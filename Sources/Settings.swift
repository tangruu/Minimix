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
    static let surface = NSColor(name:nil) { appearance in
        let dark = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        return (dark ? NSColor.systemGray : NSColor.controlBackgroundColor).withAlphaComponent(dark ? 0.16 : 0.38)
    }
}

private final class SidePanel: NSView {
    override func draw(_ dirtyRect: NSRect) {
        AppStyle.canvas.setFill()
        bounds.fill()
        AppStyle.surface.setFill()
        bounds.fill()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class CanvasView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        AppStyle.canvas.setFill()
        bounds.fill()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !CommandLine.arguments.contains("--background") && !CommandLine.arguments.contains("--measure") else { return }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let login = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        if !login {
            showSettings()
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
        let link = "https://github.com/tangruu/Minimix"
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let credits = NSAttributedString(string:"github.com/tangruu/Minimix",attributes:[
            .link:URL(string:link)!, .font:NSFont.systemFont(ofSize:NSFont.smallSystemFontSize), .paragraphStyle:centered
        ])
        // Both bundle version keys hold the same value, so hide the repeated one.
        NSApp.orderFrontStandardAboutPanel(options:[.credits:credits, .version:""])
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
    }
}

private final class SidebarRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect:bounds.insetBy(dx:4,dy:1),xRadius:7,yRadius:7).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { isSelected ? .emphasized : .normal }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, NSTableViewDelegate, NSTableViewDataSource {
    // AppKit can retain a closed window during transitions. Never retain a
    // hidden window ourselves or allocate a second frame while it is available.
    private static weak var spareFrame: NSWindow?
    let sidebar = NSTableView()
    let detail: NSView = CanvasView()
    var editor: InputEditor?
    var general: GeneralView?
    let pages = [("通用设置","gearshape"),("自动切换输入法","keyboard")]
    init() {
        let win = Self.spareFrame ?? NSWindow(contentRect:NSRect(x:0,y:0,width:870,height:604),
                           styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        let previousSize = win.contentLayoutRect.size
        let reuse = Self.spareFrame != nil
        Self.spareFrame = nil
        win.isReleasedWhenClosed = false
        super.init(window:win)
        win.title = "Minimix"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.backgroundColor = AppStyle.canvas
        win.titlebarSeparatorStyle = .none
        win.contentMinSize = NSSize(width:780,height:600)
        if !reuse { win.center() }
        win.contentView = NSView(frame:NSRect(x:0,y:0,width:870,height:604))
        win.setContentSize(NSSize(width:870,height:604))
        win.delegate = self
        let root = win.contentView!
        root.wantsLayer = true
        let side = SidePanel(frame:NSRect(x:0,y:0,width:190,height:604))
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
        let line = NSBox(frame:NSRect(x:189,y:0,width:1,height:604))
        line.boxType = .separator
        line.autoresizingMask = [.height]
        root.addSubview(line)
        detail.frame = NSRect(x:190,y:0,width:680,height:604)
        detail.autoresizingMask = [.width,.height]
        root.addSubview(detail)
        sidebar.delegate = self
        sidebar.dataSource = self
        sidebar.reloadData()
        sidebar.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
        if general == nil { display(0) }
        if reuse { win.setContentSize(previousSize) }
    }
    required init?(coder:NSCoder) { fatalError() }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SidebarRow() }
    func numberOfRows(in tableView:NSTableView) -> Int { pages.count }
    func tableView(_ tableView:NSTableView, viewFor column:NSTableColumn?, row:Int) -> NSView? {
        let cell = NSTableCellView(frame:NSRect(x:0,y:0,width:162,height:34))
        let symbol = NSImageView(frame:NSRect(x:6,y:8,width:22,height:22))
        symbol.image = NSImage(systemSymbolName:pages[row].1,accessibilityDescription:nil)
        symbol.symbolConfiguration = .init(pointSize:13,weight:.medium)
        symbol.contentTintColor = .white
        symbol.wantsLayer = true
        symbol.layer?.backgroundColor = (row == 0 ? NSColor.systemBlue : NSColor.systemTeal).cgColor
        symbol.layer?.cornerRadius = 5
        let name = NSTextField(labelWithString:pages[row].0)
        name.frame = NSRect(x:36,y:9,width:120,height:20)
        cell.addSubview(symbol)
        cell.imageView = symbol
        cell.addSubview(name)
        cell.textField = name
        return cell
    }
    func tableViewSelectionDidChange(_ notification:Notification) {
        if sidebar.selectedRow >= 0 { display(sidebar.selectedRow) }
    }
    func display(_ page:Int) {
        detail.subviews.forEach { $0.removeFromSuperview() }
        general = nil
        editor = nil
        let view: NSView
        if page == 0 {
            let pane = GeneralView()
            general = pane
            view = pane
        } else {
            let pane = InputEditor(inputManager)
            editor = pane
            view = pane.view
        }
        view.autoresizingMask = [.width,.height]
        view.frame = detail.bounds
        detail.addSubview(view)
        window?.recalculateKeyViewLoop()
    }
    func syncClock() { general?.syncClock() }
    func windowDidBecomeKey(_ notification: Notification) { general?.syncLogin() }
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
    let login = NSSwitch()
    let source = NSPopUpButton()
    let preview = NSTextField(labelWithString:"")
    var switches = [Setting:NSSwitch]()
    var dependents = [NSControl]()
    init() {
        super.init(frame:NSRect(x:0,y:0,width:680,height:604))
        func label(_ title:String,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ size:CGFloat = 13,_ weight:NSFont.Weight = .regular) -> NSTextField {
            let field = NSTextField(labelWithString:title)
            field.font = .systemFont(ofSize:size,weight:weight)
            field.frame = NSRect(x:x,y:y,width:width,height:size+7)
            field.autoresizingMask = [.minYMargin]
            addSubview(field)
            return field
        }
        _ = label("通用设置",26,553,250,20,.semibold)
        var top:CGFloat = 535
        func group(_ title:String,_ symbol:String,_ rows:[(String,NSControl)]) {
            let icon = NSImageView(frame:NSRect(x:26,y:top-19,width:18,height:18))
            icon.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
            icon.contentTintColor = .secondaryLabelColor
            icon.autoresizingMask = [.minYMargin]
            addSubview(icon)
            _ = label(title,50,top-20,320,13,.semibold)
            top -= 26
            let height = CGFloat(rows.count)*32 + 4
            let box = NSBox(frame:NSRect(x:26,y:top-height,width:628,height:height))
            box.boxType = .custom
            box.cornerRadius = 14
            box.borderColor = .separatorColor
            box.fillColor = AppStyle.surface
            box.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
            box.autoresizingMask = [.width,.minYMargin]
            addSubview(box)
            for (i,row) in rows.enumerated() {
                let mid = top - 18 - CGFloat(i)*32
                let control = row.1
                let field = label(row.0,42,mid-10,194)
                if control === source || [Setting.date,.weekday,.seconds,.fullDay].contains(where: { switches[$0] === control }) {
                    dependents.append(field)
                    dependents.append(control)
                }
                control.setAccessibilityLabel(row.0)
                let w:CGFloat = control is NSSwitch ? 52 : (control === source ? 255 : 142)
                control.frame = NSRect(x:638-w,y:mid-13,width:w,height:26)
                if let popup = control as? NSPopUpButton {
                    popup.alignment = .right
                    popup.lineBreakMode = .byTruncatingTail
                }
                control.autoresizingMask = [.minXMargin,.minYMargin]
                addSubview(control)
                if i > 0 {
                    let line = NSBox(frame:NSRect(x:42,y:mid+16,width:596,height:1))
                    line.boxType = .separator
                    line.autoresizingMask = [.width,.minYMargin]
                    addSubview(line)
                }
            }
            top -= height+12
        }
        func toggle(_ key:Setting) -> NSSwitch {
            let control = NSSwitch()
            control.state = key.enabled ? .on : .off
            control.target = self
            control.action = #selector(changed(_:))
            switches[key] = control
            return control
        }
        login.target = self
        login.action = #selector(changeLogin)
        let close = NSPopUpButton()
        close.addItems(withTitles:["后台运行","退出程序","每次询问"])
        close.selectItem(at:prefs.integer(forKey:"CloseBehavior"))
        close.target = self
        close.action = #selector(changeClose(_:))
        let appearance = NSPopUpButton()
        appearance.addItems(withTitles:["跟随系统","浅色","深色"])
        appearance.selectItem(at:prefs.integer(forKey:"HubAppearance"))
        appearance.target = self
        appearance.action = #selector(changeAppearance(_:))
        group("外观与行为","slider.horizontal.3",[("外观",appearance),("登录时自动启动",login),("关闭主窗口时",close)])
        source.target = self
        source.action = #selector(changeSource)
        group("菜单栏","menubar.rectangle",[("显示时钟",toggle(.clock)),("时钟来源",source),("显示日期",toggle(.date)),
                     ("显示星期",toggle(.weekday)),("显示秒数",toggle(.seconds)),("24 小时制",toggle(.fullDay))])
        group("下拉菜单","list.bullet",[("显示双时区时间",toggle(.dual)),("显示电池状态",toggle(.battery)),("显示充电器与功耗",toggle(.charger))])
        let previewIcon = NSImageView(frame:NSRect(x:632,y:557,width:18,height:18))
        previewIcon.image = NSImage(systemSymbolName:"clock",accessibilityDescription:"菜单栏预览")
        previewIcon.contentTintColor = .secondaryLabelColor
        previewIcon.autoresizingMask = [.minXMargin,.minYMargin]
        addSubview(previewIcon)
        preview.frame = NSRect(x:260,y:555,width:364,height:22)
        preview.alignment = .right
        preview.textColor = .secondaryLabelColor
        preview.font = .monospacedDigitSystemFont(ofSize:13,weight:.medium)
        preview.autoresizingMask = [.width,.minYMargin]
        addSubview(preview)
        syncClock()
        syncLogin()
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
    @objc func changeAppearance(_ sender:NSPopUpButton) {
        prefs.set(sender.indexOfSelectedItem,forKey:"HubAppearance")
        AppStyle.apply()
    }
    @objc func changeClose(_ sender:NSPopUpButton) { prefs.set(sender.indexOfSelectedItem,forKey:"CloseBehavior") }
    func syncClock() {
        source.removeAllItems()
        source.addItems(withTitles:ClockSource.allCases.map(\.title))
        source.selectItem(at:ClockSource.allCases.firstIndex(of:selectedSource)!)
        source.toolTip = selectedSource.title
        for control in dependents {
            control.isEnabled = Setting.clock.enabled
            (control as? NSTextField)?.textColor = Setting.clock.enabled ? .labelColor : .disabledControlTextColor
        }
        updatePreview()
    }
    func updatePreview() {
        preview.stringValue = Setting.clock.enabled ? (item.button?.title ?? "") : "菜单栏仅显示图标"
    }
    @objc func changeSource() { chooseClock(ClockSource.allCases[source.indexOfSelectedItem]) }
    @objc func changed(_ sender:NSSwitch) {
        guard let key = switches.first(where: { $0.value === sender })?.key else { return }
        key.set(sender.state == .on)
        switch key {
        case .dual,.battery,.charger: rebuildMenu()
        default: scheduleClock(); syncClock()
        }
    }
}
