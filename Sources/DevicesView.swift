import Cocoa
import IOKit.hid

private final class FlippedPage: NSView { override var isFlipped: Bool { true } }

/// Connected mice and USB devices. Reads when the page becomes visible and when a device comes or goes. While it can be seen,
/// the mouse is asked again every five seconds. Everything stops when it cannot.
final class DevicesView: NSView {
    private static let hubsKey = "DevicesShowHubs"
    private let content = NSStackView(), scroll = NSScrollView()
    private var timer: VisibleTimer!
    private var watcher: USBWatcher?
    private(set) var usb: [USBDevice]?
    private(set) var showsHubs = prefs.bool(forKey: hubsKey)
    private(set) var usbReads = 0
    let refresh = NSButton(title: "刷新", target: nil, action: nil)
    private var usbPending = false
    private(set) var bluetoothReads = 0
    private var bluetoothTask: Process?
    private(set) var bluetooth: [BluetoothDevice]?
    private var bluetoothError = false
    private var lastBluetoothRead: TimeInterval?
    private var bluetoothRevision = 0
    private var fresh = false
    private var shown: [String] = []
    var refreshing: Bool { timer.running }
    var watching: Bool { watcher != nil }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 680, height: 604))
        let title = NSTextField(labelWithString: "外接设备")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.frame = NSRect(x: 26, y: 553, width: 200, height: 27)
        title.autoresizingMask = [.minYMargin]
        addSubview(title)
        refresh.frame = NSRect(x: 562, y: 551, width: 92, height: 30)
        refresh.autoresizingMask = [.minXMargin, .minYMargin]
        refresh.bezelStyle = .rounded
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        refresh.imagePosition = .imageLeading
        refresh.toolTip = "刷新 USB 和蓝牙设备"
        refresh.setAccessibilityLabel("刷新 USB 和蓝牙设备")
        refresh.target = self
        refresh.action = #selector(refreshDevices)
        addSubview(refresh)
        scroll.frame = NSRect(x: 0, y: 0, width: 680, height: 541)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let page = FlippedPage()
        page.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = page
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(content)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            page.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.topAnchor.constraint(equalTo: page.topAnchor, constant: 4),
            content.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 26),
            content.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -52),
            content.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -20)
        ])
        timer = VisibleTimer(every: 5, changed: { [weak self] visible in
            guard let self else { return }
            watcher = visible ? USBWatcher { [weak self] in self?.reload() } : nil
            // The first tick follows at once and reads the mice.
            fresh = visible
            if visible {
                readUSB()
                if let lastBluetoothRead, ProcessInfo.processInfo.systemUptime - lastBluetoothRead < 10 { return }
                readBluetooth()
            } else {
                if SessionActivity.shared.paused { lastBluetoothRead = nil }
                if let task = bluetoothTask, task.isRunning { task.terminate() }
                if bluetoothTask != nil { lastBluetoothRead = nil }
                bluetoothTask = nil
                usbPending = false
                refresh.isEnabled = false
            }
        }, tick: { [weak self] in self?.readMice() })
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer.attach(window)
    }

    // MARK: Reading

    @objc private func refreshDevices() {
        guard timer.running, refresh.isEnabled else { return }
        reload()
        readBluetooth()
    }

    private func updateRefreshButton() {
        refresh.isEnabled = timer.running && !usbPending && bluetoothTask == nil
    }

    // Some BLE keyboards expose charge only in the system report. Never run this on the mouse timer.
    private func readBluetooth() {
        guard timer.running, bluetoothTask == nil else { return }
        bluetoothRevision += 1
        bluetoothReads += 1
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        task.arguments = ["SPBluetoothDataType", "-json", "-timeout", "8"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch {
            bluetoothError = true
            bluetooth = nil
            rebuild()
            return
        }
        bluetoothTask = task
        updateRefreshButton()
        rebuild()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            let devices = task.terminationStatus == 0 ? BluetoothDevice.connected(in: data) : nil
            DispatchQueue.main.async {
                guard let self, self.bluetoothTask === task else { return }
                self.bluetoothTask = nil
                self.updateRefreshButton()
                self.bluetoothRevision += 1
                if devices != nil { self.lastBluetoothRead = ProcessInfo.processInfo.systemUptime }
                self.bluetooth = devices
                self.bluetoothError = devices == nil
                self.rebuild()
            }
        }
    }
    private func reload() { fresh = true; readUSB(); readMice() }
    private func readUSB() {
        usbReads += 1
        let request = usbReads
        usbPending = true
        updateRefreshButton()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let devices = USBDevice.all()
            DispatchQueue.main.async {
                guard let self, self.timer.running, self.usbReads == request else { return }
                self.usbPending = false
                self.updateRefreshButton()
                self.usb = devices
                self.rebuild()
            }
        }
    }
    private func readMice() {
        let request = usbReads
        MouseReader.shared.read(fresh: fresh) { [weak self] in
            guard let self, timer.running, request == usbReads else { return }
            rebuild()
        }
        fresh = false
    }

    // MARK: Layout

    /// Builds the page again, but only after something visible changed.
    func rebuild() {
        let reader = MouseReader.shared
        let state = reader.mice.map { "\($0.key)\($0.name)\($0.batteryText ?? "")\($0.charging)\($0.dpi ?? 0)\($0.dpiSource ?? "")\($0.answered)\($0.answered ? "" : Self.time($0.read))" }
            + (usb ?? []).map { "\($0)" } + ["\(usb == nil) \(reader.needsPermission) \(reader.hasUnknownSilent) \(showsHubs)"]
            + [String(bluetoothRevision)]
        guard state != shown else { return }
        shown = state
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if !reader.mice.isEmpty || reader.needsPermission || reader.hasUnknownSilent {
            heading("鼠标", "computermouse")
            reader.mice.forEach { fill(card($0)) }
            if reader.needsPermission { fill(permission()) }
            if reader.mice.isEmpty && reader.hasUnknownSilent { fill(message("鼠标没有回应，可能在休眠。晃动鼠标后，几秒内会自动显示。")) }
        }
        heading("蓝牙设备", "antenna.radiowaves.left.and.right", bluetoothTask == nil ? "" : "正在读取…")
        if let bluetooth, !bluetooth.isEmpty {
            let rows = NSStackView()
            rows.orientation = .vertical
            rows.spacing = 12
            for device in bluetooth {
                let name = text(device.name)
                let level = text(device.battery ?? "未上报电量", 12, .medium, device.battery == nil ? .secondaryLabelColor : .labelColor)
                level.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = NSStackView(views: [icon(device.symbol, 15, 22), name, level])
                name.setContentHuggingPriority(.defaultLow, for: .horizontal)
                rows.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            }
            fill(box(rows))
        } else if bluetoothTask == nil {
            fill(message(bluetoothError ? "无法读取蓝牙设备，请刷新重试。" : "没有已连接的蓝牙设备。"))
        }
        heading("USB 设备", "cable.connector", "申请供电是设备声明的上限，不是实际用电。")
        guard let usb else { return }
        let devices = usb.filter { !$0.isHub }, hubs = usb.filter(\.isHub)
        if devices.isEmpty { fill(message("没有接着 USB 设备。")) } else { fill(table(devices)) }
        if !hubs.isEmpty {
            let toggle = NSButton(title: "集线器（\(hubs.count)）", image: NSImage(systemSymbolName: showsHubs ? "chevron.down" : "chevron.right", accessibilityDescription: nil)!, target: self, action: #selector(toggleHubs))
            toggle.isBordered = false
            toggle.imagePosition = .imageLeading
            toggle.contentTintColor = .secondaryLabelColor
            toggle.font = .systemFont(ofSize: 12)
            toggle.setAccessibilityLabel((showsHubs ? "收起" : "展开") + "集线器，\(hubs.count) 个")
            content.setCustomSpacing(12, after: content.arrangedSubviews.last!)
            content.addArrangedSubview(toggle)
            if showsHubs { fill(table(hubs)) }
        }
    }
    @objc func toggleHubs() {
        showsHubs.toggle()
        prefs.set(showsHubs, forKey: Self.hubsKey)
        rebuild()
        // Rebuilding replaces the button, so give the keyboard focus back.
        if let toggle = content.arrangedSubviews.first(where: { ($0 as? NSButton)?.action == #selector(toggleHubs) }) { window?.makeFirstResponder(toggle) }
    }
    private static func time(_ date: Date) -> String { DateFormatter.localizedString(from: date, dateStyle: Calendar.current.isDateInToday(date) ? .none : .short, timeStyle: .short) }

    private func fill(_ view: NSView) {
        content.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }
    private func text(_ string: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: string)
        field.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = string
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    private func icon(_ symbol: String, _ size: CGFloat, _ width: CGFloat) -> NSImageView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor
        icon.widthAnchor.constraint(equalToConstant: width).isActive = true
        return icon
    }
    private func heading(_ title: String, _ symbol: String, _ note: String = "") {
        let icon = icon(symbol, 13, 18)
        let name = text(title, 13, .semibold), detail = text(note, 11, .regular, .secondaryLabelColor)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        let gap = NSView()
        let row = NSStackView(views: [icon, name, gap, detail])
        row.spacing = 6
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        if let last = content.arrangedSubviews.last { content.setCustomSpacing(18, after: last) }
        fill(row)
    }
    private func box(_ inner: NSView, _ x: CGFloat = 16, _ y: CGFloat = 12) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = 14
        box.borderColor = .separatorColor
        box.fillColor = AppStyle.surface
        box.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        box.contentViewMargins = .zero
        inner.translatesAutoresizingMaskIntoConstraints = false
        let view = box.contentView!
        view.addSubview(inner)
        NSLayoutConstraint.activate([inner.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: x), inner.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -x),
                                     inner.topAnchor.constraint(equalTo: view.topAnchor, constant: y), inner.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -y)])
        return box
    }
    private func message(_ string: String) -> NSView {
        let field = NSTextField(wrappingLabelWithString: string)
        field.textColor = .secondaryLabelColor
        return box(field)
    }
    private func permission() -> NSView {
        let field = NSTextField(wrappingLabelWithString: "macOS 不允许 Minimix 查询这只罗技鼠标。在“输入监控”中允许后可显示电量和 DPI。Minimix 不会读取按键。")
        field.textColor = .secondaryLabelColor
        let button = NSButton(title: "打开设置…", target: self, action: #selector(openPermission))
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [field, button])
        row.spacing = 12
        return box(row)
    }
    @objc private func openPermission() {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }

    private func card(_ mouse: Mouse) -> NSView {
        let name = text(mouse.name, 15, .semibold), detail = text(mouse.connection, 12, .regular, .secondaryLabelColor)
        let head = NSStackView(views: [name, NSView(), detail])
        detail.setContentCompressionResistancePriority(.required, for: .horizontal)
        if !mouse.answered { detail.stringValue = "没有回应，显示的是 \(Self.time(mouse.read)) 的数值"; detail.toolTip = detail.stringValue }
        // Each value has its own column, the same for every mouse. What a mouse does not report stays empty.
        var facts = [(String, String, String)](repeating: ("", "", ""), count: 3)
        if let battery = mouse.batteryText { facts[0] = ("电量", battery, mouse.charging ? "充电中" : mouse.battery.map { $0 <= 15 } == true ? "电量低" : "使用电池") }
        if let dpi = mouse.dpi { facts[1] = ("当前 DPI", "\(dpi)", mouse.dpiSource ?? "") }
        if let range = mouse.dpiRange {
            let parts = range.components(separatedBy: "，")
            facts[2] = ("可选 DPI", parts[0], parts.count > 1 ? parts[1] : "")
        }
        let tiles = NSStackView(views: facts.map { fact in
            let stack = NSStackView(views: [text(fact.0, 12, .regular, .secondaryLabelColor), text(fact.1, 17, .semibold), text(fact.2, 11, .regular, .secondaryLabelColor)])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 2
            guard !fact.0.isEmpty else { return stack }
            stack.setAccessibilityElement(true)
            stack.setAccessibilityRole(.staticText)
            stack.setAccessibilityLabel(fact.0 + "，" + fact.1 + "，" + fact.2)
            return stack
        })
        tiles.distribution = .fillEqually
        tiles.spacing = 12
        let all = NSStackView(views: facts.allSatisfy(\.0.isEmpty) ? [head] : [head, tiles])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 10
        all.arrangedSubviews.forEach { $0.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true }
        return box(all)
    }

    private func table(_ devices: [USBDevice]) -> NSView {
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        func add(_ view: NSView, _ height: CGFloat? = nil) {
            list.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            if let height { view.heightAnchor.constraint(equalToConstant: height).isActive = true }
        }
        /// Speed and power sit at fixed places from the right edge, so they line up in every row. Long names are cut off before them.
        func row(_ name: NSView, _ speed: NSTextField, _ power: NSTextField) -> NSView {
            let row = NSView()
            for view in [name, speed, power] { view.translatesAutoresizingMaskIntoConstraints = false; row.addSubview(view); view.centerYAnchor.constraint(equalTo: row.centerYAnchor).isActive = true }
            for field in [speed, power] { field.alignment = .right; field.widthAnchor.constraint(equalToConstant: 96).isActive = true }
            NSLayoutConstraint.activate([name.leadingAnchor.constraint(equalTo: row.leadingAnchor), name.trailingAnchor.constraint(lessThanOrEqualTo: speed.leadingAnchor, constant: -12),
                                         speed.trailingAnchor.constraint(equalTo: power.leadingAnchor, constant: -12), power.trailingAnchor.constraint(equalTo: row.trailingAnchor)])
            return row
        }
        func small(_ title: String) -> NSTextField { text(title, 11, .regular, .secondaryLabelColor) }
        let head = row(small("设备"), small("速率"), small("申请供电"))
        head.setAccessibilityHidden(true)
        add(head, 26)
        for device in devices {
            let line = NSBox()
            line.boxType = .separator
            add(line)
            let names = NSStackView(views: [text(device.name, 13, .medium), small([device.vendor, device.kind].compactMap { $0 }.joined(separator: " · "))])
            names.orientation = .vertical
            names.alignment = .leading
            names.spacing = 1
            let name = NSStackView(views: [icon(device.symbol, 15, 24), names])
            name.spacing = 10
            // Hubs usually ask for nothing.
            let power = device.requestedMilliamps.map { "\($0) mA" } ?? ""
            let row = row(name, text(device.speed ?? "", 12), text(power, 12))
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.group)
            row.setAccessibilityLabel([device.name, device.vendor, device.kind, device.speed, power.isEmpty ? nil : "申请供电 " + power].compactMap { $0 }.joined(separator: "，"))
            add(row, 44)
        }
        return box(list, 14, 3)
    }
}
