import SwiftUI
import UIKit

/// The grid a circuit is built on. One finger moves parts and draws wires, two move and zoom the grid.
struct CircuitPad: UIViewRepresentable {
    let model: CircuitModel
    let circuit: Circuit
    let pick: CircuitModel.Pick?
    let onDark: Bool

    init(model: CircuitModel, onDark: Bool) {
        self.model = model
        // Read here, so that the pad is drawn again when they change.
        circuit = model.circuit
        pick = model.pick
        self.onDark = onDark
    }

    func makeUIView(context: Context) -> CircuitPadView { CircuitPadView(model: model) }

    func updateUIView(_ view: CircuitPadView, context: Context) {
        view.onDark = onDark
        view.circuit = circuit
        view.pick = pick
    }
}

final class CircuitPadView: UIView, UIGestureRecognizerDelegate {
    private enum Drag {
        /// `grip` is where on the part the finger is, in squares from its first end.
        case part(Int, grip: CGPoint)
        case wire(from: Circuit.Place, to: Circuit.Place, levelFirst: Bool)
    }

    private let model: CircuitModel
    var circuit = Circuit() {
        didSet { if circuit != oldValue { setNeedsDisplay() } }
    }
    var pick: CircuitModel.Pick? {
        didSet { if pick != oldValue { setNeedsDisplay() } }
    }
    var onDark = false {
        didSet { if onDark != oldValue { setNeedsDisplay() } }
    }
    private var drag: Drag?
    /// A square of the grid, and where the grid's corner is.
    private var unit: CGFloat = 0
    private var origin = CGPoint.zero
    /// The size the grid was last placed for, and how far it was moved then to keep the picked part in view.
    private var laidOut = CGSize.zero
    private var aside = CGPoint.zero
    private let edit = UIPanGestureRecognizer(), pan = UIPanGestureRecognizer(), pinch = UIPinchGestureRecognizer()

    private static let units: ClosedRange<CGFloat> = 12...80

    init(model: CircuitModel) {
        self.model = model
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        clipsToBounds = true
        edit.maximumNumberOfTouches = 1
        edit.addTarget(self, action: #selector(edited(_:)))
        pan.minimumNumberOfTouches = 2
        // Two fingers on a trackpad too.
        pan.allowedScrollTypesMask = .all
        pan.addTarget(self, action: #selector(panned(_:)))
        pinch.addTarget(self, action: #selector(pinched(_:)))
        for gesture in [edit, pan, pinch, UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, bounds.size != laidOut else { return }
        let last = laidOut
        laidOut = bounds.size
        guard unit == 0 else { return refit(from: last) }
        // Large enough for a finger, with what there is in the middle.
        let shown = circuit.isEmpty ? CGRect(x: 0, y: 0, width: Circuit.columns, height: Circuit.rows) : CircuitArt.frame(of: circuit)
        unit = min(max(min(bounds.width / shown.width, bounds.height / shown.height), 28), 44)
        origin = CGPoint(x: bounds.midX - shown.midX * unit, y: bounds.midY - shown.midY * unit)
        keepInView()
    }

    /// Keeps what was in the middle there when the pad changes size, as it does for the keyboard, and the part being labelled in view.
    private func refit(from last: CGSize) {
        origin = CGPoint(x: origin.x - aside.x + (bounds.width - last.width) / 2, y: origin.y - aside.y + (bounds.height - last.height) / 2)
        aside = .zero
        keepInView()
        guard bounds.width < last.width || bounds.height < last.height, case .part(let index) = pick, circuit.parts.indices.contains(index) else { return }
        let start = point(circuit.parts[index].start), end = point(circuit.parts[index].end), before = origin
        func shift(_ a: CGFloat, _ b: CGFloat, _ room: CGFloat) -> CGFloat {
            let low = min(a, b) - unit, high = max(a, b) + unit
            if high - low > room { return room / 2 - (low + high) / 2 }
            return low < 0 ? -low : min(room - high, 0)
        }
        origin = CGPoint(x: origin.x + shift(start.x, end.x, bounds.width), y: origin.y + shift(start.y, end.y, bounds.height))
        keepInView()
        aside = CGPoint(x: origin.x - before.x, y: origin.y - before.y)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), unit > 0 else { return }
        let ink = TextBox.Tint.ink.color(onDark: onDark), accent = TextBox.Tint.cobalt.color(onDark: onDark)
        ctx.setFillColor(ink.withAlphaComponent(0.3).cgColor)
        for y in 0...Circuit.rows {
            for x in 0...Circuit.columns {
                let dot = point(Circuit.Place(x: x, y: y))
                if bounds.contains(dot) { ctx.fillEllipse(in: CGRect(x: dot.x - 1, y: dot.y - 1, width: 2, height: 2)) }
            }
        }
        var part: Int?, wire: Int?
        switch pick {
        case .part(let index): part = index
        case .wire(let index): wire = index
        case nil: break
        }
        CircuitArt.draw(circuit, in: ctx, origin: origin, unit: unit, onDark: onDark, markedPart: part, markedWire: wire)
        guard case .wire(let start, let end, let levelFirst) = drag else { return }
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(max(unit * 0.08, 1))
        ctx.setLineCap(.round)
        for piece in Circuit.path(from: start, to: end, levelFirst: levelFirst) {
            ctx.addLines(between: [point(piece.start), point(piece.end)])
            ctx.strokePath()
        }
    }

    // MARK: Places

    private func point(_ place: Circuit.Place) -> CGPoint { CGPoint(x: origin.x + CGFloat(place.x) * unit, y: origin.y + CGFloat(place.y) * unit) }

    /// A point in squares of the grid.
    private func squares(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - origin.x) / unit, y: (point.y - origin.y) / unit) }

    private func nearest(_ point: CGPoint) -> Circuit.Place {
        Circuit.Place(x: min(max(Int(point.x.rounded()), 0), Circuit.columns), y: min(max(Int(point.y.rounded()), 0), Circuit.rows))
    }

    /// The part with its body under a point, the one on top first.
    private func part(at point: CGPoint) -> Int? {
        circuit.parts.indices.last { index in
            let part = circuit.parts[index], middle = CGPoint(x: CGFloat(part.start.x + part.end.x) / 2, y: CGFloat(part.start.y + part.end.y) / 2)
            // Its ends are left to the wires.
            let along: CGFloat = part.kind == .ground ? 0.5 : 0.6, across: CGFloat = 0.6, isLevel = part.turn % 2 == 0
            return abs(point.x - middle.x) <= (isLevel ? along : across) && abs(point.y - middle.y) <= (isLevel ? across : along)
        }
    }

    private func wire(at point: CGPoint) -> Int? {
        circuit.wires.indices.last { index in
            let wire = circuit.wires[index]
            let x = min(max(point.x, CGFloat(min(wire.start.x, wire.end.x))), CGFloat(max(wire.start.x, wire.end.x)))
            let y = min(max(point.y, CGFloat(min(wire.start.y, wire.end.y))), CGFloat(max(wire.start.y, wire.end.y)))
            return hypot(point.x - x, point.y - y) <= 0.4
        }
    }

    // MARK: Gestures

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard unit > 0 else { return }
        let point = squares(gesture.location(in: self))
        model.pick = part(at: point).map { .part($0) } ?? wire(at: point).map { .wire($0) }
    }

    @objc private func edited(_ gesture: UIPanGestureRecognizer) {
        guard unit > 0 else { return }
        let at = gesture.location(in: self), point = squares(at)
        switch gesture.state {
        case .began:
            // Where the finger came down, before it moved far enough to be a drag.
            let by = gesture.translation(in: self), first = squares(CGPoint(x: at.x - by.x, y: at.y - by.y))
            if let index = part(at: first) {
                let start = circuit.parts[index].start
                drag = .part(index, grip: CGPoint(x: first.x - CGFloat(start.x), y: first.y - CGFloat(start.y)))
                model.pick = .part(index)
                model.beginMove()
            } else {
                drag = .wire(from: nearest(first), to: nearest(point), levelFirst: abs(by.x) >= abs(by.y))
            }
            setNeedsDisplay()
        case .changed:
            follow(point)
        case .ended:
            follow(point)
            finish(keeping: true)
        case .cancelled, .failed:
            finish(keeping: false)
        default:
            break
        }
    }

    private func follow(_ point: CGPoint) {
        switch drag {
        case .part(let index, let grip):
            model.move(index, to: nearest(CGPoint(x: point.x - grip.x, y: point.y - grip.y)))
        case .wire(let start, let old, var levelFirst):
            let end = nearest(point)
            guard end != old else { return }
            // Back on one line, the way it leaves next is open again.
            if end.x == start.x || end.y == start.y { levelFirst = end.y == start.y }
            drag = .wire(from: start, to: end, levelFirst: levelFirst)
            setNeedsDisplay()
        case nil:
            break
        }
    }

    private func finish(keeping: Bool) {
        switch drag {
        case .part: model.endMove()
        case .wire(let start, let end, let levelFirst): if keeping { model.connect(start, end, levelFirst: levelFirst) }
        case nil: break
        }
        drag = nil
        setNeedsDisplay()
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed, unit > 0 else { return }
        let by = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        origin = CGPoint(x: origin.x + by.x, y: origin.y + by.y)
        aside = .zero
        keepInView()
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed, unit > 0 else { return }
        let at = gesture.location(in: self), held = squares(at)
        unit = min(max(unit * gesture.scale, Self.units.lowerBound), Self.units.upperBound)
        gesture.scale = 1
        origin = CGPoint(x: at.x - held.x * unit, y: at.y - held.y * unit)
        aside = .zero
        keepInView()
    }

    /// Keeps the grid over the pad, or in the middle of it where it is the smaller.
    private func keepInView() {
        func held(_ start: CGFloat, _ length: CGFloat, _ room: CGFloat) -> CGFloat {
            let edge = unit * 0.7
            return length + edge * 2 <= room ? (room - length) / 2 : min(max(start, room - length - edge), edge)
        }
        origin = CGPoint(x: held(origin.x, CGFloat(Circuit.columns) * unit, bounds.width), y: held(origin.y, CGFloat(Circuit.rows) * unit, bounds.height))
        setNeedsDisplay()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === pan && other === pinch || gestureRecognizer === pinch && other === pan
    }

    /// The sheet's own drag waits for these, so that moving a part down doesn't close it.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other.view !== self && other is UIPanGestureRecognizer
    }
}
