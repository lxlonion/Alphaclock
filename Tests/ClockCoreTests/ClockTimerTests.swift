import XCTest
@testable import ClockCore

final class ClockTimerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testContinuousDurationIgnoresClockChangesThroughSleepPauseAndOvertime() throws {
        let start = TimerInstant(uptime: 100, bootID: "boot")
        var timer = ClockTimer()
        timer.input = "60秒"
        try timer.start(at: now, instant: start)
        let afterSleep = TimerInstant(uptime: 145, bootID: "boot")
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(3600), instant: afterSleep), 15)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(-3600), instant: afterSleep), 15)
        XCTAssertFalse(timer.finishIfNeeded(at: now.addingTimeInterval(3600), instant: afterSleep))
        timer.pause(at: now.addingTimeInterval(-3600), instant: afterSleep)
        XCTAssertEqual(timer.seconds(at: now), 15)
        timer.resume(at: now.addingTimeInterval(500), instant: TimerInstant(uptime: 300, bootID: "boot"))
        let later = TimerInstant(uptime: 325, bootID: "boot")
        XCTAssertTrue(timer.finishIfNeeded(at: now.addingTimeInterval(-500), instant: later))
        XCTAssertEqual(timer.seconds(at: now, instant: later), 10)
    }

    func testElapsedAndRecoveryUseSameBootOrWallFallback() throws {
        var timer = ClockTimer()
        timer.mode = .elapsed
        timer.input = "30.0秒"
        try timer.start(at: now, instant: TimerInstant(uptime: 100, bootID: "A"))
        timer = try JSONDecoder().decode(ClockTimer.self, from: JSONEncoder().encode(timer))
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(5000), instant: TimerInstant(uptime: 125, bootID: "A")), 55)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(40), instant: TimerInstant(uptime: 10, bootID: "B")), 70)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(-40), instant: TimerInstant(uptime: 10, bootID: "B")), 30)
        timer.reanchor(at: now.addingTimeInterval(40), instant: TimerInstant(uptime: 10, bootID: "B"))
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(-100), instant: TimerInstant(uptime: 20, bootID: "B")), 80)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(50)), 80)
    }

    func testTargetTimeUsesWallClockEvenWithContinuousInstant() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "12:00"
        try timer.start(at: now, calendar: calendar, instant: TimerInstant(uptime: 100, bootID: "A"))
        let deadline = try XCTUnwrap(timer.deadline)
        XCTAssertEqual(timer.seconds(at: deadline.addingTimeInterval(-12), instant: TimerInstant(uptime: 101, bootID: "A")), 12)
        XCTAssertTrue(timer.finishIfNeeded(at: deadline.addingTimeInterval(10), instant: TimerInstant(uptime: 102, bootID: "A")))
        XCTAssertEqual(timer.seconds(at: deadline.addingTimeInterval(10), instant: TimerInstant(uptime: 102, bootID: "A")), 10)
    }

    func testTargetClockRollbackBeforeStartSurvivesPauseArchiveAndResume() throws {
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2030-01-01T12:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let suite = "FloatingClock.targetRollback.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "12:06"
        try timer.start(at: start, calendar: calendar)
        let rollback = start.addingTimeInterval(-60)
        XCTAssertEqual(timer.seconds(at: rollback), 420)
        XCTAssertEqual(timer.deadline, start.addingTimeInterval(360))
        XCTAssertFalse(timer.finishIfNeeded(at: rollback))
        timer.pause(at: rollback)
        XCTAssertEqual(timer.seconds(at: start), 420)
        XCTAssertTrue(timer.isValid)
        XCTAssertEqual(timer.input, "12:06")
        ClockTimerStore(defaults: defaults).save([timer])
        timer = try XCTUnwrap(ClockTimerStore(defaults: defaults).load().first)
        XCTAssertEqual(timer.seconds(at: start), 420)
        let resume = start.addingTimeInterval(20)
        timer.resume(at: resume)
        XCTAssertEqual(timer.deadline, resume.addingTimeInterval(420))
        XCTAssertEqual(timer.seconds(at: resume.addingTimeInterval(20)), 400)
        XCTAssertTrue(timer.finishIfNeeded(at: resume.addingTimeInterval(420)))
        timer.reset()
        XCTAssertEqual(timer.input, "12:06")
    }

    func testTargetOvertimeAfterRollbackPauseAndResumeKeepsDisplayedZero() throws {
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2030-01-01T12:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "12:06"
        try timer.start(at: start, calendar: calendar)
        XCTAssertTrue(timer.finishIfNeeded(at: start.addingTimeInterval(370)))
        XCTAssertEqual(timer.seconds(at: start.addingTimeInterval(370)), 10)
        let rollback = start.addingTimeInterval(-60)
        XCTAssertTrue(timer.isOvertime)
        XCTAssertEqual(timer.seconds(at: rollback), 0)
        XCTAssertFalse(timer.finishIfNeeded(at: rollback))
        timer.pause(at: rollback)
        XCTAssertEqual(timer.seconds(at: start), 0)
        timer = try JSONDecoder().decode(ClockTimer.self, from: JSONEncoder().encode(timer))
        XCTAssertTrue(timer.isValid)
        timer.resume(at: start.addingTimeInterval(20))
        XCTAssertNil(timer.deadline)
        XCTAssertEqual(timer.seconds(at: start.addingTimeInterval(25)), 5)
    }

    func testRunningTargetArchiveStillUsesAbsoluteDeadlineAfterRollback() throws {
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2030-01-01T12:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "12:06"
        try timer.start(at: start, calendar: calendar)
        let restored = try JSONDecoder().decode(ClockTimer.self, from: JSONEncoder().encode(timer))
        XCTAssertTrue(restored.isValid)
        XCTAssertEqual(restored.seconds(at: start.addingTimeInterval(-60)), 420)
        XCTAssertEqual(restored.deadline, start.addingTimeInterval(360))
    }

    func testDurationAcceptsUnsignedMinutesAndStoredWholeSeconds() throws {
        for text in ["90", "5400秒", "5400.0秒"] {
            XCTAssertEqual(try TimerInputParser.duration(text), 5400, text)
        }
        XCTAssertEqual(try TimerInputParser.duration("90.0秒"), 90)
        XCTAssertEqual(try TimerInputParser.duration("0"), 0)
        let maximum = TimeInterval(9999 * 3600 + 9999 * 60)
        XCTAssertEqual(try TimerInputParser.duration("\(maximum)秒"), maximum)
        XCTAssertThrowsError(try TimerInputParser.duration("\(maximum + 1)秒"))
    }

    func testDurationRejectsAlternateFormatsAndUnboundedValues() {
        for text in ["", "abc", " 5", "-5", "+5", "−0", "90分钟", "1小时30min", "1h 30m", "90:00", "1:30:00",
                     "5s", "0.5", "30.5秒", "0.00001秒", "NaN", "inf", "1e3", "1e3秒", "999998", "999999999999999999999"] {
            XCTAssertThrowsError(try TimerInputParser.duration(text), text)
        }
    }

    func testCountdownRoundsUpThenRunsOvertimeAndTransitionsOnce() throws {
        var timer = ClockTimer()
        timer.input = "2秒"
        try timer.start(at: now)
        XCTAssertEqual(timer.deadline, now.addingTimeInterval(2))
        XCTAssertEqual(TimerDisplayFormat.totalMinutes.string(seconds: timer.seconds(at: now.addingTimeInterval(1.2)), countingDown: true), "00分01秒")
        XCTAssertFalse(timer.finishIfNeeded(at: now.addingTimeInterval(1.99)))
        XCTAssertTrue(timer.finishIfNeeded(at: now.addingTimeInterval(2)))
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(100)), 98)
        XCTAssertEqual(timer.state, .running)
        XCTAssertTrue(timer.isOvertime)
        XCTAssertNil(timer.deadline)
        XCTAssertFalse(timer.finishIfNeeded(at: now.addingTimeInterval(100)))
    }


    func testOvertimeStopResumeAndResetPreserveOriginalInput() throws {
        var timer = ClockTimer()
        timer.input = "60.0秒"
        try timer.start(at: now)
        timer.pause(at: now.addingTimeInterval(75))
        XCTAssertTrue(timer.isOvertime)
        XCTAssertEqual(timer.state, .paused)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(500)), 15)
        timer.resume(at: now.addingTimeInterval(500))
        XCTAssertNil(timer.deadline)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(510)), 25)
        timer.reset()
        XCTAssertFalse(timer.isOvertime)
        XCTAssertTrue(timer.countsDown)
        XCTAssertEqual(timer.input, "60.0秒")
        try timer.start(at: now)
        XCTAssertEqual(timer.deadline, now.addingTimeInterval(60))
    }

    func testOvertimeSurvivesSerializationAndLateWakeKeepsFullOverrun() throws {
        var timer = ClockTimer()
        timer.input = "1"
        try timer.start(at: now)
        var restored = try JSONDecoder().decode(ClockTimer.self, from: JSONEncoder().encode(timer))
        XCTAssertTrue(restored.finishIfNeeded(at: now.addingTimeInterval(3600)))
        XCTAssertEqual(restored.seconds(at: now.addingTimeInterval(3600)), 3540)
        let overtime = try JSONDecoder().decode(ClockTimer.self, from: JSONEncoder().encode(restored))
        XCTAssertTrue(overtime.isOvertime)
        XCTAssertNil(overtime.deadline)
        XCTAssertEqual(overtime.seconds(at: now.addingTimeInterval(3660)), 3600)
        let countdown = try JSONDecoder().decode(ClockTimer.self, from: JSONEncoder().encode(timer))
        XCTAssertFalse(countdown.isOvertime)
        XCTAssertEqual(countdown.deadline, now.addingTimeInterval(60))
    }

    func testStoppingExactlyAtZeroKeepsOvertimePaused() throws {
        var timer = ClockTimer()
        timer.input = "1秒"
        try timer.start(at: now)
        timer.pause(at: now.addingTimeInterval(1))
        XCTAssertTrue(timer.isOvertime)
        XCTAssertEqual(timer.state, .paused)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(20)), 0)
        timer.resume(at: now.addingTimeInterval(20))
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(21)), 1)
    }

    func testElapsedFromZeroAndStopResumePreservesElapsedTime() throws {
        var timer = ClockTimer()
        timer.toggleMode()
        try timer.start(at: now)
        XCTAssertEqual(timer.mode, .elapsed)
        XCTAssertNil(timer.deadline)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(90)), 90)
        timer.pause(at: now.addingTimeInterval(90))
        XCTAssertEqual(timer.state, .paused)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(900)), 90)
        timer.resume(at: now.addingTimeInterval(900))
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(910)), 100)
        XCTAssertFalse(timer.finishIfNeeded(at: now.addingTimeInterval(100_000)))
    }

    func testCountdownStopResumeSchedulesOnlyRemainingTime() throws {
        var timer = ClockTimer()
        timer.input = "90"
        try timer.start(at: now)
        timer.pause(at: now.addingTimeInterval(60))
        XCTAssertNil(timer.deadline)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(600)), 5340)
        timer.resume(at: now.addingTimeInterval(600))
        XCTAssertEqual(timer.deadline, now.addingTimeInterval(5940))
    }

    func testZeroCountdownFailsWithoutChangingRunningState() throws {
        var timer = ClockTimer()
        timer.input = "0"
        XCTAssertThrowsError(try timer.start(at: now))
        XCTAssertEqual(timer.state, .idle)
        timer.mode = .elapsed
        try timer.start(at: now)
        XCTAssertEqual(timer.seconds(at: now), 0)
    }

    func testElapsedCanStartFromNonzero() throws {
        var timer = ClockTimer()
        timer.mode = .elapsed
        timer.input = "5400.0秒"
        try timer.start(at: now)
        XCTAssertEqual(timer.mode, .elapsed)
        XCTAssertEqual(timer.seconds(at: now.addingTimeInterval(30)), 5430)
        timer.reset()
        XCTAssertEqual(timer.state, .idle)
        XCTAssertEqual(timer.seconds(at: now), 0)
    }

    func testTargetTimeRollsToTomorrowAndRejectsAlternateFormats() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let formatter = ISO8601DateFormatter()
        let date = formatter.date(from: "2026-11-15T23:30:00+08:00")!
        XCTAssertEqual(try TimerInputParser.targetDate("00:15", now: date, calendar: calendar), formatter.date(from: "2026-11-16T00:15:00+08:00")!)
        XCTAssertEqual(try TimerInputParser.targetDate("23:30", now: date, calendar: calendar), date.addingTimeInterval(86_400))
        for text in ["2026-11-16 09:00", "23:30:10", "24:00", "12:60", "7:00", " 07:00", "+07:00", "07:0", "7:"] {
            XCTAssertThrowsError(try TimerInputParser.targetDate(text, now: date, calendar: calendar), text)
        }
    }

    func testSameDayTargetAt1840From1834IsSixMinutes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = ISO8601DateFormatter().date(from: "2026-11-15T18:34:00+08:00")!
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "18:40"
        try timer.start(at: now, calendar: calendar)
        XCTAssertEqual(timer.duration, 360)
        XCTAssertEqual(timer.seconds(at: now), 360)
        XCTAssertEqual(timer.deadline, now.addingTimeInterval(360))
    }

    func testSameDayTargetKeepsSecondsAndOnlyPassedTimesRollToTomorrow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = ISO8601DateFormatter().date(from: "2026-11-15T18:34:45+08:00")!
        XCTAssertEqual(try TimerInputParser.targetDate("18:40", now: now, calendar: calendar).timeIntervalSince(now), 315)
        XCTAssertEqual(try TimerInputParser.targetDate("18:30", now: now, calendar: calendar).timeIntervalSince(now), 86_115)
    }

    func testTargetTimerUsesDeadlineAndSurvivesLongSleep() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "12:00"
        try timer.start(at: now, calendar: calendar)
        XCTAssertTrue(timer.isValid)
        XCTAssertEqual(timer.deadline, try TimerInputParser.targetDate(timer.input, now: now, calendar: calendar))
        XCTAssertTrue(timer.finishIfNeeded(at: now.addingTimeInterval(1_000_000_000)))
        XCTAssertEqual(timer.state, .running)
        XCTAssertTrue(timer.isOvertime)
    }

    func testDisplayFormat() {
        XCTAssertEqual(TimerDisplayFormat.totalMinutes.string(seconds: 5400, countingDown: true), "90分00秒")
        XCTAssertEqual(TimerDisplayFormat.hoursMinutes.string(seconds: 5400, countingDown: true), "1时30分00秒")
        XCTAssertEqual(TimerDisplayFormat.totalMinutes.string(seconds: 0, countingDown: false), "00分00秒")
        XCTAssertEqual(TimerDisplayFormat.totalMinutes.string(seconds: 59.9, countingDown: false), "00分59秒")
    }

    func testTimerStoreRestoresActiveTimersAndCapsAtThree() throws {
        let suite = "FloatingClock.timerTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var timer = ClockTimer()
        timer.input = "90"
        try timer.start(at: now)
        let store = ClockTimerStore(defaults: defaults)
        store.save([timer, ClockTimer(), ClockTimer(), ClockTimer()])
        let restored = store.load()
        XCTAssertEqual(restored.count, 3)
        XCTAssertEqual(restored[0], timer)
        XCTAssertEqual(restored[0].seconds(at: now.addingTimeInterval(3600)), 1800)
        defaults.set(Data("invalid".utf8), forKey: "FloatingClock.timers.v1")
        XCTAssertTrue(store.load().isEmpty)
    }

    func testAttachmentGrowsAwayFromScreenEdgesAndCollapsesToOriginalDial() {
        let screen = CGRect(x: -1920, y: 1080, width: 1920, height: 1080)
        for (y, above) in [(1100.0, true), (1850.0, false)] {
            let dial = CGRect(x: -1800, y: y, width: 248, height: 248)
            let layout = TimerAttachmentLayout(clock: dial, trayHeight: 254, screen: screen)
            XCTAssertEqual(layout.isAbove, above)
            XCTAssertTrue(screen.contains(layout.frame))
            XCTAssertEqual(layout.dialFrame.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY), dial)
            XCTAssertEqual(layout.trayFrame.height, 254)
            XCTAssertEqual(TimerAttachmentLayout(clock: dial, trayHeight: 0, screen: screen).frame, dial)
        }
    }

    func testSmallDialExpandsToUsableRowWidthAndStaysOnDisplay() {
        let screen = CGRect(x: 0, y: 25, width: 1440, height: 875)
        for x in [0.0, 1276] {
            let layout = TimerAttachmentLayout(clock: CGRect(x: x, y: 600, width: 164, height: 164), trayHeight: 254, screen: screen)
            XCTAssertEqual(layout.frame.width, 284)
            XCTAssertTrue(screen.contains(layout.frame))
            XCTAssertTrue(layout.frame.contains(layout.dialFrame.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY)))
        }
    }

    func testSingleTimerFooterStaysBelowClockAndTrayInBothDirections() {
        let screen = CGRect(x: -1920, y: 1080, width: 1920, height: 1080)
        for (y, above) in [(1150.0, true), (1850.0, false)] {
            let clock = CGRect(x: -1800, y: y, width: 248, height: 248)
            let layout = TimerAttachmentLayout(clock: clock, trayHeight: 98, screen: screen, footerHeight: 28)
            XCTAssertEqual(layout.isAbove, above)
            XCTAssertTrue(screen.contains(layout.frame))
            XCTAssertEqual(layout.dialFrame.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY), clock)
            XCTAssertGreaterThanOrEqual(layout.dialFrame.minY, 28)
            XCTAssertGreaterThanOrEqual(layout.trayFrame.minY, 28 + ClockLayout.padding)
            XCTAssertEqual(layout.frame.height, clock.height + 98 + 28)
        }
    }

    func testAttachmentAndQuickEntrySwitchAtTheSameScreenMidline() {
        let screen = CGRect(x: -1920, y: 1080, width: 1920, height: 1080)
        for trayHeight in [62.0, 170] {
            for offset in [-1.0, 0, 1, -1, 1] {
                let dial = CGRect(x: -1800, y: screen.midY - 124 + offset, width: 248, height: 248)
                let layout = TimerAttachmentLayout(clock: dial, trayHeight: trayHeight, screen: screen,
                                                    footerHeight: trayHeight == 62 ? 28 : 0, constrainToScreen: false)
                XCTAssertEqual(layout.isAbove, QuickAccessLayout.corner(for: dial, on: screen).isBottom)
                XCTAssertEqual(layout.dialFrame.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY), dial)
            }
        }
    }

    func testOversizedAttachmentUsesScreenHeightWithoutShrinkingDial() {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 620)
        let side: CGFloat = 444
        for y in [5.0, 171.0] {
            let dial = CGRect(x: 300, y: y, width: side, height: side)
            let layout = TimerAttachmentLayout(clock: dial, trayHeight: 256, screen: screen)
            XCTAssertTrue(screen.contains(layout.frame))
            XCTAssertEqual(layout.dialFrame.size, dial.size)
            XCTAssertEqual(layout.trayFrame.height, 176)
            XCTAssertEqual(layout.isAbove, y < screen.midY - side / 2)
            let drag = TimerAttachmentLayout(clock: dial, trayHeight: 256, screen: screen, constrainToScreen: false)
            XCTAssertEqual(drag.dialFrame.offsetBy(dx: drag.frame.minX, dy: drag.frame.minY), dial)
            XCTAssertEqual(TimerAttachmentLayout(clock: dial, trayHeight: 0, screen: screen).frame, dial)
        }
    }

    func testDraggingKeepsTheDialAnchoredAcrossEdgesAndOversizedAttachments() {
        let screen = CGRect(x: -1920, y: 1080, width: 1920, height: 800)
        for side in [164.0, 384] {
            for x in [screen.minX - 40, screen.maxX - side + 40] {
                for y in [screen.minY - 40, screen.midY - side / 2, screen.maxY - side + 40] {
                    let dial = CGRect(x: x, y: y, width: side, height: side)
                    let layout = TimerAttachmentLayout(clock: dial, trayHeight: 254, screen: screen,
                                                        footerHeight: 28, constrainToScreen: false)
                    XCTAssertEqual(layout.dialFrame.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY), dial)
                }
            }
        }
    }
}
