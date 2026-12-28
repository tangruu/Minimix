import Cocoa

/// Hardware values as text in the menu bar. Off by default. While switched on it samples only the chosen values
/// every few seconds and pauses when the screens sleep or another user is active.
final class BarReadout {
    static let shared = BarReadout()
    static let intervals = [1, 2, 3, 5, 10, 30]
    /// Seconds between two readings. The load is the average over the whole interval.
    static var interval: Int {
        get { let saved = prefs.integer(forKey: "BarReadoutInterval"); return intervals.contains(saved) ? saved : 3 }
        set { prefs.set(newValue, forKey: "BarReadoutInterval") }
    }
    private var timer: Timer?
    private var stats: SystemStats?
    // A settings change restarts sampling. Keep preference reads off the timer path.
    private var active: [Readout] = []
    private(set) var sampledParts: Set<SystemStats.Part> = []
    private var values: [Setting: String] = [:]
    private var nextMouse = Date.distantPast
    private(set) var ticks = 0
    var running: Bool { timer != nil }

    private func parts(for visible: [Readout]) -> Set<SystemStats.Part> {
        var parts = MonitorAlerts.shared.parts
        parts.formUnion(visible.compactMap(\.part))
        if parts.contains(.fan) && SystemStats.fanlessAir { parts.remove(.fan) }
        return parts
    }

    var configuredParts: Set<SystemStats.Part> {
        parts(for: Self.enabled ? Self.readouts.filter(\.setting.enabled) : [])
    }

    /// Applies the settings. Call after a switch or the interval changes.
    func update() {
        MonitorAlerts.shared.configure()
        values = [:]
        showStatus()
        MenuBarActivity.update()
        restart()
    }
    func alertsChanged() {
        MonitorAlerts.shared.configure()
        restart(onlyIfChanged: true)
    }

    func restart(onlyIfChanged: Bool = false) {
        // Occlusion suspends display work only. A paused session suspends both consumers.
        let visible = MenuBarActivity.readoutsVisible && Self.enabled ? Self.readouts.filter(\.setting.enabled) : []
        let requested: Set<SystemStats.Part> = SessionActivity.shared.paused ? [] : parts(for: visible)
        if onlyIfChanged, requested == sampledParts, active.elementsEqual(visible, by: { $0.setting == $1.setting }) { return }
        timer?.invalidate()
        (timer, stats) = (nil, nil)
        layouts.removeAll()
        recentIcons.removeAll()
        active = visible
        sampledParts = requested
        guard !requested.isEmpty || visible.contains(where: { $0.setting == .barMouse }) else { return }
        let stats = SystemStats()
        self.stats = stats
        nextMouse = .distantPast
        // Batteries and free space change slowly, so on their own they need no more than a reading a minute.
        let interval = requested.isSubset(of: [.battery, .space]) ? 60 : TimeInterval(Self.interval)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        // Lets the system combine wake-ups.
        timer.tolerance = interval * 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
        // The load and network rates need a second sample. Take it early once.
        if !requested.isDisjoint(with: [.cpu, .network]) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in if self?.stats === stats { self?.tick() } } }
    }
    private func tick() {
        guard let stats else { return }
        ticks += 1
        if active.contains(where: { $0.setting == .barMouse }) && nextMouse <= Date() { readMouse(stats) }
        guard !sampledParts.isEmpty else { return }
        stats.sample(sampledParts) { [weak self] now in
            guard let self, self.stats === stats else { return }
            MonitorAlerts.shared.process(now)
            guard !active.isEmpty else { return }
            var new: [Setting: String] = [:]
            for readout in active where readout.part != nil { new[readout.setting] = readout.text(now) ?? "—" }
            new[.barMouse] = values[.barMouse]
            change(to: new)
        }
    }
    /// Every five minutes, or after a minute when no mouse answered. A sleeping mouse keeps its last value.
    private func readMouse(_ stats: SystemStats) {
        nextMouse = Date().addingTimeInterval(290)
        MouseReader.shared.read { [weak self] in
            guard let self, self.stats === stats, Self.enabled, Setting.barMouse.enabled else { return }
            let mice = Self.mice
            if !mice.contains(where: \.answered) { nextMouse = Date().addingTimeInterval(55) }
            var new = values
            new[.barMouse] = mice.isEmpty ? "—" : mice.map { mice.count > 1 ? $0.shortName + " " + $0.batteryText! : $0.batteryText! }.joined(separator: "，")
            change(to: new)
            // Tells which mouse it is and how old the value is.
            let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
            items[.barMouse]?.button?.toolTip = mice.isEmpty ? "没有读到鼠标电量，\(time)" : mice.map {
                "\($0.name) \($0.batteryText!)，\(DateFormatter.localizedString(from: $0.read, dateStyle: .none, timeStyle: .short)) 读取"
            }.joined(separator: "\n")
        }
    }
    static var mice: [Mouse] { MouseReader.shared.mice.filter { $0.batteryText != nil } }
    private func change(to new: [Setting: String]) {
        guard new != values else { return }
        let previous = values
        values = new
        for readout in active where new[readout.setting] != previous[readout.setting] {
            if let button = items[readout.setting]?.button { render(readout, on: button) }
        }
    }

    struct Readout {
        let setting: Setting
        /// Nil for the mouse, which `MouseReader` asks.
        let part: SystemStats.Part?
        /// `name` identifies the item for macOS and must not change.
        let name: String, label: String, title: String, widest: [String]
        let text: (SystemSnapshot) -> String?
    }
    private static func percent(_ value: Double?) -> String? { value.map { String(format: "%.0f%%", $0 * 100) } }
    private static func rate(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value < 999_500 ? String(format: "%.0f KB/s", value / 1000) : String(format: value < 99_950_000 ? "%.1f MB/s" : "%.0f MB/s", value / 1_000_000)
    }
    /// Every value has its own menu bar item, so each can be dragged with ⌘ and macOS remembers where it was. One timer serves all.
    static let readouts: [Readout] = [
        .init(setting: .barTemperature, part: .temperature, name: "CPU Temperature", label: "TEM", title: "CPU 温度", widest: ["100°C", "212°F"]) { $0.cpuTemperature.map(Temperature.short) },
        .init(setting: .barCPU, part: .cpu, name: "CPU Load", label: "CPU", title: "CPU 占用率", widest: ["100%"]) { percent($0.cpu.map { 1 - $0.idle }) },
        .init(setting: .barGPU, part: .gpu, name: "GPU Load", label: "GPU", title: "GPU 占用率", widest: ["100%"]) { percent($0.gpu?.device) },
        .init(setting: .barMemory, part: .memory, name: "Memory", label: "MEM", title: "内存占用率", widest: ["100%"]) { now in percent(now.memoryUsed.map { $0 / now.memoryTotal }) },
        // Two lines without a label.
        .init(setting: .barNetwork, part: .network, name: "Network", label: "", title: "网速", widest: ["↑ 888 KB/s", "↑ 88.8 MB/s"]) { "↑ " + rate($0.sending) + "\n↓ " + rate($0.receiving) },
        .init(setting: .barPower, part: .power, name: "Power", label: "PWR", title: "系统功耗", widest: ["88.8 W"]) { $0.power.map { String(format: $0 < 99.95 ? "%.1f W" : "%.0f W", $0) } },
        .init(setting: .barBattery, part: .battery, name: "Battery", label: "BAT", title: "电池电量", widest: ["100%"]) { percent($0.charge) },
        .init(setting: .barDisk, part: .space, name: "Disk", label: "SSD", title: "磁盘可用空间", widest: ["888 GB", "8.8 TB"]) {
            $0.diskFree.map { $0 < 999.5e9 ? String(format: "%.0f GB", $0 / 1e9) : String(format: "%.1f TB", $0 / 1e12) }
        },
        .init(setting: .barMouse, part: nil, name: "Mouse Battery", label: "MOUSE", title: "鼠标电量", widest: ["100%"]) { _ in nil },
        .init(setting: .barFan, part: .fan, name: "Fan Speed", label: "RPM", title: "风扇转速", widest: ["30000", "无风扇"]) { now in
            if SystemStats.fanlessAir { return "无风扇" }
            return now.fanRPM.map(String.init)
        }]
    func value(_ setting: Setting) -> String {
        if setting == .barFan && SystemStats.fanlessAir { return "无风扇" }
        return values[setting] ?? "—"
    }
    private(set) var items: [Setting: NSStatusItem] = [:]
    // Existing installations already have individual selections and no master preference.
    static var enabled: Bool {
        get { prefs.object(forKey: "MenuBarMonitoring") as? Bool ?? readouts.contains { $0.setting.enabled } }
        set {
            if newValue && !readouts.contains(where: { $0.setting.enabled }) { Setting.barCPU.set(true) }
            prefs.set(newValue, forKey: "MenuBarMonitoring")
        }
    }
    var isShown: Bool { Self.enabled && Self.readouts.contains { $0.setting.enabled } }

    /// Creates an item when its value is first switched on and only hides it afterwards.
    func show() {
        let enabled = Self.enabled
        for readout in Self.readouts {
            guard enabled, readout.setting.enabled else {
                if let item = items[readout.setting] { setVisible(item, false) }
                continue
            }
            let item = items[readout.setting] ?? {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item.autosaveName = readout.name
                item.button?.imagePosition = .imageOnly
                connectToPanel(item)
                items[readout.setting] = item
                return item
            }()
            if let button = item.button { render(readout, on: button) }
            setVisible(item, true)
        }
    }
    private func render(_ readout: Readout, on button: NSStatusBarButton) {
        button.image = image(readout)
        button.setAccessibilityLabel(readout.title + " " + value(readout.setting).replacingOccurrences(of: "\n", with: " "))
    }
    /// The value above its label, as a template image. The width does not depend on the value.
    func image(_ readout: Readout) -> NSImage {
        let mice = readout.setting == .barMouse && values[.barMouse] != nil ? Self.mice : []
        guard mice.count > 1 else { return image(readout, value(readout.setting), readout.label) }
        // Several mice stand side by side, each above its own name.
        let images = mice.map { image(readout, $0.batteryText!, $0.shortName) }
        let all = NSImage(size: NSSize(width: images.reduce(CGFloat(images.count - 1) * 8) { $0 + $1.size.width }, height: 22), flipped: false) { _ in
            var x: CGFloat = 0
            for image in images { image.draw(at: NSPoint(x: x, y: 0), from: .zero, operation: .sourceOver, fraction: 1); x += image.size.width + 8 }
            return true
        }
        all.isTemplate = true
        return all
    }
    // Keep only the current layout per item. Mouse labels can change on reconnect.
    private var layouts: [Setting: IconLayout] = [:]
    private var recentIcons: [Setting: [(text: String, image: NSImage)]] = [:]

    private func image(_ readout: Readout, _ value: String, _ label: String) -> NSImage {
        let key = readout.setting
        let reuse = key == .barTemperature || key == .barCPU || key == .barGPU || key == .barMemory
        if reuse, let hit = recentIcons[key]?.first(where: { $0.text == value }) { return hit.image }
        let layout: IconLayout
        if let cached = layouts[key], cached.label == label {
            layout = cached
        } else {
            layout = IconLayout(readout, label)
            layouts[key] = layout
        }
        let image = layout.image(value)
        if reuse {
            // Short, bounded history for recurring integer readings. Never cache network rates.
            if recentIcons[key]?.count == 4 { recentIcons[key]?.removeFirst() }
            recentIcons[key, default: []].append((value, image))
        }
        return image
    }

    private struct IconLayout {
        let label: String
        let width: CGFloat
        let labelX: CGFloat
        let style: [NSAttributedString.Key: Any]
        let caption: [NSAttributedString.Key: Any]

        init(_ readout: Readout, _ label: String) {
            func attributes(_ size: CGFloat) -> [NSAttributedString.Key: Any] {
                [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.black]
            }
            let large = attributes(label.isEmpty ? 9 : 11)
            let small = label.isEmpty ? large : attributes(8.5)
            let labelWidth = (label as NSString).size(withAttributes: small).width
            self.label = label
            style = large
            caption = small
            width = readout.widest.reduce(ceil(labelWidth)) { max($0, ceil(($1 as NSString).size(withAttributes: large).width)) }
            labelX = (width - labelWidth) / 2
        }

        func image(_ value: String) -> NSImage {
            let lines = label.isEmpty ? value.components(separatedBy: "\n") : [value]
            let text = lines[0] as NSString
            let textWidth = text.size(withAttributes: style).width
            let x = lines.count > 1 ? width - textWidth : (width - textWidth) / 2
            let second = (lines.count > 1 ? lines[1] : label) as NSString
            let secondX = label.isEmpty ? width - second.size(withAttributes: caption).width : labelX
            let image = NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
                text.draw(at: NSPoint(x: x, y: label.isEmpty ? 10.5 : 9), withAttributes: style)
                second.draw(at: NSPoint(x: secondX, y: 0.5), withAttributes: caption)
                return true
            }
            image.isTemplate = true
            return image
        }
    }
}
