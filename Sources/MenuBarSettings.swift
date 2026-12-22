import Cocoa

/// Everything that sits in the menu bar itself: the clock and the hardware readouts.
final class MenuBarView: NSView {
    let clock = NSSwitch(), secondZone = NSPopUpButton(), choice = NSPopUpButton(), interval = NSPopUpButton()
    static let formats: [(Setting, String)] = [(.date, "日期"), (.weekday, "星期"), (.seconds, "秒数"), (.fullDay, "24 小时制")]
    private(set) var formatChecks: [NSButton] = [], readoutChecks: [NSButton] = []
    private let systemZone = NSTextField(labelWithString: "")
    private let change = NSButton(title: "更改…", target: nil, action: nil)
    private var observer: NSObjectProtocol?
    private var clockLabels: [NSTextField] = []
    private weak var intervalLabel: NSTextField?
    private let preview = NSStackView()
    private var shown: [String] = []

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 680, height: 604))
        _ = label("菜单栏设置", 26, 553, 300, 20, .semibold)

        // The same content as in the menu bar.
        let strip = card(NSRect(x: 26, y: 501, width: 628, height: 38))
        strip.setAccessibilityLabel("菜单栏预览")
        _ = label("预览", 42, 508, 60, 13, .regular, .secondaryLabelColor)
        preview.orientation = .horizontal
        preview.spacing = 10
        preview.alignment = .centerY
        preview.translatesAutoresizingMaskIntoConstraints = false
        // What does not fit disappears on the left, as in the menu bar.
        let clip = NSView()
        clip.clipsToBounds = true
        clip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clip)
        clip.addSubview(preview)
        NSLayoutConstraint.activate([clip.trailingAnchor.constraint(equalTo: strip.trailingAnchor, constant: -16), preview.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
                                     clip.topAnchor.constraint(equalTo: strip.topAnchor), clip.bottomAnchor.constraint(equalTo: strip.bottomAnchor),
                                     preview.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
                                     clip.leadingAnchor.constraint(equalTo: strip.leadingAnchor, constant: 60)])

        heading("时钟", "clock", "", 485)
        _ = card(NSRect(x: 26, y: 275, width: 628, height: 184))
        clock.target = self
        clock.action = #selector(changeClock)
        for (popup, action) in [(secondZone, #selector(changeSecond)), (choice, #selector(changeChoice))] { popup.target = self; popup.action = action }
        _ = row(0, 459, "在菜单栏显示时钟", clock, 52)
        clockLabels = [row(1, 459, "系统时区", change, 70), row(2, 459, "第二时区", secondZone, 190),
                       row(3, 459, "菜单栏上显示", choice, 190), row(4, 459, "格式", nil, 0)]
        // macOS owns the system time zone, so this only shows it.
        change.target = self
        change.action = #selector(openDateSettings)
        change.setAccessibilityLabel("在系统设置中更改时区")
        systemZone.alignment = .right
        systemZone.textColor = .secondaryLabelColor
        systemZone.lineBreakMode = .byTruncatingTail
        systemZone.frame = NSRect(x: 150, y: 459 - 2 - 2 * 36 + 8, width: 410, height: 20)
        systemZone.autoresizingMask = [.width, .minYMargin]
        addSubview(systemZone)
        observer = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in self?.sync() }
        for (index, (key, name)) in Self.formats.enumerated() {
            let check = NSButton(checkboxWithTitle: name, target: self, action: #selector(changeFormat(_:)))
            check.tag = index
            check.state = key.enabled ? .on : .off
            check.frame = NSRect(x: 340 + CGFloat(index) * 70, y: 459 - 2 - 5 * 36 + 7, width: index == 3 ? 92 : 66, height: 22)
            check.autoresizingMask = [.minXMargin, .minYMargin]
            addSubview(check)
            formatChecks.append(check)
        }

        heading("硬件读数", "gauge.with.dots.needle.50percent", "每项都能按住 ⌘ 单独拖动。放不下时，系统会隐藏靠左的项目。", 259)
        _ = card(NSRect(x: 26, y: 89, width: 628, height: 144))
        for (index, readout) in BarReadout.readouts.enumerated() {
            let check = NSButton(checkboxWithTitle: readout.title, target: self, action: #selector(changeReadout(_:)))
            check.tag = index
            check.state = readout.setting.enabled ? .on : .off
            check.frame = NSRect(x: 42 + CGFloat(index % 4) * 132, y: 233 - 32 - CGFloat(index / 4) * 34, width: 128, height: 22)
            check.autoresizingMask = [.minYMargin]
            addSubview(check)
            readoutChecks.append(check)
        }
        interval.addItems(withTitles: BarReadout.intervals.map { "\($0) 秒" })
        interval.selectItem(at: BarReadout.intervals.firstIndex(of: BarReadout.interval)!)
        interval.target = self
        interval.action = #selector(changeInterval)
        intervalLabel = row(2, 199, "刷新间隔，越长占用越低，屏幕关闭时暂停", interval, 100)
        sync()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    // MARK: Layout

    private func label(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: title)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.frame = NSRect(x: x, y: y, width: width, height: size + 7)
        field.autoresizingMask = [.minYMargin]
        addSubview(field)
        return field
    }
    private func card(_ frame: NSRect) -> NSBox {
        let box = NSBox(frame: frame)
        box.boxType = .custom
        box.cornerRadius = 14
        box.borderColor = .separatorColor
        box.fillColor = AppStyle.surface
        box.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        box.autoresizingMask = [.width, .minYMargin]
        addSubview(box)
        return box
    }
    private func heading(_ title: String, _ symbol: String, _ detail: String, _ top: CGFloat) {
        let icon = NSImageView(frame: NSRect(x: 26, y: top - 19, width: 18, height: 18))
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.autoresizingMask = [.minYMargin]
        addSubview(icon)
        _ = label(title, 50, top - 20, 140, 13, .semibold)
        guard !detail.isEmpty else { return }
        let note = label(detail, 200, top - 19, 442, 11, .regular, .secondaryLabelColor)
        note.alignment = .right
        note.lineBreakMode = .byTruncatingTail
        note.toolTip = detail
        note.autoresizingMask = [.width, .minYMargin]
    }
    private func row(_ index: Int, _ top: CGFloat, _ title: String, _ control: NSControl?, _ width: CGFloat) -> NSTextField {
        let mid = top - 2 - (CGFloat(index) + 0.5) * 36
        let field = label(title, 42, mid - 10, 290)
        if index > 0 {
            let line = NSBox(frame: NSRect(x: 42, y: mid + 18, width: 596, height: 1))
            line.boxType = .separator
            line.autoresizingMask = [.width, .minYMargin]
            addSubview(line)
        }
        if let control {
            control.setAccessibilityLabel(title)
            control.frame = NSRect(x: 638 - width, y: mid - 13, width: width, height: 26)
            control.autoresizingMask = [.minXMargin, .minYMargin]
            addSubview(control)
        }
        return field
    }

    // MARK: Values

    /// Reads all clock settings again. The panel can change them too.
    func sync() {
        let second = ClockZone.second, on = Setting.clock.enabled
        clock.state = on ? .on : .off
        systemZone.stringValue = ClockZone.systemName
        systemZone.toolTip = TimeZone.current.identifier
        secondZone.removeAllItems()
        secondZone.addItems(withTitles: ["不使用"] + ClockZone.choices.map(\.menuTitle))
        secondZone.selectItem(at: second.flatMap { ClockZone.choices.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        choice.removeAllItems()
        choice.addItems(withTitles: ["系统时间"] + (second.map { [$0.title] } ?? []))
        choice.selectItem(at: ClockZone.showsSecond ? 1 : 0)
        ([secondZone, change] + formatChecks as [NSControl]).forEach { $0.isEnabled = on }
        choice.isEnabled = on && second != nil
        systemZone.textColor = on ? .secondaryLabelColor : .disabledControlTextColor
        clockLabels.forEach { $0.textColor = on ? .labelColor : .disabledControlTextColor }
        interval.isEnabled = BarReadout.shared.isShown
        intervalLabel?.textColor = interval.isEnabled ? .labelColor : .disabledControlTextColor
        updatePreview()
    }
    func updatePreview() {
        let clock = Setting.clock.enabled ? timeString(for: .main, at: Date()) : nil, readouts = BarReadout.shared
        let new = BarReadout.readouts.filter(\.setting.enabled).map { $0.label + readouts.value($0.setting) } + [clock ?? "-"]
        guard new != shown else { return }
        shown = new
        preview.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var images = BarReadout.readouts.filter(\.setting.enabled).map { readouts.image($0) }
        if images.isEmpty && clock == nil { images = [menuBarIcon()] }
        for image in images {
            let view = NSImageView(image: image)
            view.contentTintColor = .labelColor
            preview.addArrangedSubview(view)
        }
        if let clock {
            let field = NSTextField(labelWithString: clock)
            field.font = .menuBarFont(ofSize: 0)
            preview.addArrangedSubview(field)
        }
    }

    // MARK: Actions

    private func apply() { scheduleClock(); sync(); PanelController.shared.rebuild() }
    @objc private func changeClock() { Setting.clock.set(clock.state == .on); apply() }
    @objc func changeSecond() {
        let index = secondZone.indexOfSelectedItem
        ClockZone.second = index == 0 ? nil : ClockZone.choices[index - 1]
        apply()
    }
    @objc func changeChoice() { ClockZone.showsSecond = choice.indexOfSelectedItem == 1; apply() }
    @objc private func openDateSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!) }
    @objc private func changeFormat(_ sender: NSButton) { Self.formats[sender.tag].0.set(sender.state == .on); apply() }
    @objc private func changeReadout(_ sender: NSButton) {
        BarReadout.readouts[sender.tag].setting.set(sender.state == .on)
        BarReadout.shared.update()
        sync()
    }
    @objc func changeInterval() {
        BarReadout.interval = BarReadout.intervals[interval.indexOfSelectedItem]
        BarReadout.shared.update()
    }
}
