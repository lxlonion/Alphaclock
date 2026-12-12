import AppKit
import ClockCore

private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

final class SettingsSliderRow: NSView {
    private let track: NativeSliderTrack
    var slider: NSSlider { track.slider }
    private let titleLabel: NSTextField
    private let valueLabel = NSTextField(labelWithString: "")
    private var endpointLabels: [NSTextField] = []
    private let suffix: String
    var onChange: ((Double) -> Void)?

    var title: String {
        get { titleLabel.stringValue }
        set {
            titleLabel.stringValue = newValue
            slider.setAccessibilityLabel(newValue)
        }
    }

    var isEnabled = true {
        didSet {
            track.isEnabled = isEnabled
            titleLabel.textColor = isEnabled ? .labelColor : .disabledControlTextColor
            valueLabel.textColor = isEnabled ? .labelColor : .disabledControlTextColor
            for label in endpointLabels {
                label.textColor = isEnabled ? .secondaryLabelColor : .disabledControlTextColor
            }
        }
    }

    init(title: String, value: Double, range: ClosedRange<Double>, suffix: String = "%",
         endpoints: NativeSliderTrack.Endpoints = .transparency, rangeLabels: (low: String, high: String)? = nil,
         glassFeedback: SliderGlassFeedback? = nil, help: String) {
        track = NativeSliderTrack(value: value, range: range, endpoints: endpoints, glassFeedback: glassFeedback)
        titleLabel = NSTextField(labelWithString: title)
        self.suffix = suffix
        super.init(frame: .zero)
        let fontSize = NSFont.systemFontSize
        titleLabel.font = .systemFont(ofSize: fontSize)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
        valueLabel.alignment = .right
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.setAccessibilityLabel(title)
        slider.setAccessibilityHelp(help)
        toolTip = help
        for view in [titleLabel, valueLabel, track] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: track.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: track.centerYAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            valueLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            valueLabel.widthAnchor.constraint(equalToConstant: 42),
            track.topAnchor.constraint(equalTo: topAnchor),
            track.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 152),
            track.trailingAnchor.constraint(equalTo: valueLabel.leadingAnchor, constant: -8)
        ])
        if let rangeLabels {
            let low = NSTextField(labelWithString: rangeLabels.low)
            let high = NSTextField(labelWithString: rangeLabels.high)
            endpointLabels = [low, high]
            high.alignment = .right
            for label in endpointLabels {
                label.font = .systemFont(ofSize: 11)
                label.textColor = .secondaryLabelColor
                label.translatesAutoresizingMaskIntoConstraints = false
                addSubview(label)
            }
            NSLayoutConstraint.activate([
                low.topAnchor.constraint(equalTo: track.bottomAnchor, constant: 2),
                low.leadingAnchor.constraint(equalTo: track.leadingAnchor),
                low.bottomAnchor.constraint(equalTo: bottomAnchor),
                high.firstBaselineAnchor.constraint(equalTo: low.firstBaselineAnchor),
                high.trailingAnchor.constraint(equalTo: track.trailingAnchor)
            ])
        } else {
            track.bottomAnchor.constraint(equalTo: bottomAnchor).isActive = true
        }
        update(value)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ value: Double) {
        slider.doubleValue = value
        valueLabel.stringValue = "\(Int(value.rounded()))\(suffix)"
    }

    @objc private func sliderChanged() {
        let value = slider.doubleValue.rounded()
        update(value)
        onChange?(value)
    }
}

final class ClockTimeZoneRow: NSView {
    let timeZonePopup = NSPopUpButton(frame: .zero, pullsDown: true)
    let statusLabel = NSTextField(labelWithString: "")
    var onChange: ((ClockTimeZoneSettings) -> Void)?
    private let catalog = ClockTimeZoneCatalog.shared
    private let currentItem = NSMenuItem()
    private let fixedMenu = NSMenu(title: "固定 UTC 偏移")
    private var optionItems: [NSMenuItem] = []
    private var currentSettings = ClockTimeZoneSettings.pacific
    private var currentOption: ClockTimeZoneOption?

    init(slot: ClockSlot) {
        super.init(frame: .zero)
        buildMenu()
        timeZonePopup.setAccessibilityLabel("\(slot.title)时区")
        timeZonePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let cell = timeZonePopup.cell as? NSPopUpButtonCell {
            cell.lineBreakMode = .byTruncatingTail
            cell.altersStateOfSelectedItem = false
        }
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: slot.title)
        label.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let choice = NSStackView(views: [label, timeZonePopup])
        choice.orientation = .horizontal
        choice.alignment = .centerY
        choice.spacing = 12
        let statusIndent = NSView()
        statusIndent.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let status = NSStackView(views: [statusIndent, statusLabel])
        status.spacing = choice.spacing
        let layout = NSStackView(views: [choice, status])
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 6
        layout.translatesAutoresizingMaskIntoConstraints = false
        addSubview(layout)
        NSLayoutConstraint.activate([
            layout.topAnchor.constraint(equalTo: topAnchor),
            layout.bottomAnchor.constraint(equalTo: bottomAnchor),
            layout.leadingAnchor.constraint(equalTo: leadingAnchor),
            layout.trailingAnchor.constraint(equalTo: trailingAnchor),
            choice.widthAnchor.constraint(equalTo: layout.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(currentItem)
        for option in catalog.commonOptions { addTimeZone(option, to: menu) }
        menu.addItem(.separator())
        for region in ClockTimeZoneRegion.allCases {
            let options = catalog.options.filter { $0.regions.contains(region) }
            guard !options.isEmpty else { continue }
            let submenu = NSMenu(title: region.rawValue)
            for option in options { addTimeZone(option, to: submenu) }
            addSubmenu(submenu, to: menu)
        }
        menu.addItem(.separator())
        for option in catalog.fixedOptions { addTimeZone(option, to: fixedMenu) }
        addSubmenu(fixedMenu, to: menu)
        timeZonePopup.menu = menu
        currentItem.isHidden = true
    }

    private func addSubmenu(_ submenu: NSMenu, to menu: NSMenu) {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        submenu.autoenablesItems = false
        menu.addItem(item)
        menu.setSubmenu(submenu, for: item)
    }

    private func addTimeZone(_ option: ClockTimeZoneOption, to menu: NSMenu) {
        let item = NSMenuItem(title: option.title, action: #selector(timeZoneChanged(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = option
        item.toolTip = option.help
        menu.addItem(item)
        optionItems.append(item)
    }

    func update(_ settings: ClockTimeZoneSettings) {
        currentSettings = settings
        refreshStatus()
    }

    func refreshStatus() {
        let date = Date()
        guard let option = catalog.option(for: currentSettings, at: date) else { return }
        if option != currentOption {
            currentOption = option
            if !optionItems.contains(where: { ($0.representedObject as? ClockTimeZoneOption)?.identifier == option.identifier }) {
                if option.regions.isEmpty {
                    addTimeZone(option, to: fixedMenu)
                } else if let submenu = timeZonePopup.menu?.item(withTitle: option.regions[0].rawValue)?.submenu {
                    addTimeZone(option, to: submenu)
                }
            }
            for item in optionItems {
                item.state = (item.representedObject as? ClockTimeZoneOption)?.identifier == option.identifier ? .on : .off
            }
            currentItem.title = option.title
            timeZonePopup.synchronizeTitleAndSelectedItem()
            timeZonePopup.toolTip = option.help
        }
        let zone = currentSettings.timeZone(at: date)
        let offset = ClockTimeZoneCatalog.offsetTitle(zone.secondsFromGMT(for: date))
        let season = zone.isDaylightSavingTime(for: date) ? "夏令时" : "标准时间"
        statusLabel.stringValue = "当前 " + offset + (option.hasDaylightSavingTime ? " · " + season : "")
    }

    @objc private func timeZoneChanged(_ item: NSMenuItem) {
        guard let option = item.representedObject as? ClockTimeZoneOption,
              option.identifier != currentOption?.identifier else { return }
        update(option.settings)
        onChange?(option.settings)
    }
}

final class AdvancedSettingsWindowController: NSWindowController, NSWindowDelegate {
    let settingsScrollView = NSScrollView()
    let lockButton = NSButton(checkboxWithTitle: "锁定位置（鼠标穿透）", target: nil, action: nil)
    let moveToScreenButton = NSButton(title: "移回当前屏幕", target: nil, action: nil)
    let stylePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let appearancePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let timerFormatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let clockSlotPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let secondTimeZoneRow = ClockTimeZoneRow(slot: .second)
    let thirdTimeZoneRow = ClockTimeZoneRow(slot: .third)
    let secondsButton = NSButton(checkboxWithTitle: "显示秒针", target: nil, action: nil)
    let dateButton = NSButton(checkboxWithTitle: "显示日期与星期", target: nil, action: nil)
    let minuteNumeralsButton = NSButton(checkboxWithTitle: "显示分钟大字", target: nil, action: nil)
    let transparencyRow = SettingsSliderRow(
        title: "整体透明度", value: 20, range: 0...90, glassFeedback: .preview,
        help: "重新联动背景和信息元素。中间档位的信息元素稍清晰，滑块两端使用相同透明度。")
    let contentTransparencyRow = SettingsSliderRow(
        title: "信息元素透明度", value: 20, range: 0...90, glassFeedback: .preview,
        help: "单独调整刻度、指针、文字、分钟大字和计时器。")
    let backgroundTransparencyRow = SettingsSliderRow(
        title: "背景透明度", value: 20, range: 0...90, glassFeedback: .preview,
        help: "单独调整时钟底板和阴影。")
    let faceSizeRow = SettingsSliderRow(
        title: "时钟大小", value: Double(ClockLayout.minimumFaceSize), range: Double(ClockLayout.minimumFaceSize)...Double(ClockLayout.maximumFaceSize), suffix: "",
        endpoints: .dialSize, rangeLabels: ("260 · 小号", "420 · 大号"), help: "调整整个表盘的大小，最小尺寸与计时区宽度对齐。")
    let minuteOpacityRow = SettingsSliderRow(
        title: "大字浓度", value: 40, range: 0...100,
        endpoints: .opacity, rangeLabels: ("0% · 透明", "100% · 实色"), glassFeedback: .preview,
        help: "只改变分钟大字的浓度，不影响背景透明度。")
    let minuteSizeRow = SettingsSliderRow(
        title: "大字大小", value: 100, range: 40...100,
        endpoints: .textSize, rangeLabels: ("40% · 较小", "100% · 最大"), help: "相对于表盘内可用空间的大小，数字始终居中。")
    var settings: ClockSettings { didSet { refresh() } }
    var onSettingsChanged: ((ClockSettings) -> Void)?
    var onMoveToCurrentScreen: (() -> Void)?
    private var timeZoneStatusTimer: Timer?

    init(settings: ClockSettings) {
        self.settings = settings.normalized()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Alphaclock · 高级设置"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        super.init(window: window)
        window.delegate = self
        buildContent()
        refresh()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func showSettings() {
        refresh()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if timeZoneStatusTimer == nil {
            timeZoneStatusTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                self?.secondTimeZoneRow.refreshStatus()
                self?.thirdTimeZoneRow.refreshStatus()
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        timeZoneStatusTimer?.invalidate()
        timeZoneStatusTimer = nil
    }

    private func buildContent() {
        guard let window, let content = window.contentView else { return }
        let subtitle = note("调整会立即生效，并自动保存。")
        let header = stack([subtitle], spacing: 5)

        lockButton.target = self
        lockButton.action = #selector(lockChanged)
        moveToScreenButton.target = self
        moveToScreenButton.action = #selector(moveToCurrentScreen)
        moveToScreenButton.bezelStyle = .rounded
        let clockActions = NSStackView(views: [lockButton, NSView(), moveToScreenButton])
        clockActions.orientation = .horizontal
        clockActions.alignment = .centerY
        let transparency = stack([transparencyRow, contentTransparencyRow, backgroundTransparencyRow], spacing: 8)
        transparency.setCustomSpacing(12, after: transparencyRow)
        let general = stack([heading("常规"), transparency, clockActions])
        general.setCustomSpacing(16, after: transparency)

        clockSlotPopup.addItems(withTitles: ClockSlot.allCases.map { settings.title(for: $0) })
        clockSlotPopup.target = self
        clockSlotPopup.action = #selector(clockSlotChanged)
        clockSlotPopup.setAccessibilityLabel("当前时钟槽位")
        clockSlotPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        (clockSlotPopup.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingMiddle
        secondTimeZoneRow.onChange = { [weak self] value in self?.change { $0.secondClockTimeZone = value } }
        thirdTimeZoneRow.onChange = { [weak self] value in self?.change { $0.thirdClockTimeZone = value } }
        let timeZones = stack([
            heading("时钟槽位与时区"),
            choiceRow("当前槽位", control: clockSlotPopup),
            note("槽位 1 · 系统时区，自动跟随 macOS。"),
            secondTimeZoneRow, thirdTimeZoneRow
        ])

        stylePopup.addItems(withTitles: ClockStyle.allCases.map(\.menuTitle))
        stylePopup.target = self
        stylePopup.action = #selector(styleChanged)
        stylePopup.setAccessibilityLabel("表盘样式")
        appearancePopup.addItems(withTitles: ["暖白", "墨黑", "跟随系统"])
        appearancePopup.target = self
        appearancePopup.action = #selector(appearanceChanged)
        appearancePopup.setAccessibilityLabel("表盘外观")
        let dial = stack([
            heading("表盘"),
            choiceRow("样式", control: stylePopup),
            choiceRow("外观", control: appearancePopup),
            faceSizeRow
        ])

        secondsButton.target = self
        secondsButton.action = #selector(secondsChanged)
        dateButton.target = self
        dateButton.action = #selector(dateChanged)
        let toggles = NSStackView(views: [secondsButton, dateButton])
        toggles.orientation = .horizontal
        toggles.spacing = 28
        let details = stack([heading("显示内容"), toggles])

        minuteNumeralsButton.target = self
        minuteNumeralsButton.action = #selector(minuteNumeralsChanged)
        let minutes = stack([
            heading("分钟大字"), minuteNumeralsButton,
            note("开启后可调整浓度和大小，可叠加在任一表盘上。"),
            minuteOpacityRow, minuteSizeRow
        ])
        timerFormatPopup.addItems(withTitles: TimerDisplayFormat.allCases.map(\.menuTitle))
        timerFormatPopup.target = self
        timerFormatPopup.action = #selector(timerFormatChanged)
        timerFormatPopup.setAccessibilityLabel("计时显示格式")
        let timers = stack([
            heading("计时"), choiceRow("显示格式", control: timerFormatPopup),
            note("解锁后移入时钟，点击赤陶色计时按钮添加；最多三组。"),
            note("＋ 倒计时 / 到点提醒；− 累计计时。时长可超过 60 分钟。"),
            note("到点提醒使用系统时区，切换时钟槽位不影响已有计时。")
        ])
        let done = NSButton(title: "完成", target: self, action: #selector(closeSettings))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        let footer = NSStackView(views: [NSView(), done])
        footer.orientation = .horizontal
        let form = stack([general, separator(), timeZones, separator(), dial, separator(), details, separator(), minutes, separator(), timers], spacing: 16)
        form.translatesAutoresizingMaskIntoConstraints = false
        let document = SettingsDocumentView(frame: CGRect(x: 0, y: 0, width: 452, height: 0))
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(form)
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: document.topAnchor),
            form.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -12),
            form.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        let formHeight = form.fittingSize.height
        document.setFrameSize(NSSize(width: 452, height: formHeight))
        let scroll = settingsScrollView
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor)
        ])
        let availableHeight = (NSScreen.main?.visibleFrame.height ?? 900) - 200
        scroll.heightAnchor.constraint(equalToConstant: min(formHeight, max(300, min(560, availableHeight)))).isActive = true
        let layout = stack([header, separator(), scroll, separator(), footer], spacing: 16)
        layout.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(layout)
        NSLayoutConstraint.activate([
            layout.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            layout.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            layout.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            layout.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
        let height = layout.fittingSize.height + 44
        window.setContentSize(NSSize(width: 500, height: height))
        transparencyRow.onChange = { [weak self] value in self?.change { $0.transparency = value } }
        contentTransparencyRow.onChange = { [weak self] value in self?.change { $0.contentTransparency = value } }
        backgroundTransparencyRow.onChange = { [weak self] value in self?.change { $0.backgroundTransparency = value } }
        faceSizeRow.onChange = { [weak self] value in self?.change { $0.faceSize = value } }
        minuteOpacityRow.onChange = { [weak self] value in self?.change { $0.minuteNumeralOpacity = value } }
        minuteSizeRow.onChange = { [weak self] value in self?.change { $0.minuteNumeralSize = value } }
    }

    private func stack(_ views: [NSView], spacing: CGFloat = 10) -> NSStackView {
        let result = NSStackView(views: views)
        result.orientation = .vertical
        result.alignment = .leading
        result.spacing = spacing
        for view in views { view.widthAnchor.constraint(equalTo: result.widthAnchor).isActive = true }
        return result
    }

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private func note(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func choiceRow(_ title: String, control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    private func separator() -> NSBox {
        let line = NSBox()
        line.boxType = .separator
        return line
    }

    private func refresh() {
        transparencyRow.title = settings.usesCustomTransparency ? "整体透明度 · 手动分层" : "整体透明度"
        transparencyRow.update(settings.transparency)
        contentTransparencyRow.update(settings.contentTransparency)
        backgroundTransparencyRow.update(settings.backgroundTransparency)
        lockButton.state = settings.isLocked ? .on : .off
        for (index, slot) in ClockSlot.allCases.enumerated() {
            clockSlotPopup.item(at: index)?.title = settings.title(for: slot)
        }
        clockSlotPopup.selectItem(at: ClockSlot.allCases.firstIndex(of: settings.selectedClockSlot) ?? 0)
        secondTimeZoneRow.update(settings.secondClockTimeZone)
        thirdTimeZoneRow.update(settings.thirdClockTimeZone)
        stylePopup.selectItem(at: ClockStyle.allCases.firstIndex(of: settings.style) ?? 0)
        appearancePopup.selectItem(at: ClockAppearance.allCases.firstIndex(of: settings.appearance) ?? 0)
        timerFormatPopup.selectItem(at: TimerDisplayFormat.allCases.firstIndex(of: settings.timerDisplayFormat) ?? 0)
        secondsButton.state = settings.showsSeconds ? .on : .off
        dateButton.state = settings.showsDate ? .on : .off
        minuteNumeralsButton.state = settings.showsMinuteNumerals ? .on : .off
        faceSizeRow.update(settings.faceSize)
        minuteOpacityRow.update(settings.minuteNumeralOpacity)
        minuteSizeRow.update(settings.minuteNumeralSize)
        minuteOpacityRow.isEnabled = settings.showsMinuteNumerals
        minuteSizeRow.isEnabled = settings.showsMinuteNumerals
    }

    private func change(_ edit: (inout ClockSettings) -> Void) {
        var updated = settings
        edit(&updated)
        if let onSettingsChanged {
            onSettingsChanged(updated)
        } else {
            settings = updated.normalized()
        }
    }

    @objc private func styleChanged() { change { $0.style = ClockStyle.allCases[stylePopup.indexOfSelectedItem] } }
    @objc private func clockSlotChanged() { change { $0.selectedClockSlot = ClockSlot.allCases[clockSlotPopup.indexOfSelectedItem] } }
    @objc private func appearanceChanged() { change { $0.appearance = ClockAppearance.allCases[appearancePopup.indexOfSelectedItem] } }
    @objc private func timerFormatChanged() { change { $0.timerDisplayFormat = TimerDisplayFormat.allCases[timerFormatPopup.indexOfSelectedItem] } }
    @objc private func secondsChanged() { change { $0.showsSeconds = secondsButton.state == .on } }
    @objc private func dateChanged() { change { $0.showsDate = dateButton.state == .on } }
    @objc private func minuteNumeralsChanged() { change { $0.showsMinuteNumerals = minuteNumeralsButton.state == .on } }
    @objc private func lockChanged() { change { $0.isLocked = lockButton.state == .on } }
    @objc private func moveToCurrentScreen() { onMoveToCurrentScreen?() }
    @objc private func closeSettings() { close() }
}
