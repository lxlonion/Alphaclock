import XCTest
import ClockCore

final class TimerCalendarTests: XCTestCase {
    private let iso = ISO8601DateFormatter()

    private func date(_ text: String) throws -> Date {
        try XCTUnwrap(iso.date(from: text), text)
    }

    private func calendar(_ identifier: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: identifier))
        return calendar
    }

    func testSpringGapUsesFirstValidMinuteAndStartsOvertimeOnTime() throws {
        let newYork = try calendar("America/New_York")
        let start = try date("2024-03-10T01:50:00-05:00")
        let deadline = try date("2024-03-10T03:00:00-04:00")
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "02:30"
        try timer.start(at: start, calendar: newYork)
        XCTAssertEqual(timer.deadline, deadline)
        XCTAssertEqual(timer.duration, 600)
        XCTAssertFalse(timer.finishIfNeeded(at: deadline.addingTimeInterval(-1)))
        XCTAssertTrue(timer.finishIfNeeded(at: deadline))
        XCTAssertEqual(timer.seconds(at: deadline.addingTimeInterval(30)), 30)
    }

    func testRepeatedHourUsesNearestFutureOccurrence() throws {
        let newYork = try calendar("America/New_York")
        for (start, expected) in [
            ("2024-11-03T00:45:00-04:00", "2024-11-03T01:30:00-04:00"),
            ("2024-11-03T01:45:00-04:00", "2024-11-03T01:30:00-05:00"),
            ("2024-11-03T01:10:00-05:00", "2024-11-03T01:30:00-05:00"),
            ("2024-11-03T01:45:00-05:00", "2024-11-04T01:30:00-05:00")
        ] {
            let target = try TimerInputParser.targetDate("01:30", now: date(start), calendar: newYork)
            XCTAssertEqual(target, try date(expected), start)
        }
    }

    func testDurationsAndElapsedTimeAcrossBothClockChanges() throws {
        let newYork = try calendar("America/New_York")
        for (before, after) in [
            ("2024-03-10T01:55:00-05:00", "2024-03-10T03:05:00-04:00"),
            ("2024-11-03T01:55:00-04:00", "2024-11-03T01:05:00-05:00")
        ] {
            let start = try date(before)
            let end = try date(after)
            var countdown = ClockTimer()
            countdown.input = "10"
            var elapsed = ClockTimer()
            elapsed.toggleMode()
            let anchor = TimerInstant(uptime: 1000, bootID: "A")
            let current = TimerInstant(uptime: 1600, bootID: "A")
            try countdown.start(at: start, calendar: newYork, instant: anchor)
            try elapsed.start(at: start, calendar: newYork, instant: anchor)
            XCTAssertEqual(countdown.deadline, end)
            XCTAssertTrue(countdown.finishIfNeeded(at: end, instant: current))
            XCTAssertEqual(elapsed.seconds(at: end, instant: current), 600)
            XCTAssertEqual(elapsed.seconds(at: end), 600)
        }
    }

    func testMidnightAcrossLeapDayShortMonthAndNewYear() throws {
        let utc = try calendar("UTC")
        for (before, after, day, weekday) in [
            ("2024-02-28", "2024-02-29", "29", "周四"),
            ("2024-02-29", "2024-03-01", "1", "周五"),
            ("2025-02-28", "2025-03-01", "1", "周六"),
            ("2025-04-30", "2025-05-01", "1", "周四"),
            ("2025-12-31", "2026-01-01", "1", "周四")
        ] {
            let start = try date(before + "T23:59:59Z")
            let target = try TimerInputParser.targetDate("00:00", now: start, calendar: utc)
            XCTAssertEqual(target, try date(after + "T00:00:00Z"), before)
            let readout = ClockReadout(date: target, calendar: utc)
            XCTAssertEqual(readout.weekday, weekday, before)
            XCTAssertEqual(readout.day, day, before)
        }
    }

    func testChangingSystemZoneAcrossDateLinePreservesStartedDeadline() throws {
        let east = try calendar("Pacific/Kiritimati")
        let west = try calendar("Pacific/Pago_Pago")
        let now = try date("2024-12-31T10:30:00Z")
        let settings = ClockSettings()
        let eastern = ClockReadout(date: now, calendar: settings.calendar(at: now, systemCalendar: east))
        let western = ClockReadout(date: now, calendar: settings.calendar(at: now, systemCalendar: west))
        XCTAssertEqual(eastern.day, "1")
        XCTAssertEqual(eastern.weekday, "周三")
        XCTAssertEqual(western.day, "30")
        XCTAssertEqual(western.weekday, "周一")

        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "00:45"
        try timer.start(at: now, calendar: east)
        let archived = try JSONEncoder().encode(timer)
        let restored = try JSONDecoder().decode(ClockTimer.self, from: archived)
        XCTAssertEqual(restored.deadline, try date("2024-12-31T10:45:00Z"))
        XCTAssertEqual(restored.seconds(at: now.addingTimeInterval(60)), 840)
        timer.reset()
        try timer.start(at: now, calendar: west)
        XCTAssertEqual(timer.deadline, try date("2024-12-31T11:45:00Z"))
    }
}
