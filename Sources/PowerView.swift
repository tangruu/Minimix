import Cocoa
import IOKit
import IOKit.ps

struct ChargerDetails: Equatable {
    struct Row: Equatable { let name: String; let value: String }
    struct Mode: Equatable {
        let volts: Double, amps: Double, active: Bool
        var short: String { String(format: "%gV %gA", volts, amps) }
        var level: String { String(format: "%g V × %g A", volts, amps) }
        var watts: String { String(format: "%g W", (volts * amps * 10).rounded() / 10) }
    }
    var charger: [Row] = []
    var modes: [Mode] = []
    var cable: [Row] = []

    /// Returns nil when no charger is connected or the power data is unavailable.
    init?(_ data: Properties) {
        guard data["ExternalConnected"] as? Bool == true else { return nil }
        let adapter = data["AdapterDetails"] as? Properties
        if let watts = adapter?["Watts"] as? Int { charger.append(Row(name: "上报功率", value: "\(watts) W")) }
        if let name = adapter?["Description"] as? String, !name.isEmpty { charger.append(Row(name: "名称", value: name)) }
        let active = adapter?["UsbHvcHvcIndex"] as? Int
        modes = (adapter?["UsbHvcMenu"] as? [Properties] ?? []).compactMap { mode in
            guard let mv = mode["MaxVoltage"] as? Double, mv > 0,
                  let ma = mode["MaxCurrent"] as? Double, ma > 0 else { return nil }
            return Mode(volts: mv / 1000, amps: ma / 1000, active: active != nil && active == mode["Index"] as? Int)
        }
        guard let partner = Self.partner(data), let port = partner["ParentBuiltInPortNumber"] as? Int else { return }
        charger.append(Row(name: "USB-C 接口", value: "\(port)"))
        if let revision = partner["Specification Revision"] as? Int {
            charger.append(Row(name: "USB PD 版本", value: "\(revision).x"))
        }
        if let id = identity(partner) { charger.append(Row(name: "供电端 VID:PID", value: id)) }
        guard let plug = portComponents("IOPortTransportComponentCCUSBPDSOPp").first(where: {
            $0["ParentBuiltInPortNumber"] as? Int == port
        }) else { return }
        let kind = plug["Product Type Description"] as? String
        cable.append(Row(name: "类型", value: kind == "Passive Cable" ? "无源线" : kind == "Active Cable" ? "有源线" : "电子标记线"))
        if let meta = plug["Metadata"] as? Properties, let vdos = meta["VDOs"] as? [Data],
           vdos.count >= 4, vdos[3].count == 4, kind == "Passive Cable" || kind == "Active Cable" {
            // USB PD Cable VDO 1, bits 6:5 (little endian).
            let current = (vdos[3][vdos[3].startIndex] >> 5) & 3
            if current == 1 || current == 2 { cable.append(Row(name: "支持电流", value: current == 2 ? "5 A" : "3 A")) }
        }
        if let id = identity(plug) { cable.append(Row(name: "线材 VID:PID", value: id)) }
    }

    /// The PD endpoint supplying power. Ambiguous matches return nil instead of a guess.
    private static func partner(_ data: Properties) -> Properties? {
        let sources = (data["FedDetails"] as? [Properties] ?? []).filter { $0["FedExternalConnected"] as? Int == 1 }
        guard sources.count == 1, let source = sources.first,
              let vid = source["FedVendorID"] as? Int, vid > 0,
              let pid = source["FedProductID"] as? Int else { return nil }
        let matches = portComponents("IOPortTransportComponentCCUSBPDSOP").filter {
            $0["Vendor ID"] as? Int == vid && $0["Product ID"] as? Int == pid
        }
        return matches.count == 1 ? matches[0] : nil
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Refreshes every second while the page can actually be seen. The timer stops when the page is left, or the window
/// is closed, minimized or fully covered. Slow battery data is read again only after the gauge or power source changes.
final class PowerView: NSView {
    private final class Tile {
        let value = NSTextField(labelWithString: "—")
        let detail = NSTextField(labelWithString: " ")
        let box: NSBox
        let name: String
        init(_ name: String, _ box: NSBox) { self.name = name; self.box = box }
        func set(_ text: String?, _ note: String? = nil) {
            guard value.stringValue != text ?? "—" || note.map({ $0 != detail.stringValue }) ?? false else { return }
            value.stringValue = text ?? "—"
            if let note { detail.stringValue = note }
            detail.toolTip = detail.stringValue
            box.setAccessibilityLabel(name + "，" + value.stringValue + "，" + detail.stringValue)
        }
    }
    private var details: ChargerDetails?
    private var loaded = false
    private var source: CFRunLoopSource?
    private var tiles: [String: Tile] = [:]
    private let flow = PowerFlow()
    private let updated = NSTextField(labelWithString: "每秒刷新")
    private let content = NSStackView()
    private let device = NSStackView()
    private let scroll = NSScrollView()
    private var timer: VisibleTimer!
    private var data: Properties = [:]
    private var gauge: Int?
    private var live = LivePower()
    private var chip = PowerFlow.Chip.measuring
    private(set) var ticks = 0
    var refreshing: Bool { timer.running }
    var watching: Bool { source != nil }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 680, height: 604))
        timer = VisibleTimer(changed: { [weak self] visible in
            if visible { self?.start() } else { self?.stop() }
        }, tick: { [weak self] in self?.tick() })
        let title = NSTextField(labelWithString: "电源与功耗")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.frame = NSRect(x: 26, y: 553, width: 200, height: 27)
        title.autoresizingMask = [.minYMargin]
        addSubview(title)
        updated.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        updated.textColor = .secondaryLabelColor
        updated.alignment = .right
        updated.frame = NSRect(x: 454, y: 558, width: 200, height: 16)
        updated.autoresizingMask = [.minXMargin, .minYMargin]
        addSubview(updated)

        scroll.frame = NSRect(x: 0, y: 0, width: 680, height: 541)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let page = FlippedView()
        page.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = page
        for stack in [content, device] {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(content)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            page.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.topAnchor.constraint(equalTo: page.topAnchor, constant: 4),
            content.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 26),
            // Measured from the scroll view so a visible scroller sits in the margin instead of narrowing the page.
            content.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -52),
            content.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -20)
        ])
        let chart = box(14)
        pin(flow, in: chart, 16, 8)
        add("功率分配", "bolt", chart, to: content)
        let note = NSTextField(labelWithString: "注：CPU、GPU、内存和神经引擎是芯片估算值，其余用电都算在“其他”里。")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.toolTip = note.stringValue
        fill(note, in: content)
        content.setCustomSpacing(5, after: chart)
        content.setCustomSpacing(14, after: note)
        add("电池", "battery.75percent", rows(["电量", "电流", "电压", "电池温度", "循环次数"].map(tile), 5, 8), to: content)
        fill(device, in: content)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer.attach(window)
    }
    private func start() {
        guard source == nil, window != nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<PowerView>.fromOpaque(context).takeUnretainedValue().refresh()
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        refresh()
        if !data.isEmpty {
            BatteryHealth.onLoad { [weak self] in
                guard let self, refreshing else { return }
                show(PowerReading(data, live))
            }
        }
    }
    private var generation = 0
    private func stop() {
        generation &+= 1
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
        ChipPower.shared.endSteps("page")
    }
    deinit { if refreshing { stop() } }
    private func tick() {
        ticks += 1
        let request = generation
        ChipPower.shared.step("page") { [weak self] reading, supported, live in
            guard let self, refreshing, request == generation else { return }
            self.live = live
            // Keep the last picture on the first sample after a pause.
            if !supported { chip = .unsupported } else if let reading { chip = .ready(reading) }
            if let time = batteryUpdateTime(), time != gauge { refresh() } else { show(PowerReading(data, live)) }
        }
    }

    /// Reads the battery and charger again. Live values keep coming from the timer.
    private func refresh() {
        data = readBattery()
        gauge = data["UpdateTime"] as? Int
        show(PowerReading(data, live))
        show(ChargerDetails(data))
    }
    func show(_ power: PowerReading) {
        flow.show(power, chip)
        tiles["循环次数"]?.set(BatteryHealth.current.cycleText, "电池健康 " + BatteryHealth.current.capacityText)
        tiles["电量"]?.set(power.level, power.status)
        tiles["电流"]?.set(power.current.map { String(format: "%.0f mA", abs($0)) }, power.flow)
        tiles["电压"]?.set(power.voltage.map { String(format: "%.2f V", $0) }, "电池端")
        tiles["电池温度"]?.set(power.temperature.map(Temperature.text), "理想 15–35°C")
    }
    /// For checking layouts with fixed data.
    func show(_ power: PowerReading, chip: PowerFlow.Chip) {
        self.chip = chip
        show(power)
    }
    func show(_ new: ChargerDetails?) {
        guard !loaded || new != details else { return }
        loaded = true
        details = new
        device.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let new else {
            add("充电器", "powerplug", card([], fallback: "未连接充电器"), to: device)
            return
        }
        let pair = [("充电器", "powerplug", card(new.charger, fallback: "充电器没有提供详细信息")),
                    ("线材", "cable.connector", card(new.cable, fallback: "没有读取到线材的电子标记"))].map { title, symbol, body in
            let column = NSStackView()
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 8
            add(title, symbol, body, to: column)
            return column
        }
        let sideBySide = NSStackView(views: pair)
        sideBySide.alignment = .top
        sideBySide.distribution = .fillEqually
        sideBySide.spacing = 12
        fill(sideBySide, in: device)
        device.setCustomSpacing(16, after: sideBySide)
        let current = new.modes.first(where: \.active).map { NSTextField(labelWithString: "当前 \($0.level) · \($0.watts)") }
        // Longer labels such as "20V 3.25A" need a wider cell at the minimum window size.
        let columns = new.modes.contains { $0.short.count > 8 } ? 6 : 7
        add("功率档位", "slider.horizontal.below.rectangle", new.modes.isEmpty ? card([], fallback: "没有读取到 USB PD 功率档位")
            : rows(new.modes.map(chip), columns, 5), to: device, trailing: current)
    }

    private func fill(_ view: NSView, in stack: NSStackView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    private func add(_ title: String, _ symbol: String, _ body: NSView, to stack: NSStackView, trailing: NSTextField? = nil) {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        let header = NSStackView(views: [icon, label, NSView()])
        header.spacing = 6
        if let trailing {
            trailing.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            trailing.textColor = .secondaryLabelColor
            header.addArrangedSubview(trailing)
        }
        fill(header, in: stack)
        fill(body, in: stack)
        stack.setCustomSpacing(16, after: body)
    }
    private func box(_ radius: CGFloat) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = radius
        box.contentViewMargins = .zero
        box.borderColor = .separatorColor
        box.fillColor = AppStyle.surface
        box.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        return box
    }
    private func pin(_ view: NSView, in box: NSBox, _ x: CGFloat, _ y: CGFloat) {
        let host = box.contentView!
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: x),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -x),
            view.topAnchor.constraint(equalTo: host.topAnchor, constant: y),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -y)
        ])
    }
    private func card(_ rows: [ChargerDetails.Row], fallback: String) -> NSView {
        let list = NSStackView()
        list.orientation = .vertical
        list.spacing = 0
        func append(_ row: NSView, _ height: CGFloat) {
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            row.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                append(line, 1)
            }
            let name = NSTextField(labelWithString: row.name)
            name.setContentCompressionResistancePriority(.required, for: .horizontal)
            let value = NSTextField(labelWithString: row.value)
            value.textColor = .secondaryLabelColor
            value.alignment = .right
            value.isSelectable = true
            value.lineBreakMode = .byTruncatingTail
            value.toolTip = row.value
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            value.setAccessibilityLabel(row.name)
            let line = NSStackView(views: [name, value])
            line.distribution = .fill
            name.setContentHuggingPriority(.required, for: .horizontal)
            value.setContentHuggingPriority(.defaultLow, for: .horizontal)
            append(line, 31)
        }
        if rows.isEmpty {
            let label = NSTextField(labelWithString: fallback)
            label.textColor = .secondaryLabelColor
            append(NSStackView(views: [label, NSView()]), 31)
        }
        let result = box(14)
        pin(list, in: result, 16, 2)
        return result
    }
    private func rows(_ cells: [NSView], _ columns: Int, _ spacing: CGFloat) -> NSView {
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.spacing = spacing
        for start in stride(from: 0, to: cells.count, by: columns) {
            var line = Array(cells[start..<min(start + columns, cells.count)])
            while line.count < columns { line.append(NSView()) }
            let row = NSStackView(views: line)
            row.distribution = .fillEqually
            row.spacing = spacing
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        return rows
    }
    private func tile(_ name: String) -> NSView {
        let result = box(10)
        let tile = Tile(name, result)
        tiles[name] = tile
        let caption = NSTextField(labelWithString: name)
        caption.font = .systemFont(ofSize: 12)
        caption.textColor = .secondaryLabelColor
        tile.value.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        tile.detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        tile.detail.textColor = .secondaryLabelColor
        let text = NSStackView(views: [caption, tile.value, tile.detail])
        for label in [caption, tile.value, tile.detail] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        pin(text, in: result, 12, 7)
        result.setAccessibilityElement(true)
        result.setAccessibilityRole(.staticText)
        return result
    }
    private func chip(_ mode: ChargerDetails.Mode) -> NSView {
        let text = NSTextField(labelWithString: mode.short)
        text.font = .monospacedDigitSystemFont(ofSize: 12, weight: mode.active ? .semibold : .regular)
        text.alignment = .center
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let result = box(7)
        if mode.active {
            result.borderColor = .controlAccentColor
            result.borderWidth = 1.5
        }
        pin(text, in: result, 2, 5)
        result.toolTip = mode.level + " · " + mode.watts
        result.setAccessibilityElement(true)
        result.setAccessibilityRole(.staticText)
        result.setAccessibilityLabel(mode.level + "，" + mode.watts + (mode.active ? "，当前档位" : ""))
        return result
    }
}
