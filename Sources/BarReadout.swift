import Cocoa

/// Hardware values as text in the menu bar. Off by default. While switched on it samples only the chosen values
/// every few seconds and pauses when the screens sleep or another user is active.
final class BarReadout {
    static let shared = BarReadout()
    static let intervals = [2, 3, 5, 10, 30]
    /// Seconds between two readings. The load is the average over the whole interval.
    static var interval: Int {
        get { let saved = prefs.integer(forKey: "BarReadoutInterval"); return intervals.contains(saved) ? saved : 3 }
        set { prefs.set(newValue, forKey: "BarReadoutInterval") }
    }
    private var timer: Timer?
    private var stats: SystemStats?
    private var observers: [NSObjectProtocol] = []
    private var asleep = false
    private var values: [Setting: String] = [:]
    private var nextMouse = Date.distantPast
    private(set) var ticks = 0
    var running: Bool { timer != nil }

    private var parts: Set<SystemStats.Part> {
        var parts = Set<SystemStats.Part>()
        for readout in Self.readouts where readout.setting.enabled { if let part = readout.part { parts.insert(part) } }
        return parts
    }

    /// Applies the settings. Call after a switch or the interval changes.
    func update() {
        let wanted = isShown, center = NSWorkspace.shared.notificationCenter
        if wanted && observers.isEmpty {
            for (name, sleeps) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.sessionDidResignActiveNotification, true),
                                   (NSWorkspace.screensDidWakeNotification, false), (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.asleep = sleeps; self?.restart() })
            }
        } else if !wanted {
            observers.forEach(center.removeObserver)
            observers = []
            asleep = false
        }
        values = [:]
        restart()
        showStatus()
    }
    private func restart() {
        timer?.invalidate()
        (timer, stats) = (nil, nil)
        guard isShown, !asleep else { return }
        let stats = SystemStats()
        self.stats = stats
        nextMouse = .distantPast
        // Batteries and free space change slowly, so on their own they need no more than a reading a minute.
        let interval = parts.isSubset(of: [.battery, .space]) ? 60 : TimeInterval(Self.interval)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        // Lets the system combine wake-ups.
        timer.tolerance = interval * 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
        // The load and network rates need a second sample. Take it early once.
        if !parts.isDisjoint(with: [.cpu, .network]) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in if self?.stats === stats { self?.tick() } } }
    }
    private func tick() {
        guard let stats else { return }
        ticks += 1
        if Setting.barMouse.enabled && nextMouse <= Date() { readMouse(stats) }
        guard !parts.isEmpty else { return }
        stats.sample(parts) { [weak self] now in
            guard let self, self.stats === stats else { return }
            var new: [Setting: String] = [:]
            for readout in Self.readouts where readout.setting.enabled && readout.part != nil { new[readout.setting] = readout.text(now) ?? "—" }
            new[.barMouse] = values[.barMouse]
            change(to: new)
        }
    }
    /// Every five minutes, or after a minute when no mouse answered. A sleeping mouse keeps its last value.
    private func readMouse(_ stats: SystemStats) {
        nextMouse = Date().addingTimeInterval(290)
        MouseReader.shared.read { [weak self] in
            guard let self, self.stats === stats, Setting.barMouse.enabled else { return }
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
        values = new
        show()
        appDelegate.controller?.menuBar?.updatePreview()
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
        .init(setting: .barMouse, part: nil, name: "Mouse Battery", label: "MOUSE", title: "鼠标电量", widest: ["100%"]) { _ in nil }]
    func value(_ setting: Setting) -> String { values[setting] ?? "—" }
    private(set) var items: [Setting: NSStatusItem] = [:]
    var isShown: Bool { Self.readouts.contains { $0.setting.enabled } }

    /// Creates an item when its value is first switched on and only hides it afterwards.
    func show() {
        for readout in Self.readouts {
            guard readout.setting.enabled else {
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
            item.button?.image = image(readout)
            item.button?.setAccessibilityLabel(readout.title + " " + value(readout.setting).replacingOccurrences(of: "\n", with: " "))
            setVisible(item, true)
        }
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
    private func image(_ readout: Readout, _ value: String, _ label: String) -> NSImage {
        func style(_ size: CGFloat) -> [NSAttributedString.Key: Any] { [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.black] }
        let two = label.isEmpty, large = style(two ? 9 : 11), small = style(two ? 9 : 8.5)
        let lines = two ? value.components(separatedBy: "\n") : [value, label]
        let width = (readout.widest.map { ceil(($0 as NSString).size(withAttributes: large).width) } + [ceil((label as NSString).size(withAttributes: small).width)]).max() ?? 0
        let image = NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
            for (text, style, y) in zip(lines, zip([large, small], two ? [10.5, 0.5] : [9, 0.5])).map({ ($0, $1.0, $1.1) }) {
                let size = (text as NSString).size(withAttributes: style)
                // Rates line up on the right, single values are centered.
                (text as NSString).draw(at: NSPoint(x: two && lines.count > 1 ? width - size.width : (width - size.width) / 2, y: y), withAttributes: style)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
