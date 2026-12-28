import Cocoa
import Carbon
import ScreenCaptureKit

/// A target lives only for the duration of one invocation. Never persist window titles.
private struct WindowTarget {
    let app: NSRunningApplication
    let title: String
    let element: AXUIElement?
    let local: NSWindow?
    let order: Int
    let focused: Bool
    let number: CGWindowID?
    let minimized: Bool

    var name: String { app.localizedName ?? app.bundleIdentifier ?? "应用" }

    // Strip only a matching app suffix. Keep separators within page and document titles.
    func caption(appName: String) -> String {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return appName }
        if let suffix = text.range(of: appName, options: [.backwards, .anchored, .caseInsensitive]) {
            let prefix = text[..<suffix.lowerBound]
            for separator in [" - ", " – ", " — ", " | ", " · "] where prefix.hasSuffix(separator) {
                let page = prefix.dropLast(separator.count).trimmingCharacters(in: .whitespacesAndNewlines)
                if !page.isEmpty { return page }
            }
        }
        return text
    }

    func activate() {
        if let local {
            if local.isMiniaturized { local.deminiaturize(nil) }
            guard local.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            local.makeKeyAndOrderFront(nil)
            return
        }
        guard !app.isTerminated else { return }
        if let element {
            if minimized { AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            let owner = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(owner, 0.15)
            AXUIElementSetAttributeValue(owner, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            if AXUIElementPerformAction(element, kAXRaiseAction as CFString) != .success {
                NSSound.beep()
            }
            return
        }
        let workspace = NSWorkspace.shared
        guard workspace.frontmostApplication != app else { return }
        // A nonactivating panel cannot yield the foreground app's activation.
        // Use Launch Services only when the URL identifies a single running instance.
        guard let url = app.bundleURL,
              !workspace.runningApplications.contains(where: { $0 != app && $0.bundleURL == url }) else {
            if !app.activate(options: []) { NSSound.beep() }
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        config.allowsRunningApplicationSubstitution = false
        config.addsToRecentItems = false
        config.promptsUserIfNeeded = false
        workspace.openApplication(at: url, configuration: config) { instance, error in
            if error != nil || instance != app { NSSound.beep() }
        }
    }

    private static func attribute<T>(_ element: AXUIElement, _ key: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value as? T
    }

    // Match the public window-server stacking order to accessibility windows by
    // process and bounds. Keep overlapping windows distinct, even with identical titles.
    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let origin: AXValue = attribute(element, kAXPositionAttribute),
              let dimensions: AXValue = attribute(element, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(origin, .cgPoint, &point), AXValueGetValue(dimensions, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func list(apps: [NSRunningApplication], front: pid_t?, trusted: Bool, cancelled: () -> Bool) -> (windows: [WindowTarget], order: [Int: Int]) {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var bounds: [pid_t: [(Int, CGRect, CGWindowID)]] = [:]
        var orderByNumber: [Int: Int] = [:]
        for (index, row) in info.enumerated() {
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  let rect = row[kCGWindowBounds as String] as? NSDictionary,
                  let box = CGRect(dictionaryRepresentation: rect), box.width >= 24, box.height >= 24 else { continue }
            guard let id = row[kCGWindowNumber as String] as? CGWindowID else { continue }
            bounds[pid, default: []].append((index, box, id))
            if let number = row[kCGWindowNumber as String] as? Int { orderByNumber[number] = index }
        }
        var targets: [WindowTarget] = []
        for app in apps {
            if cancelled() { return ([], [:]) }
            let pid = app.processIdentifier
            var available = bounds[pid] ?? []
            if pid == getpid() {
                // Local AppKit objects are handled on the main thread after enumeration.
                continue
            }
            // Without AX permission only public application activation is available.
            // Never redirect a chosen window to a guessed window in the same app.
            if !trusted {
                targets.append(WindowTarget(app: app, title: "", element: nil, local: nil,
                    order: available.first?.0 ?? info.count + targets.count, focused: pid == front,
                    number: nil, minimized: false))
                continue
            }
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, 0.15)
            guard let windows: [AXUIElement] = attribute(application, kAXWindowsAttribute) else { continue }
            let current: AXUIElement? = pid == front ? attribute(application, kAXFocusedWindowAttribute) : nil
            for window in windows {
                if cancelled() { return ([], [:]) }
                AXUIElementSetMessagingTimeout(window, 0.15)
                if attribute(window, kAXMinimizedAttribute) == true {
                    let title: String = attribute(window, kAXTitleAttribute) ?? ""
                    targets.append(WindowTarget(app: app, title: title, element: window, local: nil,
                        order: info.count + targets.count, focused: false, number: nil, minimized: true))
                    continue
                }
                guard !available.isEmpty, let rect = frame(window),
                      let index = available.firstIndex(where: {
                          let box = $0.1
                          return abs(box.minX - rect.minX) <= 2 && abs(box.minY - rect.minY) <= 2 &&
                              abs(box.width - rect.width) <= 2 && abs(box.height - rect.height) <= 2
                      }) else { continue }
                let title: String = attribute(window, kAXTitleAttribute) ?? ""
                let match = available.remove(at: index)
                targets.append(WindowTarget(app: app, title: title, element: window, local: nil,
                    order: match.0, focused: current.map { CFEqual(window, $0) } ?? false,
                    number: match.2, minimized: false))
            }
        }
        return (targets, orderByNumber)
    }
}

enum SwitcherPreview {
    enum Size: Int, CaseIterable {
        case small, medium, large
        var title: String { ["小", "中", "大"][rawValue] }
        var iconSide: CGFloat { [48, 64, 84][rawValue] }
        var captionIconSide: CGFloat { [14, 18, 22][rawValue] }
        var appWidth: CGFloat { [112, 136, 164][rawValue] }
        var dimensions: NSSize {
            let width: CGFloat = [140, 180, 238][rawValue]
            return NSSize(width: width, height: floor(width * 0.68))
        }
    }
    static var size: Size {
        get { (prefs.object(forKey: "SwitcherSize") as? Int).flatMap(Size.init(rawValue:)) ?? .medium }
        set { if size != newValue { prefs.set(newValue.rawValue, forKey: "SwitcherSize") } }
    }
    static let delays = [0, 100, 200, 300, 500, 750, 1000]
    static var delay: Int {
        get {
            guard let value = prefs.object(forKey: "SwitcherDelayMS") as? Int, delays.contains(value) else { return 200 }
            return value
        }
        set { if delays.contains(newValue), newValue != delay { prefs.set(newValue, forKey: "SwitcherDelayMS") } }
    }

    static func sample(appsOnly: Bool, showThumbnail: Bool) -> NSView {
        WindowListPanel.sample(size, appsOnly: appsOnly, showThumbnail: showThumbnail)
    }
}

final class WindowSwitcher {
    private static var active: WindowSwitcher?
    static func dismiss() {
        active?.cancel()
        active = nil
    }
    static func advance(reverse: Bool = false) {
        guard enabled, !SessionActivity.shared.paused else { return }
        if let active { active.move(reverse ? -1 : 1); return }
        let session = WindowSwitcher()
        active = session
        session.present(holding: HotKey.windows.heldModifiers, reverse: reverse)
    }
    static var enabled: Bool {
        get { prefs.bool(forKey: "EnableWindowSwitcher") }
        set { prefs.set(newValue, forKey: "EnableWindowSwitcher") }
    }

    private var panel: WindowListPanel?
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var request: BlockOperation?
    private var targets: [WindowTarget] = []
    private var index = 0
    private var held: NSEvent.ModifierFlags = []
    private var monitor: Any?
    private var global: Any?
    private var spaceObserver: NSObjectProtocol?
    private var acceptWhenReady = false

    private func present(holding modifiers: NSEvent.ModifierFlags, reverse: Bool) {
        PanelController.shared.close()
        let trusted = PermissionGuide.accessibilityAllowed
        let workspace = NSWorkspace.shared
        let front = workspace.frontmostApplication?.processIdentifier
        let apps = workspace.runningApplications.filter { $0.activationPolicy == .regular && !$0.isHidden && !$0.isTerminated }
        let local = NSApp.windows.filter { ($0.isMiniaturized || ($0.isVisible && $0.isOnActiveSpace)) && !($0 is NSPanel) && $0.level == .normal }
        held = modifiers
        index = reverse ? -1 : 0
        observe()
        checkRelease(NSEvent.modifierFlags)
        let work = BlockOperation()
        work.addExecutionBlock { [weak self, weak work] in
            let result = WindowTarget.list(apps: apps, front: front, trusted: trusted, cancelled: { work?.isCancelled != false })
            DispatchQueue.main.async { [weak self] in
                guard let self, Self.active === self else { return }
                request = nil
                targets = result.windows
                for window in local where window.isVisible || window.isMiniaturized {
                    let order = result.order[window.windowNumber] ?? Int.max
                    let row = WindowTarget(app: .current, title: window.title, element: nil, local: window, order: order, focused: window.isKeyWindow, number: CGWindowID(exactly: window.windowNumber), minimized: window.isMiniaturized)
                    targets.append(row)
                }
                targets.sort { $0.order < $1.order }
                guard !targets.isEmpty else { cancel(); NSSound.beep(); return }
                if let current = targets.firstIndex(where: { $0.focused }) {
                    targets.insert(targets.remove(at: current), at: 0)
                }
                if !reverse && targets.first?.app.processIdentifier == front { index += 1 }
                index = Self.wrapped(index, count: targets.count)
                if acceptWhenReady { accept(); return }
                let list = WindowListPanel(appsOnly: !trusted)
                list.choose = { [weak self] in self?.accept($0) }
                list.lostFocus = { [weak self] in self?.cancel() }
                panel = list
                draw()
                list.makeKeyAndOrderFront(nil)
                checkRelease(NSEvent.modifierFlags)
            }
        }
        request = work
        queue.addOperation(work)
    }

    static func wrapped(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (index % count + count) % count
    }

    private func move(_ delta: Int) {
        index += delta
        guard !targets.isEmpty else { return }
        index = Self.wrapped(index, count: targets.count)
        draw()
    }

    private func draw() {
        panel?.render(targets, selection: index)
    }

    private func checkRelease(_ flags: NSEvent.ModifierFlags) {
        guard !held.isEmpty, !flags.isSuperset(of: held) else { return }
        if targets.isEmpty { acceptWhenReady = true } else { accept() }
    }

    private func observe() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .flagsChanged { checkRelease(event.modifierFlags); return event }
            if event.type != .keyDown {
                if event.window !== panel { cancel() }
                return event
            }
            switch Int(event.keyCode) {
            case kVK_Escape: cancel()
            case kVK_LeftArrow: move(-1)
            case kVK_RightArrow: move(1)
            case kVK_UpArrow: move(-(panel?.columns ?? 1))
            case kVK_DownArrow: move(panel?.columns ?? 1)
            case kVK_Tab: move(event.modifierFlags.contains(.shift) ? -1 : 1)
            case kVK_Return, kVK_ANSI_KeypadEnter: accept()
            default: return event
            }
            return nil
        }
        global = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            if event.type == .flagsChanged { self?.checkRelease(event.modifierFlags) }
            else { self?.cancel() }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in self?.cancel() }
    }

    func accept(_ chosen: Int? = nil) {
        let item = chosen ?? index
        guard targets.indices.contains(item) else { acceptWhenReady = true; return }
        let target = targets[item]
        cancel()
        DispatchQueue.main.async {
            guard Self.active == nil, Self.enabled, !SessionActivity.shared.paused else { return }
            target.activate()
        }
    }

    func cancel() {
        request?.cancel()
        request = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let global { NSEvent.removeMonitor(global) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        monitor = nil
        global = nil
        spaceObserver = nil
        panel?.lostFocus = nil
        panel?.stopPreviews()
        panel?.orderOut(nil)
        panel = nil
        targets = []
        held = []
        acceptWhenReady = false
        if Self.active === self { Self.active = nil }
    }
}

/// One page at a time, with a centered last row. The panel owns all preview images.
private final class WindowListPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var choose: ((Int) -> Void)?
    var lostFocus: (() -> Void)?
    override func resignKey() {
        super.resignKey()
        DispatchQueue.main.async { [weak self] in
            guard let self, !isKeyWindow else { return }
            lostFocus?()
        }
    }
    private(set) var columns = 1
    private let surface = NSView()
    private let tint = NSView()
    private var cardColor = NSColor.quaternaryLabelColor
    private var tiles: [Tile] = []
    private var page = -1
    private var previews: Task<Void, Never>?
    private let area: NSRect
    private let appsOnly: Bool

    init(appsOnly: Bool) {
        self.appsOnly = appsOnly
        area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? .main)?.visibleFrame ?? .zero
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        title = "多窗口切换"
        let radius: CGFloat = 20
        surface.wantsLayer = true
        surface.layer?.cornerRadius = radius
        surface.layer?.masksToBounds = true
        contentView = surface
        // Each invocation gets the latest slider value. Keep the tint below the tiles.
        tint.frame = surface.bounds
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        let workspace = NSWorkspace.shared
        // Keep the rounded backdrop drawable at zero, just as at the first slider step.
        let minimum: CGFloat = workspace.accessibilityDisplayShouldIncreaseContrast ? 0.8 : 0.01
        let opacity = workspace.accessibilityDisplayShouldReduceTransparency
            ? 1 : max(minimum, CGFloat(AppStyle.windowOpacity) / 100)
        surface.effectiveAppearance.performAsCurrentDrawingAppearance {
            tint.layer?.backgroundColor = AppStyle.canvas.withAlphaComponent(opacity).cgColor
            let base = NSColor.quaternaryLabelColor
            cardColor = base.withAlphaComponent(base.alphaComponent * (0.3 + 0.7 * min(1, opacity / 0.4)))
        }
        surface.addSubview(tint)
    }

    // Install blur after the panel has a real frame and window number. A popover
    // material underneath the tint would stay gray even at zero slider opacity.
    private func installBlur() {
        guard tint.layer?.backgroundColor?.alpha != 1, !WindowBlur.set(48, on: self) else { return }
        let material = NSVisualEffectView(frame: surface.bounds)
        material.autoresizingMask = [.width, .height]
        material.material = .fullScreenUI
        material.state = .active
        material.blendingMode = .behindWindow
        let radius = surface.layer?.cornerRadius ?? 20
        let mask = NSImage(size: NSSize(width: 2 * radius + 1, height: 2 * radius + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        material.maskImage = mask
        surface.addSubview(material, positioned: .below, relativeTo: tint)
    }

    func render(_ list: [WindowTarget], selection: Int) {
        let option = SwitcherPreview.size
        let width = appsOnly ? option.appWidth : option.dimensions.width
        let height = option.dimensions.height
        let gap: CGFloat = appsOnly ? 6 : 10
        let inset: CGFloat = appsOnly ? 14 : 16
        let maxColumns = max(1, min(appsOnly ? 8 : 6, Int((area.width - 70) / (width + gap))))
        let maxRows = max(1, min(4, Int((area.height - 100) / (height + gap))))
        let capacity = maxRows * maxColumns
        let start = selection / capacity * capacity
        if page != start {
            stopPreviews()
            let firstPage = page == -1
            page = start
            tiles.forEach { $0.removeFromSuperview() }
            tiles.removeAll()
            let count = min(capacity, list.count - start)
            let rows = (count + maxColumns - 1) / maxColumns
            columns = appsOnly ? min(count, maxColumns) : (count + rows - 1) / rows
            let gridWidth = CGFloat(columns) * (width + gap) - gap
            let w = gridWidth + 2 * inset
            let h = CGFloat(rows) * (height + gap) - gap + 2 * inset
            setFrame(NSRect(x: area.midX - w/2, y: area.midY - h/2, width: w, height: h).integral, display: false)
            if firstPage { installBlur() }
            invalidateShadow()
            var jobs: [(CGWindowID, pid_t, Int)] = []
            for offset in 0..<count {
                let row = offset / columns
                let inRow = min(columns, count - row * columns)
                let rowWidth = CGFloat(inRow) * (width + gap) - gap
                let x = (w - rowWidth) / 2 + CGFloat(offset % columns) * (width + gap)
                let y = h - inset - height - CGFloat(row) * (height + gap)
                let target = list[start + offset]
                let tile = Tile(target, option: option, cardColor: cardColor, frame: NSRect(x: x, y: y, width: width, height: height))
                tile.tag = start + offset
                tile.target = self
                tile.action = #selector(selectTile(_:))
                surface.addSubview(tile)
                tiles.append(tile)
                if !target.minimized, let number = target.number { jobs.append((number, target.app.processIdentifier, offset)) }
            }
            if !appsOnly && prefs.bool(forKey: "SwitcherThumbnails"), !jobs.isEmpty {
                jobs.sort { abs($0.2 - (selection - start)) < abs($1.2 - (selection - start)) }
                loadPreviews(jobs, width: width - 20, height: height - 47)
            }
        }
        for tile in tiles { tile.isCurrentChoice = tile.tag == selection }
        NSAccessibility.post(element: tiles[selection - start], notification: .focusedUIElementChanged)
    }

    @objc private func selectTile(_ sender: Tile) { choose?(sender.tag) }
    func stopPreviews() {
        previews?.cancel()
        previews = nil
    }

    // No capture stream. Fetch a single scaled still for each visible tile.
    private func loadPreviews(_ jobs: [(CGWindowID, pid_t, Int)], width: CGFloat, height: CGFloat) {
        previews = Task { @MainActor [weak self] in
            let delay = SwitcherPreview.delay
            if delay > 0 {
                do { try await Task.sleep(for: .milliseconds(delay)) }
                catch { return }
            }
            guard !Task.isCancelled, self != nil, PermissionGuide.captureAllowed,
                  let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return }
            for (id, pid, offset) in jobs {
                guard !Task.isCancelled, self != nil else { return }
                guard let window = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == pid }),
                      window.frame.width > 0, window.frame.height > 0 else { continue }
                let scale = min(width / window.frame.width, height / window.frame.height) * 2
                let config = SCStreamConfiguration()
                config.width = max(1, Int(window.frame.width * scale))
                config.height = max(1, Int(window.frame.height * scale))
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                let filter = SCContentFilter(desktopIndependentWindow: window)
                guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                      !Task.isCancelled else { continue }
                self?.tiles[offset].setPreview(image)
            }
        }
    }

    static func sample(_ option: SwitcherPreview.Size, appsOnly: Bool, showThumbnail: Bool) -> NSView {
        var size = option.dimensions
        if appsOnly { size.width = option.appWidth }
        let example = WindowTarget(app: .current, title: "Minimix", element: nil, local: nil,
                                   order: 0, focused: false, number: nil, minimized: false)
        let tile = Tile(example, option: option, frame: NSRect(origin: .zero, size: size))
        tile.isCurrentChoice = true
        tile.refusesFirstResponder = true
        tile.setAccessibilityRole(.image)
        tile.setAccessibilityLabel("缩略图大小示例")
        if !appsOnly && showThumbnail { tile.showExample() }
        return tile
    }

    private final class Tile: NSButton {
        private let cardColor: NSColor
        private let option: SwitcherPreview.Size
        private let picture = NSImageView()
        private let label = NSTextField(labelWithString: "")
        var isCurrentChoice = false {
            didSet {
                guard isCurrentChoice != oldValue else { return }
                layer?.borderWidth = isCurrentChoice ? (NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 3 : 2) : 0
                layer?.borderColor = NSColor.controlAccentColor.cgColor
                layer?.backgroundColor = (isCurrentChoice ? NSColor.controlAccentColor.withAlphaComponent(0.15) : cardColor).cgColor
                setAccessibilityValue(isCurrentChoice ? "已选中" : "")
            }
        }
        init(_ window: WindowTarget, option: SwitcherPreview.Size, cardColor: NSColor = .quaternaryLabelColor, frame: NSRect) {
            self.cardColor = cardColor
            self.option = option
            super.init(frame: frame)
            title = ""
            isBordered = false
            focusRingType = .none
            wantsLayer = true
            layer?.cornerRadius = 12
            layer?.cornerCurve = .continuous
            layer?.backgroundColor = cardColor.cgColor
            let appName = window.name
            let caption = window.caption(appName: appName)
            let status = window.minimized ? "已最小化 · " : ""
            picture.imageScaling = .scaleProportionallyUpOrDown
            picture.image = window.app.icon
            addSubview(picture)
            label.stringValue = status + caption
            label.font = .systemFont(ofSize: frame.width < 120 ? 12 : 13, weight: .medium)
            label.lineBreakMode = .byTruncatingTail
            label.alignment = .center
            label.frame = NSRect(x: 5, y: frame.height - 29, width: frame.width - 10, height: 18)
            addSubview(label)
            let size = option.iconSide
            picture.frame = NSRect(x: floor((frame.width - size)/2), y: floor((frame.height - 30 - size)/2), width: size, height: size)
            let fullTitle = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if fullTitle.isEmpty || fullTitle == appName {
                toolTip = status + appName
            } else if caption != fullTitle {
                toolTip = status + fullTitle
            } else {
                toolTip = status + appName + " · " + fullTitle
            }
            setAccessibilityLabel(toolTip)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
        // Only a window screenshot needs a separate app icon in its caption.
        private func preparePreview() {
            let side = option.captionIconSide
            let offset = side + 4
            let textWidth = min(ceil(label.intrinsicContentSize.width), bounds.width - offset - 20)
            let x = floor((bounds.width - textWidth - offset) / 2)
            let icon = NSImageView(frame: NSRect(x: x, y: label.frame.midY - side / 2, width: side, height: side))
            icon.image = picture.image
            icon.imageScaling = .scaleProportionallyUpOrDown
            addSubview(icon)
            label.frame = NSRect(x: x + offset, y: label.frame.minY, width: textWidth, height: 18)
            picture.frame = previewFrame
        }
        func showExample() {
            preparePreview()
            picture.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
            picture.contentTintColor = .controlAccentColor
        }
        private var previewFrame: NSRect {
            NSRect(x: 10, y: 10, width: bounds.width - 20, height: bounds.height - 47)
        }
        func setPreview(_ image: CGImage) {
            preparePreview()
            picture.image = NSImage(cgImage: image, size: .zero)
        }
    }
}
