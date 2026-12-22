import Cocoa
import Carbon

struct InputApp {
    let id: String
    let name: String
    let url: URL
    static func scan() -> [InputApp] {
        let fm = FileManager.default
        var results = [String: InputApp]()
        func add(_ url: URL) {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier, id != "local.tangru.beijingclock",
                  bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true,
                  bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true else { return }
            let name = fm.displayName(atPath: url.path)
            results[id] = InputApp(id: id, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, url: url)
        }
        for path in ["/System/Applications", "/Applications", NSHomeDirectory() + "/Applications"] {
            guard let files = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil,
                                            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in files where url.pathExtension == "app" { add(url) }
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let url = app.bundleURL { add(url) }
        }
        return results.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

enum Keyboard {
    static let sogou = "com.sogou.inputmethod.sogou.pinyin"
    static let english = sogou + ":en"
    static let remember = ":remember"
    /// Leaves the current input source alone.
    static let keep = ":keep"
    static func value(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
    }
    static func id(_ source: TISInputSource) -> String {
        value(source, kTISPropertyInputSourceID) as? String ?? ""
    }
    static func current() -> String {
        guard let input = TISCopyCurrentKeyboardInputSource() else { return "" }
        return id(input.takeRetainedValue())
    }
    static func sources(_ filter: CFDictionary? = nil, all: Bool = false) -> [TISInputSource] {
        guard let list = TISCreateInputSourceList(filter, all) else { return [] }
        return (list.takeRetainedValue() as! [TISInputSource]).filter {
            value($0, kTISPropertyInputSourceCategory) as? String == kTISCategoryKeyboardInputSource as String &&
            value($0, kTISPropertyInputSourceIsSelectCapable) as? Bool == true && !id($0).isEmpty
        }
    }
    static func source(_ id: String, all: Bool = false) -> TISInputSource? {
        sources([kTISPropertyInputSourceID as String: id] as CFDictionary, all: all).first
    }
    static func select(_ rule: String) {
        let target = rule == english ? sogou : rule
        guard !target.isEmpty, !target.hasPrefix(":"), current() != target, let input = source(target) else { return }
        TISSelectInputSource(input)
    }
}

// Sogou exposes only one TIS source. Its per-application English preference
// is version-specific. Only modify rows we own and preserve outside edits.
struct SogouRules {
    typealias Entry = [String: String]
    let directory: URL
    let defaults: UserDefaults
    var file: URL { directory.appendingPathComponent("autoEngUserSet.plist") }
    let key = "SogouOriginalRows"
    func sync(_ desired: [String: Entry]) throws {
        var saved = defaults.dictionary(forKey: key) as? [String: Entry] ?? [:]
        guard !saved.isEmpty || !desired.isEmpty else { return }
        let original = try Data(contentsOf: file)
        let decoder = PropertyListDecoder()
        var rows = try decoder.decode([Entry].self, from: original)
        if !desired.isEmpty {
            let prefs = NSDictionary(contentsOf: directory.appendingPathComponent("UserPreferences.plist"))
            guard prefs?["keyAutoEngMode"] as? String == "1" else {
                throw NSError(domain: "Minimix", code: 1, userInfo: [NSLocalizedDescriptionKey: "请先在搜狗偏好设置中开启按应用自动切换英文。"])
            }
        }
        let before = rows
        for (id, record) in saved {
            let index = rows.firstIndex { $0["identifier"] == id }
            if let i = index, rows[i]["isCheck"] == record["applied"] {
                if let old = record["original"] { rows[i]["isCheck"] = old }
                else { rows.remove(at: i) }
            }
            saved[id] = nil
        }
        for (id, rule) in desired {
            let check = rule["english"] ?? "0"
            if let i = rows.firstIndex(where: { $0["identifier"] == id }) {
                guard let old = rows[i]["isCheck"], old != check else { continue }
                saved[id] = ["original": old, "applied": check]
                rows[i]["isCheck"] = check
            } else if check == "1" {
                let n = (rows.compactMap { Int($0["number"] ?? "") }.max() ?? 0) + 1
                rows.append(["identifier": id, "name": rule["name"] ?? id, "isCheck": check,
                             "iconPath": rule["icon"] ?? "", "number": String(n)])
                saved[id] = ["applied": check]
            }
        }
        if rows != before {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .xml
            let output = try encoder.encode(rows)
            guard try Data(contentsOf: file) == original else { throw CocoaError(.fileWriteUnknown) }
            try output.write(to: file, options: .atomic)
        }
        defaults.set(saved, forKey: key)
    }
}

final class InputManager: NSObject {
    let defaults = UserDefaults.standard
    var rules = UserDefaults.standard.dictionary(forKey: "AppInputRules") as? [String: [String:String]] ?? [:]
    var memory = UserDefaults.standard.dictionary(forKey: "AppInputMemory") as? [String:String] ?? [:]
    var watching = false
    var enabled: Bool { defaults.bool(forKey: "AutoInputEnabled") }
    /// Used for every app without its own enabled rule.
    var fallback: String { defaults.string(forKey: "InputDefaultChoice") ?? Keyboard.keep }
    func setFallback(_ choice: String) {
        guard choice != fallback else { return }
        defaults.set(choice, forKey: "InputDefaultChoice")
        configure()
    }
    func configure() {
        let center = NSWorkspace.shared.notificationCenter
        let needed = enabled && (fallback != Keyboard.keep || rules.values.contains { $0["on"] == "1" && $0["choice"] != Keyboard.keep })
        if watching { center.removeObserver(self) }
        watching = needed
        if needed {
            center.addObserver(self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
            if fallback == Keyboard.remember || rules.values.contains(where: { $0["on"] == "1" && $0["choice"] == Keyboard.remember }) {
                center.addObserver(self, selector: #selector(deactivated), name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
            }
        }
    }
    func rule(_ note: Notification) -> (String,String)? {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = app.bundleIdentifier else { return nil }
        if let row = rules[id], row["on"] == "1" { return row["choice"].map { (id, $0) } }
        // Opening Minimix itself should not change the input source.
        guard fallback != Keyboard.keep, id != Bundle.main.bundleIdentifier else { return nil }
        return (id, fallback)
    }
    @objc func activated(_ note: Notification) {
        guard let (id, choice) = rule(note) else { return }
        Keyboard.select(choice == Keyboard.remember ? memory[id] ?? "" : choice)
    }
    @objc func deactivated(_ note: Notification) {
        guard let (id, choice) = rule(note), choice == Keyboard.remember else { return }
        let value = Keyboard.current()
        if !value.isEmpty && value != memory[id] {
            memory[id] = value
            defaults.set(memory, forKey: "AppInputMemory")
        }
    }
    func save(_ new: [String:[String:String]], active: Bool) -> Bool {
        var desired = [String:SogouRules.Entry]()
        for (id, row) in new where active && row["on"] == "1" {
            guard let choice = row["choice"], [Keyboard.sogou,Keyboard.english].contains(choice) else { continue }
            desired[id] = ["name":row["name"] ?? id, "icon":row["icon"] ?? "", "english":choice == Keyboard.english ? "1":"0"]
        }
        let sg = SogouRules(directory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Sogou/InputMethod/SogouPY"), defaults: defaults)
        let changed = active != enabled || Set(new.keys).union(rules.keys).contains { id in
            let choices = [Keyboard.sogou, Keyboard.english]
            return new[id] != rules[id] && (choices.contains(new[id]?["choice"] ?? "") || choices.contains(rules[id]?["choice"] ?? ""))
        }
        if !desired.isEmpty && !defaults.bool(forKey: "AllowSogouRules") {
            let alert = NSAlert()
            alert.messageText = "允许同步搜狗的应用规则？"
            alert.informativeText = "搜狗只提供一个系统输入源。Minimix 会修改搜狗 autoEngUserSet.plist 中对应应用的英文设置，中文使用搜狗默认模式。可能需要重启搜狗才生效。退出 Minimix 后设置仍保留，取消勾选可恢复。"
            alert.addButton(withTitle: "允许同步")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        do { if changed { try sg.sync(desired) } } catch {
            NSAlert(error: error).runModal()
            return false
        }
        if !desired.isEmpty { defaults.set(true, forKey: "AllowSogouRules") }
        rules = new
        defaults.set(new, forKey: "AppInputRules")
        defaults.set(active, forKey: "AutoInputEnabled")
        configure()
        return true
    }
}

final class InputEditor: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    unowned let manager: InputManager
    let table = NSTableView()
    let search = NSSearchField()
    let only = NSButton(checkboxWithTitle: "仅显示已启用", target: nil, action: nil)
    let count = NSTextField(labelWithString: "")
    let empty = NSTextField(labelWithString: "正在读取应用…")
    let fallback = NSPopUpButton(frame: .zero, pullsDown: false)
    var apps: [InputApp] = []
    var visible: [InputApp] = []
    var options = [(String,String)]()
    var additional: [(String,String)] = []
    init(_ manager: InputManager) {
        self.manager = manager
        super.init(nibName:nil, bundle:nil)
    }
    override func loadView() {
        let root = NSView(frame:NSRect(x:0,y:0,width:680,height:536))
        view = root
        func put(_ view: NSView, _ frame: NSRect, _ mask: NSView.AutoresizingMask) {
            view.frame = frame
            view.autoresizingMask = mask
            root.addSubview(view)
        }
        let heading = NSTextField(labelWithString: "自动切换输入法")
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        put(heading, NSRect(x:26,y:485,width:210,height:27), [.minYMargin])
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        put(count, NSRect(x:240,y:489,width:350,height:18), [.width,.minYMargin])
        search.placeholderString = "搜索应用名称或标识符"
        search.delegate = self
        put(search, NSRect(x:26,y:439,width:468,height:26), [.width,.minYMargin])
        only.target = self
        only.action = #selector(filter)
        put(only, NSRect(x:518,y:440,width:144,height:24), [.minXMargin,.minYMargin])
        for (key,title,width) in [("on","启用",56),("app","应用",238),("rule","切换规则",216)] {
            let column = NSTableColumn(identifier: .init(key))
            column.title = title
            if key == "on" {
                column.headerCell.alignment = .center
                column.headerCell.textColor = .labelColor
            }
            column.width = CGFloat(width)
            column.minWidth = key == "app" ? 150 : CGFloat(width)
            column.resizingMask = key == "app" ? .autoresizingMask : []
            table.addTableColumn(column)
        }
        table.rowHeight = 38
        table.style = .plain
        table.allowsColumnReordering = false
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.gridColor = .separatorColor
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        // The classic scroll bar and the corner above it are opaque.
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        table.cornerView = nil
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 15
        scroll.layer?.masksToBounds = true
        scroll.documentView = table
        // The same translucent card as on the other pages.
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = 15
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = AppStyle.surface
        put(box, NSRect(x:26,y:60,width:628,height:325), [.width,.height])
        put(scroll, NSRect(x:26,y:60,width:628,height:325), [.width,.height])
        let common = NSTextField(labelWithString:"全局默认")
        put(common, NSRect(x:26,y:399,width:64,height:18), [.minYMargin])
        let hint = NSTextField(labelWithString:"用于下方未启用的应用")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize:12)
        put(hint, NSRect(x:320,y:399,width:334,height:18), [.width,.minYMargin])
        fallback.target = self
        fallback.action = #selector(chooseFallback(_:))
        fallback.setAccessibilityLabel("全局默认输入法")
        put(fallback, NSRect(x:92,y:395,width:216,height:26), [.minYMargin])
        table.sizeToFit()
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        put(empty, NSRect(x:22,y:240,width:636,height:24), [.width,.minYMargin,.maxYMargin])
        let note = NSTextField(labelWithString:"已启用的应用使用各自的规则，其他应用使用全局默认。更改自动保存。")
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize:12)
        put(note, NSRect(x:26,y:21,width:628,height:18), [.width])
        let toggle = NSSwitch()
        toggle.target = self
        toggle.action = #selector(changeEnabled(_:))
        toggle.state = manager.enabled ? .on : .off
        toggle.setAccessibilityLabel("自动切换输入法")
        put(toggle, NSRect(x:602,y:485,width:52,height:26), [.minXMargin,.minYMargin])
        if !manager.enabled {
            for element in [search,only,box,scroll,note,common,hint,fallback] as [NSView] { element.isHidden = true }
            let keyboard = NSImageView()
            keyboard.image = NSImage(systemSymbolName:"keyboard",accessibilityDescription:nil)
            keyboard.symbolConfiguration = .init(pointSize:40, weight:.regular)
            keyboard.contentTintColor = .controlAccentColor
            let center: NSView.AutoresizingMask = [.minYMargin,.maxYMargin,.minXMargin,.maxXMargin]
            put(keyboard, NSRect(x:300,y:282,width:80,height:52),center)
            let title = NSTextField(labelWithString:"为不同应用指定输入法")
            title.font = .systemFont(ofSize:16,weight:.semibold)
            title.alignment = .center
            put(title,NSRect(x:140,y:247,width:400,height:24),center)
            empty.frame.origin.y = 213
            empty.stringValue = "打开右上角的开关，选择应用和切换规则。"
            let enable = NSButton(title:"开启自动切换",target:toggle,action:#selector(NSControl.performClick(_:)))
            enable.keyEquivalent = "\r"
            put(enable,NSRect(x:261,y:166,width:158,height:34),center)
            return
        }
        loadSources()
        fillFallback()
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let apps = InputApp.scan()
            DispatchQueue.main.async { [weak self] in
                self?.apps = apps
                self?.filter()
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func changeEnabled(_ sender: NSSwitch) {
        if manager.save(manager.rules,active:sender.state == .on) {
            appDelegate.controller?.display(.input)
        } else { sender.state = manager.enabled ? .on : .off }
    }
    func loadSources() {
        options = [(Keyboard.keep,"不切换"), (Keyboard.remember,"自动记忆")]
        additional = []
        var seen = Set<String>()
        let active = Set(Keyboard.sources().map(Keyboard.id))
        for source in Keyboard.sources(all:true) {
            let id = Keyboard.id(source)
            guard seen.insert(id).inserted else { continue }
            let name = id == "com.apple.inputmethod.SCIM.ITABC" ? "拼音 · 简体" : (Keyboard.value(source,kTISPropertyLocalizedName) as? String ?? id)
            let enabled = active.contains(id)
            if id == Keyboard.sogou && enabled {
                options += [(id,"搜狗输入法 · 中文"), (Keyboard.english,"搜狗输入法 · 英文")]
            } else if enabled { options.append((id,name)) }
            else if Keyboard.value(source,kTISPropertyInputSourceIsEnableCapable) as? Bool == true {
                additional.append((id,name))
            }
        }
        additional.sort { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
    func controlTextDidChange(_ obj: Notification) { filter() }
    @objc func filter() {
        let text = search.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let enabled = manager.rules.filter { $0.value["on"] == "1" }
        visible = apps.filter {
            (only.state == .off || enabled[$0.id] != nil) &&
            (text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) || $0.id.localizedCaseInsensitiveContains(text))
        }
        count.stringValue = "共 \(apps.count) 个应用 · 已启用 \(apps.filter { enabled[$0.id] != nil }.count) 个"
        empty.stringValue = "没有符合条件的应用"
        empty.isHidden = !visible.isEmpty
        table.reloadData()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let app = visible[row]
        let rule = manager.rules[app.id]
        let on = rule?["on"] == "1"
        let key = column!.identifier
        let reused = table.makeView(withIdentifier:key, owner:self)
        let cell: NSView
        switch key.rawValue {
        case "on":
            let button = reused as? NSButton ?? NSButton()
            if reused == nil {
                button.setButtonType(.toggle)
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.image = NSImage(systemSymbolName: "square", accessibilityDescription: nil)
                button.alternateImage = NSImage(systemSymbolName: "checkmark.square.fill", accessibilityDescription: nil)
                button.symbolConfiguration = .init(pointSize: 16, weight: .regular)
                button.setAccessibilityRole(.checkBox)
                button.target = self
                button.action = #selector(check(_:))
            }
            button.contentTintColor = on ? .controlAccentColor : .labelColor
            button.state = on ? .on : .off
            button.setAccessibilityLabel("启用" + app.name)
            button.tag = row
            cell = button
        case "app":
            let box = reused as? NSTableCellView ?? NSTableCellView()
            if box.textField == nil {
                let icon = NSImageView(frame:NSRect(x:0,y:7,width:24,height:24))
                let label = NSTextField(labelWithString:"")
                label.frame = NSRect(x:32,y:10,width:200,height:18)
                label.lineBreakMode = .byTruncatingTail
                label.autoresizingMask = [.width]
                box.frame = NSRect(x:0,y:0,width:234,height:38)
                box.addSubview(icon); box.imageView = icon
                box.addSubview(label); box.textField = label
            }
            box.textField?.stringValue = app.name
            box.toolTip = app.id
            box.textField?.textColor = on ? .labelColor : .disabledControlTextColor
            box.imageView?.image = NSWorkspace.shared.icon(forFile: app.url.path)
            box.imageView?.alphaValue = on ? 1 : 0.42
            cell = box
        default:
            let pop = reused as? NSPopUpButton ?? NSPopUpButton(frame:.zero,pullsDown:false)
            pop.tag = row
            pop.isEnabled = on
            pop.target = self
            pop.action = #selector(choose(_:))
            fill(pop, options, rule?["choice"] ?? Keyboard.remember)
            cell = pop
        }
        cell.identifier = key
        return cell
    }
    private func fill(_ pop: NSPopUpButton, _ options: [(String,String)], _ choice: String) {
        pop.removeAllItems()
        for (id,name) in options {
            let item = NSMenuItem(title:name,action:nil,keyEquivalent:"")
            item.representedObject = id
            pop.menu?.addItem(item)
        }
        if let i = options.firstIndex(where: { $0.0 == choice }) { pop.selectItem(at:i) }
        else { pop.addItem(withTitle:"输入源不可用"); pop.selectItem(at:pop.numberOfItems-1) }
        if !additional.isEmpty {
            pop.menu?.addItem(.separator())
            pop.addItem(withTitle:"添加系统输入源…")
            pop.lastItem?.representedObject = ":add"
        }
    }
    private func fillFallback() {
        // Sogou's English mode is stored per application, so it cannot be a default for all of them.
        let common = options.filter { $0.0 != Keyboard.english }.map { $0.0 == Keyboard.sogou ? ($0.0,"搜狗输入法") : $0 }
        fill(fallback, common, manager.fallback)
    }
    @objc func chooseFallback(_ sender:NSPopUpButton) {
        defer { fillFallback(); filter() }
        guard let choice = picked(sender) else { return }
        manager.setFallback(choice)
    }
    @objc func check(_ sender:NSButton) {
        let app = visible[sender.tag]
        var rules = manager.rules
        var row = rules[app.id] ?? ["choice":Keyboard.remember, "name":app.name, "icon":app.url.path]
        row["on"] = sender.state == .on ? "1" : "0"
        rules[app.id] = row
        _ = manager.save(rules,active:true)
        filter()
    }
    @objc func choose(_ sender:NSPopUpButton) {
        let app = visible[sender.tag]
        defer { filter() }
        guard let choice = picked(sender) else { return }
        var rules = manager.rules
        rules[app.id]?["choice"] = choice
        _ = manager.save(rules,active:true)
    }
    /// The chosen input source, after adding it to macOS when needed. nil if nothing was chosen.
    private func picked(_ sender:NSPopUpButton) -> String? {
        guard var choice = sender.selectedItem?.representedObject as? String else { return nil }
        if choice == ":add" {
            let prompt = NSAlert()
            prompt.messageText = "添加系统输入源"
            prompt.informativeText = "所选输入源也会加入 macOS 的输入法菜单。"
            let list = NSPopUpButton(frame:NSRect(x:0,y:0,width:310,height:26))
            for (_,name) in additional { list.menu?.addItem(withTitle:name,action:nil,keyEquivalent:"") }
            list.selectItem(at:0)
            prompt.accessoryView = list
            prompt.addButton(withTitle:"添加")
            prompt.addButton(withTitle:"取消")
            guard prompt.runModal() == .alertFirstButtonReturn, list.indexOfSelectedItem >= 0 else { return nil }
            choice = additional[list.indexOfSelectedItem].0
            guard let source = Keyboard.source(choice,all:true), TISEnableInputSource(source) == noErr else {
                let error = NSAlert()
                error.messageText = "请在系统设置的键盘输入源中添加该输入法，然后重新打开设置页。"
                error.runModal()
                return nil
            }
            loadSources()
            fillFallback()
        }
        return choice
    }
}
