import AppKit
import ClockCore

final class TimerActionButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
}

final class TimerRowView: NSView {
    var preferredHeight: CGFloat { statusLabel.isHidden ? 48 : 64 }
    let id: UUID
    let signButton = TimerActionButton(title: "+", target: nil, action: nil)
    let timeField = NSTextField(string: "")
    let durationInput = TimerTimeInput(kind: .duration)
    let targetInput = TimerTimeInput(kind: .targetTime)
    let primaryButton = TimerActionButton()
    let deleteButton = TimerActionButton()
    let kindButton = TimerActionButton()
    let statusLabel = NSTextField(labelWithString: "")
    let resetButton = TimerActionButton()
    var onSign: (() -> Void)?
    var onPrimary: (() -> Void)?
    var onDelete: (() -> Void)?
    var onReset: (() -> Void)?
    var onInput: ((String) -> Void)?
    var onKind: ((ClockTimerInput) -> Void)?
    private var currentInputKind: ClockTimerInput = .duration
    private var isIdle = true
    private var isChangingKind = false
    private var selectedAppearance: ClockAppearance = .light
    private var countsDown = true
    private var isOvertime = false
    private var hasError = false

    init(timer: ClockTimer) {
        id = timer.id
        super.init(frame: CGRect(x: 0, y: 0, width: ClockLayout.minimumFaceSize - 2 * CardGeometry.inset, height: 48))
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        signButton.font = .systemFont(ofSize: 17, weight: .medium)
        signButton.target = self; signButton.action = #selector(toggleSign)
        primaryButton.target = self; primaryButton.action = #selector(primary)
        deleteButton.target = self; deleteButton.action = #selector(deleteTimer)
        deleteButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "删除计时")
        deleteButton.toolTip = "删除这组计时"
        deleteButton.setAccessibilityLabel("删除计时")
        resetButton.target = self; resetButton.action = #selector(resetTimer)
        resetButton.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "重设计时")
        resetButton.setAccessibilityLabel("重设计时")
        resetButton.toolTip = "停止后重新设置时间"
        resetButton.isHidden = true
        for button in [signButton, kindButton, primaryButton, deleteButton, resetButton] { button.isBordered = false }
        timeField.font = .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        timeField.isBezeled = false
        timeField.drawsBackground = false
        timeField.focusRingType = .none
        timeField.usesSingleLineMode = true
        timeField.lineBreakMode = .byTruncatingMiddle
        timeField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        timeField.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        timeField.setAccessibilityLabel("计时时间")
        timeField.cell?.sendsActionOnEndEditing = false
        durationInput.onChange = { [weak self] text in
            guard let self, self.isIdle, self.currentInputKind == .duration, !self.isChangingKind else { return }
            self.onInput?(text)
        }
        durationInput.onSubmit = { [weak self] in self?.primary() }
        targetInput.onChange = { [weak self] text in
            guard let self, self.isIdle, self.currentInputKind == .targetTime, !self.isChangingKind else { return }
            self.onInput?(text)
        }
        targetInput.onSubmit = { [weak self] in self?.primary() }
        kindButton.target = self; kindButton.action = #selector(kindChanged)
        kindButton.imageScaling = .scaleProportionallyDown
        kindButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        statusLabel.font = .systemFont(ofSize: 9)
        statusLabel.lineBreakMode = .byTruncatingTail
        let leftControls = NSStackView(views: [signButton, kindButton, resetButton])
        let rightControls = NSStackView(views: [primaryButton, deleteButton])
        for column in [leftControls, rightControls] {
            column.orientation = .vertical
            column.alignment = .centerX
            column.distribution = .fill
            column.spacing = 1
        }
        let line = NSStackView(views: [leftControls, durationInput, targetInput, timeField, rightControls])
        line.orientation = .horizontal; line.alignment = .centerY; line.spacing = 4; line.distribution = .fill
        for view in [line, statusLabel] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.heightAnchor.constraint(equalToConstant: 38),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            statusLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            statusLabel.heightAnchor.constraint(equalToConstant: 10),
            leftControls.widthAnchor.constraint(equalToConstant: 20),
            rightControls.widthAnchor.constraint(equalToConstant: 22)
        ])
        for button in [signButton, kindButton, resetButton, primaryButton, deleteButton] {
            button.widthAnchor.constraint(equalToConstant: 18).isActive = true
            button.heightAnchor.constraint(equalToConstant: 18).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = CardGeometry.timerRowCornerRadius(height: bounds.height)
        CATransaction.commit()
    }

    func refresh(timer: ClockTimer, settings: ClockSettings, error: String?, now: Date = Date(),
                 instant: TimerInstant? = TimerInstant.current()) {
        let editing = timer.state == .idle
        let inputKind = timer.inputKind
        isIdle = editing
        currentInputKind = inputKind
        selectedAppearance = settings.appearance
        countsDown = timer.countsDown
        isOvertime = timer.isOvertime
        hasError = error != nil
        let editingDuration = editing && inputKind == .duration
        let editingTarget = editing && inputKind == .targetTime
        durationInput.isHidden = !editingDuration
        targetInput.isHidden = !editingTarget
        timeField.isHidden = editing
        if editing { (inputKind == .duration ? durationInput : targetInput).update(input: timer.input) }
        signButton.title = countsDown ? "+" : "−"
        signButton.isEnabled = timer.state != .running
        signButton.toolTip = "点击切换：＋ 倒计时，− 累计计时"
        signButton.setAccessibilityLabel(countsDown ? "倒计时；点击切换为累计计时" : "累计计时；点击切换为倒计时")
        if editing {
            setReadout(timer.input)
        } else {
            refreshReadout(timer: timer, format: settings.timerDisplayFormat, at: now, instant: instant)
        }
        timeField.isEditable = false
        timeField.isSelectable = false
        timeField.font = .monospacedDigitSystemFont(ofSize: settings.faceSize < 224 ? 14 : 16, weight: .medium)
        timeField.toolTip = "当前计时读数"
        let symbol = timer.state == .running ? "stop.fill" : "play.fill"
        primaryButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: timer.state == .running ? "停止计时" : "开始计时")
        primaryButton.toolTip = timer.state == .running ? "停止并保留当前时间" : (timer.state == .paused ? "继续计时" : "开始计时")
        primaryButton.setAccessibilityLabel(primaryButton.toolTip)
        kindButton.isHidden = !editing
        kindButton.isEnabled = timer.mode == .countdown
        let durationMode = inputKind == .duration
        kindButton.image = NSImage(systemSymbolName: durationMode ? "stopwatch" : "arrow.right",
                                  accessibilityDescription: durationMode ? "时长" : "到点时间")
        kindButton.toolTip = durationMode ? "时长 · 点击切换为到点时间" : "到点时间 · 点击切换为时长"
        kindButton.setAccessibilityLabel(kindButton.toolTip)
        resetButton.isHidden = editing || timer.state == .running
        if let error { statusLabel.stringValue = error }
        else {
            switch timer.state {
            case .idle: statusLabel.stringValue = ""
            case .running: statusLabel.stringValue = timer.isOvertime ? "时间到了 · 正在累计超时" : (timer.mode == .elapsed ? "正在累计" : "倒计时中 · 到时通知")
            case .paused: statusLabel.stringValue = timer.isOvertime ? "超时已停止 · 可继续" : "已停止 · 可继续"
            }
        }
        statusLabel.toolTip = statusLabel.stringValue
        statusLabel.isHidden = statusLabel.stringValue.isEmpty
        applyAppearance()
    }

    func refreshReadout(timer: ClockTimer, format: TimerDisplayFormat, at now: Date, instant: TimerInstant?) {
        setReadout(format.string(seconds: timer.seconds(at: now, instant: instant), countingDown: timer.countsDown))
    }

    private func setReadout(_ text: String) {
        if timeField.stringValue != text && timeField.currentEditor() == nil { timeField.stringValue = text }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        let palette = ClockPalette(selectedAppearance, effectiveAppearance: effectiveAppearance)
        let ink = palette.ink
        let readoutColor = isOvertime ? palette.timerOvertime : ink
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = palette.timerRowBackground.cgColor
        layer?.borderColor = ink.withAlphaComponent(0.06).cgColor
        CATransaction.commit()
        durationInput.apply(palette: palette)
        targetInput.apply(palette: palette)
        signButton.contentTintColor = countsDown ? palette.accent : readoutColor
        timeField.textColor = readoutColor
        primaryButton.contentTintColor = palette.accent
        kindButton.contentTintColor = ink.withAlphaComponent(0.65)
        resetButton.contentTintColor = ink.withAlphaComponent(0.65)
        deleteButton.contentTintColor = ink.withAlphaComponent(0.5)
        statusLabel.textColor = hasError ? palette.error : (isOvertime ? readoutColor : ink.withAlphaComponent(0.55))
        needsDisplay = true
    }

    @objc private func toggleSign() { window?.makeFirstResponder(nil); onSign?() }
    @objc private func primary() {
        guard window?.makeFirstResponder(nil) != false else { return }
        if isIdle { (currentInputKind == .targetTime ? targetInput : durationInput).commit() }
        onPrimary?()
    }
    @objc private func deleteTimer() { window?.makeFirstResponder(nil); onDelete?() }
    @objc private func resetTimer() { onReset?() }
    @objc private func kindChanged() {
        let selected: ClockTimerInput = currentInputKind == .duration ? .targetTime : .duration
        isChangingKind = true
        if window?.makeFirstResponder(nil) == false { window?.endEditing(for: nil) }
        onKind?(selected)
        isChangingKind = false
        if isIdle && currentInputKind == selected {
            let field = selected == .targetTime ? targetInput.hours.field : durationInput.minutes.field
            if window?.makeFirstResponder(field) == true { field.selectText(nil) }
        }
    }
}

final class TimerTrayView: NSView {
    private static let rowSpacing: CGFloat = CardGeometry.inset
    let notice = NSTextField(labelWithString: "")
    let scrollView = NSScrollView()
    private let document = NSView()
    private var wasOverflowing = false
    private var selectedAppearance: ClockAppearance = .light
    private(set) var rows: [TimerRowView] = []
    var coordinator: TimerCoordinator?

    var contentHeight: CGFloat {
        rows.isEmpty ? 0 : CardGeometry.inset + rows.reduce(0) { $0 + $1.preferredHeight + Self.rowSpacing } + (notice.isHidden ? 0 : 32)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        notice.font = .systemFont(ofSize: 10)
        notice.lineBreakMode = .byTruncatingTail
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.setAccessibilityLabel("计时列表，可滚动")
        scrollView.documentView = document
        addSubview(scrollView)
        document.addSubview(notice)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func refresh(settings: ClockSettings) {
        guard let coordinator else { return }
        selectedAppearance = settings.appearance
        applyAppearance()
        if rows.map(\.id) != coordinator.timers.map(\.id) {
            let previousRows = rows
            let existing = Dictionary(uniqueKeysWithValues: previousRows.map { ($0.id, $0) })
            rows = coordinator.timers.map { timer in
                if let row = existing[timer.id] { return row }
                let row = TimerRowView(timer: timer)
                let id = timer.id
                row.onSign = { [weak coordinator] in coordinator?.toggleMode(id) }
                row.onPrimary = { [weak coordinator] in coordinator?.primaryAction(id) }
                row.onDelete = { [weak coordinator] in coordinator?.remove(id) }
                row.onReset = { [weak coordinator] in coordinator?.reset(id) }
                row.onInput = { [weak coordinator] in coordinator?.editInput(id, text: $0) }
                row.onKind = { [weak coordinator] in coordinator?.setInputKind(id, kind: $0) }
                document.addSubview(row)
                return row
            }
            let remaining = Set(rows.map(\.id))
            for row in previousRows where !remaining.contains(row.id) {
                row.onInput = nil
                row.removeFromSuperview()
            }
        }
        notice.stringValue = coordinator.notificationMessage == nil ? "" : "通知未就绪 · 请检查系统通知设置"
        notice.toolTip = coordinator.notificationMessage
        notice.isHidden = coordinator.notificationMessage == nil
        let (now, instant) = coordinator.readoutTime()
        for (row, timer) in zip(rows, coordinator.timers) {
            row.refresh(timer: timer, settings: settings, error: coordinator.errors[timer.id], now: now, instant: instant)
        }
        needsLayout = true
    }

    func refreshReadouts(format: TimerDisplayFormat, at now: Date, instant: TimerInstant?) {
        guard let coordinator else { return }
        for (row, timer) in zip(rows, coordinator.timers) where timer.state == .running {
            row.refreshReadout(timer: timer, format: format, at: now, instant: instant)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        notice.textColor = ClockPalette(selectedAppearance, effectiveAppearance: effectiveAppearance).warning
    }

    override func layout() {
        super.layout()
        guard bounds.width > 2 * CardGeometry.inset, bounds.height > 0 else { return }
        scrollView.frame = bounds
        let contentHeight = self.contentHeight
        let height = max(scrollView.contentView.bounds.height, contentHeight)
        document.setFrameSize(CGSize(width: document.frame.width, height: height))
        let viewport = scrollView.contentView.bounds
        document.setFrameSize(CGSize(width: viewport.width, height: height))
        let overflowing = contentHeight > viewport.height + 0.5
        if overflowing && !wasOverflowing {
            scrollView.contentView.scroll(to: CGPoint(x: 0, y: height - viewport.height))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        wasOverflowing = overflowing
        var top = height - CardGeometry.inset
        for row in rows {
            row.frame = CGRect(x: CardGeometry.inset, y: top - row.preferredHeight,
                               width: document.bounds.width - 2 * CardGeometry.inset, height: row.preferredHeight)
            top = row.frame.minY - Self.rowSpacing
        }
        notice.frame = CGRect(x: 10, y: 8, width: document.bounds.width - 20, height: 18)
    }
}
