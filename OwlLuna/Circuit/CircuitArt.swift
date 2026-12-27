import UIKit

/// Circuit diagrams as they are drawn on a page and in their sheet, straight on the paper. Thread-safe.
enum CircuitArt {
    /// A square of the grid on a page, for a new circuit.
    static let unit: CGFloat = 22

    /// The part of the grid a circuit takes up, with its labels, which may be longer than their parts.
    static func frame(of circuit: Circuit) -> CGRect {
        // Measured large, for the smallest type is not as wide as its size says.
        let unit: CGFloat = 40
        return circuit.parts.reduce(circuit.frame) { frame, part in
            guard let label = Label(part, from: CGPoint(x: CGFloat(part.start.x) * unit, y: CGFloat(part.start.y) * unit),
                                    to: CGPoint(x: CGFloat(part.end.x) * unit, y: CGFloat(part.end.y) * unit), unit: unit) else { return frame }
            return frame.union(CGRect(x: label.rect.minX / unit, y: label.rect.minY / unit, width: label.rect.width / unit, height: label.rect.height / unit).insetBy(dx: -0.15, dy: -0.1))
        }
    }

    /// How large a circuit is on the page, no wider or taller than `room`.
    static func size(of circuit: Circuit, unit: CGFloat = Self.unit, room: CGSize) -> CGSize {
        let frame = frame(of: circuit), fit = min(unit, room.width / frame.width, room.height / frame.height)
        return CGSize(width: frame.width * fit, height: frame.height * fit)
    }

    /// Fills `rect` with the part of the grid that is used.
    static func draw(_ circuit: Circuit, in ctx: CGContext, rect: CGRect, onDark: Bool = false) {
        let frame = frame(of: circuit), unit = min(rect.width / frame.width, rect.height / frame.height)
        guard unit > 0, unit.isFinite else { return }
        draw(circuit, in: ctx, origin: CGPoint(x: rect.midX - frame.midX * unit, y: rect.midY - frame.midY * unit), unit: unit, onDark: onDark)
    }

    /// Draws it with the grid's corner at `origin`. Parts and wires in `marked` are in the accent colour.
    static func draw(_ circuit: Circuit, in ctx: CGContext, origin: CGPoint, unit: CGFloat, onDark: Bool, markedPart: Int? = nil, markedWire: Int? = nil) {
        let ink = TextBox.Tint.ink.color(onDark: onDark), accent = TextBox.Tint.cobalt.color(onDark: onDark)
        func point(_ place: Circuit.Place) -> CGPoint { CGPoint(x: origin.x + CGFloat(place.x) * unit, y: origin.y + CGFloat(place.y) * unit) }
        ctx.saveGState()
        UIGraphicsPushContext(ctx)
        defer {
            UIGraphicsPopContext()
            ctx.restoreGState()
        }
        ctx.setLineWidth(max(unit * 0.08, 0.5))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for (index, wire) in circuit.wires.enumerated() {
            ctx.setStrokeColor((index == markedWire ? accent : ink).cgColor)
            ctx.addLines(between: [point(wire.start), point(wire.end)])
            ctx.strokePath()
        }
        for (index, part) in circuit.parts.enumerated() {
            let color = index == markedPart ? accent : ink
            ctx.setStrokeColor(color.cgColor)
            ctx.setFillColor(color.cgColor)
            ctx.saveGState()
            ctx.translateBy(x: point(part.start).x, y: point(part.start).y)
            ctx.rotate(by: CGFloat(part.turn) * .pi / 2)
            ctx.scaleBy(x: unit, y: unit)
            // Strokes are scaled with the rest from here.
            ctx.setLineWidth(max(0.08, 0.5 / unit))
            symbol(part.kind, zigzags: circuit.hasZigzags, in: ctx)
            ctx.restoreGState()
            drawWords(of: part, from: point(part.start), to: point(part.end), unit: unit, color: color, in: ctx)
        }
        ctx.setFillColor(ink.cgColor)
        for joint in circuit.joints {
            let middle = point(joint), radius = max(unit * 0.13, 1)
            ctx.fillEllipse(in: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2))
        }
    }

    /// The letter inside a meter, which stays upright however it is turned, and the label beside a part.
    private static func drawWords(of part: Circuit.Part, from start: CGPoint, to end: CGPoint, unit: CGFloat, color: UIColor, in ctx: CGContext) {
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        if let letter = part.kind.letter {
            let words = NSAttributedString(string: letter, attributes: [.font: UIFont.systemFont(ofSize: unit * 0.6, weight: .semibold), .foregroundColor: color])
            let size = words.size()
            words.draw(at: CGPoint(x: middle.x - size.width / 2, y: middle.y - size.height / 2))
        }
        Label(part, from: start, to: end, unit: unit)?.draw(in: ctx, color: color)
    }

    /// What is written beside a part: over a level one, and to the right of an upright one.
    private struct Label {
        let rect: CGRect
        private let text: String
        private let font: UIFont
        /// For a label with a subscript or a command in it.
        private let formula: MathFormula?

        init?(_ part: Circuit.Part, from start: CGPoint, to end: CGPoint, unit: CGFloat) {
            guard part.label.contains(where: { !$0.isWhitespace }) else { return nil }
            let words = part.label, type = UIFont.systemFont(ofSize: unit * 0.6)
            let typeset = words.contains(where: { "_^\\".contains($0) }) ? MathFormula(words, size: unit * 0.64, display: false, textFont: type) : nil
            var size = NSAttributedString(string: words, attributes: [.font: type]).size()
            if let typeset { size = CGSize(width: typeset.width, height: typeset.ascent + typeset.descent) }
            text = words
            font = type
            formula = typeset
            let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2), off = unit * part.kind.reach
            rect = part.turn % 2 == 0 ? CGRect(x: middle.x - size.width / 2, y: middle.y - off - size.height, width: size.width, height: size.height)
                : CGRect(x: middle.x + off, y: middle.y - size.height / 2, width: size.width, height: size.height)
        }

        func draw(in ctx: CGContext, color: UIColor) {
            if let formula {
                formula.draw(in: ctx, at: CGPoint(x: rect.minX, y: rect.minY + formula.ascent), color: color.cgColor)
            } else {
                NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]).draw(at: rect.origin)
            }
        }
    }

    // MARK: Symbols

    /// Draws a part from (0, 0) to the right, a square of the grid being 1.
    private static func symbol(_ kind: Circuit.Kind, zigzags: Bool, in ctx: CGContext) {
        func line(_ points: (CGFloat, CGFloat)...) {
            ctx.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            ctx.strokePath()
        }
        /// The wires on both sides of a symbol that lies between two places.
        func leads(_ from: CGFloat, _ to: CGFloat) {
            line((0, 0), (from, 0))
            line((to, 0), (2, 0))
        }
        func circle(_ radius: CGFloat) { ctx.strokeEllipse(in: CGRect(x: 1 - radius, y: -radius, width: radius * 2, height: radius * 2)) }
        func box() { ctx.stroke(CGRect(x: 0.4, y: -0.25, width: 1.2, height: 0.5)) }
        func arrow(from start: CGPoint, to end: CGPoint) {
            let angle = atan2(end.y - start.y, end.x - start.x)
            ctx.addLines(between: [start, end])
            for side in [CGFloat(2.6), -2.6] {
                ctx.move(to: end)
                ctx.addLine(to: CGPoint(x: end.x + cos(angle + side) * 0.22, y: end.y + sin(angle + side) * 0.22))
            }
            ctx.strokePath()
        }
        func resistor() {
            leads(0.4, 1.6)
            guard zigzags else { return box() }
            line((0.4, 0), (0.5, -0.27), (0.7, 0.27), (0.9, -0.27), (1.1, 0.27), (1.3, -0.27), (1.5, 0.27), (1.6, 0))
        }
        func diode() {
            leads(0.7, 1.3)
            ctx.addLines(between: [CGPoint(x: 0.7, y: -0.32), CGPoint(x: 1.3, y: 0), CGPoint(x: 0.7, y: 0.32)])
            ctx.closePath()
            ctx.fillPath()
            line((1.3, -0.32), (1.3, 0.32))
        }

        switch kind {
        case .cell:
            // The long line is the positive end.
            leads(0.9, 1.1)
            line((0.9, -0.22), (0.9, 0.22))
            line((1.1, -0.45), (1.1, 0.45))
        case .battery:
            leads(0.6, 1.4)
            for x in [CGFloat(0.6), 1.14] { line((x, -0.22), (x, 0.22)) }
            for x in [CGFloat(0.86), 1.4] { line((x, -0.45), (x, 0.45)) }
        case .source:
            leads(0.5, 1.5)
            circle(0.5)
            ctx.addLines(between: (0...16).map { CGPoint(x: 0.72 + 0.56 * CGFloat($0) / 16, y: -0.17 * sin(CGFloat($0) / 8 * .pi)) })
            ctx.strokePath()
        case .resistor:
            resistor()
        case .variable:
            resistor()
            arrow(from: CGPoint(x: 0.55, y: 0.5), to: CGPoint(x: 1.45, y: -0.5))
        case .lamp:
            leads(0.5, 1.5)
            circle(0.5)
            let reach = 0.5 * CGFloat(0.5).squareRoot()
            line((1 - reach, -reach), (1 + reach, reach))
            line((1 - reach, reach), (1 + reach, -reach))
        case .open, .closed:
            leads(0.5, 1.5)
            if kind == .open { line((0.5, 0), (1.4, -0.5)) } else { line((0.5, 0), (1.5, 0)) }
            for x in [CGFloat(0.5), 1.5] { ctx.fillEllipse(in: CGRect(x: x - 0.09, y: -0.09, width: 0.18, height: 0.18)) }
        case .capacitor:
            leads(0.88, 1.12)
            line((0.88, -0.42), (0.88, 0.42))
            line((1.12, -0.42), (1.12, 0.42))
        case .inductor:
            leads(0.36, 1.64)
            for index in 0..<4 {
                ctx.addArc(center: CGPoint(x: 0.52 + 0.32 * CGFloat(index), y: 0), radius: 0.16, startAngle: .pi, endAngle: 0, clockwise: false)
            }
            ctx.strokePath()
        case .diode:
            diode()
        case .led:
            diode()
            arrow(from: CGPoint(x: 1, y: -0.35), to: CGPoint(x: 1.25, y: -0.65))
            arrow(from: CGPoint(x: 1.25, y: -0.3), to: CGPoint(x: 1.5, y: -0.6))
        case .ammeter, .voltmeter, .motor:
            leads(0.5, 1.5)
            circle(0.5)
        case .fuse:
            line((0, 0), (2, 0))
            box()
        case .ground:
            line((0, 0), (0.5, 0))
            line((0.5, -0.45), (0.5, 0.45))
            line((0.67, -0.28), (0.67, 0.28))
            line((0.84, -0.11), (0.84, 0.11))
        }
    }

    /// A part alone, for the row it is picked from.
    static func drawSample(_ kind: Circuit.Kind, zigzags: Bool, in ctx: CGContext, size: CGSize, onDark: Bool) {
        var circuit = Circuit(parts: [Circuit.Part(kind: kind, start: Circuit.Place(x: 0, y: 0), turn: kind == .ground ? 1 : 0)])
        circuit.hasZigzags = zigzags
        let unit = min(size.width / 2.2, size.height / 1.4), long = CGFloat(kind.length) * unit
        let origin = kind == .ground ? CGPoint(x: size.width / 2, y: (size.height - long) / 2) : CGPoint(x: (size.width - long) / 2, y: size.height / 2)
        draw(circuit, in: ctx, origin: origin, unit: unit, onDark: onDark)
    }
}

extension Circuit.Kind {
    fileprivate var letter: String? {
        switch self {
        case .ammeter: "A"
        case .voltmeter: "V"
        case .motor: "M"
        default: nil
        }
    }

    /// How far to the side of its line a part reaches, in squares.
    fileprivate var reach: CGFloat {
        switch self {
        case .resistor, .fuse, .inductor: 0.32
        case .led: 0.72
        default: 0.55
        }
    }

    var title: String {
        switch self {
        case .cell: String(localized: "Cell")
        case .battery: String(localized: "Battery")
        case .source: String(localized: "AC Source")
        case .resistor: String(localized: "Resistor")
        case .variable: String(localized: "Variable Resistor")
        case .lamp: String(localized: "Lamp")
        case .open: String(localized: "Open Switch")
        case .closed: String(localized: "Closed Switch")
        case .capacitor: String(localized: "Capacitor")
        case .inductor: String(localized: "Inductor")
        case .diode: String(localized: "Diode")
        case .led: String(localized: "LED")
        case .ammeter: String(localized: "Ammeter")
        case .voltmeter: String(localized: "Voltmeter")
        case .motor: String(localized: "Motor")
        case .fuse: String(localized: "Fuse")
        case .ground: String(localized: "Ground")
        }
    }
}

extension Circuit {
    /// What VoiceOver says a circuit holds.
    var spoken: String {
        guard !parts.isEmpty else { return String(localized: "Circuit diagram") }
        let names = parts.map { $0.label.isEmpty ? $0.kind.title : "\($0.kind.title) \(MathFormula.spoken($0.label) ?? $0.label)" }
        return String(localized: "Circuit diagram: \(names.formatted(.list(type: .and)))")
    }
}
