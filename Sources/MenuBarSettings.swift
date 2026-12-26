import Cocoa
import UserNotifications

/// Shared layout only. Each sidebar page owns its controls and updates its own preview.
class MenuBarPage: NSView {
    fileprivate let settings = NSView(frame: NSRect(x: 0, y: 0, width: 680, height: 532))

    init(_ title: String, control: NSSwitch) {
        super.init(frame: NSRect(x: 0, y: 0, width: 680, height: 604))
        _ = label(title, 26, 553, 300, 20, .semibold)
        let caption = label("菜单栏显示", 490, 557, 100)
        caption.alignment = .right
        caption.autoresizingMask = [.minXMargin, .minYMargin]
        control.frame = NSRect(x: 602, y: 554, width: 52, height: 26)
        control.autoresizingMask = [.minXMargin, .minYMargin]
        control.setAccessibilityLabel(title + "，菜单栏显示")
        addSubview(control)
        settings.autoresizingMask = [.width, .minYMargin]
        addSubview(settings)
    }
    required init?(coder: NSCoder) { fatalError() }

    fileprivate func label(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: title)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.frame = NSRect(x: x, y: y, width: width, height: size + 7)
        field.autoresizingMask = [.minYMargin]
        addSubview(field)
        return field
    }
    fileprivate func card(_ frame: NSRect, in parent: NSView) -> NSBox {
        let box = NSBox(frame: frame)
        box.boxType = .custom
        box.cornerRadius = 14
        box.borderColor = .separatorColor
        box.fillColor = AppStyle.surface
        box.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        box.autoresizingMask = [.width, .minYMargin]
        parent.addSubview(box)
        return box
    }
    fileprivate func previewRow(_ row: NSView, _ value: NSView, _ title: String) {
        row.frame = NSRect(x: 26, y: 494, width: 628, height: 38)
        row.autoresizingMask = [.width, .minYMargin]
        row.isHidden = true
        addSubview(row)
        let bg = card(row.bounds, in: row)
        bg.autoresizingMask = [.width, .height]
        let caption = label("菜单栏预览", 16, 9, 85, 12, .regular, .secondaryLabelColor)
        row.addSubview(caption)
        let clip = NSView(frame: NSRect(x: 102, y: 0, width: 510, height: 38))
        clip.clipsToBounds = true
        clip.autoresizingMask = [.width]
        row.addSubview(clip)
        value.setAccessibilityLabel(title + "菜单栏预览")
        value.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(value)
        NSLayoutConstraint.activate([value.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
                                     value.centerYAnchor.constraint(equalTo: clip.centerYAnchor)])
    }
    fileprivate func showPreview(_ row: NSView, enabled: Bool) {
        let hidden = !enabled
        guard row.isHidden != hidden else { return }
        row.isHidden = hidden
        let top = enabled ? row.frame.minY - 16 : row.frame.maxY
        settings.frame.origin.y = top - settings.frame.height
    }

    fileprivate func row(_ index: Int, _ top: CGFloat, _ title: String, _ control: NSControl?, _ width: CGFloat) -> NSTextField {
        let mid = top - 2 - (CGFloat(index) + 0.5) * 46
        let field = label(title, 42, mid - 10, 290)
        settings.addSubview(field)
        if index > 0 {
            let line = NSBox(frame: NSRect(x: 42, y: mid + 23, width: 596, height: 1))
            line.boxType = .separator
            line.autoresizingMask = [.width, .minYMargin]
            settings.addSubview(line)
        }
        if let control {
            control.setAccessibilityLabel(title)
            control.frame = NSRect(x: 638 - width, y: mid - 13, width: width, height: 26)
            control.autoresizingMask = [.minXMargin, .minYMargin]
            settings.addSubview(control)
        }
        return field
    }

}

final class ClockSettingsView: MenuBarPage {
    let clock = NSSwitch(), secondZone = NSPopUpButton(), choice = NSPopUpButton()
    let clockPreview = NSView()
    private let clockText = NSTextField(labelWithString: "")
    static let formats: [(Setting, String)] = [(.date, "日期"), (.weekday, "星期"), (.seconds, "秒数"), (.fullDay, "24 小时制")]
    private(set) var formatChecks: [NSButton] = []
    private let systemZone = NSTextField(labelWithString: "")
    private let change = NSButton(title: "更改…", target: nil, action: nil)
    private var observer: NSObjectProtocol?
    private var clockLabels: [NSTextField] = []

    init() {
        super.init("双时区时钟", control: clock)
        _ = card(NSRect(x: 26, y: 344, width: 628, height: 188), in: settings)
        previewRow(clockPreview, clockText, "双时区时钟")
        clockText.font = .menuBarFont(ofSize: 0)
        clock.target = self
        clock.action = #selector(changeClock)
        for (popup, action) in [(secondZone, #selector(changeSecond)), (choice, #selector(changeChoice))] { popup.target = self; popup.action = action }
        clockLabels = [row(0, 532, "系统时区", change, 70), row(1, 532, "第二时区", secondZone, 190),
                       row(2, 532, "菜单栏上显示", choice, 190), row(3, 532, "格式", nil, 0)]
        // macOS owns the system time zone, so this only shows it.
        change.target = self
        change.action = #selector(openDateSettings)
        change.setAccessibilityLabel("在系统设置中更改时区")
        systemZone.alignment = .right
        systemZone.textColor = .secondaryLabelColor
        systemZone.lineBreakMode = .byTruncatingTail
        systemZone.frame = NSRect(x: 150, y: 532 - 2 - 46 + 13, width: 410, height: 20)
        systemZone.autoresizingMask = [.width, .minYMargin]
        settings.addSubview(systemZone)
        observer = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in self?.sync() }
        for (index, (key, name)) in Self.formats.enumerated() {
            let check = NSButton(checkboxWithTitle: name, target: self, action: #selector(changeFormat(_:)))
            check.tag = index
            check.state = key.enabled ? .on : .off
            check.frame = NSRect(x: 340 + CGFloat(index) * 70, y: 532 - 2 - 4 * 46 + 12, width: index == 3 ? 92 : 66, height: 22)
            check.autoresizingMask = [.minXMargin, .minYMargin]
            settings.addSubview(check)
            formatChecks.append(check)
        }

        sync()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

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
        updatePreview()
    }
    func updatePreview() {
        showPreview(clockPreview, enabled: Setting.clock.enabled)
        if !clockPreview.isHidden { clockText.stringValue = timeString(for: .main, at: Date()) }
    }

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
}

final class MonitorSettingsView: MenuBarPage {
    let monitoring = NSSwitch(), interval = NSPopUpButton()
    let monitorPreview = NSView()
    private(set) var readoutChecks: [NSButton] = []
    private weak var intervalLabel: NSTextField?
    let automaticInterval = NSTextField(labelWithString: "")
    private weak var intervalNote: NSTextField?
    private let preview = NSStackView()
    private var shown: [String] = []

    private(set) var alertChecks: [NSButton] = []
    private(set) var thresholds: [NSTextField] = []
    private var steppers: [NSStepper] = []
    private let alertNote = NSTextField(labelWithString: "")
    private let alertHelp = "仅检查上方已勾选的读数。超标时提醒一次，恢复后再次超标才会提醒。"
    private let requestAlerts: (@escaping (Bool) -> Void) -> Void

    init(requestAlerts: @escaping (@escaping (Bool) -> Void) -> Void = { complete in
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { allowed, _ in
            DispatchQueue.main.async { complete(allowed) }
        }
    }) {
        self.requestAlerts = requestAlerts
        super.init("性能监控", control: monitoring)
        monitoring.target = self
        monitoring.action = #selector(changeMonitoring)
        _ = card(NSRect(x: 26, y: 344, width: 628, height: 188), in: settings)
        preview.orientation = .horizontal
        preview.spacing = 6
        preview.alignment = .centerY
        previewRow(monitorPreview, preview, "性能监控")
        let note = label("", 32, 314, 616, 12, .regular, .secondaryLabelColor)
        note.autoresizingMask = [.width, .minYMargin]
        settings.addSubview(note)
        intervalNote = note
        settings.addSubview(label("按住 ⌘ 可单独拖动菜单栏项目。空间不足时，系统会隐藏靠左的项目。", 32, 290, 520, 11, .regular, .secondaryLabelColor))
        for (index, readout) in BarReadout.readouts.enumerated() {
            let check = NSButton(checkboxWithTitle: readout.title, target: self, action: #selector(changeReadout(_:)))
            if readout.setting == .barFan { check.toolTip = SystemStats.fanlessAir ? "此 Mac 无风扇" : "显示风扇转速，单位为 RPM" }
            check.tag = index
            check.state = readout.setting.enabled ? .on : .off
            check.frame = NSRect(x: 42 + CGFloat(index % 4) * 127, y: 497 - CGFloat(index / 4) * 46, width: 126, height: 22)
            check.autoresizingMask = [.minYMargin]
            settings.addSubview(check)
            readoutChecks.append(check)
        }
        interval.addItems(withTitles: BarReadout.intervals.map { "\($0) 秒" })
        interval.selectItem(at: BarReadout.intervals.firstIndex(of: BarReadout.interval)!)
        interval.target = self
        interval.action = #selector(changeInterval)
        intervalLabel = row(3, 532, "菜单栏刷新间隔", interval, 100)
        automaticInterval.frame = NSRect(x: 408, y: 359, width: 230, height: 20)
        automaticInterval.alignment = .right
        automaticInterval.autoresizingMask = [.minXMargin, .minYMargin]
        settings.addSubview(automaticInterval)
        buildAlerts()
        sync()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func buildAlerts() {
        settings.addSubview(label("超标提醒", 32, 259, 150, 13, .semibold))
        _ = card(NSRect(x: 26, y: 52, width: 628, height: 200), in: settings)
        for (index, metric) in AlertMetric.allCases.enumerated() {
            let y = 232 - CGFloat(index) * 40
            let check = NSButton(checkboxWithTitle: metric.title, target: self, action: #selector(changeAlert(_:)))
            check.setAccessibilityLabel(metric.title + "超标提醒")
            check.frame = NSRect(x: 42, y: y - 11, width: 200, height: 22)
            check.autoresizingMask = [.minYMargin]
            check.toolTip = "请先在上方勾选" + metric.title
            let field = NSTextField()
            field.alignment = .right
            field.frame = NSRect(x: 500, y: y - 11, width: 68, height: 22)
            field.setAccessibilityLabel(metric.title + "提醒阈值，单位 " + metric.unit)
            field.toolTip = "请输入 \(metric.range.lowerBound) 到 \(metric.range.upperBound) 之间的整数"
            field.target = self
            field.action = #selector(changeThreshold(_:))
            (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
            let step = NSStepper(frame: NSRect(x: 572, y: y - 14, width: 19, height: 28))
            step.minValue = Double(metric.range.lowerBound)
            step.maxValue = Double(metric.range.upperBound)
            step.valueWraps = false
            step.setAccessibilityLabel(metric.title + "提醒阈值")
            step.target = self
            step.action = #selector(changeThreshold(_:))
            for control in [check as NSControl, field, step] {
                control.tag = index
                settings.addSubview(control)
            }
            for view in [field as NSView, step, label("超过", 454, y - 10, 42), label(metric.unit, 600, y - 10, 38)] {
                view.autoresizingMask = [.minXMargin, .minYMargin]
                if view.superview !== settings { settings.addSubview(view) }
            }
            alertChecks.append(check)
            thresholds.append(field)
            steppers.append(step)
        }
        alertNote.frame = NSRect(x: 32, y: 24, width: 616, height: 19)
        alertNote.font = .systemFont(ofSize: 12)
        alertNote.autoresizingMask = [.width, .minYMargin]
        alertNote.lineBreakMode = .byTruncatingTail
        settings.addSubview(alertNote)
        showAlertError(nil)
    }

    func showAlertError(_ message: String?) {
        alertNote.stringValue = message ?? alertHelp
        alertNote.toolTip = alertNote.stringValue
        alertNote.textColor = message == nil ? .secondaryLabelColor : .systemRed
    }

    private func syncAlerts() {
        for (i, metric) in AlertMetric.allCases.enumerated() {
            let active = BarReadout.enabled && metric.setting.enabled
            alertChecks[i].state = metric.enabled ? .on : .off
            alertChecks[i].isEnabled = active || metric.enabled
            thresholds[i].isEnabled = active
            steppers[i].isEnabled = active
            thresholds[i].integerValue = metric.threshold
            steppers[i].integerValue = metric.threshold
        }
    }

    @objc private func changeAlert(_ sender: NSButton) {
        let metric = AlertMetric.allCases[sender.tag]
        showAlertError(nil)
        if sender.state == .off {
            metric.enabled = false
            MonitorAlerts.shared.configure()
            syncAlerts()
            return
        }
        sender.isEnabled = false
        requestAlerts { [weak self] granted in
            metric.enabled = granted
            MonitorAlerts.shared.configure()
            self?.syncAlerts()
            if !granted { self?.showAlertError("无法发送通知，请在“系统设置 → 通知 → Minimix”中允许横幅通知。") }
        }
    }

    @objc private func changeThreshold(_ sender: NSControl) {
        let metric = AlertMetric.allCases[sender.tag]
        let value = sender is NSStepper ? sender.integerValue : Int(sender.stringValue.trimmingCharacters(in: .whitespaces))
        if let value, metric.range.contains(value) {
            metric.threshold = value
            MonitorAlerts.shared.configure()
            showAlertError(nil)
        } else {
            showAlertError(thresholds[sender.tag].toolTip)
        }
        thresholds[sender.tag].integerValue = metric.threshold
        steppers[sender.tag].integerValue = metric.threshold
    }

    private func sync() {
        syncAlerts()
        monitoring.state = BarReadout.enabled ? .on : .off
        for (check, readout) in zip(readoutChecks, BarReadout.readouts) {
            check.state = readout.setting.enabled ? .on : .off
            check.isEnabled = monitoring.state == .on
        }
        let on = BarReadout.shared.isShown
        let automatic = on && !BarReadout.shared.usesSelectedInterval
        interval.isEnabled = on && !automatic
        interval.isHidden = automatic
        automaticInterval.isHidden = !automatic
        intervalLabel?.textColor = on ? .labelColor : .disabledControlTextColor
        let minute = Setting.barBattery.enabled || Setting.barDisk.enabled
        let mouse = Setting.barMouse.enabled
        automaticInterval.stringValue = !BarReadout.shared.needsSampling ? "无需刷新" : minute && mouse ? "自动" : mouse ? "约 5 分钟" : "约 1 分钟"
        var notes = [String]()
        if on && Setting.barFan.enabled && SystemStats.fanlessAir { notes.append("此 Mac 无风扇。") }
        if minute {
            let names = BarReadout.readouts.filter { [.barBattery, .barDisk].contains($0.setting) && $0.setting.enabled }
            notes.append(names.map(\.title).joined(separator: "和") + "约每分钟更新。")
        }
        if mouse { notes.append("鼠标电量约每 5 分钟更新。") }
        intervalNote?.stringValue = notes.isEmpty ? "菜单栏隐藏或屏幕睡眠时暂停刷新。" : notes.joined()
        updatePreview()
    }
    func updatePreview() {
        let readouts = BarReadout.shared
        showPreview(monitorPreview, enabled: readouts.isShown)
        let active = monitorPreview.isHidden ? [] : BarReadout.readouts.filter(\.setting.enabled)
        let new = active.map { $0.name + readouts.value($0.setting) }
        guard new != shown else { return }
        shown = new
        preview.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in active {
            let view = NSImageView(image: readouts.image(entry))
            view.setAccessibilityLabel(entry.title + " " + readouts.value(entry.setting))
            view.contentTintColor = .labelColor
            preview.addArrangedSubview(view)
        }
    }

    @objc private func changeMonitoring() {
        BarReadout.enabled = monitoring.state == .on
        BarReadout.shared.update()
        sync()
    }
    @objc private func changeReadout(_ sender: NSButton) {
        BarReadout.readouts[sender.tag].setting.set(sender.state == .on)
        if !BarReadout.readouts.contains(where: { $0.setting.enabled }) { BarReadout.enabled = false }
        BarReadout.shared.update()
        sync()
    }
    @objc func changeInterval() {
        BarReadout.interval = BarReadout.intervals[interval.indexOfSelectedItem]
        BarReadout.shared.update()
    }
}
