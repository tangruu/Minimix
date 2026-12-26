import Cocoa
import IOKit.pwr_mgt

/// The round buttons in the menu bar panel. Everything here acts on click. Only 保持亮屏, 锁定Dock and 隐藏刘海 keep
/// working after the panel closes, and only while they are switched on.
enum QuickAction: String, CaseIterable {
    case dark, awake, saver, cleanScreen, cleanKeys, hideDesktop, hideDock, hideNotch, hideMenuBar, lockDock

    var title: String {
        switch self {
        case .dark: return "深色模式"
        case .awake: return "保持亮屏"
        case .saver: return "进入屏保"
        case .cleanScreen: return "清洁屏幕"
        case .cleanKeys: return "清洁键盘"
        case .hideDesktop: return "隐藏桌面文件"
        case .hideDock: return "隐藏程序坞"
        case .hideNotch: return "隐藏刘海"
        case .hideMenuBar: return "自动隐藏菜单栏"
        case .lockDock: return "锁定Dock"
        }
    }
    var symbol: String {
        switch self {
        case .dark: return "circle.lefthalf.filled"
        case .awake: return "lock.open.display"
        case .saver: return "play.display"
        case .cleanScreen: return "sparkles.tv.fill"
        case .cleanKeys: return "keyboard"
        case .hideDesktop: return "eye.fill"
        case .hideDock: return "dock.rectangle"
        case .hideNotch: return "macbook"
        case .hideMenuBar: return "menubar.rectangle"
        case .lockDock: return "lock.display"
        }
    }
    var detail: String {
        switch self {
        case .dark: return "切换系统的深色和浅色外观"
        case .awake: return "防止屏幕因闲置而关闭，退出 Minimix 后失效"
        case .saver: return "立即启动屏幕保护程序"
        case .cleanScreen: return "屏幕全黑，方便擦拭，点击或按任意键退出"
        case .cleanKeys: return "暂停键盘输入 60 秒，可随时用鼠标结束"
        case .hideDesktop: return "隐藏或显示桌面上的文件，不会移动或删除"
        case .hideDock: return "自动隐藏或一直显示程序坞"
        case .hideNotch: return "将菜单栏背景变黑，让刘海融入其中"
        case .hideMenuBar: return "自动隐藏或一直显示菜单栏"
        case .lockDock: return "使用多台显示器时，防止程序坞跳到其他屏幕"
        }
    }
    /// Actions without a state just run.
    var isOn: Bool {
        switch self {
        case .dark: return SystemSwitch.dark
        case .awake: return KeepAwake.shared.isOn
        case .hideDesktop: return SystemSwitch.desktopHidden
        case .hideDock: return SystemSwitch.dockHidden
        case .hideNotch: return NotchStrip.shared.isOn
        case .hideMenuBar: return SystemSwitch.menuBarHidden
        case .lockDock: return DockLock.shared.isOn
        case .saver, .cleanScreen, .cleanKeys: return false
        }
    }
    var hasState: Bool { ![.saver, .cleanScreen, .cleanKeys].contains(self) }
    /// Why the action cannot run right now.
    var problem: String? {
        switch self {
        case .dark: return SystemSwitch.canSetDark ? nil : "这个系统版本不支持"
        case .hideDock: return SystemSwitch.canHideDock ? nil : "这个系统版本不支持"
        case .hideMenuBar: return SystemSwitch.canHideMenuBar ? nil : "这个系统版本不支持"
        case .hideNotch: return NotchStrip.shared.requested || NotchStrip.shared.available ? nil : "当前没有使用带刘海的内建屏幕"
        case .lockDock: return isOn || NSScreen.screens.count > 1 ? nil : "只有一台显示器时不需要"
        default: return nil
        }
    }
    /// The panel closes first for actions that take over the screen or open another window.
    var closesPanel: Bool { [.saver, .cleanScreen, .cleanKeys].contains(self) }

    func run() {
        let on = !isOn
        switch self {
        case .dark: SystemSwitch.setDark(on)
        case .awake: KeepAwake.shared.set(on)
        case .saver: NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
        case .cleanScreen: CleaningMode.start(keyboard: false)
        case .cleanKeys: CleaningMode.start(keyboard: true)
        case .hideDesktop: SystemSwitch.setDesktopHidden(on)
        case .hideDock: SystemSwitch.setDockHidden(on)
        case .hideNotch: NotchStrip.shared.toggle()
        case .hideMenuBar: SystemSwitch.setMenuBarHidden(on)
        case .lockDock: DockLock.shared.set(on)
        }
    }

    // The order chosen on the 功能管理 page. Actions added later go to the end.
    static var ordered: [QuickAction] {
        let saved = (prefs.stringArray(forKey: "PanelActionOrder") ?? []).compactMap(QuickAction.init)
        return saved + allCases.filter { !saved.contains($0) }
    }
    static func setOrder(_ order: [QuickAction]?) { prefs.set(order?.map(\.rawValue), forKey: "PanelActionOrder") }
    /// Actions worth switching from the keyboard.
    var canHaveHotKey: Bool { self == .awake || self == .lockDock }

    // Stored as the hidden ones, so actions added later appear by default.
    private static let key = "PanelHiddenActions"
    static var hidden: Set<String> { Set(prefs.stringArray(forKey: key) ?? []) }
    var shown: Bool { !Self.hidden.contains(rawValue) }
    func setShown(_ value: Bool) {
        var hidden = Self.hidden
        if value { hidden.remove(rawValue) } else { hidden.insert(rawValue) }
        prefs.set(hidden.sorted(), forKey: Self.key)
    }
}

/// The row of applications in the panel, stored as paths.
enum QuickApps {
    private static let key = "PanelApps"
    static let limit = 8
    static let standard = ["/System/Applications/System Settings.app", "/System/Applications/Utilities/Disk Utility.app",
                           "/System/Applications/Utilities/System Information.app", "/System/Applications/Utilities/Screenshot.app",
                           "/System/Applications/Utilities/Activity Monitor.app"]
    static var paths: [String] {
        get { prefs.stringArray(forKey: key) ?? standard }
        set { prefs.set(newValue, forKey: key) }
    }
    static func name(_ path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

/// System settings that have no public switch. Each symbol is looked up at run time and the button is disabled if it is gone.
enum SystemSwitch {
    private typealias GetFlag = @convention(c) () -> Bool
    private typealias SetFlag = @convention(c) (Bool) -> Void
    private typealias Connection = @convention(c) () -> Int32
    private typealias SetMenuBar = @convention(c) (Int32, Bool) -> Int32
    private typealias GetMenuBar = @convention(c) (Int32, UnsafeMutablePointer<Bool>) -> Int32
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let services = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
    private static func load<T>(_ library: UnsafeMutableRawPointer?, _ name: String, _ type: T.Type) -> T? {
        library.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: type) }
    }
    private static let getDark = load(skyLight, "SLSGetAppearanceThemeLegacy", GetFlag.self)
    private static let applyDark = load(skyLight, "SLSSetAppearanceThemeLegacy", SetFlag.self)
    private static let getDock = load(services, "CoreDockGetAutoHideEnabled", GetFlag.self)
    private static let applyDock = load(services, "CoreDockSetAutoHideEnabled", SetFlag.self)
    private static let connection = load(skyLight, "SLSMainConnectionID", Connection.self)
    private static let getMenuBar = load(skyLight, "SLSGetMenuBarAutohideEnabled", GetMenuBar.self)
    private static let applyMenuBar = load(skyLight, "SLSSetMenuBarAutohideEnabled", SetMenuBar.self)

    static var canSetDark: Bool { getDark != nil && applyDark != nil }
    static var dark: Bool { getDark?() ?? false }
    static func setDark(_ on: Bool) { applyDark?(on) }

    static var canHideDock: Bool { getDock != nil && applyDock != nil }
    static var dockHidden: Bool { getDock?() ?? false }
    static func setDockHidden(_ on: Bool) { applyDock?(on) }

    static var canHideMenuBar: Bool { connection != nil && getMenuBar != nil && applyMenuBar != nil }
    static var menuBarHidden: Bool {
        guard let connection, let getMenuBar else { return false }
        var on = false
        _ = getMenuBar(connection(), &on)
        return on
    }
    static func setMenuBarHidden(_ on: Bool) {
        guard let connection, let applyMenuBar else { return }
        _ = applyMenuBar(connection(), on)
        // Also store it, so the choice survives a restart like the one in System Settings.
        CFPreferencesSetValue("_HIHideMenuBar" as CFString, on as CFBoolean, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        DistributedNotificationCenter.default().postNotificationName(.init("AppleInterfaceMenuBarHidingChangedNotification"), object: nil, userInfo: nil, deliverImmediately: true)
    }

    private static let windows = "com.apple.WindowManager" as CFString, icons = "StandardHideDesktopIcons" as CFString
    static var desktopHidden: Bool {
        CFPreferencesAppSynchronize(windows)
        return CFPreferencesCopyAppValue(icons, windows) as? Bool ?? false
    }
    static func setDesktopHidden(_ on: Bool) {
        CFPreferencesSetAppValue(icons, on as CFBoolean, windows)
        CFPreferencesAppSynchronize(windows)
    }
}

final class KeepAwake {
    static let shared = KeepAwake()
    private var assertion: IOPMAssertionID?
    var isOn: Bool { assertion != nil }
    func set(_ on: Bool) {
        if let assertion { IOPMAssertionRelease(assertion) }
        assertion = nil
        guard on else { return }
        var id = IOPMAssertionID(0)
        if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                       "Minimix 保持亮屏" as CFString, &id) == kIOReturnSuccess { assertion = id }
    }
}

/// Blackens the whole row beside the camera on the built-in display, so the notch blends in. The strip lies under the menu bar,
/// lets every click through and never touches the desktop picture. It disappears when Minimix quits. Nothing polls.
final class NotchStrip: NSObject {
    static let shared = NotchStrip()
    /// Replaced by tests on Macs whose built-in display is closed.
    var find: () -> NSScreen? = { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } }
    private static let key = "HideNotch"

    private final class Strip: NSWindow {
        // AppKit would otherwise push the window below the menu bar.
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    }
    private(set) var strip: NSWindow?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var pending: DispatchWorkItem?
    private var watched: [NSKeyValueObservation] = []
    private(set) var requested = false
    var isOn: Bool {
        guard requested, let screen = find(), let strip, strip.isVisible, strip.isOnActiveSpace else { return false }
        return strip.screen == screen && strip.frame == area(on: screen) && !hasDarkText
    }
    var available: Bool { find() != nil }
    static let changed = Notification.Name("MinimixNotchStripChanged")

    func restore() { if prefs.bool(forKey: Self.key) { set(true) } }
    func set(_ on: Bool) {
        if prefs.bool(forKey: Self.key) != on { prefs.set(on, forKey: Self.key) }
        requested = on
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        pending?.cancel()
        pending = nil
        watched = []
        guard on else { update(); return }
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, name) in [(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification),
                               (workspace, NSWorkspace.activeSpaceDidChangeNotification),
                               (workspace, NSWorkspace.screensDidWakeNotification),
                               (workspace, NSWorkspace.sessionDidBecomeActiveNotification)] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.watch()
                self?.itemsChanged()
            }
            observers.append((center, token))
        }
        watch()
        itemsChanged()
    }
    // Rebind after macOS finishes replacing the status windows.
    func itemsChanged() {
        guard requested else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.watch() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
    func watch() {
        guard requested else { return }
        watched = bars.map { $0.observe(\.effectiveAppearance) { [weak self] _, _ in DispatchQueue.main.async { self?.update() } } }
        update()
    }
    private var bars: [NSWindow] { NSApp.windows.filter { $0.className == "NSStatusBarWindow" } }
    /// Dark text would be unreadable on black.
    var hasDarkText: Bool {
        guard let screen = find() else { return false }
        let bar = bars.first { $0.screen == screen }
        return !(bar?.effectiveAppearance ?? item.button?.effectiveAppearance ?? NSApp.effectiveAppearance).isDark
    }
    private func area(on screen: NSScreen) -> NSRect {
        let height = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        return NSRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height)
    }
    private func update() {
        defer { NotificationCenter.default.post(name: Self.changed, object: self) }
        guard requested, let screen = find(), !hasDarkText else {
            strip?.close()
            strip = nil
            return
        }
        let area = area(on: screen)
        if strip == nil {
            let window = Strip(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.canHide = false
            window.backgroundColor = .black
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.level = .init(Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.setAccessibilityElement(false)
            strip = window
        }
        if strip?.frame != area { strip?.setFrame(area, display: true) }
        strip?.orderFrontRegardless()
    }
    func toggle() {
        set(!requested)
        guard requested, hasDarkText else { return }
        let alert = NSAlert()
        alert.messageText = "当前墙纸下暂不显示黑色背景"
        alert.informativeText = "这张墙纸让菜单栏使用深色文字，放在黑底上会看不清。换成较深的墙纸后，黑色背景会自动出现。"
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

/// The Dock moves when the pointer pushes against the bottom of another display. This keeps the pointer just above that edge.
/// It watches pointer movement only while switched on and while there is such an edge, and needs no permission.
final class DockLock {
    static let shared = DockLock()
    private var monitors: [Any] = []
    private var observer: NSObjectProtocol?
    private var home: NSRect?
    /// Worked out once for each display arrangement, so a movement only has to be compared with a few rectangles.
    private var edges: [NSRect] = [], top: CGFloat = 0
    private(set) var isOn = false
    var watching: Bool { !monitors.isEmpty }
    func set(_ on: Bool) {
        prefs.set(on, forKey: "LockDock")
        isOn = on
        home = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = on ? NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.arrange() } : nil
        arrange()
    }
    private func arrange() {
        let screens = NSScreen.screens
        // The Dock's display has space reserved at the bottom. Fall back to the main display when it is hidden.
        if !screens.contains(where: { $0.frame == home }) { home = (screens.first { $0.visibleFrame.minY > $0.frame.minY + 5 } ?? screens.first)?.frame }
        top = screens.first?.frame.maxY ?? 0
        edges = isOn ? home.map { Self.edges(home: $0, screens: screens.map(\.frame)) } ?? [] : []
        guard watching == edges.isEmpty else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard !edges.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in self?.check() }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] in self?.check(); return $0 }) { monitors.append(monitor) }
    }
    func restore() { if prefs.bool(forKey: "LockDock") { set(true) } }
    private func check() {
        let point = NSEvent.mouseLocation
        guard let edge = edges.first(where: { $0.contains(point) }) else { return }
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: top - edge.minY - 4))
        // Without this the pointer freezes briefly after each move.
        CGAssociateMouseAndMouseCursorPosition(1)
    }
    /// The lowest three points of every display without the Dock. Parts that lead to another display below stay open.
    static func edges(home: NSRect, screens: [NSRect]) -> [NSRect] {
        screens.filter { $0 != home }.flatMap { screen in
            var free = [screen.minX..<screen.maxX]
            for below in screens where below != screen && abs(below.maxY - screen.minY) < 2 {
                free = free.flatMap { part in [part.lowerBound..<max(part.lowerBound, min(part.upperBound, below.minX)), min(part.upperBound, max(part.lowerBound, below.maxX))..<part.upperBound] }
            }
            return free.filter { !$0.isEmpty }.map { NSRect(x: $0.lowerBound, y: screen.minY, width: $0.upperBound - $0.lowerBound, height: 3) }
        }
    }
}
