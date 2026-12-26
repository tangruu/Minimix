import Cocoa

/// A rounded card with drawn text and an optional chart, shared by the menu bar panel and the dashboard.
final class StatCard: NSView {
    /// One piece of text, placed by the vertical center of its line.
    struct Item {
        enum Align { case left(CGFloat = 12), right(CGFloat = 12), center }
        let text: String
        let align: Align
        let y: CGFloat
        var size: CGFloat = 11
        var color = NSColor.labelColor
        var symbol: String?
        init(_ text: String, _ align: Align, _ y: CGFloat, _ size: CGFloat = 11, _ color: NSColor = .labelColor, symbol: String? = nil) {
            (self.text, self.align, self.y, self.size, self.color, self.symbol) = (text, align, y, size, color, symbol)
        }
    }
    struct Series { let color: NSColor; let name: String; var values: [Double] = []; var latest: Double? }
    static let points = 50
    static let blue = NSColor(srgbRed: 0.333, green: 0.667, blue: 0.949, alpha: 1)
    static let red = NSColor(srgbRed: 0.902, green: 0.286, blue: 0.325, alpha: 1)
    static let teal = NSColor(srgbRed: 0.275, green: 0.784, blue: 0.784, alpha: 1)
    /// The accent color, lightened on dark cards so small text stays readable.
    static let accent = NSColor(name: nil) { $0.isDark ? NSColor.controlAccentColor.blended(withFraction: 0.35, of: .white) ?? .controlAccentColor : .controlAccentColor }
    static let gray = NSColor(name: nil) { NSColor(white: $0.isDark ? 0.68 : 0.47, alpha: 1) }
    static let plot = NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.045) }

    enum Icon { case symbol(String), chip(String) }
    private let title: String
    private let icon: Icon
    private let action: (() -> Void)?
    var fill = AppStyle.surface
    var heading: String? { didSet { if heading != oldValue { needsDisplay = true } } }
    private var trailing = ""
    private var items: [Item] = []
    private var share: Double?
    var compactChart = false
    private(set) var series: [Series] = []

    init(_ title: String, icon: Icon, action: (() -> Void)? = nil) {
        (self.title, self.icon, self.action) = (title, icon, action)
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(action == nil ? .staticText : .button)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// `trailing` is the accent text at the end of the title line, `bar` the filled share of an optional bar.
    func show(_ trailing: String, _ items: [Item], bar: Double? = nil) {
        (self.trailing, self.items, share) = (trailing, items, bar)
        let legend = series.map { $0.name + " " + Self.percent($0.latest) }
        setAccessibilityLabel(([(heading ?? title) + " " + trailing] + items.map(\.text) + legend).joined(separator: "，"))
        needsDisplay = true
    }
    /// Stacked areas. All values are shares from 0 to 1.
    func chart(_ series: [(String, NSColor)]) { self.series = series.map { Series(color: $0.1, name: $0.0) } }
    /// `scale` keeps a stack of independent percentages inside the chart. The legend shows the plain values.
    func add(_ values: [Double?], scale: Double = 1) {
        for index in series.indices where index < values.count {
            series[index].latest = values[index]
            guard let value = values[index] else { continue }
            series[index].values.append(min(1, max(0, value)) * scale)
            if series[index].values.count > Self.points { series[index].values.removeFirst() }
        }
    }
    private static func percent(_ value: Double?) -> String { value.map { String(format: "%.0f%%", $0 * 100) } ?? "—" }

    override var acceptsFirstResponder: Bool { action != nil }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 15, yRadius: 15).fill() }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() } }
    override func keyDown(with event: NSEvent) {
        if let action, event.charactersIgnoringModifiers == " " { action() } else { super.keyDown(with: event) }
    }
    override func accessibilityPerformPress() -> Bool { action?(); return action != nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 15, yRadius: 15)
        fill.setFill()
        shape.fill()
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { NSColor.separatorColor.setStroke(); shape.stroke() }
        drawIcon()
        let room = bounds.width - 32 - 12 - (trailing.isEmpty ? 0 : draw(Item(trailing, .right(), 18, 12, Self.accent)) + 6)
        draw(Item(heading ?? title, .left(32), 18, 13), limit: room)
        items.forEach { draw($0) }
        if let share {
            let track = NSRect(x: 10, y: 50, width: bounds.width - 20, height: 8), outline = NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4)
            Self.plot.setFill()
            outline.fill()
            NSColor.labelColor.withAlphaComponent(0.12).setStroke()
            outline.lineWidth = 0.5
            outline.stroke()
            NSColor.controlAccentColor.setFill()
            let width = track.width * min(1, max(0, share))
            if width > 0 { NSBezierPath(roundedRect: NSRect(x: 10, y: 50, width: max(8, width), height: 8), xRadius: 4, yRadius: 4).fill() }
        }
        guard !series.isEmpty else { return }
        if compactChart {
            drawPlot(NSRect(x: 10, y: 49, width: bounds.width - 20, height: bounds.height - 59))
            return
        }
        drawPlot(NSRect(x: 10, y: 50, width: bounds.width - 20, height: bounds.height - 114))
        for (index, item) in series.enumerated() {
            let y = bounds.height - 43 + CGFloat(index) * 13
            item.color.setFill()
            NSBezierPath(roundedRect: NSRect(x: 10, y: y - 5, width: 10, height: 10), xRadius: 2, yRadius: 2).fill()
            draw(Item(item.name, .left(25), y, 10))
            draw(Item(Self.percent(item.latest), .right(), y, 10))
        }
    }
    @discardableResult private func draw(_ item: Item, limit: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = item.text as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: item.size, weight: .regular), .foregroundColor: item.color, .paragraphStyle: style]
        let size = text.size(withAttributes: attributes), width = min(ceil(size.width), limit)
        let image = item.symbol.flatMap { NSImage.symbol($0, item.size, .regular, Self.gray) }
        let lead = image == nil ? 0 : item.size + 6
        let x: CGFloat
        switch item.align {
        case .left(let inset): x = inset
        case .right(let inset): x = bounds.width - inset - width - lead
        case .center: x = (bounds.width - width - lead) / 2
        }
        if let image {
            image.draw(in: NSRect(x: x + (item.size - image.size.width) / 2, y: item.y - image.size.height / 2, width: image.size.width, height: image.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        text.draw(in: NSRect(x: x + lead, y: item.y - size.height / 2, width: width, height: size.height), withAttributes: attributes)
        return width
    }
    private func drawIcon() {
        let center = NSPoint(x: 17.5, y: 18), color = Self.gray
        switch icon {
        case .symbol(let name):
            guard let image = NSImage.symbol(name, name.hasPrefix("battery") ? 10.5 : 13.5, .regular, color) else { return }
            image.draw(in: NSRect(x: center.x - image.size.width / 2, y: center.y - image.size.height / 2, width: image.size.width, height: image.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .chip(let name):
            // A chip outline with its name inside and pins around it.
            let body = NSRect(x: center.x - 7, y: center.y - 4.5, width: 14, height: 9), pins = NSBezierPath()
            for x in stride(from: body.minX + 2.5, through: body.maxX - 2, by: 3) {
                pins.move(to: NSPoint(x: x, y: body.minY - 2)); pins.line(to: NSPoint(x: x, y: body.minY))
                pins.move(to: NSPoint(x: x, y: body.maxY)); pins.line(to: NSPoint(x: x, y: body.maxY + 2))
            }
            color.setStroke()
            pins.lineWidth = 1
            pins.stroke()
            let outline = NSBezierPath(roundedRect: body, xRadius: 1.8, yRadius: 1.8)
            outline.lineWidth = 1
            outline.stroke()
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 4.8, weight: .bold), .foregroundColor: color]
            let size = (name as NSString).size(withAttributes: attributes)
            (name as NSString).draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attributes)
        }
    }
    private func drawPlot(_ area: NSRect) {
        guard area.height > 4 else { return }
        let frame = NSBezierPath(roundedRect: area, xRadius: 4, yRadius: 4)
        Self.plot.setFill()
        frame.fill()
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        frame.addClip()
        let step = area.width / CGFloat(Self.points - 1)
        // The newest value sits at the right edge.
        func point(_ index: Int, _ count: Int, _ value: Double) -> NSPoint {
            NSPoint(x: area.maxX - CGFloat(count - 1 - index) * step, y: area.maxY - CGFloat(min(1, value)) * area.height)
        }
        var base = [Double](repeating: 0, count: Self.points)
        for item in series where item.values.count > 1 {
            let count = item.values.count, path = NSBezierPath()
            path.move(to: point(0, count, base[0]))
            for index in 0..<count { path.line(to: point(index, count, base[index] + item.values[index])) }
            for index in (0..<count).reversed() { path.line(to: point(index, count, base[index])) }
            path.close()
            item.color.setFill()
            path.fill()
            for index in 0..<count { base[index] += item.values[index] }
        }
    }
}

/// Detailed CPU and GPU cards in the menu bar panel.
extension StatCard {
    static func fan() -> StatCard {
        let card = StatCard("风扇", icon: .symbol("fanblades"))
        card.showFan(nil)
        return card
    }

    func showFan(_ rpm: Int?) {
        if let rpm {
            show("", [Item("\(rpm) RPM", .center, 52, 15, Self.accent)])
        } else {
            show("", [Item(SystemStats.fanlessAir ? "无风扇" : "暂无读数", .center, 52, 12, .secondaryLabelColor)])
        }
    }

    static func cpu(_ action: (() -> Void)? = nil) -> StatCard {
        let card = StatCard("CPU", icon: .symbol("cpu"), action: action)
        card.chart([("用户", blue), ("系统", red), ("闲置", plot)])
        card.showCPU(nil, nil)
        return card
    }
    static func gpu(_ action: (() -> Void)? = nil) -> StatCard {
        let card = StatCard("GPU", icon: .chip("GPU"), action: action)
        card.chart([("利用率", blue), ("渲染利用率", red), ("Tiler 利用率", teal)])
        card.showGPU(nil)
        return card
    }
    func showCPU(_ load: SystemSnapshot.CPU?, _ temperature: Double?) {
        if let load { add([load.user, load.system]); series[2].latest = load.idle }
        show("", [Item(SystemStats.chip, .left(), 36.5, 10), Item(temperature.map(Temperature.text) ?? "—", .right(), 37.5, 12, Self.accent)])
    }
    func showGPU(_ load: SystemSnapshot.GPU?) {
        // The three overlap, so a third of each keeps a full stack at 100%.
        if let load { add([load.device, load.renderer, load.tiler], scale: 1.0 / 3) }
        show("", [Item(SystemStats.gpu.name, .left(), 36.5, 10), Item(SystemStats.gpu.cores.map { "\($0) 核" } ?? "", .right(), 37.5, 12)])
    }
}

extension NSImage {
    /// A symbol in one flat color.
    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSImage? {
        guard let shape = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight)) else { return nil }
        return NSImage(size: shape.size, flipped: false) { area in
            shape.draw(in: area)
            color.set()
            area.fill(using: .sourceAtop)
            return true
        }
    }
}
extension NSAppearance { var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua } }

enum Temperature {
    static let key = "TemperatureUnit"
    static func short(_ celsius: Double) -> String {
        prefs.integer(forKey: key) == 1 ? String(format: "%.0f°F", celsius * 9 / 5 + 32) : String(format: "%.0f°C", celsius)
    }
    static func text(_ celsius: Double) -> String {
        prefs.integer(forKey: key) == 1 ? String(format: "%.1f°F", celsius * 9 / 5 + 32) : String(format: "%.1f°C", celsius)
    }
}
