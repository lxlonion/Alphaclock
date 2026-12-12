import AppKit
import ClockCore
import XCTest
@testable import Alphaclock

private final class RefreshClock {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var wallOffset: TimeInterval = 0
    var continuousOffset: TimeInterval = 0
    private(set) var wallSamples = 0
    private(set) var continuousSamples = 0

    func now() -> Date {
        wallSamples += 1
        return start.addingTimeInterval(wallOffset)
    }

    func instant() -> TimerInstant {
        continuousSamples += 1
        return TimerInstant(uptime: 100 + continuousOffset, bootID: "timer-refresh")
    }

    func advance(by seconds: TimeInterval) {
        wallOffset = seconds
        continuousOffset = seconds
    }
}

private final class RefreshNotifications: TimerNotificationScheduling {
    var completion: ((String?) -> Void)?

    func schedule(_ timer: ClockTimer, completion: @escaping (String?) -> Void) {
        self.completion = completion
    }

    func cancel(_ id: UUID) {}
}

private final class RefreshSession {
    private let suite = "FloatingClock.timerRefresh.\(UUID())"
    private let defaults: UserDefaults
    let clock = RefreshClock()
    let notifications = RefreshNotifications()
    let coordinator: TimerCoordinator
    let panel: ClockPanel
    private(set) var fullRefreshes = 0

    var savedTimers: [ClockTimer] { ClockTimerStore(defaults: defaults).load() }

    init() throws {
        _ = NSApplication.shared
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: notifications,
                                       now: clock.now, instant: clock.instant)
        panel = ClockPanel(settings: ClockSettings())
        panel.timerCoordinator = coordinator
        coordinator.onChange = { [weak self] in
            guard let self else { return }
            self.fullRefreshes += 1
            self.panel.refreshTimers()
        }
        coordinator.restore()
    }

    func addRow(input: String? = nil) throws -> TimerRowView {
        let id = try XCTUnwrap(coordinator.add())
        if let input { coordinator.editInput(id, text: input) }
        return try XCTUnwrap(panel.timerTray.rows.first(where: { $0.id == id }))
    }

    deinit {
        panel.hideClock()
        defaults.removePersistentDomain(forName: suite)
    }
}

final class TimerRefreshTests: XCTestCase {
    func testOrdinaryTicksWriteOnlyChangedReadoutsAndPreserveEditing() throws {
        let session = try RefreshSession()
        let panel = session.panel
        panel.layoutScreenFrameOverride = CGRect(x: 0, y: 0, width: 1000, height: 300)
        let running = try session.addRow(input: "8秒")
        session.coordinator.primaryAction(running.id)
        let paused = try session.addRow(input: "3秒")
        session.coordinator.primaryAction(paused.id)
        session.coordinator.primaryAction(paused.id)
        let idle = try session.addRow()
        panel.showClock()
        panel.face.layoutSubtreeIfNeeded()
        let field = idle.durationInput.minutes.field
        XCTAssertTrue(panel.makeFirstResponder(field))
        field.selectText(nil)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("19", replacementRange: editor.selectedRange())
        let selection = NSRange(location: 1, length: 1)
        editor.setSelectedRange(selection)

        var writes: [String] = []
        let runningObserver = running.timeField.observe(\.stringValue) { field, _ in writes.append(field.stringValue) }
        let pausedObserver = paused.timeField.observe(\.stringValue) { field, _ in writes.append(field.stringValue) }
        let idleObserver = idle.timeField.observe(\.stringValue) { field, _ in writes.append(field.stringValue) }
        defer { withExtendedLifetime((runningObserver, pausedObserver, idleObserver)) {} }

        let fullRefreshes = session.fullRefreshes
        let wallSamples = session.clock.wallSamples
        let continuousSamples = session.clock.continuousSamples
        let windowFrame = panel.frame
        let clipBounds = panel.timerTray.scrollView.contentView.bounds
        let buttonFrame = panel.addTimerButton.frame.offsetBy(dx: 1, dy: 0)
        panel.addTimerButton.frame = buttonFrame
        panel.timerTray.needsLayout = false

        for offset in [0.2, 0.4, 0.6, 0.8] {
            session.clock.advance(by: offset)
            session.coordinator.tick()
        }
        XCTAssertTrue(writes.isEmpty)
        XCTAssertFalse(panel.timerTray.needsLayout)

        session.clock.advance(by: 1.2)
        session.coordinator.tick()
        XCTAssertEqual(writes, ["00分07秒"])
        XCTAssertEqual(session.fullRefreshes, fullRefreshes)
        XCTAssertEqual(session.clock.wallSamples - wallSamples, 5)
        XCTAssertEqual(session.clock.continuousSamples - continuousSamples, 5)
        XCTAssertEqual(panel.frame, windowFrame)
        XCTAssertEqual(panel.timerTray.scrollView.contentView.bounds, clipBounds)
        XCTAssertEqual(panel.addTimerButton.frame, buttonFrame)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertTrue(field.currentEditor() === editor)
        XCTAssertEqual(editor.string, "19")
        XCTAssertEqual(editor.selectedRange(), selection)
    }

    func testTickUsesContinuousTimeForDurationsAndWallTimeForTargets() throws {
        let session = try RefreshSession()
        let duration = try session.addRow(input: "2")
        session.coordinator.primaryAction(duration.id)
        let target = try session.addRow()
        session.coordinator.setInputKind(target.id, kind: .targetTime, at: session.clock.start)
        session.coordinator.primaryAction(target.id)
        session.panel.showClock()

        let fullRefreshes = session.fullRefreshes
        let wallSamples = session.clock.wallSamples
        let continuousSamples = session.clock.continuousSamples
        session.clock.wallOffset = 5
        session.clock.continuousOffset = 2
        session.coordinator.tick()

        XCTAssertEqual(duration.timeField.stringValue, "01分58秒")
        XCTAssertEqual(target.timeField.stringValue, "00分55秒")
        XCTAssertEqual(session.fullRefreshes, fullRefreshes)
        XCTAssertEqual(session.clock.wallSamples - wallSamples, 1)
        XCTAssertEqual(session.clock.continuousSamples - continuousSamples, 1)
        let savedDuration = try XCTUnwrap(session.savedTimers.first(where: { $0.id == duration.id }))
        XCTAssertEqual(savedDuration.startedAt, session.clock.start.addingTimeInterval(5))
        XCTAssertEqual(savedDuration.accumulated, 2)

        session.panel.hideClock()
        session.clock.wallOffset = 6
        session.clock.continuousOffset = 3
        session.coordinator.tick()
        XCTAssertEqual(duration.timeField.stringValue, "01分58秒")
        XCTAssertEqual(target.timeField.stringValue, "00分55秒")
        session.panel.showClock()
        XCTAssertEqual(duration.timeField.stringValue, "01分57秒")
        XCTAssertEqual(target.timeField.stringValue, "00分54秒")
        XCTAssertEqual(session.fullRefreshes, fullRefreshes)
    }

    func testShowingAfterDeadlineRefreshesAndPersistsOvertimeThenReportsErrors() throws {
        let session = try RefreshSession()
        let row = try session.addRow(input: "2秒")
        session.coordinator.primaryAction(row.id)
        XCTAssertEqual(row.signButton.title, "+")
        XCTAssertEqual(row.statusLabel.stringValue, "倒计时中 · 到时通知")
        session.panel.showClock()
        session.panel.hideClock()

        let fullRefreshes = session.fullRefreshes
        let wallSamples = session.clock.wallSamples
        let continuousSamples = session.clock.continuousSamples
        session.clock.advance(by: 7)
        session.panel.showClock()

        XCTAssertEqual(session.fullRefreshes, fullRefreshes + 1)
        XCTAssertEqual(session.clock.wallSamples - wallSamples, 1)
        XCTAssertEqual(session.clock.continuousSamples - continuousSamples, 1)
        let saved = try XCTUnwrap(session.savedTimers.first)
        XCTAssertEqual(saved.state, .running)
        XCTAssertTrue(saved.isOvertime)
        XCTAssertEqual(row.timeField.stringValue, "00分05秒")
        XCTAssertEqual(row.signButton.title, "−")
        XCTAssertEqual(row.statusLabel.stringValue, "时间到了 · 正在累计超时")
        XCTAssertTrue(session.panel.timerTray.notice.isHidden)

        let report = try XCTUnwrap(session.notifications.completion)
        report("通知未开启")
        XCTAssertEqual(session.fullRefreshes, fullRefreshes + 2)
        XCTAssertFalse(session.panel.timerTray.notice.isHidden)
        XCTAssertEqual(session.panel.timerTray.notice.toolTip, "通知未开启")
        session.coordinator.primaryAction(row.id)
        XCTAssertEqual(session.fullRefreshes, fullRefreshes + 3)
        XCTAssertEqual(row.statusLabel.stringValue, "超时已停止 · 可继续")
        XCTAssertFalse(row.resetButton.isHidden)
    }

    func testOvertimeRowFollowsSystemAppearanceWhileRunningAndPaused() throws {
        let session = try RefreshSession()
        let panel = session.panel
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let lightPalette = ClockPalette(.system, effectiveAppearance: light)
        let darkPalette = ClockPalette(.system, effectiveAppearance: dark)
        let lightOvertime = NSColor(srgbRed: 1, green: 135.0 / 255, blue: 53.0 / 255, alpha: 1)
        var settings = ClockSettings()
        settings.appearance = .system
        panel.appearance = light
        panel.apply(settings)

        let row = try session.addRow(input: "2秒")
        session.coordinator.primaryAction(row.id)
        XCTAssertEqual(row.timeField.textColor, lightPalette.ink)
        XCTAssertEqual(row.signButton.contentTintColor, lightPalette.accent)

        func assertOvertimeColor(_ color: NSColor, line: UInt = #line) {
            XCTAssertEqual(row.timeField.textColor, color, line: line)
            XCTAssertEqual(row.signButton.contentTintColor, color, line: line)
            XCTAssertEqual(row.statusLabel.textColor, color, line: line)
        }

        session.clock.advance(by: 7)
        session.coordinator.tick()
        assertOvertimeColor(lightOvertime)
        panel.appearance = dark
        assertOvertimeColor(darkPalette.warning)

        session.coordinator.primaryAction(row.id)
        assertOvertimeColor(darkPalette.warning)
        panel.appearance = light
        assertOvertimeColor(lightOvertime)

        session.coordinator.reset(row.id)
        XCTAssertEqual(row.timeField.textColor, lightPalette.ink)
        XCTAssertEqual(row.signButton.contentTintColor, lightPalette.accent)
    }

    func testContentAndBackgroundTransparencyPreserveSelectionAcrossThemes() throws {
        let session = try RefreshSession()
        let panel = session.panel
        let field = try session.addRow().durationInput.minutes.field
        panel.showClock()
        panel.face.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.makeFirstResponder(field))
        field.selectText(nil)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("158", replacementRange: editor.selectedRange())
        let selection = NSRange(location: 1, length: 2)
        editor.setSelectedRange(selection)
        var settings = ClockSettings()
        for theme in [ClockAppearance.light, .dark, .system] {
            settings.appearance = theme
            for alpha in [75.0, 0, 90] {
                settings.contentTransparency = alpha
                settings.backgroundTransparency = 90 - alpha
                panel.apply(settings)
                panel.face.layoutSubtreeIfNeeded()
                XCTAssertEqual(panel.alphaValue * panel.timerTray.alphaValue, settings.contentAlpha, accuracy: 0.001)
                XCTAssertTrue(panel.firstResponder === editor)
                XCTAssertTrue(field.currentEditor() === editor)
                XCTAssertEqual(editor.string, "158")
                XCTAssertEqual(editor.selectedRange(), selection)
                XCTAssertEqual(session.savedTimers.first?.input, "5")
            }
        }
    }

    func testLockCommitsDraftAndReleasesEditorUntilUnlock() throws {
        let session = try RefreshSession()
        let panel = session.panel
        let row = try session.addRow()
        let field = row.durationInput.minutes.field
        panel.showClock()
        panel.face.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.makeFirstResponder(field))
        field.selectText(nil)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("15", replacementRange: editor.selectedRange())
        var settings = ClockSettings()
        settings.isLocked = true
        panel.apply(settings)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertNil(field.currentEditor())
        XCTAssertEqual(session.savedTimers.first?.input, "900.0秒")
        XCTAssertEqual(session.savedTimers.first?.state, .idle)
        settings.isLocked = false
        panel.apply(settings)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.makeFirstResponder(field))
        XCTAssertEqual(field.currentEditor()?.string, "15")
        row.primaryButton.performClick(nil)
        XCTAssertEqual(session.savedTimers.first?.deadline, session.clock.start.addingTimeInterval(900))
    }

    func testRemovingTheDisplayMidDragSettlesTheWholePanelOnTheRemainingScreen() throws {
        let session = try RefreshSession()
        let panel = session.panel
        let removed = CGRect(x: -1440, y: -100, width: 1440, height: 900)
        let remaining = CGRect(x: 0, y: 0, width: 1024, height: 610)
        panel.layoutScreenFrameOverride = removed
        let timer = try session.addRow()
        session.coordinator.primaryAction(timer.id)
        panel.showClock()
        panel.face.layoutSubtreeIfNeeded()
        XCTAssertTrue(removed.contains(panel.frame))
        var persisted: [CGPoint] = []
        panel.onPositionChanged = { persisted.append($0) }
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: point),
                                             modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        }
        let origin = panel.clockScreenFrame
        let start = CGPoint(x: origin.midX, y: origin.midY)
        let end = CGPoint(x: removed.midX, y: removed.midY)
        let down = try event(.leftMouseDown, at: start)
        panel.face.mouseDown(with: down)
        defer { if panel.face.isDragging { panel.face.mouseUp(with: down) } }
        XCTAssertTrue(panel.face.isDragging)
        panel.face.mouseDragged(with: try event(.leftMouseDragged, at: end))
        XCTAssertTrue(persisted.isEmpty)
        panel.layoutScreenFrameOverride = remaining
        panel.face.mouseUp(with: try event(.leftMouseUp, at: end))
        XCTAssertFalse(panel.face.isDragging)
        XCTAssertTrue(remaining.contains(panel.frame))
        XCTAssertEqual(persisted.last, panel.clockScreenFrame.origin)
        XCTAssertEqual(panel.clockScreenFrame.size, origin.size)
        XCTAssertEqual(session.savedTimers.first?.state, .running)
        XCTAssertEqual(session.savedTimers.first?.id, timer.id)
    }

    func testWakeAndSpaceChangesRefreshWithoutResurrectingHiddenWindows() throws {
        _ = NSApplication.shared
        let suite = "FloatingClock.workspace.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ClockTimerStore(defaults: defaults)
        let clock = RefreshClock()
        let coordinator = TimerCoordinator(store: store, notifications: RefreshNotifications(),
                                           now: clock.now, instant: clock.instant)
        let app = AppDelegate(store: SettingsStore(defaults: defaults), includeStatusItem: false)
        let workspace = NotificationCenter()
        app.prepareClock(timerCoordinator: coordinator)
        app.observeWorkspace(workspace)
        defer { app.panel.hideClock() }
        let id = try XCTUnwrap(coordinator.add())
        coordinator.editInput(id, text: "10秒")
        coordinator.primaryAction(id)
        app.panel.showClock()
        let row = try XCTUnwrap(app.panel.timerTray.rows.first)
        let frame = app.panel.frame
        let events = [(2.0, NSWorkspace.activeSpaceDidChangeNotification, "00分08秒"),
                      (4.0, NSWorkspace.screensDidWakeNotification, "00分06秒"),
                      (13.0, NSWorkspace.didWakeNotification, "00分03秒")]
        for (seconds, name, expected) in events {
            clock.advance(by: seconds)
            workspace.post(name: name, object: nil)
            XCTAssertTrue(app.panel.isVisible)
            XCTAssertEqual(app.panel.frame, frame)
            XCTAssertEqual(row.timeField.stringValue, expected)
            XCTAssertEqual(store.load().first?.isOvertime, seconds > 10)
        }
        app.panel.hideClock()
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertFalse(app.panel.isVisible)
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        let samples = clock.wallSamples
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(clock.wallSamples, samples)
    }

    func testBackingScaleRoundTripRebuildsOnceAndRestoresIdenticalPixels() throws {
        _ = NSApplication.shared
        let face = ClockFaceView(frame: CGRect(x: 0, y: 0, width: 284, height: 284))
        face.settings.showsMinuteNumerals = true
        face.settings.style = .cardinalNumbers
        face.fixedDate = Date(timeIntervalSince1970: 1_800_000_000)
        func render(at scale: Int) throws -> Data {
            let side = Int(face.bounds.width) * scale
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                                  bytesPerRow: side * 4, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            face.drawDial(face.bounds)
            return Data(bytes: try XCTUnwrap(context.data), count: context.bytesPerRow * side)
        }
        let reference = try render(at: 1)
        XCTAssertEqual(face.staticDialRenderCount, 1)
        let retina = try render(at: 2)
        XCTAssertEqual(face.staticDialRenderCount, 2)
        XCTAssertEqual(try render(at: 2), retina)
        XCTAssertEqual(face.staticDialRenderCount, 2)
        face.viewDidChangeBackingProperties()
        XCTAssertEqual(try render(at: 2), retina)
        XCTAssertEqual(face.staticDialRenderCount, 3)
        XCTAssertEqual(try render(at: 1), reference)
        XCTAssertEqual(face.staticDialRenderCount, 4)
    }

    func testFirstTimerKeepsUsableRowBoundsUntilTrayReceivesItsFrame() throws {
        let session = try RefreshSession()
        _ = try session.addRow()
        let tray = TimerTrayView(frame: .zero)
        tray.coordinator = session.coordinator
        tray.refresh(settings: ClockSettings())
        let row = try XCTUnwrap(tray.rows.first)
        let width = ClockLayout.minimumFaceSize - 2 * CardGeometry.inset
        XCTAssertGreaterThanOrEqual(row.frame.width, width)
        XCTAssertGreaterThanOrEqual(row.frame.height, row.preferredHeight)
        tray.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(row.frame.width, width)
        tray.frame = CGRect(x: 0, y: 0, width: ClockLayout.minimumFaceSize, height: tray.contentHeight)
        tray.layoutSubtreeIfNeeded()
        XCTAssertEqual(row.frame, tray.bounds.insetBy(dx: CardGeometry.inset, dy: CardGeometry.inset))
        for control in [row.durationInput.hours.field, row.durationInput.minutes.field,
                        row.primaryButton, row.deleteButton] as [NSView] {
            XCTAssertTrue(row.bounds.contains(control.convert(control.bounds, to: row)))
            XCTAssertFalse(control.bounds.isEmpty)
        }
    }
}
