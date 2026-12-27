import UIKit

/// Drawings for the triangle and vector sheet and for the page, dark on light or light on dark.
enum TriangleArt {
    private struct Look {
        let ink: UIColor
        let accent: UIColor

        init(onDark: Bool) {
            ink = TextBox.Tint.ink.color(onDark: onDark)
            accent = TextBox.Tint.cobalt.color(onDark: onDark)
        }

        func words(_ text: String, accented: Bool = false) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                                                          .foregroundColor: accented ? accent : ink])
        }
    }

    /// Its corners with A at the origin and B along the x axis, y going up.
    static func corners(_ triangle: Triangle, radians: Bool) -> [CGPoint] {
        let angle = radians ? triangle.angleA : triangle.angleA * .pi / 180
        return [.zero, CGPoint(x: triangle.c, y: 0), CGPoint(x: triangle.b * cos(angle), y: triangle.b * sin(angle))]
    }

    /// The same points as large as `rect` has room for, with y going down.
    static func fitted(_ points: [CGPoint], in rect: CGRect) -> [CGPoint] {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let left = xs.min(), let right = xs.max(), let foot = ys.min(), let top = ys.max(), rect.width > 0, rect.height > 0 else { return points }
        let span = max((right - left) / rect.width, (top - foot) / rect.height)
        guard span > 0, span.isFinite else { return points.map { _ in CGPoint(x: rect.midX, y: rect.midY) } }
        return points.map { CGPoint(x: rect.midX + ($0.x - (left + right) / 2) / span, y: rect.midY - ($0.y - (foot + top) / 2) / span) }
    }

    /// Without a triangle, one that only shows which letter is where.
    static func draw(_ triangle: Triangle?, radians: Bool, in ctx: CGContext, rect: CGRect, onDark: Bool = false) {
        let look = Look(onDark: onDark)
        let shape = triangle.map { corners($0, radians: radians) } ?? [.zero, CGPoint(x: 7, y: 0), CGPoint(x: 2.5, y: 4.5)]
        let points = fitted(shape, in: rect.insetBy(dx: 56, dy: 30))
        ctx.saveGState()
        UIGraphicsPushContext(ctx)
        defer {
            UIGraphicsPopContext()
            ctx.restoreGState()
        }
        ctx.setStrokeColor(look.ink.cgColor)
        ctx.setLineWidth(2)
        ctx.setLineJoin(.round)
        ctx.addLines(between: points)
        ctx.closePath()
        ctx.strokePath()

        let middle = CGPoint(x: points.map(\.x).reduce(0, +) / 3, y: points.map(\.y).reduce(0, +) / 3), unit = radians ? "" : "°"
        let angles = triangle.map { [$0.angleA, $0.angleB, $0.angleC] }, sides = triangle.map { [$0.a, $0.b, $0.c] }
        for index in 0..<3 {
            let corner = points[index], one = points[(index + 1) % 3], other = points[(index + 2) % 3]
            if let angles { drawCorner(corner, between: one, and: other, isRight: abs(angles[index] - (radians ? .pi / 2 : 90)) < 1e-6, look: look, in: ctx) }
            let name = ["A", "B", "C"][index], side = ["a", "b", "c"][index]
            place(look.words(angles.map { "\(name) \(short($0[index]))\(unit)" } ?? name), at: corner, away: middle, by: 6, in: rect)
            place(look.words(sides.map { "\(side) = \(short($0[index]))" } ?? side, accented: true),
                  at: CGPoint(x: (one.x + other.x) / 2, y: (one.y + other.y) / 2), away: middle, by: 4, in: rect)
        }
    }

    /// A small arc in a corner, or a square in a right one.
    private static func drawCorner(_ corner: CGPoint, between one: CGPoint, and other: CGPoint, isRight: Bool, look: Look, in ctx: CGContext) {
        let first = CGVector(dx: one.x - corner.x, dy: one.y - corner.y), second = CGVector(dx: other.x - corner.x, dy: other.y - corner.y)
        let long = hypot(first.dx, first.dy), wide = hypot(second.dx, second.dy), size = min(16, long / 3, wide / 3)
        guard size > 1 else { return }
        ctx.setStrokeColor(look.ink.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1)
        if isRight {
            let a = CGVector(dx: first.dx / long * size * 0.7, dy: first.dy / long * size * 0.7)
            let b = CGVector(dx: second.dx / wide * size * 0.7, dy: second.dy / wide * size * 0.7)
            ctx.addLines(between: [CGPoint(x: corner.x + a.dx, y: corner.y + a.dy), CGPoint(x: corner.x + a.dx + b.dx, y: corner.y + a.dy + b.dy),
                                   CGPoint(x: corner.x + b.dx, y: corner.y + b.dy)])
        } else {
            let start = atan2(first.dy, first.dx)
            var turn = atan2(second.dy, second.dx) - start
            if turn > .pi { turn -= 2 * .pi }
            if turn < -.pi { turn += 2 * .pi }
            ctx.addLines(between: (0...12).map { step in
                let angle = start + turn * CGFloat(step) / 12
                return CGPoint(x: corner.x + cos(angle) * size, y: corner.y + sin(angle) * size)
            })
        }
        ctx.strokePath()
    }

    /// Words beside a point, on the side away from `middle` and inside `rect`.
    private static func place(_ words: NSAttributedString, at point: CGPoint, away middle: CGPoint, by gap: CGFloat, in rect: CGRect) {
        let size = words.size(), dx = point.x - middle.x, dy = point.y - middle.y, far = max(hypot(dx, dy), 0.001)
        let x = point.x + dx / far * (size.width / 2 + gap) - size.width / 2, y = point.y + dy / far * (size.height / 2 + gap) - size.height / 2
        words.draw(at: CGPoint(x: min(max(x, rect.minX + 2), max(rect.maxX - size.width - 2, rect.minX)),
                               y: min(max(y, rect.minY + 1), max(rect.maxY - size.height - 1, rect.minY))))
    }

    /// Each vector from the end of the one before it, and their sum from the first beginning to the last end.
    static func draw(_ reading: VectorReading, in ctx: CGContext, rect: CGRect, onDark: Bool = false) {
        let look = Look(onDark: onDark)
        var ends = [CGPoint.zero]
        for vector in reading.vectors {
            let last = ends[ends.count - 1]
            ends.append(CGPoint(x: last.x + vector.x, y: last.y + vector.y))
        }
        guard ends.count > 1 else { return }
        let points = fitted(ends, in: rect.insetBy(dx: 40, dy: 30))
        ctx.saveGState()
        UIGraphicsPushContext(ctx)
        defer {
            UIGraphicsPopContext()
            ctx.restoreGState()
        }
        let middle = CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count), y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
        func arrow(from start: CGPoint, to end: CGPoint, name: String, accented: Bool) {
            let color = (accented ? look.accent : look.ink).cgColor, long = hypot(end.x - start.x, end.y - start.y)
            guard long > 1 else { return }
            let head = min(11, long / 2), way = CGVector(dx: (end.x - start.x) / long, dy: (end.y - start.y) / long)
            let neck = CGPoint(x: end.x - way.dx * head, y: end.y - way.dy * head)
            ctx.setStrokeColor(color)
            ctx.setFillColor(color)
            ctx.setLineWidth(accented ? 2.5 : 2)
            ctx.addLines(between: [start, neck])
            ctx.strokePath()
            ctx.addLines(between: [end, CGPoint(x: neck.x - way.dy * head * 0.4, y: neck.y + way.dx * head * 0.4),
                                   CGPoint(x: neck.x + way.dy * head * 0.4, y: neck.y - way.dx * head * 0.4)])
            ctx.closePath()
            ctx.fillPath()
            place(look.words(name, accented: accented), at: CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2), away: middle, by: 5, in: rect)
        }
        for (index, vector) in reading.vectors.enumerated() {
            // By the letter of its row, as in the working: a row left blank keeps its own.
            arrow(from: points[index], to: points[index + 1], name: name(vector.at ?? index), accented: false)
        }
        if reading.vectors.count > 1 { arrow(from: points[0], to: points[points.count - 1], name: "R", accented: true) }
    }

    /// The letter a vector goes by, counted from 0.
    static func name(_ index: Int) -> String { String(UnicodeScalar(UInt8(97 + min(max(index, 0), 25)))) }

    static func short(_ value: Double) -> String { GraphNumber.text(GraphNumber.about(value, to: abs(value) >= 100 ? 1 : 2)) }
}
