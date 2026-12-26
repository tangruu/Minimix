import Cocoa
import IOKit

let prefs = UserDefaults.standard
enum Setting: String, CaseIterable {
    case clock, date, weekday, seconds, fullDay, battery, charger, cpu, gpu, disk, memory, network, fan, barFan, barTemperature, barCPU, barGPU, barMemory, barNetwork, barPower, barBattery, barDisk, barMouse
    /// Menu bar readouts are off until chosen.
    var isReadout: Bool { rawValue.hasPrefix("bar") }
    var enabled: Bool { prefs.bool(forKey: "display." + rawValue) }
    func set(_ value: Bool) { prefs.set(value, forKey: "display." + rawValue) }
}
for option in Setting.allCases {
    prefs.register(defaults: ["display." + option.rawValue: option != .clock && option != .seconds && option != .fan && !option.isReadout])
}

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
menuFormatter.dateFormat = "M月d日 EEE\tHH:mm"

func timeString(for source: ClockZone, at date: Date) -> String {
    let zone = source.zone
    if formatter.timeZone != zone { formatter.timeZone = zone }
    return formatter.string(from: date)
}

if CommandLine.arguments.contains("--check") {
    print(timeString(for: .main, at: Date()))
    exit(0)
}
// Before anything appears in the menu bar.
if !CommandLine.arguments.contains("--measure") && !SingleInstance.claim(quietly: CommandLine.arguments.contains("--background")) {
    print("Minimix 已在运行")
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

/// When the battery gauge last refreshed, so its full data is only read again after a change.
func batteryUpdateTime() -> Int? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    return IORegistryEntryCreateCFProperty(service, "UpdateTime" as CFString, nil, 0)?.takeRetainedValue() as? Int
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

let inputManager = InputManager()
let appDelegate = AppDelegate()
app.delegate = appDelegate

func chooseClock(_ zone: ClockZone) {
    ClockZone.showsSecond = zone != .system
    refresh()
    appDelegate.controller?.syncClock()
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

/// The clock item. It shows "m." instead when the clock and all readouts are off, so there is always a way in.
func showStatus() {
    BarReadout.shared.show()
    item.button?.image = Setting.clock.enabled ? nil : menuBarIcon()
    item.button?.imagePosition = Setting.clock.enabled ? .noImage : .imageOnly
    item.button?.setAccessibilityHelp(Setting.clock.enabled ? "打开时钟面板" : "打开监控面板")
    let visible = Setting.clock.enabled || !BarReadout.shared.isShown
    setVisible(item, visible)
    NotchStrip.shared.itemsChanged()
}
/// macOS forgets where an item was dragged once it is hidden, so keep the position until it is shown again.
func setVisible(_ item: NSStatusItem, _ visible: Bool) {
    guard item.isVisible != visible, let name = item.autosaveName else { return }
    let system = "NSStatusItem Preferred Position \(name)", own = "MenuBarPosition \(name)"
    if visible {
        if let position = prefs.object(forKey: own) { prefs.set(position, forKey: system); prefs.removeObject(forKey: own) }
    } else if let position = prefs.object(forKey: system) { prefs.set(position, forKey: own) }
    item.isVisible = visible
}
func connectToPanel(_ item: NSStatusItem) {
    item.button?.target = PanelController.shared
    item.button?.action = #selector(PanelController.toggle(_:))
    item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
    item.button?.setAccessibilityHelp("打开监控面板")
}

// Screen sleep and fast user switching can overlap. Resume only when both have ended.
enum MenuBarActivity {
    private static var observers: [NSObjectProtocol] = []
    private static var pauses: Set<Notification.Name> = []
    private static var visibilityObservers: [NSObjectProtocol] = []
    private static var clockWindow: NSWindow?
    private static var readoutWindows: [NSWindow] = []

    // Status items stay installed while macOS slides the menu bar offscreen.
    // The clock and the readouts may also be occluded independently.
    static var clockVisible: Bool {
        pauses.isEmpty && clockWindow?.occlusionState.contains(.visible) == true
    }
    static var readoutsVisible: Bool {
        pauses.isEmpty && readoutWindows.contains { $0.occlusionState.contains(.visible) }
    }
    private static func visibilityChanged() {
        if clockVisible != (clockTimer != nil) { restartClock() }
        if (readoutsVisible && BarReadout.shared.needsSampling) != BarReadout.shared.running { BarReadout.shared.restart() }
    }

    static func update() {
        let center = NSWorkspace.shared.notificationCenter
        let bar = BarReadout.shared
        let clock = Setting.clock.enabled ? item.button?.window : nil
        let windows = bar.isShown ? BarReadout.readouts.compactMap {
            $0.setting.enabled ? bar.items[$0.setting]?.button?.window : nil
        } : []
        if clock !== clockWindow || windows != readoutWindows {
            visibilityObservers.forEach(NotificationCenter.default.removeObserver)
            clockWindow = clock
            readoutWindows = windows
            visibilityObservers = ([clock].compactMap { $0 } + windows).map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                        object: window, queue: .main) { _ in visibilityChanged() }
            }
        }
        guard Setting.clock.enabled || bar.isShown else {
            observers.forEach(center.removeObserver)
            observers.removeAll()
            pauses.removeAll()
            return
        }
        guard observers.isEmpty else { return }
        for (pause, resume) in [(NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
                                (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)] {
            for name in [pause, resume] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    if name == pause { pauses.insert(pause) } else { pauses.remove(pause) }
                    visibilityChanged()
                })
            }
        }
    }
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
    item.button?.title = timeString(for:.main, at:Date())
    appDelegate.controller?.clockSettings?.updatePreview()
}
func scheduleClock() {
    observeClock(Setting.clock.enabled)
    configureFormat()
    if !Setting.clock.enabled { item.button?.title = "" }
    showStatus()
    // Give a newly enabled variable-width item a title before observing its window.
    if Setting.clock.enabled && item.button?.title.isEmpty == true { refresh() }
    MenuBarActivity.update()
    restartClock()
}
private func restartClock() {
    clockTimer?.invalidate()
    clockTimer = nil
    guard Setting.clock.enabled && MenuBarActivity.clockVisible else { return }
    refresh()
    let interval: TimeInterval = Setting.seconds.enabled ? 1 : 60
    let next = (floor(Date().timeIntervalSince1970 / interval) + 1) * interval
    let timer = Timer(fire: Date(timeIntervalSince1970:next), interval:interval, repeats:true) { _ in refresh() }
    timer.tolerance = interval == 60 ? 0.5 : 0.05
    RunLoop.main.add(timer, forMode:.common)
    clockTimer = timer
}
inputManager.configure()
connectToPanel(item)
HotKey.all.forEach { $0.restore() }
DockLock.shared.restore()
NotchStrip.shared.restore()
scheduleClock()
BarReadout.shared.update()
if CommandLine.arguments.contains("--measure") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        guard let window = item.button?.window, let screen = window.screen else { return }
        print("Right gap:", screen.frame.maxX - window.frame.maxX, "width:", window.frame.width)
        fflush(stdout)
    }
}
app.run()
