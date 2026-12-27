import Cocoa

/// Covers every display for cleaning. Screen cleaning ends on any click or key.
/// Keyboard cleaning ignores keys and ends with a click or after 60 seconds, so the keyboard can never stay blocked.
final class CleaningMode: NSObject {
    private(set) static var active: CleaningMode?
    static func start(keyboard: Bool) {
        guard active == nil else { return }
        active = CleaningMode(keyboard)
        active?.begin()
    }

    private final class Cover: NSWindow {
        var ignoresKeys = false
        var finish: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func sendEvent(_ event: NSEvent) {
            switch event.type {
            case .keyDown, .keyUp, .flagsChanged: if !ignoresKeys && event.type == .keyDown { finish() }
            case .leftMouseDown where !ignoresKeys, .rightMouseDown where !ignoresKeys: finish()
            default: super.sendEvent(event)
            }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool { true }
    }

    /// Large enough to hit at once with the pointer, the only way out while the keyboard is paused.
    private final class FinishButton: NSButton {
        override var intrinsicContentSize: NSSize { NSSize(width: 280, height: 72) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 36, yRadius: 36).fill() }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.controlAccentColor.setFill()
            let shape = NSBezierPath(roundedRect: bounds, xRadius: 36, yRadius: 36)
            shape.fill()
            if isHighlighted { NSColor.black.withAlphaComponent(0.2).setFill(); shape.fill() }
            let text = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 26, weight: .semibold), .foregroundColor: NSColor.white]
            let size = (title as NSString).size(withAttributes: text)
            (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: text)
        }
    }

    private let keyboard: Bool
    private var covers: [Cover] = []
    private var timer: Timer?
    private var remaining = 60
    private var counters: [NSTextField] = []
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var options: NSApplication.PresentationOptions = []
    private var previous: NSRunningApplication?
    private var observer: NSObjectProtocol?

    private init(_ keyboard: Bool) { self.keyboard = keyboard }

    private func begin() {
        previous = NSWorkspace.shared.frontmostApplication
        options = NSApp.presentationOptions
        for screen in NSScreen.screens {
            let cover = Cover(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            cover.setFrame(screen.frame, display: false)
            cover.isReleasedWhenClosed = false
            cover.level = .screenSaver
            cover.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            cover.isOpaque = !keyboard
            cover.backgroundColor = keyboard ? NSColor.black.withAlphaComponent(0.8) : .black
            cover.ignoresKeys = keyboard
            cover.finish = { [weak self] in self?.end() }
            cover.contentView = message()
            covers.append(cover)
        }
        NSApp.activate(ignoringOtherApps: true)
        covers.forEach { $0.orderFrontRegardless() }
        covers.first?.makeKey()
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableHideApplication]
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.end() }
        if keyboard { block() }
        let timer = Timer(timeInterval: keyboard ? 1 : 3, repeats: keyboard) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    private func tick() {
        guard keyboard else {
            // Leave a completely black screen once the hint has been read.
            covers.forEach { $0.contentView?.subviews.forEach { $0.isHidden = true } }
            NSCursor.setHiddenUntilMouseMoves(true)
            return
        }
        remaining -= 1
        counters.forEach { $0.stringValue = "\(remaining) 秒后自动恢复" }
        if remaining <= 0 { end() }
    }
    @objc func end() {
        timer?.invalidate()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        NSApp.presentationOptions = options
        covers.forEach { $0.close() }
        covers = []
        previous?.activate()
        Self.active = nil
    }

    /// With Accessibility permission, volume, brightness and system shortcuts are blocked too.
    private func block() {
        guard PermissionGuide.accessibilityAllowed else { return }
        let types: [UInt32] = [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue, CGEventType.flagsChanged.rawValue, 14]
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: types.reduce(0) { $0 | CGEventMask(1) << $1 }, callback: { _, _, _, _ in nil }, userInfo: nil)
        guard let tap else { return }
        tapSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
    }
    @objc private func authorize() {
        end()
        appDelegate.showSettings()
        if let parent = appDelegate.controller?.window { PermissionGuide.present(on: parent) }
    }

    private func message() -> NSView {
        let root = NSView()
        func text(_ string: String, _ size: CGFloat, _ alpha: CGFloat) -> NSTextField {
            let label = NSTextField(labelWithString: string)
            label.font = .monospacedDigitSystemFont(ofSize: size, weight: size > 20 ? .semibold : .regular)
            label.textColor = NSColor.white.withAlphaComponent(alpha)
            return label
        }
        var views: [NSView] = []
        if keyboard {
            let button = FinishButton(title: "结束清洁", target: self, action: #selector(end))
            let counter = text("\(remaining) 秒后自动恢复", 18, 0.8)
            counters.append(counter)
            views = [text("键盘已暂停，可以开始清洁", 32, 1), counter, button]
            if !PermissionGuide.accessibilityAllowed {
                let more = NSButton(title: "前往权限管理开启辅助功能…", target: self, action: #selector(authorize))
                more.isBordered = false
                more.contentTintColor = .white
                views += [text("音量、亮度等功能键和部分系统快捷键仍会生效。电源键始终有效。", 13, 0.7), more]
            } else { views.append(text("电源键始终有效。", 13, 0.7)) }
        } else { views = [text("点击或按任意键退出", 16, 0.6)] }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = 14
        if keyboard { stack.setCustomSpacing(30, after: views[1]); stack.setCustomSpacing(30, after: views[2]) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: root.centerXAnchor), stack.centerYAnchor.constraint(equalTo: root.centerYAnchor)])
        return root
    }
}
