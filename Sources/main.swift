import Cocoa
import IOKit

enum ClockSource: String, CaseIterable {
    case system
    case beijing

    var title: String {
        switch self {
        case .system:
            let zone = timeZone
            let style: TimeZone.NameStyle = zone.isDaylightSavingTime() ? .daylightSaving : .standard
            let name = zone.localizedName(for: style, locale: .current) ?? zone.identifier
            return "系统时间（\(name)）"
        case .beijing:
            return "北京时间"
        }
    }

    var timeZone: TimeZone {
        switch self {
        case .system: return .current
        case .beijing: return TimeZone(identifier: "Asia/Shanghai")!
        }
    }
}

let prefs = UserDefaults.standard
enum Setting: String, CaseIterable {
    case clock, date, weekday, seconds, fullDay, dual, battery, charger
    var enabled: Bool { prefs.bool(forKey: "display." + rawValue) }
    func set(_ value: Bool) { prefs.set(value, forKey: "display." + rawValue) }
}
for option in Setting.allCases {
    prefs.register(defaults: ["display." + option.rawValue: option != .seconds])
}

let sourceKey = "ClockSource"
var selectedSource = UserDefaults.standard.string(forKey: sourceKey)
    .flatMap(ClockSource.init(rawValue:)) ?? .beijing
let formatter = DateFormatter()
formatter.locale = Locale(identifier: "zh_CN")
func configureFormat() {
    let date = [Setting.date.enabled ? "M月d日" : nil, Setting.weekday.enabled ? "EEE" : nil]
        .compactMap { $0 }.joined(separator: " ")
    formatter.dateFormat = (date.isEmpty ? "" : date + "  ") +
        (Setting.fullDay.enabled ? "HH:mm" : "a h:mm") + (Setting.seconds.enabled ? ":ss" : "")
}
configureFormat()
let menuFormatter = DateFormatter()
menuFormatter.locale = formatter.locale
menuFormatter.dateFormat = "M月d日 EEE  HH:mm"

func timeString(for source: ClockSource, at date: Date) -> String {
    if formatter.timeZone != source.timeZone { formatter.timeZone = source.timeZone }
    return formatter.string(from: date)
}

if CommandLine.arguments.contains("--check") {
    print(timeString(for: selectedSource, at: Date()))
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position Clock": 1])
item.autosaveName = "Clock"

func readBattery() -> [String: Any] {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard service != 0 else { return [:] }
    defer { IOObjectRelease(service) }
    var properties: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service, &properties, nil, 0) == KERN_SUCCESS else { return [:] }
    return properties?.takeRetainedValue() as? [String: Any] ?? [:]
}

func batteryLines(_ data: [String: Any]) -> [String] {
    guard !data.isEmpty else { return ["无法读取电池信息"] }
    let plugged = data["ExternalConnected"] as? Bool
    var status = "状态未知"
    if data["IsCharging"] as? Bool == true { status = "充电中" }
    else if plugged == false { status = "电池供电" }
    else if data["FullyCharged"] as? Bool == true { status = "已充满" }
    else if plugged == true { status = "已接电，未充电" }

    var level = "—"
    if let current = data["CurrentCapacity"] as? Double,
       let max = data["MaxCapacity"] as? Double, max > 0 {
        let percent = min(100, Swift.max(0, current * 100 / max))
        level = String(format: "%.0f%%", percent)
    }
    var lines = ["状态　\(status) · \(level)"]
    let voltage = (data["Voltage"] as? NSNumber).map { $0.doubleValue / 1000 }
    if let current = (data["InstantAmperage"] ?? data["Amperage"]) as? NSNumber {
        let ma = Double(current.int32Value)
        let label = ma < 0 ? "放电" : ma > 0 ? "充电" : "空闲"
        let power = voltage.map { String(format: " · %+.1f W", $0 * ma / 1000) } ?? ""
        lines.append("速率　" + label + String(format: "（%.0f mA）", abs(ma)) + power)
    }
    let volts = voltage.map { String(format: "%.2f V", $0) } ?? "—"
    // Match chargestat's Temperature scale (hundredths of a degree).
    let temp = (data["Temperature"] as? NSNumber).map { String(format: "%.1f °C", $0.doubleValue / 100) } ?? "—"
    lines.append("电池　\(volts) · \(temp)")
    return lines
}

typealias Properties = [String: Any]

func portComponents(_ name: String) -> [Properties] {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(iterator) }
    var result: [Properties] = []
    while true {
        let object = IOIteratorNext(iterator)
        guard object != 0 else { break }
        defer { IOObjectRelease(object) }
        var values: Unmanaged<CFMutableDictionary>?
        if IORegistryEntryCreateCFProperties(object, &values, nil, 0) == KERN_SUCCESS,
           let properties = values?.takeRetainedValue() as? Properties {
            result.append(properties)
        }
    }
    return result
}

func identity(_ device: Properties) -> String? {
    guard let vid = device["Vendor ID"] as? Int, vid > 0,
          let pid = device["Product ID"] as? Int else { return nil }
    // USB-IF VID owners identify the PD endpoint, not necessarily the retail brand.
    let owners = [0x0bda: "Realtek", 0x315c: "ConvenientPower", 0x05ac: "Apple"]
    let id = String(format: "%04X:%04X", vid, pid)
    return owners[vid].map { "\($0) · \(id)" } ?? id
}

func adapterInfo(_ data: Properties) -> [String] {
    guard data["ExternalConnected"] as? Bool == true,
          let devices = data["FedDetails"] as? [Properties] else { return [] }
    let sources = devices.filter { $0["FedExternalConnected"] as? Int == 1 }
    guard sources.count == 1, let source = sources.first,
          let vid = source["FedVendorID"] as? Int, vid > 0,
          let pid = source["FedProductID"] as? Int else { return [] }
    let matches = portComponents("IOPortTransportComponentCCUSBPDSOP").filter {
        $0["Vendor ID"] as? Int == vid && $0["Product ID"] as? Int == pid
    }
    guard matches.count == 1, let partner = matches.first,
          let port = partner["ParentBuiltInPortNumber"] as? Int,
          let id = identity(partner) else { return [] }
    var lines = ["供电端 VID:PID　" + id]
    var connection = "USB-C 接口　\(port)"
    if let revision = partner["Specification Revision"] as? Int {
        connection += " · USB PD \(revision).x"
    }
    lines.append(connection)
    guard let cable = portComponents("IOPortTransportComponentCCUSBPDSOPp").first(where: {
        $0["ParentBuiltInPortNumber"] as? Int == port
    }) else { return lines + ["线材　未读取到电子标记"] }
    let kind = cable["Product Type Description"] as? String
    var specs = [kind == "Passive Cable" ? "无源线" : kind == "Active Cable" ? "有源线" : "电子标记线"]
    if let meta = cable["Metadata"] as? Properties, let vdos = meta["VDOs"] as? [Data],
       vdos.count >= 4, vdos[3].count == 4, kind == "Passive Cable" || kind == "Active Cable" {
        // USB PD Cable VDO 1, bits 6:5 (little endian).
        let current = (vdos[3][0] >> 5) & 3
        if current == 1 || current == 2 { specs.append(current == 2 ? "5 A" : "3 A") }
    }
    lines.append("线材　" + specs.joined(separator: " · "))
    if let id = identity(cable) { lines.append("线材 VID:PID　" + id) }
    return lines
}

func chargerLines(_ data: [String: Any]) -> [String] {
    guard !data.isEmpty else { return ["无法读取充电器信息"] }
    let plugged = data["ExternalConnected"] as? Bool
    var lines: [String] = []
    let telemetry = data["PowerTelemetryData"] as? [String: Any]
    let load = (telemetry?["SystemLoad"] as? NSNumber).map { String(format: "系统 %.1f W", $0.doubleValue / 1000) }
    if plugged == false { return ["Adapter　未连接", load ?? "系统功耗　—"] }
    let adapter = data["AdapterDetails"] as? [String: Any]
    let limit = (adapter?["Watts"] as? Int).map { "\($0) W" } ?? "—"
    var summary = [limit]
    if let name = adapter?["Description"] as? String, !name.isEmpty { summary.append(name) }
    let modes = adapter?["UsbHvcMenu"] as? [[String: Any]] ?? []
    let active = adapter?["UsbHvcHvcIndex"] as? Int
    if let active, let mode = modes.first(where: { $0["Index"] as? Int == active }),
       let v = mode["MaxVoltage"] as? Double, let a = mode["MaxCurrent"] as? Double {
        summary.append(String(format: "%.1f V × %.2f A 已协商", v / 1000, a / 1000))
    } else if !modes.isEmpty {
        summary.append("未确认 PD 档位")
    } else if let v = adapter?["AdapterVoltage"] as? Double, let a = adapter?["Current"] as? Double {
        summary.append(String(format: "%.1f V × %.2f A 额定", v / 1000, a / 1000))
    }
    lines.append("Adapter　" + summary.joined(separator: " · "))
    let profiles = modes.compactMap { mode -> String? in
        guard let mv = mode["MaxVoltage"] as? Double, mv > 0,
              let ma = mode["MaxCurrent"] as? Double, ma > 0 else { return nil }
        let title = String(format: "%gV %gA", mv / 1000, ma / 1000)
        if let active, active == mode["Index"] as? Int { return "[" + title + "]" }
        return title
    }
    if !profiles.isEmpty { lines.append("PDOs　" + profiles.joined(separator: " · ")) }
    let mv = telemetry?["SystemVoltageIn"] as? Double
    let ma = telemetry?["SystemCurrentIn"] as? Double
    var input = telemetry?["SystemPowerIn"] as? Double
    if input == nil, let mv, let ma { input = mv * ma / 1000 }
    var actual = input.map { String(format: "%.1f W", $0 / 1000) } ?? "—"
    if let mv, let ma {
        actual += String(format: "（%.2f A @ %.1f V）", ma / 1000, mv / 1000)
    }
    if let input, let loss = telemetry?["AdapterEfficiencyLoss"] as? NSNumber {
        actual += String(format: " · 插座约 %.1f W", (input + Double(loss.int64Value)) / 1000)
    }
    lines.append("当前输入　" + actual)
    let battery = (telemetry?["BatteryPower"] as? NSNumber).map {
        String(format: "电池 %+.1f W", Double($0.int64Value) / 1000)
    }
    let flow = [load, battery].compactMap { $0 }
    if !flow.isEmpty { lines.append("功率分配　→ " + flow.joined(separator: " · ")) }
    return lines
}

final class ClockMenuTarget: NSObject, NSMenuDelegate {
    let chargerItems = (0..<4).map { _ in NSMenuItem(title: "", action: nil, keyEquivalent: "") }
    let batteryItems = (0..<3).map { _ in NSMenuItem(title: "", action: nil, keyEquivalent: "") }

    func menuWillOpen(_ menu: NSMenu) {
        updateClockRows()
        if Setting.battery.enabled || Setting.charger.enabled { updatePower(readBattery()) }
    }

    func updatePower(_ data: [String: Any]) {
        if Setting.battery.enabled { update(batteryItems, batteryLines(data)) }
        guard Setting.charger.enabled else { return }
        let adapter = chargerItems[0]
        adapter.submenu = nil
        update(chargerItems, chargerLines(data))
        let details = adapterInfo(data)
        if !details.isEmpty {
            let menu = NSMenu()
            for detail in details { menu.addItem(withTitle: detail, action: nil, keyEquivalent: "") }
            adapter.submenu = menu
        }
    }

    private func update(_ items: [NSMenuItem], _ lines: [String]) {
        for (index, row) in items.enumerated() {
            row.isHidden = index >= lines.count
            row.view = nil
            guard !row.isHidden else { continue }
            let text = lines[index]
            row.title = text
            if text.hasPrefix("PDOs"), let active = text.range(of: #"\[[^\]]+\]"#, options: .regularExpression) {
                let title = NSMutableAttributedString(string: text, attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: NSFont.menuFont(ofSize: 0)
                ])
                title.addAttributes([
                    .foregroundColor: NSColor.labelColor
                ], range: NSRange(active, in: text))
                // AppKit dims disabled menu titles, including attributed strings.
                let label = NSTextField(labelWithAttributedString: title)
                label.sizeToFit()
                let frame = NSRect(x: 0, y: 0, width: label.frame.width + 40, height: 24)
                let container = NSView(frame: frame)
                label.setFrameOrigin(NSPoint(x: 24, y: floor((frame.height - label.frame.height) / 2)))
                container.addSubview(label)
                row.view = container
            }
        }

    }

    @objc func selectSource(_ sender: NSMenuItem) {
        guard let source = sender.representedObject as? ClockSource else { return }
        chooseClock(source)
    }
}

let target = ClockMenuTarget()
let menu = NSMenu()
menu.delegate = target
let inputManager = InputManager()
let appDelegate = AppDelegate()
app.delegate = appDelegate
let settings = NSMenuItem(title: "设置…", action: #selector(AppDelegate.showSettings), keyEquivalent: ",")
settings.target = appDelegate
let quit = NSMenuItem(title: "退出 Minimix", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
let clockRows = ClockSource.allCases.map { source in
    let row = NSMenuItem(title: source.title, action: #selector(ClockMenuTarget.selectSource(_:)), keyEquivalent: "")
    row.target = target
    row.representedObject = source
    return row
}
func rebuildMenu() {
    menu.removeAllItems()
    if Setting.dual.enabled {
        clockRows.forEach { menu.addItem($0) }
        menu.addItem(.separator())
    }
    if Setting.battery.enabled {
        menu.addItem(.sectionHeader(title: "电池状态"))
        target.batteryItems.forEach { menu.addItem($0) }
        menu.addItem(.separator())
    }
    if Setting.charger.enabled {
        menu.addItem(.sectionHeader(title: "充电器与功耗"))
        target.chargerItems.forEach { menu.addItem($0) }
        menu.addItem(.separator())
    } else {
        target.chargerItems.forEach { $0.submenu = nil; $0.view = nil }
    }
    menu.addItem(settings)
    menu.addItem(quit)
}

func chooseClock(_ source: ClockSource) {
    selectedSource = source
    prefs.set(source.rawValue, forKey: sourceKey)
    refresh()
    appDelegate.controller?.syncClock()
}

func updateClockRows() {
    guard Setting.dual.enabled else { return }
    let now = Date()
    for (source,row) in zip(ClockSource.allCases,clockRows) {
        menuFormatter.timeZone = source.timeZone
        row.title = source.title + "　" + menuFormatter.string(from: now)
        row.state = source == selectedSource ? .on : .off
    }
}

// The app icon's "m" and dot, with a wider gap so the dot survives at menu bar size.
func menuBarIcon() -> NSImage {
    let icon = NSImage(size:NSSize(width:20,height:16), flipped:false) { _ in
        let line = NSBezierPath()
        line.lineWidth = 2.2
        line.lineCapStyle = .round
        line.lineJoinStyle = .round
        line.move(to:NSPoint(x:2.5,y:3.1))
        line.line(to:NSPoint(x:2.5,y:8.6))
        line.appendArc(withCenter:NSPoint(x:6.25,y:8.6),radius:3.75,startAngle:180,endAngle:0,clockwise:true)
        line.line(to:NSPoint(x:10,y:3.1))
        line.move(to:NSPoint(x:10,y:8.6))
        line.appendArc(withCenter:NSPoint(x:13.75,y:8.6),radius:3.75,startAngle:180,endAngle:0,clockwise:true)
        line.line(to:NSPoint(x:17.5,y:7.3))
        NSColor.black.setStroke()
        line.stroke()
        NSColor.black.setFill()
        NSBezierPath(ovalIn:NSRect(x:16.2,y:1.8,width:2.6,height:2.6)).fill()
        return true
    }
    icon.isTemplate = true
    icon.accessibilityDescription = "Minimix"
    return icon
}

var clockTimer: Timer?
private var clockObservers: [(NotificationCenter, NSObjectProtocol)] = []
private func observeClock(_ enabled: Bool) {
    if !enabled {
        for (center,token) in clockObservers { center.removeObserver(token) }
        clockObservers.removeAll()
        return
    }
    guard clockObservers.isEmpty else { return }
    let events: [(NotificationCenter,Notification.Name)] = [
        (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
        (.default,.NSSystemClockDidChange), (.default,.NSSystemTimeZoneDidChange)
    ]
    for (center,name) in events {
        let token = center.addObserver(forName:name,object:nil,queue:.main) { _ in
            scheduleClock()
            appDelegate.controller?.syncClock()
        }
        clockObservers.append((center,token))
    }
}
func refresh() {
    guard Setting.clock.enabled else { return }
    item.button?.title = timeString(for:selectedSource, at:Date())
    appDelegate.controller?.general?.updatePreview()
}
func scheduleClock() {
    clockTimer?.invalidate()
    clockTimer = nil
    configureFormat()
    observeClock(Setting.clock.enabled)
    guard Setting.clock.enabled else {
        item.button?.title = ""
        item.button?.image = menuBarIcon()
        return
    }
    item.button?.image = nil
    refresh()
    let interval: TimeInterval = Setting.seconds.enabled ? 1 : 60
    let next = (floor(Date().timeIntervalSince1970 / interval) + 1) * interval
    let timer = Timer(fire: Date(timeIntervalSince1970:next), interval:interval, repeats:true) { _ in refresh() }
    timer.tolerance = interval == 60 ? 0.5 : 0.05
    RunLoop.main.add(timer, forMode:.common)
    clockTimer = timer
}
inputManager.configure()
rebuildMenu()
item.menu = menu
scheduleClock()
if CommandLine.arguments.contains("--measure") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        guard let window = item.button?.window, let screen = window.screen else { return }
        print("Right gap:", screen.frame.maxX - window.frame.maxX, "width:", window.frame.width)
        fflush(stdout)
    }
}
app.run()
