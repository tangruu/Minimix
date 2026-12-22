import Cocoa
import IOKit

/// Facts about this Mac. They are read once each time the page opens, locally, and are never stored or logged.
enum MacInfo {
    static func rows() -> [(String, String)] {
        [("系统版本", version), ("型号标识符", text("hw.model") ?? "—"), ("序列号", serial), ("CPU", cpu),
         ("GPU", SystemStats.gpu.name + (SystemStats.gpu.cores.map { " (\($0) 核心)" } ?? "")),
         ("内存", String(format: "%.0f GB", Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824)),
         ("开机时间", SystemStats.uptime()), ("磁盘名称", (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? "—"),
         ("磁盘型号", disk), ("系统完整性保护状态", protection)]
    }
    private static var version: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let name = [14: "Sonoma ", 15: "Sequoia ", 26: "Tahoe "][v.majorVersion] ?? ""
        let number = "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
        return "macOS \(name)版本 \(number)" + (text("kern.osversion").map { " (版号 \($0))" } ?? "")
    }
    private static var serial: String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return "—" }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, kIOPlatformSerialNumberKey as CFString, nil, 0)?.takeRetainedValue() as? String ?? "—"
    }
    private static var cpu: String {
        guard let fast = number("hw.perflevel0.physicalcpu"), let slow = number("hw.perflevel1.physicalcpu") else {
            return SystemStats.chip + (number("hw.physicalcpu").map { " \($0) 核" } ?? "")
        }
        return "\(SystemStats.chip) \(fast + slow) 核 (\(fast) 性能 + \(slow) 能效)"
    }
    private static var disk: String {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"), &iterator) == KERN_SUCCESS else { return "—" }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func value(_ key: String) -> Properties? { IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() as? Properties }
            if value("Protocol Characteristics")?["Physical Interconnect Location"] as? String == "Internal",
               let name = value("Device Characteristics")?["Product Name"] as? String { return name.trimmingCharacters(in: .whitespaces) }
        }
        return "—"
    }
    private static var protection: String {
        typealias Config = @convention(c) (UnsafeMutablePointer<UInt32>) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csr_get_active_config") else { return "—" }
        var flags: UInt32 = 0
        guard unsafeBitCast(symbol, to: Config.self)(&flags) == 0 else { return "—" }
        return flags == 0 ? "已启用" : "已停用或部分停用"
    }
    private static func text(_ name: String) -> String? {
        var length = 0
        guard sysctlbyname(name, nil, &length, nil, 0) == 0, length > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        return sysctlbyname(name, &buffer, &length, nil, 0) == 0 ? String(cString: buffer) : nil
    }
    private static func number(_ name: String) -> Int? {
        var value: Int32 = 0, length = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &length, nil, 0) == 0 ? Int(value) : nil
    }
}

/// Runs a block every second, or at another interval, while its view can actually be seen. Stops when the page is left, or the window is closed,
/// minimized or fully covered.
final class VisibleTimer {
    private weak var window: NSWindow?
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private let changed: (Bool) -> Void
    private let tick: () -> Void
    var running: Bool { timer != nil }

    var interval: TimeInterval { didSet { if interval != oldValue && running { start() } } }

    init(every interval: TimeInterval = 1, changed: @escaping (Bool) -> Void = { _ in }, tick: @escaping () -> Void) {
        (self.interval, self.changed, self.tick) = (interval, changed, tick)
    }
    deinit { attach(nil) }

    func attach(_ window: NSWindow?) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        self.window = window
        if let window {
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in self?.update() }
        }
        update()
    }
    private func update() {
        let visible = window?.occlusionState.contains(.visible) == true
        guard visible != running else { return }
        timer?.invalidate()
        timer = nil
        if visible { start() }
        changed(visible)
        if visible { tick() }
    }
    private func start() {
        timer?.invalidate()
        let new = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        new.tolerance = interval * 0.1
        RunLoop.main.add(new, forMode: .common)
        timer = new
    }
}

final class DashboardView: NSView {
    private(set) var values: [String: NSTextField] = [:]
    /// What the menu bar panel shows. CPU and GPU also apply to the charts on this page. Unchecked items are not sampled.
    static let hardwareItems: [(Setting, String)] = [(.cpu, "CPU"), (.gpu, "GPU"), (.disk, "磁盘"), (.memory, "内存"), (.network, "网络"), (.battery, "电池"), (.charger, "功耗")]
    private(set) var checks: [NSButton] = []
    private(set) var cpu: StatCard?, gpu: StatCard?
    private var stats: SystemStats?
    private var timer: VisibleTimer!
    private(set) var ticks = 0, samples = 0
    var refreshing: Bool { timer.running }
    /// Without charts only the uptime is left, which is shown in minutes.
    private var interval: TimeInterval { cpu == nil && gpu == nil ? 60 : 1 }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 680, height: 604))
        let title = NSTextField(labelWithString: "仪表盘")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.frame = NSRect(x: 26, y: 553, width: 200, height: 27)
        title.autoresizingMask = [.minYMargin]
        addSubview(title)
        let rows = MacInfo.rows(), line: CGFloat = 31, height = CGFloat(rows.count) * line + 3
        let box = NSBox(frame: NSRect(x: 26, y: 545 - height, width: 628, height: height))
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = 15
        box.borderColor = .separatorColor
        box.fillColor = AppStyle.surface
        box.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        box.autoresizingMask = [.width, .minYMargin]
        addSubview(box)
        for (index, row) in rows.enumerated() {
            let y = box.frame.maxY - 2 - CGFloat(index + 1) * line
            let name = NSTextField(labelWithString: row.0)
            name.font = .systemFont(ofSize: 12, weight: .medium)
            name.frame = NSRect(x: 36, y: y + 6, width: 150, height: 18)
            name.autoresizingMask = [.minYMargin]
            addSubview(name)
            let value = NSTextField(labelWithString: row.1)
            value.alignment = .right
            value.isSelectable = true
            value.lineBreakMode = .byTruncatingTail
            value.setAccessibilityLabel(row.0)
            value.frame = NSRect(x: 200, y: y + 6, width: 443, height: 18)
            value.autoresizingMask = [.width, .minYMargin]
            addSubview(value)
            values[row.0] = value
            if index > 0 {
                let separator = NSBox(frame: NSRect(x: 36, y: y + line, width: 608, height: 1))
                separator.boxType = .separator
                separator.autoresizingMask = [.width, .minYMargin]
                addSubview(separator)
            }
        }
        addChecks(box.frame.minY - 12)
        makeCards()
        timer = VisibleTimer(every: interval, changed: { [weak self] visible in self?.stats = visible ? SystemStats() : nil }, tick: { [weak self] in self?.tick() })
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        placeCards()
    }
    private func placeCards() {
        // A single card takes the whole width.
        let cards = [cpu, gpu].compactMap { $0 }, count = CGFloat(cards.count)
        let top = bounds.height - (604 - 545) - 313 - 12 - 62 - 14, height = min(240, max(120, top - 20)), width = (bounds.width - 52 - 20 * (count - 1)) / count
        for (index, card) in cards.enumerated() { card.frame = NSRect(x: 26 + CGFloat(index) * (width + 20), y: top - height, width: width, height: height) }
    }
    private func makeCards() {
        [cpu, gpu].forEach { $0?.removeFromSuperview() }
        cpu = Setting.cpu.enabled ? .cpu() : nil
        gpu = Setting.gpu.enabled ? .gpu() : nil
        [cpu, gpu].compactMap { $0 }.forEach(addSubview)
        placeCards()
    }
    private func addChecks(_ top: CGFloat) {
        let title = NSTextField(labelWithString: "监控的硬件")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: 36, y: top - 20, width: 120, height: 20)
        title.autoresizingMask = [.minYMargin]
        addSubview(title)
        let note = NSTextField(labelWithString: "勾选的项目显示在监控面板里。CPU 和 GPU 同时显示在下面。")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.alignment = .right
        note.lineBreakMode = .byTruncatingTail
        note.toolTip = note.stringValue
        note.frame = NSRect(x: 160, y: top - 19, width: 483, height: 16)
        note.autoresizingMask = [.width, .minYMargin]
        addSubview(note)
        let box = NSBox(frame: NSRect(x: 26, y: top - 62, width: 628, height: 36))
        box.boxType = .custom
        box.cornerRadius = 14
        box.borderColor = .separatorColor
        box.fillColor = AppStyle.surface
        box.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        box.autoresizingMask = [.width, .minYMargin]
        addSubview(box)
        for (index, (key, name)) in Self.hardwareItems.enumerated() {
            let check = NSButton(checkboxWithTitle: name, target: self, action: #selector(changeHardware(_:)))
            check.state = key.enabled ? .on : .off
            check.tag = index
            check.frame = NSRect(x: 38 + CGFloat(index) * 76, y: top - 55, width: 74, height: 22)
            check.autoresizingMask = [.minYMargin]
            addSubview(check)
            checks.append(check)
        }
    }
    @objc private func changeHardware(_ sender: NSButton) {
        let key = Self.hardwareItems[sender.tag].0
        key.set(sender.state == .on)
        PanelController.shared.rebuild()
        guard key == .cpu || key == .gpu else { return }
        makeCards()
        timer.interval = interval
        // Start over, so the first value does not cover the time before.
        if stats != nil { stats = SystemStats(); tick() }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        placeCards()
        timer.attach(window)
    }
    private func tick() {
        ticks += 1
        let uptime = SystemStats.uptime()
        if values["开机时间"]?.stringValue != uptime { values["开机时间"]?.stringValue = uptime }
        let parts = Set((cpu == nil ? [] : [.cpu, .temperature]) + (gpu == nil ? [] : [SystemStats.Part.gpu]))
        guard let stats, !parts.isEmpty else { return }
        samples += 1
        stats.sample(parts) { [weak self] now in
            guard let self, self.stats === stats else { return }
            cpu?.showCPU(now.cpu, now.cpuTemperature)
            gpu?.showGPU(now.gpu)
        }
    }
}
