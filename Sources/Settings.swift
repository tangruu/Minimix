import Cocoa
import Carbon
import ServiceManagement

enum AppStyle {
    static func apply() {
        switch prefs.integer(forKey:"HubAppearance") {
        case 1: NSApp.appearance = NSAppearance(named:.aqua)
        case 2: NSApp.appearance = NSAppearance(named:.darkAqua)
        default: NSApp.appearance = nil
        }
    }
    static let canvas = NSColor(name:nil) { appearance in
        let dark = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        return NSColor.windowBackgroundColor.blended(withFraction: dark ? 0.09 : 0.12, of:.systemGray)?
            .blended(withFraction:dark ? 0.018 : 0.022,of:.systemTeal) ?? .windowBackgroundColor
    }
    /// Cards on the translucent menu background, a little more solid than `surface`.
    static let card = NSColor(name:nil) { appearance in
        let dark = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        return (dark ? NSColor.systemGray : NSColor.controlBackgroundColor).withAlphaComponent(dark ? 0.24 : 0.55)
    }
    /// Percent of color over the blurred main window background, from 0 (most see-through) to 100 (solid).
    static var windowOpacity: Int {
        get { min(100,max(0,prefs.object(forKey:"WindowOpacity") as? Int ?? 40)) }
        set { if newValue != windowOpacity { prefs.set(newValue,forKey:"WindowOpacity") } }
    }
    /// Added on top in the sidebar.
    static let sidebarTint: CGFloat = 0.22
    static let sidebar = NSColor(name:nil) { $0.isDark ? NSColor(white:0.32,alpha:1) : NSColor(white:0.99,alpha:1) }
    static let surface = NSColor(name:nil) { appearance in
        let dark = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        return (dark ? NSColor.systemGray : NSColor.controlBackgroundColor).withAlphaComponent(dark ? 0.16 : 0.38)
    }
}

/// WindowServer blurs the pixels behind the window before AppKit draws its contents.
/// The private entry points are optional. Fall back to a full-strength AppKit material.
enum WindowBlur {
    private typealias Connection = @convention(c) () -> Int32
    private typealias SetRadius = @convention(c) (Int32, Int32, Int32) -> Int32
    private static let connection: Connection? = symbol("CGSMainConnectionID", "SLSMainConnectionID")
    private static let setRadius: SetRadius? = symbol("CGSSetWindowBackgroundBlurRadius", "SLSSetWindowBackgroundBlurRadius")

    private static func symbol<T>(_ names: String...) -> T? {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        for name in names {
            if let address = dlsym(handle, name) { return unsafeBitCast(address, to: T.self) }
        }
        return nil
    }

    static func set(_ radius: Int32, on window: NSWindow) -> Bool {
        guard let connection, let setRadius, let number = Int32(exactly: window.windowNumber), number > 0 else { return false }
        return setRadius(connection(), number, radius) == 0
    }
}

/// This view sits below all controls. The slider only changes the tint over the blur.
private final class WindowBackdrop: NSView {
    private let material = NSVisualEffectView()
    private let tint = NSView()
    private let sidebar = NSView()
    private var observer: NSObjectProtocol?
    private var usingWindowBlur = false
    private var wantsBlur = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        material.material = .fullScreenUI
        material.blendingMode = .behindWindow
        material.state = .active
        material.isHidden = true
        for view in [material, tint, sidebar] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        tint.wantsLayer = true
        sidebar.wantsLayer = true
        sidebar.frame.size.width = 190
        sidebar.autoresizingMask = [.height]
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow {
            if usingWindowBlur, let window { _ = WindowBlur.set(0, on: window) }
            usingWindowBlur = false
            wantsBlur = false
            if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
            observer = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateOpacity()
            appDelegate.controller?.general?.syncOpacity()
        }
        updateOpacity()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateOpacity()
    }

    func updateOpacity() {
        guard let window else { return }
        let workspace = NSWorkspace.shared
        let solid = workspace.accessibilityDisplayShouldReduceTransparency
        let opacity = solid ? 1 : CGFloat(AppStyle.windowOpacity) / 100
        // Only enter or leave blur mode at the opaque endpoint, never vary the
        // radius or fade the effect while dragging through translucent values.
        if wantsBlur != (opacity < 1) {
            wantsBlur = opacity < 1
            if wantsBlur {
                usingWindowBlur = WindowBlur.set(48, on: window)
            } else if usingWindowBlur {
                _ = WindowBlur.set(0, on: window)
                usingWindowBlur = false
            }
            material.isHidden = !wantsBlur || usingWindowBlur
        }

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.isDark
            // The untinted blur needs a contrast floor. AppKit's fallback supplies its own.
            // Lighten the tint at the low end, preserving the default 40% and higher settings.
            let relief = 0.08 * max(0, 1 - opacity / 0.4)
            let minimum: CGFloat = usingWindowBlur ? (dark ? 0.48 : 0.42) - relief : (dark ? 0.2 : 0)
            let floor = workspace.accessibilityDisplayShouldIncreaseContrast ? max(minimum, 0.8) : minimum
            let alpha = floor + (1 - floor) * opacity
            tint.layer?.backgroundColor = AppStyle.canvas.withAlphaComponent(alpha).cgColor
            let side = AppStyle.sidebarTint * (dark ? 0.75 : 1) * (0.5 + 0.5 * min(1, opacity / 0.4))
            sidebar.layer?.backgroundColor = AppStyle.sidebar.withAlphaComponent(solid ? 1 : side).cgColor
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: MainWindowController?
    var about: AboutWindow?

    func applicationWillTerminate(_ notification: Notification) { SingleInstance.release() }
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !CommandLine.arguments.contains("--background") && !CommandLine.arguments.contains("--measure") else { return }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let login = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        if !login {
            showSettings()
            if CommandLine.arguments.contains("--window-switcher") {
                controller?.select(.switcher)
            }
        }
    }
    private func installCommands() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let commands = NSMenu()
        appItem.submenu = commands
        commands.addItem(withTitle:"关于 Minimix",action:#selector(showAbout),keyEquivalent:"").target = self
        commands.addItem(.separator())
        commands.addItem(withTitle:"设置…",action:#selector(showSettings),keyEquivalent:",").target = self
        commands.addItem(.separator())
        commands.addItem(withTitle:"隐藏 Minimix",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        commands.addItem(.separator())
        commands.addItem(withTitle:"退出 Minimix",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit = NSMenuItem(title:"编辑",action:nil,keyEquivalent:"")
        main.addItem(edit)
        let edits = NSMenu(title:"编辑")
        edit.submenu = edits
        for (name,action,key) in [("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edits.addItem(withTitle:name, action:NSSelectorFromString(action), keyEquivalent:key)
        }
        let windowItem = NSMenuItem(title:"窗口", action:nil, keyEquivalent:"")
        main.addItem(windowItem)
        let windows = NSMenu(title:"窗口")
        windowItem.submenu = windows
        windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        windows.addItem(withTitle:"缩放",action:#selector(NSWindow.performZoom(_:)),keyEquivalent:"")
        windows.addItem(withTitle:"关闭窗口",action:#selector(closeKeyWindow),keyEquivalent:"w").target = self
        NSApp.mainMenu = main
    }
    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows flag:Bool) -> Bool {
        showSettings()
        return true
    }
    @objc func showAbout() {
        if about == nil { about = AboutWindow() }
        about?.makeKeyAndOrderFront(nil)
    }
    @objc func closeKeyWindow() {
        (NSApp.keyWindow ?? controller?.window)?.performClose(nil)
    }
    @objc func showSettings() {
        // Keep login launches silent, but give an open window a Dock tile and ⌘Tab entry.
        AppStyle.apply()
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if controller == nil {
            if NSApp.mainMenu == nil { installCommands() }
            controller = MainWindowController()
        }
        NSApp.activate(ignoringOtherApps:true)
        controller?.window?.deminiaturize(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
        if let window = controller?.window { PermissionGuide.presentIfNeeded(on: window) }
    }
}

private final class SidebarRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        (isEmphasized ? NSColor.selectedContentBackgroundColor : NSColor.labelColor.withAlphaComponent(0.15)).setFill()
        NSBezierPath(roundedRect:bounds.insetBy(dx:4,dy:1),xRadius:7,yRadius:7).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { isSelected && isEmphasized ? .emphasized : .normal }
    override var isEmphasized: Bool { didSet { needsDisplay = true } }
}

/// The icon is one drawn image. AppKit restyles a cell's own image and text views when the window loses focus, which used to
/// wash the selected icon out, so neither is registered with the cell.
private final class SidebarCell: NSTableCellView {
    private let name: NSTextField
    init(_ title: String, _ symbol: String, _ color: NSColor) {
        name = NSTextField(labelWithString:title)
        super.init(frame:NSRect(x:0,y:0,width:162,height:34))
        let icon = NSImageView(frame:NSRect(x:6,y:8,width:22,height:22))
        icon.image = NSImage(size:NSSize(width:22,height:22),flipped:false) { area in
            let tile = NSBezierPath(roundedRect:area.insetBy(dx:0.5,dy:0.5),xRadius:5,yRadius:5)
            color.setFill()
            tile.fill()
            // Keeps a tile apart from a selection in the same color.
            NSColor.white.withAlphaComponent(0.4).setStroke()
            tile.stroke()
            if let glyph = NSImage.symbol(symbol,13,.medium,.white) {
                glyph.draw(in:NSRect(x:(22-glyph.size.width)/2,y:(22-glyph.size.height)/2,width:glyph.size.width,height:glyph.size.height))
            }
            return true
        }
        name.frame = NSRect(x:36,y:9,width:120,height:20)
        addSubview(icon)
        addSubview(name)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { name.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor }
    }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, NSTableViewDelegate, NSTableViewDataSource {
    // AppKit can retain a closed window during transitions. Never retain a
    // hidden window ourselves or allocate a second frame while it is available.
    private static weak var spareFrame: NSWindow?
    private static let fullHeight: CGFloat = 690, minHeight: CGFloat = 640
    let sidebar = NSTableView()
    let detail = NSView()
    fileprivate weak var backdrop: WindowBackdrop?
    var editor: InputEditor?
    var general: GeneralView?
    var clockSettings: ClockSettingsView?
    var monitorSettings: MonitorSettingsView?
    var power: PowerView?
    var dashboard: DashboardView?
    var features: FeaturesView?
    var devices: DevicesView?
    enum Page: Int, CaseIterable { case dashboard, general, clock, monitor, input, switcher, power, devices, features }
    let pages = [("仪表盘","gauge.with.dots.needle.50percent"),("通用设置","gearshape"),("双时区时钟","clock"),("性能监控","waveform.path.ecg"),
                 ("自动切换输入法","keyboard"),("多窗口切换","rectangle.on.rectangle"),("电源与功耗","bolt"),("外接设备","cable.connector"),("功能管理","square.grid.2x2")]
    func select(_ page:Page) { sidebar.selectRowIndexes(IndexSet(integer:page.rawValue),byExtendingSelection:false) }
    init() {
        let win = Self.spareFrame ?? NSWindow(contentRect:NSRect(x:0,y:0,width:870,height:604),
                           styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        let reuse = Self.spareFrame != nil
        Self.spareFrame = nil
        win.isReleasedWhenClosed = false
        super.init(window:win)
        win.title = "Minimix"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isOpaque = false
        // Keep AppKit's normal window shape even with the custom translucent backdrop.
        win.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.01)
        win.titlebarSeparatorStyle = .none
        // The background reaches under the title bar, the pages start below it.
        let bar = win.frame.height-win.contentLayoutRect.height, previousSize = win.contentLayoutRect.size
        func fit(_ size:NSSize) { win.setContentSize(NSSize(width:size.width,height:size.height+bar)) }
        win.contentMinSize = NSSize(width:780,height:Self.minHeight+bar)
        let content = NSView(frame:NSRect(x:0,y:0,width:870,height:604+bar))
        win.contentView = content
        content.wantsLayer = true
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        updateWindowCorners()
        fit(NSSize(width:870,height:604))
        win.delegate = self
        let backdrop = WindowBackdrop(frame:content.bounds)
        backdrop.autoresizingMask = [.width,.height]
        content.addSubview(backdrop)
        self.backdrop = backdrop
        let root = NSView(frame:NSRect(x:0,y:0,width:870,height:604))
        root.autoresizingMask = [.width,.height]
        content.addSubview(root)
        let side = NSView(frame:NSRect(x:0,y:0,width:190,height:604))
        side.autoresizingMask = [.height]
        root.addSubview(side)
        let logo = NSImageView(frame:NSRect(x:55,y:502,width:80,height:80))
        logo.image = NSApp.applicationIconImage
        logo.autoresizingMask = [.minYMargin]
        side.addSubview(logo)
        let brand = NSTextField(labelWithString:"Minimix")
        brand.font = .systemFont(ofSize:14,weight:.medium)
        brand.alignment = .center
        brand.frame = NSRect(x:0,y:474,width:190,height:22)
        brand.autoresizingMask = [.minYMargin]
        side.addSubview(brand)
        // Set once in Resources/Info.plist.
        let version = NSTextField(labelWithString:"版本 "+AboutWindow.version)
        version.font = .systemFont(ofSize:11)
        version.textColor = .secondaryLabelColor
        version.alignment = .center
        version.frame = NSRect(x:0,y:457,width:190,height:16)
        version.autoresizingMask = [.minYMargin]
        side.addSubview(version)
        let scroll = NSScrollView(frame:NSRect(x:4,y:16,width:182,height:420))
        scroll.autoresizingMask = [.height]
        scroll.drawsBackground = false
        sidebar.headerView = nil
        sidebar.style = .sourceList
        sidebar.backgroundColor = .clear
        sidebar.rowHeight = 38
        sidebar.allowsEmptySelection = false
        sidebar.setAccessibilityLabel("设置分类")
        let column = NSTableColumn(identifier:.init("page"))
        column.width = 148
        sidebar.addTableColumn(column)
        scroll.documentView = sidebar
        side.addSubview(scroll)
        let line = NSBox(frame:NSRect(x:189,y:0,width:1,height:content.bounds.height))
        line.boxType = .separator
        line.autoresizingMask = [.height]
        content.addSubview(line)
        detail.frame = NSRect(x:190,y:0,width:680,height:604)
        detail.autoresizingMask = [.width,.height]
        root.addSubview(detail)
        sidebar.delegate = self
        sidebar.dataSource = self
        sidebar.reloadData()
        sidebar.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
        if dashboard == nil { display(.dashboard) }
        if reuse { fit(previousSize) } else {
            // Tall enough for the whole power page, unless the screen is smaller.
            let room = ((win.screen ?? .main)?.visibleFrame ?? win.frame).height-bar
            fit(NSSize(width:870,height:max(Self.minHeight,min(Self.fullHeight,room))))
            win.center()
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SidebarRow() }
    func numberOfRows(in tableView:NSTableView) -> Int { pages.count }
    func tableView(_ tableView:NSTableView, viewFor column:NSTableColumn?, row:Int) -> NSView? {
        SidebarCell(pages[row].0,pages[row].1,[NSColor.systemIndigo,.systemGray,.systemBlue,.systemPurple,.systemTeal,.systemCyan,.systemGreen,.systemPink,.systemOrange][row])
    }
    func tableViewSelectionDidChange(_ notification:Notification) {
        if let page = Page(rawValue:sidebar.selectedRow) { display(page) }
    }
    func display(_ page:Page) {
        detail.subviews.forEach { $0.removeFromSuperview() }
        (general, clockSettings, monitorSettings, editor, power, dashboard, features, devices) = (nil, nil, nil, nil, nil, nil, nil, nil)
        let view: NSView
        switch page {
        case .dashboard:
            let pane = DashboardView()
            dashboard = pane
            view = pane
        case .clock:
            let pane = ClockSettingsView()
            clockSettings = pane
            view = pane
        case .monitor:
            let pane = MonitorSettingsView()
            monitorSettings = pane
            view = pane
        case .general:
            let pane = GeneralView()
            general = pane
            view = pane
        case .switcher:
            view = WindowSwitcherSettings()
        case .power:
            let pane = PowerView()
            power = pane
            view = pane
        case .devices:
            let pane = DevicesView()
            devices = pane
            view = pane
        case .features:
            let pane = FeaturesView()
            features = pane
            view = pane
        case .input:
            let pane = InputEditor(inputManager)
            editor = pane
            view = pane.view
        }
        view.autoresizingMask = [.width,.height]
        view.frame = detail.bounds
        detail.addSubview(view)
        window?.recalculateKeyViewLoop()
    }
    func syncClock() { clockSettings?.sync() }
    private func updateWindowCorners() {
        guard let window, let layer = window.contentView?.layer else { return }
        let radius: CGFloat
        if #available(macOS 26, *) { radius = 16 } else { radius = 10 }
        layer.cornerRadius = window.styleMask.contains(.fullScreen) ? 0 : radius
    }
    func windowDidEnterFullScreen(_ notification: Notification) { updateWindowCorners() }
    func windowDidExitFullScreen(_ notification: Notification) { updateWindowCorners() }
    func windowDidBecomeKey(_ notification: Notification) {
        general?.syncLogin()
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        var behavior = prefs.integer(forKey:"CloseBehavior")
        if behavior == 2 {
            let alert = NSAlert()
            alert.messageText = "关闭窗口后如何运行 Minimix？"
            alert.informativeText = "后台运行会保留菜单栏和已启用的输入法规则。退出将停止所有功能。"
            alert.addButton(withTitle:"后台运行")
            alert.addButton(withTitle:"退出 Minimix")
            alert.addButton(withTitle:"取消")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "记住我的选择"
            let response = alert.runModal()
            guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else { return false }
            behavior = response == .alertFirstButtonReturn ? 0 : 1
            if alert.suppressionButton?.state == .on { prefs.set(behavior,forKey:"CloseBehavior") }
        }
        if behavior == 1 { NSApp.terminate(nil); return false }
        return true
    }
    func windowWillClose(_ notification:Notification) {
        Self.spareFrame = window
        window?.makeFirstResponder(nil)
        window?.contentView = nil
        window?.delegate = nil
        window = nil
        appDelegate.controller = nil
        DispatchQueue.main.async {
            guard appDelegate.controller == nil else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

final class GeneralView: NSView {
    let login = NSButton(checkboxWithTitle:"开机后自动启动",target:nil,action:nil)
    let opacity = NSSlider(value:0,minValue:0,maxValue:100,target:nil,action:nil)
    private let percent = NSTextField(labelWithString:"")
    private weak var opacityLabel: NSTextField?
    init() {
        super.init(frame:NSRect(x:0,y:0,width:680,height:604))
        let title = NSTextField(labelWithString:"通用设置")
        title.font = .systemFont(ofSize:20,weight:.semibold)
        title.frame = NSRect(x:26,y:553,width:200,height:27)
        title.autoresizingMask = [.minYMargin]
        addSubview(title)
        func popup(_ titles:[String],_ key:String,_ action:Selector) -> NSPopUpButton {
            let control = NSPopUpButton()
            control.addItems(withTitles:titles)
            control.selectItem(at:min(titles.count-1,max(0,prefs.integer(forKey:key))))
            control.target = self
            control.action = action
            return control
        }
        login.target = self
        login.action = #selector(changeLogin)
        login.toolTip = "登录 Mac 时自动启动 Minimix"
        login.setAccessibilityHelp("登录 Mac 时自动启动 Minimix")
        general([("",login),
            ("外观",popup(["跟随系统","浅色","深色"],"HubAppearance",#selector(changeAppearance(_:)))),
            ("背景不透明度",opacity),
            ("关闭主窗口时",popup(["后台运行","退出程序","每次询问"],"CloseBehavior",#selector(changeClose(_:)))),
            ("温度单位",popup(["°C","°F"],Temperature.key,#selector(changeUnit(_:)))),
            ("菜单栏面板主题",popup(["GoldenGate","跟随外观","浅色","深色"],"PanelAppearance",#selector(changePanel(_:)))),
            ("快捷键呼出/关闭监控面板",ShortcutButton(.panel)),
            ("系统权限",NSButton(title:"权限管理…",target:self,action:#selector(permissions)))])
        opacity.target = self
        opacity.action = #selector(changeOpacity)
        syncLogin()
        syncOpacity()
    }
    @objc private func permissions() {
        if let window { PermissionGuide.present(on: window) }
    }

    /// One tall card with the general options.
    private func general(_ rows:[(String,NSControl)]) {
        let step:CGFloat = 49, height = CGFloat(rows.count)*step+6
        let box = NSBox(frame:NSRect(x:26,y:535-height,width:628,height:height))
        box.boxType = .custom
        box.cornerRadius = 15
        box.borderColor = .separatorColor
        box.fillColor = AppStyle.surface
        box.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        box.autoresizingMask = [.width,.minYMargin]
        addSubview(box)
        for (index,(title,control)) in rows.enumerated() {
            let mid = 535-3-(CGFloat(index)+0.5)*step
            if title.isEmpty {
                control.frame = NSRect(x:45,y:mid-11,width:300,height:22)
                control.autoresizingMask = [.minYMargin]
            } else {
                let label = NSTextField(labelWithString:title)
                label.frame = NSRect(x:46,y:mid-9,width:300,height:18)
                label.autoresizingMask = [.minYMargin]
                addSubview(label)
                control.setAccessibilityLabel(title)
                control.frame = NSRect(x:484,y:mid-13,width:152,height:26)
                control.autoresizingMask = [.minXMargin,.minYMargin]
                if control === opacity {
                    opacityLabel = label
                    control.frame = NSRect(x:424,y:mid-13,width:160,height:26)
                    percent.frame = NSRect(x:590,y:mid-9,width:46,height:18)
                    percent.alignment = .right
                    percent.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
                    percent.autoresizingMask = control.autoresizingMask
                    addSubview(percent)
                }
            }
            addSubview(control)
            if index > 0 {
                let line = NSBox(frame:NSRect(x:41,y:mid+step/2,width:600,height:1))
                line.boxType = .separator
                line.autoresizingMask = [.width,.minYMargin]
                addSubview(line)
            }
        }
    }
    @objc func changeUnit(_ sender:NSPopUpButton) { prefs.set(sender.indexOfSelectedItem,forKey:Temperature.key); BarReadout.shared.update() }
    @objc func changePanel(_ sender:NSPopUpButton) {
        prefs.set(sender.indexOfSelectedItem,forKey:"PanelAppearance")
        PanelController.shared.rebuild()
    }
    required init?(coder:NSCoder) { fatalError() }
    func syncLogin() {
        let status = SMAppService.mainApp.status
        login.state = status == .enabled || status == .requiresApproval ? .on : .off
        login.toolTip = status == .requiresApproval ? "需要在系统设置的登录项中批准" : nil
    }
    @objc func changeLogin() {
        let service = SMAppService.mainApp
        do {
            if login.state == .on { try service.register() } else { try service.unregister() }
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { NSAlert(error:error).runModal() }
        syncLogin()
    }
    @objc func changeOpacity() {
        AppStyle.windowOpacity = opacity.integerValue
        syncOpacity()
        appDelegate.controller?.backdrop?.updateOpacity()
    }
    func syncOpacity() {
        let value = AppStyle.windowOpacity, solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if opacity.integerValue != value { opacity.integerValue = value }
        opacity.isEnabled = !solid
        opacity.setAccessibilityValueDescription("\(value)%")
        percent.stringValue = solid ? "100%" : "\(value)%"
        percent.textColor = solid ? .disabledControlTextColor : .secondaryLabelColor
        opacityLabel?.stringValue = solid ? "背景不透明度（系统已开启“减少透明度”）" : "背景不透明度"
        opacityLabel?.textColor = solid ? .disabledControlTextColor : .labelColor
    }
    @objc func changeAppearance(_ sender:NSPopUpButton) {
        prefs.set(sender.indexOfSelectedItem,forKey:"HubAppearance")
        AppStyle.apply()
    }
    @objc func changeClose(_ sender:NSPopUpButton) { prefs.set(sender.indexOfSelectedItem,forKey:"CloseBehavior") }
}
