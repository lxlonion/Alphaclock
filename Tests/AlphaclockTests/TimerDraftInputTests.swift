import AppKit
import XCTest
import ClockCore
@testable import Alphaclock

private final class DraftNotifications: TimerNotificationScheduling {
    private(set) var scheduled: [ClockTimer] = []

    func schedule(_ timer: ClockTimer, completion: @escaping (String?) -> Void) {
        scheduled.append(timer)
        completion(nil)
    }

    func cancel(_ id: UUID) {}
}

private final class DraftSession {
    let window: NSWindow
    let coordinator: TimerCoordinator
    let notifications = DraftNotifications()
    let row: TimerRowView
    private let suite = "FloatingClock.timerDraft.\(UUID())"
    private let defaults: UserDefaults

    var timer: ClockTimer { coordinator.timers[0] }
    var savedTimer: ClockTimer? { ClockTimerStore(defaults: defaults).load().first }

    init(input: String, mode: ClockTimerMode = .countdown, kind: ClockTimerInput = .duration, now: Date) throws {
        _ = NSApplication.shared
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let frame = NSRect(x: 0, y: 0, width: 284, height: 120)
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let tray = TimerTrayView(frame: frame)
        window.contentView = tray
        var draft = ClockTimer()
        draft.input = input
        draft.mode = mode
        draft.inputKind = kind
        ClockTimerStore(defaults: defaults).save([draft])
        coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: notifications,
                                       now: { now }, instant: { TimerInstant(uptime: 100, bootID: "draft-input") })
        tray.coordinator = coordinator
        let settings = ClockSettings()
        coordinator.onChange = { [weak tray] in tray?.refresh(settings: settings) }
        coordinator.restore()
        tray.layout()
        row = try XCTUnwrap(tray.rows.first)
    }

    deinit { defaults.removePersistentDomain(forName: suite) }

    func focus(_ input: TimerNumberInput) throws -> NSTextView {
        XCTAssertTrue(window.makeFirstResponder(input.field))
        input.field.selectText(nil)
        return try XCTUnwrap(input.field.currentEditor() as? NSTextView)
    }

    func enter(_ text: String, in input: TimerNumberInput) throws -> NSTextView {
        let editor = try focus(input)
        editor.insertText(text, replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, text)
        return editor
    }

    func leaveEditing() {
        XCTAssertTrue(window.makeFirstResponder(nil))
    }
}

final class TimerDraftInputTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRestoredDurationsKeepTheirSavedModeOnPlayAndReturn() throws {
        let fixtures: [(String, ClockTimerMode, Int, Bool)] = [
            ("5", .countdown, 5, false),
            ("0", .elapsed, 0, true),
            ("420.0秒", .elapsed, 7, true),
            ("300.0秒", .countdown, 5, false)
        ]
        for (input, mode, minutes, pressReturn) in fixtures {
            let session = try DraftSession(input: input, mode: mode, now: now)
            let row = session.row
            XCTAssertEqual(row.signButton.title, mode == .elapsed ? "−" : "+", input)
            XCTAssertEqual(row.kindButton.isEnabled, mode == .countdown, input)
            XCTAssertFalse(row.durationInput.isHidden, input)
            XCTAssertEqual(row.durationInput.minutes.value, minutes, input)
            _ = try session.focus(row.durationInput.minutes)
            session.leaveEditing()
            XCTAssertEqual(session.timer.input, input)
            XCTAssertEqual(session.savedTimer?.input, input)
            XCTAssertEqual(session.savedTimer?.mode, mode)

            if pressReturn {
                let editor = try session.focus(row.durationInput.minutes)
                editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            } else {
                row.primaryButton.performClick(nil)
            }
            let seconds = Double(minutes * 60)
            XCTAssertEqual(session.timer.state, .running, input)
            XCTAssertEqual(session.timer.mode, mode, input)
            XCTAssertEqual(session.timer.inputKind, .duration, input)
            XCTAssertEqual(session.timer.duration, seconds, input)
            XCTAssertEqual(session.timer.accumulated, mode == .elapsed ? seconds : 0, input)
            XCTAssertEqual(session.timer.deadline, mode == .countdown ? now.addingTimeInterval(seconds) : nil, input)
            XCTAssertEqual(session.notifications.scheduled.count, mode == .countdown ? 1 : 0, input)
            XCTAssertEqual(session.savedTimer, session.timer, input)
        }
    }

    func testRestartAfterResetKeepsSavedModeAndInput() throws {
        let target = try TimerInputParser.targetDate("00:01", now: now)
        let fixtures: [(String, ClockTimerMode, ClockTimerInput, TimeInterval)] = [
            ("5", .elapsed, .duration, 300),
            ("1.0秒", .countdown, .duration, 1),
            ("00:01", .countdown, .targetTime, target.timeIntervalSince(now))
        ]
        for (input, mode, kind, seconds) in fixtures {
            let session = try DraftSession(input: input, mode: mode, kind: kind, now: now)
            let row = session.row
            let deadline = mode == .countdown ? now.addingTimeInterval(seconds) : nil
            for startCount in 1...2 {
                XCTAssertEqual(row.signButton.title, mode == .elapsed ? "−" : "+", input)
                row.primaryButton.performClick(nil)
                XCTAssertEqual(session.timer.state, .running, input)
                XCTAssertEqual(session.timer.mode, mode, input)
                XCTAssertEqual(session.timer.inputKind, kind, input)
                XCTAssertEqual(session.timer.duration, seconds, input)
                XCTAssertEqual(session.timer.accumulated, mode == .elapsed ? seconds : 0, input)
                XCTAssertEqual(session.timer.deadline, deadline, input)
                XCTAssertEqual(session.notifications.scheduled.count, mode == .countdown ? startCount : 0, input)
                XCTAssertEqual(session.savedTimer?.input, input, input)

                row.primaryButton.performClick(nil)
                XCTAssertEqual(session.timer.state, .paused, input)
                row.resetButton.performClick(nil)
                XCTAssertEqual(session.timer.state, .idle, input)
                XCTAssertEqual(session.savedTimer?.mode, mode, input)
            }
        }
    }

    func testEditingElapsedDurationKeepsModeAndUsesSelectedWholeMinutes() throws {
        let session = try DraftSession(input: "330.0秒", mode: .elapsed, now: now)
        let row = session.row
        _ = try session.enter("7", in: row.durationInput.minutes)
        session.leaveEditing()
        XCTAssertEqual(session.timer.mode, .elapsed)
        XCTAssertEqual(session.savedTimer?.mode, .elapsed)
        XCTAssertEqual(session.savedTimer?.input, "420.0秒")
        XCTAssertEqual(row.signButton.title, "−")

        row.signButton.performClick(nil)
        XCTAssertEqual(session.savedTimer?.input, "420.0秒")
        XCTAssertEqual(session.savedTimer?.mode, .countdown)
        XCTAssertEqual(row.signButton.title, "+")

        _ = try session.enter("8", in: row.durationInput.minutes)
        row.primaryButton.performClick(nil)
        XCTAssertEqual(session.timer.state, .running)
        XCTAssertEqual(session.timer.mode, .countdown)
        XCTAssertEqual(session.timer.duration, 480)
        XCTAssertEqual(session.notifications.scheduled.first?.deadline, now.addingTimeInterval(480))
    }

    func testSignButtonChangesCountdownToZeroElapsed() throws {
        let session = try DraftSession(input: "5", now: now)
        XCTAssertEqual(session.row.signButton.title, "+")
        session.row.signButton.performClick(nil)
        XCTAssertEqual(session.row.signButton.title, "−")
        XCTAssertEqual(session.savedTimer?.mode, .elapsed)
        XCTAssertEqual(session.savedTimer?.input, "0")

        session.row.primaryButton.performClick(nil)
        XCTAssertEqual(session.timer.state, .running)
        XCTAssertEqual(session.timer.mode, .elapsed)
        XCTAssertEqual(session.timer.duration, 0)
        XCTAssertTrue(session.notifications.scheduled.isEmpty)
    }

    func testNumberFieldRequiresDirectionButtonAndNormalizesUnsignedMinutes() throws {
        let session = try DraftSession(input: "5", now: now)
        let row = session.row
        for text in ["-5", "−5", "+5"] {
            let editor = try session.focus(row.durationInput.minutes)
            editor.insertText(text, replacementRange: editor.selectedRange())
            XCTAssertEqual(editor.string, "5")
        }
        session.leaveEditing()

        row.signButton.performClick(nil)
        _ = try session.enter("90", in: row.durationInput.minutes)
        session.leaveEditing()
        XCTAssertEqual(session.savedTimer?.input, "5400.0秒")
        XCTAssertEqual(session.savedTimer?.mode, .elapsed)
        let refreshed = expectation(description: "Deferred field update")
        DispatchQueue.main.async { refreshed.fulfill() }
        wait(for: [refreshed], timeout: 1)
        XCTAssertEqual(row.durationInput.hours.value, 1)
        XCTAssertEqual(row.durationInput.minutes.value, 30)
    }

    func testMaximumDurationCanBeEnteredAndReopenedWithBothFieldsAtFourDigits() throws {
        let session = try DraftSession(input: "5", now: now)
        let row = session.row
        _ = try session.enter("9999", in: row.durationInput.hours)
        session.leaveEditing()
        _ = try session.enter("9999", in: row.durationInput.minutes)
        session.leaveEditing()
        let seconds = TimeInterval(9999 * 3600 + 9999 * 60)
        let input = try XCTUnwrap(session.savedTimer?.input)
        XCTAssertEqual(input, "\(seconds)秒")

        let restored = try DraftSession(input: input, now: now)
        XCTAssertEqual(restored.row.durationInput.hours.value, 9999)
        XCTAssertEqual(restored.row.durationInput.minutes.value, 9999)
        restored.row.primaryButton.performClick(nil)
        XCTAssertEqual(restored.timer.duration, seconds)
        XCTAssertEqual(restored.notifications.scheduled.first?.deadline, now.addingTimeInterval(seconds))
    }

    func testUnsupportedDurationDraftsStayUnchangedUntilAFieldChanges() throws {
        for input in ["-5", "5分30秒", "1分钟0.00001秒", "999998"] {
            let session = try DraftSession(input: input, now: now)
            let row = session.row
            XCTAssertEqual(row.signButton.title, "+", input)
            _ = try session.focus(row.durationInput.minutes)
            session.leaveEditing()
            row.primaryButton.performClick(nil)
            XCTAssertEqual(session.timer.state, .idle, input)
            XCTAssertEqual(session.savedTimer?.input, input)
            XCTAssertFalse(row.statusLabel.isHidden, input)
            XCTAssertTrue(session.notifications.scheduled.isEmpty, input)
            let editor = try session.enter("7", in: row.durationInput.minutes)
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            XCTAssertEqual(session.timer.state, .running, input)
            XCTAssertEqual(session.savedTimer?.input, "420.0秒", input)
            XCTAssertEqual(session.notifications.scheduled.first?.deadline, now.addingTimeInterval(420), input)
        }
    }

    func testUnsupportedTargetDraftsRequireEnteringACurrentTime() throws {
        let expected = try TimerInputParser.targetDate("00:45", now: now)
        for input in ["2030-11-15 19:30", "12:34:56"] {
            let session = try DraftSession(input: input, kind: .targetTime, now: now)
            let row = session.row
            _ = try session.focus(row.targetInput.minutes)
            session.leaveEditing()
            row.primaryButton.performClick(nil)
            XCTAssertEqual(session.timer.state, .idle, input)
            XCTAssertEqual(session.savedTimer?.input, input)
            XCTAssertTrue(session.notifications.scheduled.isEmpty, input)

            let editor = try session.enter("45", in: row.targetInput.minutes)
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            XCTAssertEqual(session.timer.state, .running, input)
            XCTAssertEqual(session.savedTimer?.input, "00:45", input)
            XCTAssertEqual(session.timer.deadline, expected, input)
            XCTAssertEqual(session.notifications.scheduled.first?.deadline, expected, input)
        }
    }

    func testPastingMidnightReplacesUnsupportedTargetAndStartsOnReturn() throws {
        let input = "12:34:56"
        let session = try DraftSession(input: input, kind: .targetTime, now: now)
        let row = session.row
        let hourEditor = try session.focus(row.targetInput.hours)
        XCTAssertEqual(hourEditor.string, "00")
        session.leaveEditing()
        row.primaryButton.performClick(nil)
        XCTAssertEqual(session.savedTimer?.input, input)
        XCTAssertEqual(session.timer.state, .idle)

        let editor = try session.focus(row.targetInput.hours)
        editor.insertText("0000", replacementRange: editor.selectedRange())
        let minuteEditor = try XCTUnwrap(row.targetInput.minutes.field.currentEditor() as? NSTextView)
        XCTAssertEqual(minuteEditor.string, "00")
        XCTAssertEqual(session.savedTimer?.input, "00:00")
        minuteEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))

        let refreshed = expectation(description: "Deferred field update")
        DispatchQueue.main.async { refreshed.fulfill() }
        wait(for: [refreshed], timeout: 1)
        let deadline = try TimerInputParser.targetDate("00:00", now: now)
        XCTAssertEqual(session.savedTimer?.input, "00:00")
        XCTAssertEqual(session.timer.state, .running)
        XCTAssertEqual(session.timer.deadline, deadline)
        XCTAssertEqual(session.notifications.scheduled.map(\.deadline), [deadline])
    }

    func testEnteringZeroReplacesUnsupportedElapsedDuration() throws {
        let input = "-0"
        let session = try DraftSession(input: input, mode: .elapsed, now: now)
        let row = session.row
        let rejected = try session.focus(row.durationInput.minutes)
        rejected.insertText("-5", replacementRange: rejected.selectedRange())
        XCTAssertEqual(rejected.string, "0")
        session.leaveEditing()
        row.primaryButton.performClick(nil)
        XCTAssertEqual(session.savedTimer?.input, input)
        XCTAssertEqual(session.timer.state, .idle)

        let editor = try session.enter("0", in: row.durationInput.minutes)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(session.savedTimer?.input, "0.0秒")
        XCTAssertEqual(session.timer.state, .running)
        XCTAssertEqual(session.timer.mode, .elapsed)
        XCTAssertEqual(session.timer.duration, 0)
        XCTAssertTrue(session.notifications.scheduled.isEmpty)
    }

    func testKindButtonRestoresDefaultCountdownDurationFromTarget() throws {
        let session = try DraftSession(input: "12:34", kind: .targetTime, now: now)
        session.row.kindButton.performClick(nil)
        XCTAssertFalse(session.row.durationInput.isHidden)
        XCTAssertEqual(session.row.signButton.title, "+")
        XCTAssertEqual(session.savedTimer?.mode, .countdown)
        XCTAssertEqual(session.savedTimer?.inputKind, .duration)
        XCTAssertEqual(session.savedTimer?.input, "5")
        session.row.primaryButton.performClick(nil)
        XCTAssertEqual(session.timer.state, .running)
        XCTAssertEqual(session.timer.deadline, now.addingTimeInterval(300))
    }

    func testFullWidthDigitsAndMixedPastesDoNotReplaceTheDraft() throws {
        for kind in [ClockTimerInput.duration, .targetTime] {
            let session = try DraftSession(input: kind == .duration ? "5" : "12:34", kind: kind, now: now)
            let input = kind == .duration ? session.row.durationInput : session.row.targetInput
            let original = session.timer
            for field in [input.hours, input.minutes] {
                for paste in ["１２", "1２", "9a", " 5", "5 ", "12:34"] {
                    let editor = try session.focus(field)
                    let before = editor.string
                    editor.insertText(paste, replacementRange: editor.selectedRange())
                    XCTAssertEqual(editor.string, before, paste)
                    XCTAssertTrue(field.field.currentEditor() === editor)
                    session.leaveEditing()
                    XCTAssertEqual(session.savedTimer, original, paste)
                }
            }
            XCTAssertTrue(session.notifications.scheduled.isEmpty)
        }
    }

    func testInvalidFourDigitTimesDoNotAdvanceOrReplaceTheTarget() throws {
        let session = try DraftSession(input: "12:34", kind: .targetTime, now: now)
        let input = session.row.targetInput
        for paste in ["2400", "2360", "0060", "9999"] {
            let editor = try session.focus(input.hours)
            editor.insertText(paste, replacementRange: editor.selectedRange())
            XCTAssertTrue(input.hours.field.currentEditor() === editor)
            XCTAssertEqual(editor.string, "12", paste)
            XCTAssertEqual(input.minutes.value, 34)
            XCTAssertEqual(session.savedTimer?.input, "12:34")
            XCTAssertTrue(session.notifications.scheduled.isEmpty)
        }
        let editor = try session.focus(input.hours)
        editor.insertText("2359", replacementRange: editor.selectedRange())
        XCTAssertNotNil(input.minutes.field.currentEditor())
        XCTAssertEqual(session.savedTimer?.input, "23:59")
    }

    func testClearingDurationThenEnteringAReplacementOnlyStartsOnReturn() throws {
        let session = try DraftSession(input: "5", now: now)
        let editor = try session.focus(session.row.durationInput.minutes)
        editor.deleteBackward(nil)
        XCTAssertEqual(editor.string, "")
        XCTAssertEqual(session.savedTimer?.input, "5")
        XCTAssertEqual(session.timer.state, .idle)
        XCTAssertTrue(session.notifications.scheduled.isEmpty)
        editor.insertText("7", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(session.timer.state, .running)
        XCTAssertEqual(session.notifications.scheduled.map(\.deadline), [now.addingTimeInterval(420)])
    }

    func testTabMovesFromHoursToMinutesAndReturnStartsTheTimer() throws {
        let session = try DraftSession(input: "5", now: now)
        let row = session.row
        let editor = try session.enter("1", in: row.durationInput.hours)
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        let minutes = try XCTUnwrap(row.durationInput.minutes.field.currentEditor() as? NSTextView)
        XCTAssertTrue(session.window.firstResponder === minutes)
        XCTAssertEqual(minutes.selectedRange(), NSRange(location: 0, length: 1))
        minutes.insertText("25", replacementRange: minutes.selectedRange())
        minutes.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(session.timer.duration, 5100)
        XCTAssertEqual(session.notifications.scheduled.count, 1)
    }

    func testAccessibleLabelsFollowInputKindAndTimerState() throws {
        let session = try DraftSession(input: "5", now: now)
        let row = session.row
        for input in [row.durationInput, row.targetInput] {
            XCTAssertEqual(input.hours.field.accessibilityLabel(), "小时")
            XCTAssertEqual(input.minutes.field.accessibilityLabel(), "分钟")
            XCTAssertEqual(input.hours.stepper.accessibilityLabel(), "调整小时")
            XCTAssertEqual(input.minutes.stepper.accessibilityLabel(), "调整分钟")
        }
        XCTAssertEqual(row.deleteButton.accessibilityLabel(), "删除计时")
        XCTAssertEqual(row.primaryButton.accessibilityLabel(), "开始计时")
        XCTAssertTrue(try XCTUnwrap(row.kindButton.accessibilityLabel()).hasPrefix("时长"))
        row.kindButton.performClick(nil)
        XCTAssertTrue(try XCTUnwrap(row.kindButton.accessibilityLabel()).hasPrefix("到点时间"))
        row.primaryButton.performClick(nil)
        XCTAssertEqual(row.primaryButton.accessibilityLabel(), "停止并保留当前时间")
        row.primaryButton.performClick(nil)
        XCTAssertEqual(row.primaryButton.accessibilityLabel(), "继续计时")
        XCTAssertFalse(row.resetButton.isHidden)
        XCTAssertEqual(row.resetButton.accessibilityLabel(), "重设计时")
    }

    func testClearingTheOnlyDurationFieldCannotStartThePreviousCountdown() throws {
        let session = try DraftSession(input: "5", now: now)
        let editor = try session.focus(session.row.durationInput.minutes)
        editor.deleteBackward(nil)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(session.timer.state, .idle)
        XCTAssertEqual(session.savedTimer?.state, .idle)
        XCTAssertTrue(session.notifications.scheduled.isEmpty)
        XCTAssertFalse(session.row.statusLabel.isHidden)
    }
}
