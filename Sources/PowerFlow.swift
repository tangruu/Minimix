import Cocoa

/// Shows where power comes from, how it splits between the system and the battery, and what the system uses it for.
/// Band thickness is proportional to watts. Labels keep fixed positions, so updates never move the layout.
/// It only draws the latest snapshot. It never reads hardware or schedules work itself.
final class PowerFlow: NSView {
    enum Chip: Equatable { case measuring, unsupported, ready(ChipPower.Reading) }
    private struct Node: Equatable {
        var name: String, value: String, detail = "", color: NSColor, watts: Double, y: CGFloat
    }
    private struct Band: Equatable { let from: CGPoint, to: CGPoint, height: CGFloat, color: NSColor }
    private struct Picture: Equatable { var sources: [Node] = [], middle: [Node] = [], parts: [Node] = [], total = 0.1 }
    private var picture = Picture()
    private let message = "没有读取到功率数据"
    private let height: CGFloat = 180
    /// All power together. Rows are 36 points apart, so even one dominant part stays clear of its neighbours.
    private let thickest: CGFloat = 40
    private let leftWidth: CGFloat = 118, rightWidth: CGFloat = 128, bar: CGFloat = 5

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(message)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    func show(_ power: PowerReading, _ chip: Chip) {
        let new = make(power, chip)
        guard new != picture else { return }
        picture = new
        func list(_ nodes: [Node]) -> String { nodes.map { $0.name + " " + $0.value }.joined(separator: "，") }
        setAccessibilityLabel(new.middle.isEmpty ? message : "功率分配，来源：" + list(new.sources) + "；去向：" + list(new.middle)
            + (new.parts.isEmpty ? "" : "；系统内：" + list(new.parts)))
        needsDisplay = true
    }

    private func make(_ power: PowerReading, _ chip: Chip) -> Picture {
        guard let system = power.system, let plugged = power.plugged else { return Picture() }
        func watts(_ value: Double) -> String { String(format: "%.1f W", value) }
        let blue = NSColor.systemBlue, green = NSColor.systemGreen, center = height / 2
        let charge = power.idle ? 0 : power.charge ?? 0
        var result = Picture()
        result.middle = [Node(name: "系统", value: watts(system), color: blue, watts: system, y: center)]
        if !plugged {
            // Without a charger, everything the system uses comes from the battery.
            result.sources = [Node(name: "电池", value: watts(system), detail: "放电", color: green, watts: system, y: center)]
        } else {
            let detail = [power.inputDetail, power.wall.map { String(format: "插座端约 %.1f W", $0) }].compactMap { $0 }
            let supplied = max(0, system + charge)
            result.sources = [Node(name: "充电器", value: power.input.map(watts) ?? "—", detail: detail.joined(separator: "\n"),
                                   color: blue, watts: supplied, y: center)]
            if charge < 0 {
                result.sources[0].y = 45
                result.sources.append(Node(name: "电池", value: watts(-charge), detail: "放电", color: green, watts: min(system, -charge), y: 135))
            } else if charge > 0 {
                result.middle[0].y = 58
                result.middle.append(Node(name: "电池", value: watts(charge), color: green, watts: charge, y: 120))
            }
        }
        result.total = max(0.1, result.middle.map(\.watts).reduce(0, +))
        if chip != .unsupported {
            var reading = ChipPower.Reading()
            if case .ready(let new) = chip { reading = new }
            let known: [(String, Double?, NSColor)] = [("CPU", reading.cpu, .systemIndigo), ("GPU", reading.gpu, .systemPink),
                                                       ("内存", reading.memory, .systemTeal), ("神经引擎", reading.neural, .systemOrange)]
            let sum = known.compactMap(\.1).reduce(0, +)
            // The two sources are sampled separately. If the estimates exceed the whole, there is no meaningful remainder.
            let other: Double? = chip == .measuring || sum > system ? nil : system - sum
            let scale = sum > system ? system / sum : 1
            for (index, part) in (known + [("其他", other, .systemGray)]).enumerated() {
                result.parts.append(Node(name: part.0, value: part.1.map(ChipPower.Reading.watts) ?? "—", color: part.2,
                                         watts: (part.1 ?? 0) * scale, y: 18 + 36 * CGFloat(index)))
            }
        }
        return result
    }

    private func thickness(_ watts: Double) -> CGFloat { watts < 0.005 ? 0 : max(1.5, thickest * CGFloat(watts / picture.total)) }

    // Keep the live chart out of the scroll view's shared drawing surface.
    // Only the current image is retained, sized to the chart at the display scale.
    override var wantsUpdateLayer: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        guard let layer else { return }
        let scale = window?.backingScaleFactor ?? layer.contentsScale
        let width = Int(ceil(bounds.width * scale)), height = Int(ceil(bounds.height * scale))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            layer.contents = nil
            return
        }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        effectiveAppearance.performAsCurrentDrawingAppearance { drawChart() }
        NSGraphicsContext.restoreGraphicsState()
        layer.contents = context.makeImage()
    }

    private func drawChart() {
        guard !picture.middle.isEmpty else {
            let text = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]
            (message as NSString).draw(at: NSPoint(x: 0, y: bounds.midY - 8), withAttributes: text)
            return
        }
        let left = leftWidth, right = picture.parts.isEmpty ? bounds.width - 70 : bounds.width - rightWidth
        let middle = picture.parts.isEmpty ? right : (left + right) / 2
        // One side always has a single node, so bands stack on that node in order.
        func connect(_ from: [Node], _ x0: CGFloat, _ to: [Node], _ x1: CGFloat, colors: [Node]) {
            let single = from.count == 1 ? from[0] : to[0], many = from.count == 1 ? to : from
            var y = single.y - many.map { thickness($0.watts) }.reduce(0, +) / 2
            for (node, color) in zip(many, colors) {
                let height = thickness(node.watts)
                guard height > 0 else { continue }
                let inner = y, outer = node.y - height / 2
                y += height
                band(NSPoint(x: x0 + bar + 2, y: from.count == 1 ? inner : outer), NSPoint(x: x1 - 2, y: from.count == 1 ? outer : inner), height, color.color)
            }
        }
        connect(picture.sources, left, picture.middle, middle, colors: picture.middle.count > 1 ? picture.middle : picture.sources)
        if !picture.parts.isEmpty { connect([picture.middle[0]], middle, picture.parts, right, colors: picture.parts) }

        for node in picture.sources { mark(node, left); label(node, x: 0, y: node.y) }
        for (index, node) in picture.middle.enumerated() {
            mark(node, middle)
            if picture.parts.isEmpty { label(node, x: middle + bar + 10, y: node.y) }
            else { label(node, x: middle + bar / 2, y: node.y + (index == 0 ? -1 : 1) * (thickest / 2 + 21), centered: true) }
        }
        for node in picture.parts {
            mark(node, right)
            let name = text(node.name, 12, .regular, .secondaryLabelColor), value = text(node.value, 13, .semibold, .labelColor)
            name.draw(at: NSPoint(x: right + bar + 10, y: node.y - name.size().height / 2))
            value.draw(at: NSPoint(x: bounds.width - value.size().width, y: node.y - value.size().height / 2))
        }
    }
    private func band(_ start: NSPoint, _ end: NSPoint, _ height: CGFloat, _ color: NSColor) {
        let x = (start.x + end.x) / 2, shape = NSBezierPath()
        shape.move(to: start)
        shape.curve(to: end, controlPoint1: NSPoint(x: x, y: start.y), controlPoint2: NSPoint(x: x, y: end.y))
        shape.line(to: NSPoint(x: end.x, y: end.y + height))
        shape.curve(to: NSPoint(x: start.x, y: start.y + height), controlPoint1: NSPoint(x: x, y: end.y + height), controlPoint2: NSPoint(x: x, y: start.y + height))
        shape.close()
        color.withAlphaComponent(0.4).setFill()
        shape.fill()
    }
    private func mark(_ node: Node, _ x: CGFloat) {
        let height = max(3, thickness(node.watts))
        node.color.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: node.y - height / 2, width: bar, height: height), xRadius: 1.5, yRadius: 1.5).fill()
    }
    private func text(_ string: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }
    /// Draws the lines around `y`, starting at `x` or centered on it.
    private func label(_ node: Node, x: CGFloat, y: CGFloat, centered: Bool = false) {
        var lines = [text(node.name, 12, .regular, .secondaryLabelColor), text(node.value, 15, .semibold, .labelColor)]
        lines += node.detail.split(separator: "\n").map { text(String($0), 11, .regular, .secondaryLabelColor) }
        var top = y - lines.map { $0.size().height }.reduce(0, +) / 2
        for line in lines {
            line.draw(at: NSPoint(x: centered ? x - line.size().width / 2 : x, y: top))
            top += line.size().height
        }
    }
}
