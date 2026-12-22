import Cocoa
import UniformTypeIdentifiers

/// Chooses which round buttons and applications appear in the menu bar panel.
final class FeaturesView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let tabs = NSSegmentedControl(labels: ["快捷功能", "快捷应用"], trackingMode: .selectOne, target: nil, action: nil)
    let table = NSTableView()
    private let note = NSTextField(labelWithString: "")
    private let add = NSButton(title: "添加应用…", target: nil, action: nil)
    private let everything = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let reset = NSButton(title: "恢复默认", target: nil, action: nil)
    private var showingApps: Bool { tabs.selectedSegment == 1 }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 680, height: 604))
        func put(_ view: NSView, _ frame: NSRect, _ mask: NSView.AutoresizingMask) {
            view.frame = frame
            view.autoresizingMask = mask
            addSubview(view)
        }
        let title = NSTextField(labelWithString: "功能管理")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        put(title, NSRect(x: 26, y: 553, width: 200, height: 27), [.minYMargin])
        tabs.selectedSegment = 0
        tabs.selectedSegmentBezelColor = .controlAccentColor
        tabs.target = self
        tabs.action = #selector(changeTab)
        put(tabs, NSRect(x: 260, y: 552, width: 160, height: 26), [.minXMargin, .maxXMargin, .minYMargin])
        for (key, width) in [("on", 58), ("icon", 38), ("name", 114), ("key", 126), ("detail", 262)] {
            let column = NSTableColumn(identifier: .init(key))
            column.width = CGFloat(width)
            column.minWidth = CGFloat(key == "detail" ? 150 : width)
            column.resizingMask = key == "detail" ? .autoresizingMask : []
            table.addTableColumn(column)
        }
        table.rowHeight = 30
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.style = .plain
        table.allowsColumnReordering = false
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([.string])
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        table.cornerView = nil
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 15
        scroll.layer?.masksToBounds = true
        scroll.documentView = table
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = 15
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = AppStyle.surface
        put(box, NSRect(x: 26, y: 60, width: 628, height: 476), [.width, .height])
        put(scroll, NSRect(x: 26, y: 60, width: 628, height: 476), [.width, .height])
        everything.target = self
        everything.action = #selector(toggleAll)
        everything.allowsMixedState = true
        everything.setAccessibilityLabel("全部启用或停用")
        everything.frame = NSRect(x: 7, y: 4, width: 20, height: 20)
        table.headerView?.addSubview(everything)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        put(note, NSRect(x: 26, y: 22, width: 380, height: 18), [.width])
        for (button, x, width, action) in [(add, 412, 104, #selector(addApp)), (reset, 508, 146, #selector(restore))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            put(button, NSRect(x: CGFloat(x - (width == 104 ? 14 : 0)), y: 16, width: CGFloat(width), height: 28), [.minXMargin])
        }
        changeTab()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        table.sizeLastColumnToFit()
    }
    @objc func changeTab() {
        for (column, title) in zip(table.tableColumns, showingApps ? ["移除", "图标", "名称", "", "位置"] : ["       启用", "图标", "名称", "执行动作", "描述"]) { column.title = title }
        table.tableColumns[3].isHidden = showingApps
        table.headerView?.needsDisplay = true
        update()
        table.sizeLastColumnToFit()
    }
    private func update() {
        add.isHidden = !showingApps
        add.isEnabled = QuickApps.paths.count < QuickApps.limit
        reset.title = showingApps ? "恢复默认" : "重置排序"
        everything.isHidden = showingApps
        note.stringValue = showingApps ? "拖动可排序。最多 \(QuickApps.limit) 个，移除不会卸载应用。" : "勾选的功能显示在监控面板里，拖动可排序。"
        syncAll()
        table.reloadData()
    }
    private func syncAll() {
        let shown = QuickAction.allCases.filter(\.shown).count
        everything.state = shown == 0 ? .off : shown == QuickAction.allCases.count ? .on : .mixed
    }
    @objc private func toggleAll() {
        let show = QuickAction.allCases.contains { !$0.shown }
        QuickAction.allCases.forEach { $0.setShown(show) }
        update()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? { String(row) as NSString }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard info.draggingSource as? NSTableView === table, let from = info.draggingPasteboard.string(forType: .string).flatMap(Int.init), from < numberOfRows(in: table) else { return false }
        move(from, to: row)
        return true
    }
    func move(_ from: Int, to row: Int) {
        let to = from < row ? row - 1 : row
        if showingApps {
            var paths = QuickApps.paths
            paths.insert(paths.remove(at: from), at: to)
            QuickApps.paths = paths
        } else {
            var order = QuickAction.ordered
            order.insert(order.remove(at: from), at: to)
            QuickAction.setOrder(order)
        }
        update()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { showingApps ? QuickApps.paths.count : QuickAction.allCases.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let action = showingApps ? nil : QuickAction.ordered[row], path = showingApps ? QuickApps.paths[row] : ""
        let name = action?.title ?? QuickApps.name(path)
        switch column?.identifier.rawValue {
        case "on":
            if let action {
                let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
                button.state = action.shown ? .on : .off
                button.tag = row
                button.imagePosition = .imageOnly
                button.setAccessibilityLabel("显示" + name)
                return button
            }
            let button = NSButton(image: NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)!, target: self, action: #selector(removeApp(_:)))
            button.isBordered = false
            button.tag = row
            button.setAccessibilityLabel("移除" + name)
            return button
        case "icon":
            let icon = NSImageView()
            icon.imageScaling = .scaleProportionallyDown
            if let action {
                icon.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
                icon.contentTintColor = .secondaryLabelColor
            } else {
                icon.image = NSWorkspace.shared.icon(forFile: path)
                icon.image?.size = NSSize(width: 22, height: 22)
            }
            return icon
        case "key":
            guard let action, let key = HotKey.actions[action] else { return nil }
            let cell = NSView(frame: NSRect(x: 0, y: 0, width: 126, height: 30)), button = ShortcutButton(key)
            button.font = .systemFont(ofSize: 12)
            button.setAccessibilityLabel(name + "快捷键")
            button.frame = NSRect(x: 0, y: 2, width: 126, height: 26)
            cell.addSubview(button)
            return cell
        default:
            let isName = column?.identifier.rawValue == "name"
            let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
            let label = NSTextField(labelWithString: isName ? name : action?.detail ?? path)
            label.font = .systemFont(ofSize: 12)
            label.frame = NSRect(x: 0, y: 7, width: 200, height: 16)
            label.autoresizingMask = [.width]
            label.lineBreakMode = .byTruncatingTail
            label.toolTip = label.stringValue
            cell.addSubview(label)
            cell.textField = label
            return cell
        }
    }
    @objc private func toggle(_ sender: NSButton) { QuickAction.ordered[sender.tag].setShown(sender.state == .on); syncAll() }
    @objc private func removeApp(_ sender: NSButton) {
        guard QuickApps.paths.indices.contains(sender.tag) else { return }
        QuickApps.paths.remove(at: sender.tag)
        update()
    }
    @objc private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "添加"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let path = panel.url?.path, !QuickApps.paths.contains(path), QuickApps.paths.count < QuickApps.limit else { return }
            QuickApps.paths.append(path)
            self?.update()
        }
    }
    @objc private func restore() {
        if showingApps { QuickApps.paths = QuickApps.standard } else { QuickAction.setOrder(nil) }
        update()
    }
}
