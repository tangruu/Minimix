import Cocoa

private final class WideButton: NSButton {
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }
    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7) }
    override func draw(_ dirtyRect: NSRect) {
        (isHighlighted ? NSColor.secondarySystemFill : NSColor.tertiarySystemFill).setFill()
        shape.fill()
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            NSColor.separatorColor.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).stroke()
        }
        super.draw(dirtyRect)
    }
}

final class AboutWindow: NSWindow, NSWindowDelegate {
    static let repository = "https://github.com/tangruu/Minimix"

    /// Set once in Resources/Info.plist.
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }

    /// build.sh stores the local build time in CFBundleVersion as yyyyMMdd.HHmm.
    static var buildTime: String {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd.HHmm"
        guard let date = format.date(from: raw) else { return "未知" }
        format.locale = Locale(identifier: "zh_CN")
        format.dateFormat = "yyyy年M月d日 HH:mm"
        return format.string(from: date)
    }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 320, height: 392),
                   styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "关于 Minimix"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        backgroundColor = .textBackgroundColor
        delegate = self
        let root = contentView!

        let icon = NSImageView(frame: NSRect(x: 120, y: 268, width: 80, height: 80))
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        root.addSubview(icon)

        let name = NSTextField(labelWithString: "Minimix")
        name.font = .systemFont(ofSize: 26, weight: .semibold)
        name.alignment = .center
        name.frame = NSRect(x: 20, y: 226, width: 280, height: 34)
        root.addSubview(name)

        let version = NSTextField(labelWithString: Self.version)
        version.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        version.textColor = .secondaryLabelColor
        version.alignment = .center
        version.setAccessibilityLabel("版本 " + Self.version)
        let width = max(44, ceil(version.intrinsicContentSize.width) + 20)
        let pill = NSBox(frame: NSRect(x: (320 - width) / 2, y: 194, width: width, height: 24))
        pill.boxType = .custom
        pill.borderWidth = 0
        pill.cornerRadius = 7
        pill.fillColor = .tertiarySystemFill
        root.addSubview(pill)
        version.frame = NSRect(x: pill.frame.minX, y: 197, width: width, height: 18)
        root.addSubview(version)

        let built = NSTextField(labelWithString: "构建时间 " + Self.buildTime)
        built.font = .systemFont(ofSize: 13)
        built.textColor = .secondaryLabelColor
        built.alignment = .center
        built.isSelectable = true
        built.frame = NSRect(x: 20, y: 162, width: 280, height: 18)
        root.addSubview(built)

        for (title, path, y) in [("GitHub 主页", "", 92), ("反馈问题", "/issues", 48)] {
            let button = WideButton(title: title, target: self, action: #selector(open(_:)))
            button.isBordered = false
            button.contentTintColor = .labelColor
            button.font = .systemFont(ofSize: 13)
            button.identifier = .init(path)
            button.toolTip = Self.repository + path
            button.frame = NSRect(x: 64, y: CGFloat(y), width: 192, height: 30)
            root.addSubview(button)
        }
        recalculateKeyViewLoop()
        center()
    }
    @objc private func open(_ sender: NSButton) {
        guard let url = URL(string: Self.repository + (sender.identifier?.rawValue ?? "")) else { return }
        NSWorkspace.shared.open(url)
    }
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
    func windowWillClose(_ notification: Notification) {
        // AppKit can retain a closed key window. Drop its controls and icon immediately.
        makeFirstResponder(nil)
        contentView = nil
        delegate = nil
        appDelegate.about = nil
    }
}
