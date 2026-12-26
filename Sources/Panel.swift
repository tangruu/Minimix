import Cocoa
import IOKit.ps

/// Kept across panel openings. Power notifications and panel rebuilds share one deadline.
struct BatteryEstimate {
    private var next: ContinuousClock.Instant?
    private var cached: String?
    func due(at now: ContinuousClock.Instant = .now) -> Bool {
        next.map { now >= $0 } ?? true
    }
    mutating func text(plugged: Bool?, at now: ContinuousClock.Instant = .now,
                       read: () -> TimeInterval = { IOPSGetTimeRemainingEstimate() }) -> String? {
        guard plugged == false else {
            cached = nil
            return nil
        }
        if due(at: now) {
            next = now.advanced(by: .seconds(60))
            cached = PanelController.estimate(read())
        }
        return cached ?? "估算中"
    }
}

/// A separate button keeps the rest of the network card linked to System Settings.
final class NetworkAddressButton: NSButton {
    private var address: String?
    private var feedback: Timer?
    private let clipboard: NSPasteboard
    init(frame: NSRect, clipboard: NSPasteboard = .general) {
        self.clipboard = clipboard
        super.init(frame: frame)
        isBordered = false
        font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        target = self
        action = #selector(copyAddress)
        displayAddress()
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ value: String?) {
        guard value != address else { return }
        address = value
        displayAddress()
    }
    private func displayAddress() {
        feedback?.invalidate()
        feedback = nil
        title = address ?? "未连接"
        isEnabled = address != nil
        contentTintColor = isEnabled ? StatCard.accent : .secondaryLabelColor
        toolTip = address.map { "复制 IP 地址 " + $0 }
        setAccessibilityLabel(toolTip ?? "网络未连接")
    }
    @objc private func copyAddress() {
        guard let address else { return }
        clipboard.clearContents()
        title = clipboard.setString(address, forType: .string) ? "IP 已复制到剪贴板" : "复制失败"
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: title, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        feedback?.invalidate()
        feedback = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in self?.displayAddress() }
    }
    deinit { feedback?.invalidate() }
}

/// A round button with a caption. Switched-on actions use the accent color.
final class ActionButton: NSButton {
    private let symbol: String
    init(_ title: String, _ symbol: String, target: AnyObject, action: Selector) {
        self.symbol = symbol
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var allowsVibrancy: Bool { false }
    private var circle: NSRect { NSRect(x: (bounds.width - 40) / 2, y: 0, width: 40, height: 40) }
    override var focusRingMaskBounds: NSRect { circle }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: circle).fill() }
    override func draw(_ dirtyRect: NSRect) {
        let on = state == .on, dim = isEnabled ? 1 : 0.4, dark = effectiveAppearance.isDark
        (on ? NSColor.controlAccentColor : NSColor(white: dark ? 1 : 0, alpha: 0.21)).withAlphaComponent((on ? 1 : 0.21) * dim).setFill()
        NSBezierPath(ovalIn: circle).fill()
        if isHighlighted { NSColor.black.withAlphaComponent(0.15).setFill(); NSBezierPath(ovalIn: circle).fill() }
        if let image = NSImage.symbol(symbol, 12.5, .medium, .white) {
            let size = image.size
            image.draw(in: NSRect(x: circle.midX - size.width / 2, y: circle.midY - size.height / 2, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: dim, respectFlipped: true, hints: nil)
        }
        let text = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.labelColor.withAlphaComponent(isEnabled ? 0.72 : 0.35)]
        let size = (title as NSString).size(withAttributes: text)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: circle.maxY + 11.5 - size.height / 2), withAttributes: text)
    }
}

/// One clock in the clock panel. The checked one is shown in the menu bar.
private final class ClockButton: NSButton {
    let source: ClockZone
    private let fill: NSColor
    private var date = "", detail = ""
    init(_ source: ClockZone, fill: NSColor, target: AnyObject, action: Selector) {
        (self.source, self.fill) = (source, fill)
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        toolTip = "点击后在菜单栏显示" + source.title
        setAccessibilityRole(.radioButton)
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var allowsVibrancy: Bool { false }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 15, yRadius: 15).fill() }
    func update() {
        menuFormatter.timeZone = source.zone
        let parts = menuFormatter.string(from: Date()).components(separatedBy: "\t")
        (date, title, detail) = (parts[0], parts[1], source.detail)
        state = source == .main ? .on : .off
        setAccessibilityLabel([source.title, date, title, detail].joined(separator: " "))
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 15, yRadius: 15)
        fill.setFill()
        shape.fill()
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { NSColor.separatorColor.setStroke(); shape.stroke() }
        /// Draws at a vertical center, from the left or the right edge, and returns the width used.
        @discardableResult func text(_ string: String, _ size: CGFloat, _ color: NSColor, _ y: CGFloat, right: Bool = false, weight: NSFont.Weight = .regular, limit: CGFloat = .infinity) -> CGFloat {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style]
            let box = (string as NSString).size(withAttributes: attributes), width = min(ceil(box.width), limit)
            (string as NSString).draw(in: NSRect(x: right ? bounds.width - 14 - width : 14, y: y - box.height / 2, width: width, height: box.height), withAttributes: attributes)
            return width
        }
        let used = max(text(title, 25, state == .on ? StatCard.accent : .labelColor, 23, right: true, weight: .medium), text(date, 11, .secondaryLabelColor, 47, right: true))
        text(source.title, 13, .labelColor, 23, weight: .medium, limit: bounds.width - used - 38)
        text(detail, 11, .secondaryLabelColor, 47, limit: bounds.width - used - 38)
    }
}

/// The panel's background. The default theme is a soft gradient in warm, lavender and blue tones.
private final class Backdrop: NSView {
    let gradient: Bool
    init(_ frame: NSRect, gradient: Bool) { self.gradient = gradient; super.init(frame: frame); wantsLayer = true; layer?.cornerRadius = 20; layer?.masksToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark
        guard gradient else { AppStyle.canvas.setFill(); bounds.fill(); return }
        func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
        }
        NSGradient(colors: [color(0xE2D8D0), color(0xE3D6CB), color(0xD6D0D2), color(0xBCC3D1)], atLocations: [0, 0.4, 0.62, 1], colorSpace: .sRGB)?.draw(in: bounds, angle: 90)
        // Center and radii are shares of the panel, the angle is in degrees.
        for (x, y, width, height, angle, tone) in [
            (1.0, 0.5, 0.5, 0.42, 0.0, color(0xF0EDE8)), (0.0, 0.25, 0.3, 0.4, 0, color(0xEFDFCE)), (0.27, 0.27, 0.13, 0.32, 24, color(0xC6B0A1, 0.95)),
            (0.72, 0.1, 0.2, 0.3, 28, color(0xC2BBBC, 0.9)), (0.06, 0.72, 0.16, 0.3, 26, color(0xEBE0D8)), (0.3, 0.8, 0.17, 0.42, 24, color(0xA7A3B9, 0.95)),
            (0.75, 0.93, 0.45, 0.25, 0, color(0xBFD0DB, 0.85))] as [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, NSColor)] {
            NSGraphicsContext.saveGraphicsState()
            let move = NSAffineTransform()
            move.translateX(by: x * bounds.width, yBy: y * bounds.height)
            move.rotate(byDegrees: angle)
            move.scaleX(by: width * bounds.width, yBy: height * bounds.height)
            move.concat()
            NSGradient(colors: [tone, tone.withAlphaComponent(tone.alphaComponent * 0.5), tone.withAlphaComponent(0)], atLocations: [0, 0.5, 1], colorSpace: .sRGB)?
                .draw(fromCenter: .zero, radius: 0, toCenter: .zero, radius: 1, options: [])
            NSGraphicsContext.restoreGraphicsState()
        }
        if dark { color(0x14161C, 0.78).setFill(); bounds.fill(using: .sourceOver) }
    }
}

private final class FlippedPanelView: NSView { override var isFlipped: Bool { true } }

/// The panel under a menu bar item: the clocks below the clock, the hardware monitor below everything else.
/// Its views, history and timer exist only while it is open. The clock panel never reads hardware.
final class PanelController: NSObject {
    static let shared = PanelController()
    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { PanelController.shared.close() }
        override func resignKey() {
            super.resignKey()
            // Opening the panel's own menu also takes key status for a moment.
            DispatchQueue.main.async { if self.isVisible && !self.isKeyWindow && !PanelController.shared.showingMenu { PanelController.shared.close() } }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return super.performKeyEquivalent(with: event) }
            switch event.charactersIgnoringModifiers {
            case ",": PanelController.shared.openSettings(); return true
            case "q": NSApp.terminate(nil); return true
            default: return super.performKeyEquivalent(with: event)
            }
        }
    }
    private(set) var window: NSPanel?
    private(set) var ticks = 0
    private var timer: Timer?
    private var stats: SystemStats?
    private var monitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    fileprivate var showingMenu = false
    private var closedAt = Date.distantPast

    private var clocks: [ClockButton] = []
    private var buttons: [(QuickAction, ActionButton)] = []
    private var cpu: StatCard?, gpu: StatCard?, disk: StatCard?, memory: StatCard?, network: StatCard?, battery: StatCard?, power: StatCard?, fan: StatCard?
    private weak var addressButton: NetworkAddressButton?
    private var uptime: NSTextField?
    private var data: Properties = [:]
    private var gauge: Int?
    private var batterySource: CFRunLoopSource?
    private var remaining = BatteryEstimate()
    var watchingBattery: Bool { batterySource != nil }
    var isOpen: Bool { window != nil }
    /// Which of the two is open.
    private(set) var showsClock = false

    /// The menu bar button the panel hangs from.
    private(set) weak var anchor: NSStatusBarButton?

    /// Called by the menu bar items, and without a button by the shortcut.
    @objc func toggle(_ sender: Any? = nil) {
        let button = sender as? NSStatusBarButton
        if let button, button !== anchor {
            // Another item was clicked: move the panel there.
            close()
            open(from: button)
        } else if button == nil, isOpen, showsClock {
            // The shortcut always means the monitor.
            openMonitor()
        } else if isOpen { close() } else if Date().timeIntervalSince(closedAt) > 0.2 {
            // The click that closed the panel by moving focus must not open it again.
            open(from: button)
        }
    }

    @objc private func openMonitor() {
        let button = anchor
        close()
        open(from: button, monitor: true)
    }
    /// The clock opens the clocks, every other item and the shortcut open the monitor.
    func open(from button: NSStatusBarButton? = nil, monitor: Bool = false) {
        guard window == nil, !SessionActivity.shared.paused else { return }
        showsClock = !monitor && button != nil && button === item.button && Setting.clock.enabled
        let visible = [item] + BarReadout.readouts.compactMap { BarReadout.shared.items[$0.setting] }
        self.anchor = button ?? visible.first { $0.isVisible }?.button
        let content = showsClock ? buildClock() : build()
        let anchor = self.anchor?.window?.frame ?? .zero
        let screen = self.anchor?.window?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let footer: CGFloat = 40, width = content.frame.width
        let height = min(content.frame.height + footer, screen.visibleFrame.height - 8)
        let panel = Window(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = .none
        panel.title = showsClock ? "时钟" : "Minimix"
        switch prefs.integer(forKey: "PanelAppearance") {
        case 2: panel.appearance = NSAppearance(named: .aqua)
        case 3: panel.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        let effect = Backdrop(NSRect(x: 0, y: 0, width: width, height: height), gradient: prefs.integer(forKey: "PanelAppearance") == 0)
        // Only a screen too short for the panel makes this scroll.
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height - footer))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = content.frame.height > scroll.frame.height + 1
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = scroll.hasVerticalScroller ? .automatic : .none
        scroll.documentView = content
        effect.addSubview(scroll)
        effect.addSubview(bottom(NSRect(x: 0, y: height - footer, width: width, height: footer)))
        panel.contentView = effect
        let x = min(max(anchor.midX - width / 2, screen.frame.minX + 6), screen.frame.maxX - width - 6)
        panel.setFrameOrigin(NSPoint(x: x, y: min(anchor.minY, screen.visibleFrame.maxY) - 4 - height))
        window = panel
        if !showsClock { NotchStrip.shared.watch() }
        refreshActions()
        start()
        panel.makeKeyAndOrderFront(nil)
        // Tab still reaches every control. Nothing needs a focus ring before that.
        panel.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak self] in if self?.isOpen == true { self?.anchor?.highlight(true) } }
    }

    func close() {
        guard let window else { return }
        self.window = nil
        closedAt = Date()
        timer?.invalidate()
        timer = nil
        stats = nil
        if let batterySource { CFRunLoopSourceInvalidate(batterySource) }
        batterySource = nil
        lastChip = nil
        ChipPower.shared.endSteps("panel")
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        window.contentView = nil
        window.close()
        fan = nil
        (cpu, gpu, disk, memory, network, battery, power, uptime) = (nil, nil, nil, nil, nil, nil, nil, nil)
        (clocks, buttons, data, gauge) = ([], [], [:], nil)
        anchor?.highlight(false)
    }
    /// Applies changed settings to an open panel.
    func rebuild() {
        guard isOpen else { return }
        let button = anchor?.window?.isVisible == true ? anchor : nil, monitor = !showsClock
        close()
        open(from: button, monitor: monitor)
    }

    // MARK: Layout

    /// Cards on the gradient of the default theme are a little lighter.
    private var cardFill: NSColor { prefs.integer(forKey: "PanelAppearance") == 0 ? NSColor(name: nil) { NSColor(white: 1, alpha: $0.isDark ? 0.1 : 0.34) } : AppStyle.surface }
    private func buildClock() -> NSView {
        clocks = [ClockZone.system, ClockZone.second].compactMap { $0 }.map { ClockButton($0, fill: cardFill, target: self, action: #selector(pickClock(_:))) }
        let content = FlippedPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 15 + CGFloat(clocks.count) * 79))
        for (index, clock) in clocks.enumerated() {
            clock.frame = NSRect(x: 15, y: 15 + CGFloat(index) * 79, width: 270, height: 64)
            content.addSubview(clock)
        }
        return content
    }
    private func build() -> NSView {
        let content = FlippedPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 0))
        let margin: CGFloat = 15, gap: CGFloat = 15, half: CGFloat = 177.5
        var y: CGFloat = 15
        func rows(_ cards: [StatCard], _ height: CGFloat) {
            for (index, card) in cards.enumerated() {
                card.fill = cardFill
                card.frame = NSRect(x: margin + CGFloat(index % 2) * (half + gap), y: y + CGFloat(index / 2) * (height + gap), width: half, height: height)
                content.addSubview(card)
            }
            y += CGFloat((cards.count + 1) / 2) * (height + gap)
        }
        func opens(_ link: String) -> () -> Void { { [weak self] in self?.close(); NSWorkspace.shared.open(URL(string: link)!) } }
        let monitor = { [weak self] in self?.close(); _ = NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")) }
        if Setting.cpu.enabled { cpu = .cpu(monitor) }
        if Setting.gpu.enabled { gpu = .gpu(monitor) }
        rows([cpu, gpu].compactMap { $0 }, 170)
        if Setting.disk.enabled { disk = StatCard("磁盘", icon: .symbol("internaldrive"), action: opens("x-apple.systempreferences:com.apple.settings.Storage")) }
        if Setting.memory.enabled { memory = StatCard("RAM", icon: .chip("RAM"), action: monitor) }
        if Setting.battery.enabled { battery = StatCard("电池", icon: .symbol("battery.75percent"), action: { [weak self] in self?.openSettings(.power) }) }
        if Setting.network.enabled { network = StatCard("网络", icon: .symbol("network"), action: opens("x-apple.systempreferences:com.apple.Network-Settings.extension")) }
        if Setting.charger.enabled { power = StatCard("功耗", icon: .symbol("bolt"), action: { [weak self] in self?.openSettings(.power) }) }
        if Setting.fan.enabled { fan = .fan() }
        rows([disk, memory, battery, network, power, fan].compactMap { $0 }, 85)
        if let network {
            let button = NetworkAddressButton(frame: NSRect(x: network.frame.minX + 8, y: network.frame.minY + 55,
                                                            width: network.frame.width - 16, height: 26))
            content.addSubview(button)
            addressButton = button
        }
        show(SystemSnapshot())
        if battery != nil || power != nil {
            reloadBattery()
            if power != nil { show(LivePower.read(), nil, true) }
        }

        let apps = QuickApps.paths.filter { FileManager.default.fileExists(atPath: $0) }
        if !apps.isEmpty {
            let iconSize: CGFloat = 30
            let step = min(74, 370 / CGFloat(apps.count)), start = 200 - step * CGFloat(apps.count - 1) / 2
            for (index, path) in apps.enumerated() {
                let button = NSButton(frame: NSRect(x: start + step * CGFloat(index) - iconSize / 2, y: y - 3, width: iconSize, height: iconSize))
                button.isBordered = false
                button.image = NSWorkspace.shared.icon(forFile: path)
                button.imageScaling = .scaleProportionallyUpOrDown
                button.toolTip = QuickApps.name(path)
                button.setAccessibilityLabel("打开" + QuickApps.name(path))
                button.identifier = .init(path)
                button.target = self
                button.action = #selector(openApp(_:))
                content.addSubview(button)
            }
            y += 35
        }
        buttons = QuickAction.ordered.filter(\.shown).map { ($0, ActionButton($0.title, $0.symbol, target: self, action: #selector(runAction(_:)))) }
        let manage = ActionButton("功能管理", "circle.grid.2x2.fill", target: self, action: #selector(openManager))
        manage.toolTip = "选择在这里显示哪些功能"
        let all = buttons.map(\.1) + [manage]
        for (index, button) in all.enumerated() {
            button.frame = NSRect(x: 45 + 77.5 * CGFloat(index % 5) - 38, y: y + CGFloat(index / 5) * 73, width: 76, height: 60)
            content.addSubview(button)
        }
        y += CGFloat((all.count + 4) / 5) * 73
        content.setFrameSize(NSSize(width: 400, height: y))
        return content
    }
    private func bottom(_ frame: NSRect) -> NSView {
        let bar = NSBox(frame: frame)
        bar.boxType = .custom
        bar.borderWidth = 0
        bar.contentViewMargins = .zero
        bar.fillColor = NSColor(white: 0, alpha: 0.23)
        if showsClock {
            let open = NSButton(title: "打开监控面板", target: self, action: #selector(openMonitor))
            open.isBordered = false
            open.attributedTitle = NSAttributedString(string: open.title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white])
            open.frame = NSRect(x: 16, y: 6, width: open.intrinsicContentSize.width + 8, height: 28)
            bar.contentView?.addSubview(open)
        } else {
            let label = NSTextField(labelWithString: "")
            label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            label.textColor = .white
            label.frame = NSRect(x: 20, y: 11, width: 300, height: 18)
            bar.contentView?.addSubview(label)
            uptime = label
        }
        let more = NSButton(image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "更多")!, target: self, action: #selector(showMore(_:)))
        more.isBordered = false
        more.contentTintColor = .white
        more.frame = NSRect(x: frame.width - 44, y: 6, width: 32, height: 28)
        bar.contentView?.addSubview(more)
        return bar
    }

    // MARK: Updates

    private func start() {
        if showsClock { startClock() } else { startMonitor() }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() }
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping () -> Void) {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in body() }))
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.close() }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.close() }
        guard showsClock else {
            observe(.default, NotchStrip.changed) { [weak self] in self?.refreshActions() }
            return
        }
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            observe(.default, name) { [weak self] in self?.clocks.forEach { $0.update() }; self?.startClock() }
        }
    }
    static func estimate(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 360000 else { return "估算中" }
        let minutes = Int(seconds / 60)
        if minutes == 0 { return "不足 1 分钟" }
        if minutes < 60 { return "约 \(minutes) 分钟" }
        let hours = "约 \(minutes / 60) 小时"
        return minutes % 60 == 0 ? hours : hours + " \(minutes % 60) 分"
    }

    private func reloadBattery() {
        data = readBattery()
        gauge = data["UpdateTime"] as? Int
        if battery != nil { showBattery(PowerReading(data)) }
    }

    private func startMonitor() {
        if battery != nil {
            batterySource = IOPSNotificationCreateRunLoopSource({ _ in
                let panel = PanelController.shared
                guard panel.battery != nil else { return }
                panel.reloadBattery()
            }, nil)?.takeRetainedValue()
            if let batterySource { CFRunLoopAddSource(CFRunLoopGetMain(), batterySource, .commonModes) }
        }
        let stats = SystemStats()
        self.stats = stats
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
        // Rates and loads need a second sample. Take it early so the first values do not wait a full second.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in if self?.stats === stats { self?.tick() } }
    }
    /// The times have no seconds, so one update at each full minute is enough.
    private func startClock() {
        timer?.invalidate()
        let next = (floor(Date().timeIntervalSince1970 / 60) + 1) * 60
        let timer = Timer(fire: Date(timeIntervalSince1970: next), interval: 60, repeats: true) { [weak self] _ in self?.clocks.forEach { $0.update() } }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    private func tick() {
        guard let stats else { return }
        ticks += 1
        let time = "开机时间：" + SystemStats.uptime()
        if uptime?.stringValue != time { uptime?.stringValue = time }
        let shown: [(StatCard?, SystemStats.Part)] = [(cpu, .cpu), (cpu, .temperature), (gpu, .gpu), (disk, .disk), (memory, .memory), (network, .network)]
        var parts = Set(shown.filter { $0.0 != nil }.map(\.1))
        if fan != nil && !SystemStats.fanlessAir { parts.insert(.fan) }
        if !parts.isEmpty { stats.sample(parts) { [weak self] in if self?.stats === stats { self?.show($0) } } }
        if battery != nil || power != nil {
            if let time = batteryUpdateTime(), time != gauge {
                reloadBattery()
            } else if battery != nil, data["ExternalConnected"] as? Bool == false, remaining.due() {
                showBattery(PowerReading(data))
            }
        }
        if power != nil {
            ChipPower.shared.step("panel") { [weak self] reading, supported, live in
                guard let self, self.stats === stats else { return }
                show(live, reading, supported)
            }
        }
    }
    private func show(_ now: SystemSnapshot) {
        cpu?.showCPU(now.cpu, now.cpuTemperature)
        gpu?.showGPU(now.gpu)
        if fan != nil && !SystemStats.fanlessAir { fan?.showFan(now.fanRPM) }
        typealias Item = StatCard.Item
        func size(_ bytes: Double?, _ unit: Double, _ digits: Int) -> String { bytes.map { String(format: "%.*f GB", digits, $0 / unit) } ?? "—" }
        disk?.heading = now.diskName
        let used = now.diskFree.flatMap { free in now.diskTotal.map { 1 - free / max(1, $0) } } ?? 0
        disk?.show(now.diskTemperature.map(Temperature.text) ?? "", [
            Item("可用:" + size(now.diskFree, 1e9, 2), .left(), 37, 10.5), Item("共:" + size(now.diskTotal, 1e9, 2), .right(), 37, 10.5),
            Item("R: " + Self.speed(now.reading), .left(), 71, 9), Item("W: " + Self.speed(now.writing), .left(72), 71, 9),
            Item("详细>", .right(), 71, 10, StatCard.accent)], bar: used)
        let total = now.memoryTotal, unit = 1_073_741_824.0
        let share = now.memoryUsed.map { min(1, max(0, $0 / total)) }
        memory?.show(share.map { String(format: "%.0f%%", 100 * $0) } ?? "—", [
            Item("可用:" + size(now.memoryUsed.map { total - $0 }, unit, 1), .left(), 37),
            Item("共:" + size(total, unit, 1), .right(), 37),
            Item("详细>", .right(), 71, 10, StatCard.accent)], bar: share)
        network?.show(">", [Item(Self.speed(now.receiving), .left(14), 42.5, 11, symbol: "arrow.down"),
                            Item(Self.speed(now.sending), .left(98), 42.5, 11, symbol: "arrow.up")])
        addressButton?.update(now.address)
    }
    private func showBattery(_ reading: PowerReading) {
        guard let battery else { return }
        let duration = remaining.text(plugged: reading.plugged)
        battery.show(reading.temperature.map(Temperature.text) ?? "—", Self.batteryItems(reading, duration: duration))
    }

    static func batteryItems(_ reading: PowerReading, duration: String?) -> [StatCard.Item] {
        typealias Item = StatCard.Item
        var items = [Item]()
        func row(_ name: String, _ value: String, _ y: CGFloat, valueSize: CGFloat = 11) {
            items.append(Item(name, .left(), y, 11, .secondaryLabelColor))
            items.append(Item(value, .right(), y, valueSize))
        }
        row("电量", reading.level, 36, valueSize: 12)
        let watts = reading.charge.map { String(format: "%.1f W", abs($0)) } ?? "—"
        if let duration {
            row("放电功率", watts, 53)
            row("预计续航", duration, 70)
        } else if reading.plugged == true {
            if !reading.idle, let charge = reading.charge {
                row(charge > 0 ? "充电功率" : "放电功率", watts, 53)
            } else {
                row("电池状态", reading.chargeStatus, 53)
            }
        } else {
            row("电池状态", "未知", 53)
        }
        return items
    }

    private var lastChip: ChipPower.Reading?
    private func show(_ live: LivePower, _ chip: ChipPower.Reading?, _ supported: Bool) {
        let reading = PowerReading(data, live)
        typealias Item = StatCard.Item
        if let chip { lastChip = chip }
        let shown = supported ? lastChip : nil
        func watts(_ value: Double?) -> String { value.map { String(format: "%.1f W", $0) } ?? "—" }
        func small(_ value: Double?) -> String { value.map(ChipPower.Reading.watts) ?? "—" }
        let cells = [("输入", reading.plugged == false ? "未接电" : watts(reading.input)), ("插座约", watts(reading.wall)), ("CPU", small(shown?.cpu)),
                     ("GPU", small(shown?.gpu)), ("内存", small(shown?.memory)), ("神经引擎", small(shown?.neural))]
        power?.show(watts(reading.system), cells.enumerated().flatMap { index, cell -> [Item] in
            let y = 37 + CGFloat(index / 2) * 17, right = index % 2 == 1
            return [Item(cell.0, .left(right ? 88 : 12), y, 10, .secondaryLabelColor), Item(cell.1, .right(right ? 12 : 97), y, 10)]
        })
    }
    static func speed(_ bytes: Double?) -> String {
        guard let bytes else { return "—" }
        return bytes < 999_500 ? String(format: "%.0f KB/s", bytes / 1e3) : bytes < 999.5e6 ? String(format: "%.1f MB/s", bytes / 1e6) : String(format: "%.1f GB/s", bytes / 1e9)
    }
    private func refreshActions() {
        for (action, button) in buttons {
            let problem = action.problem
            button.isEnabled = problem == nil
            let active = action.isOn
            button.state = active ? .on : .off
            button.toolTip = problem ?? action.detail
            if action.hasState { button.setAccessibilityValue(active ? "已开启" : "已关闭") }
            if action == .hideNotch {
                let paused = NotchStrip.shared.requested && !active
                button.title = paused ? "刘海遮罩暂停" : action.title
                if paused {
                    button.toolTip = "当前屏幕或菜单栏文字颜色不适合显示遮罩，条件恢复后自动启用。点击取消。"
                    button.setAccessibilityValue("已暂停，点击取消")
                }
            }
        }
    }

    // MARK: Actions

    @objc private func pickClock(_ sender: NSButton) {
        guard let sender = sender as? ClockButton else { return }
        chooseClock(sender.source)
        clocks.forEach { $0.update() }
    }
    @objc private func openApp(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        close()
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
    }
    @objc private func runAction(_ sender: NSButton) {
        guard let action = buttons.first(where: { $0.1 === sender })?.0 else { return }
        if action.closesPanel { close() }
        action.run()
        refreshActions()
        // Some system switches report their new state a moment later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refreshActions() }
    }
    @objc private func openManager() { openSettings(.features) }
    func openSettings(_ page: MainWindowController.Page? = nil) {
        close()
        appDelegate.showSettings()
        if let page { appDelegate.controller?.select(page) }
    }
    @objc private func showMore(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, action, key) in [("设置…", #selector(settingsItem), ","), ("关于 Minimix", #selector(aboutItem), "")] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Minimix", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        showingMenu = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
        showingMenu = false
    }
    @objc private func settingsItem() { openSettings() }
    @objc private func aboutItem() {
        close()
        NSApp.activate(ignoringOtherApps: true)
        appDelegate.showAbout()
    }
}
