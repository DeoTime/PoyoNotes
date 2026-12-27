import UIKit

/// A graph as it lies on a page: its own paper, a grid, the axes with their numbers, the curves and a key. Thread-safe.
enum GraphArt {
    /// The size a new graph is placed at, no wider than about half the sheet.
    static func size(on sheet: CGSize) -> CGSize {
        let width = min(320, max((sheet.width * 0.55).rounded(), 120))
        return CGSize(width: width, height: width * 0.75)
    }

    /// Curves differ by their line as well as their colour.
    private static let dashes: [[CGFloat]] = [[], [8, 4], [2, 3.5], [10, 3, 2, 3], [14, 5], [5, 5]]

    private struct Look {
        let ground: UIColor
        let ink: UIColor
        /// Everything shrinks with a graph too small for its words, and stays put when one is made larger.
        let unit: CGFloat

        init(onDark: Bool, size: CGSize) {
            ground = UIColor(hex: onDark ? 0x26241F : 0xFFFFFF)
            ink = UIColor(hex: onDark ? 0xECE6DA : 0x1B2230)
            unit = min(1, size.width / 200, size.height / 150)
        }

        func words(_ text: String, size: CGFloat = 10, weight: UIFont.Weight = .regular, faint: CGFloat = 1) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: size * unit, weight: weight),
                                                          .foregroundColor: ink.withAlphaComponent(faint)])
        }
    }

    /// Where a place on the plane is in `rect`, y going down. Heights far outside are drawn only as far as fifty times its own.
    private struct Plane {
        let window: Graph.Window
        let rect: CGRect

        func x(_ value: Double) -> CGFloat { rect.minX + CGFloat((value - window.minX) / window.width) * rect.width }
        func y(_ value: Double) -> CGFloat { rect.maxY - CGFloat(min(max((value - window.minY) / window.height, -50), 50)) * rect.height }
    }

    static func draw(_ graph: Graph, in ctx: CGContext, rect: CGRect, onDark: Bool = false) {
        guard rect.width > 0, rect.height > 0 else { return }
        let look = Look(onDark: onDark, size: rect.size), plane = Plane(window: graph.window, rect: rect)
        ctx.saveGState()
        ctx.setFillColor(look.ground.cgColor)
        ctx.fill(rect)
        ctx.saveGState()
        ctx.clip(to: rect)
        UIGraphicsPushContext(ctx)
        drawGrid(plane, variable: graph.functions.first?.variable ?? "x", look: look, in: ctx)
        let programs = graph.programs, curves = programs.map { program in program.map { GraphMath.runs($0, in: graph.window) } ?? [] }
        for (function, runs) in zip(graph.functions, curves) {
            guard let side = function.side else { continue }
            shade(runs, to: side.isAbove ? rect.minY : rect.maxY, color: function.tint.color(onDark: onDark).withAlphaComponent(0.16), plane: plane, in: ctx)
        }
        drawArea(graph, programs: programs, plane: plane, onDark: onDark, in: ctx)
        let crossings = graph.showsPoints ? graph.crossings : []
        var marks: [(point: GraphPoint, color: UIColor)] = crossings.map { (point: $0, color: look.ink) }
        for (index, program) in programs.enumerated() {
            guard let program else { continue }
            let color = graph.functions[index].tint.color(onDark: onDark), runs = curves[index]
            for run in runs { ctx.addLines(between: run.map { CGPoint(x: plane.x($0.x), y: plane.y($0.y)) }) }
            strokeCurve(index, side: graph.functions[index].side, color: color, look: look, in: ctx)
            guard graph.showsPoints else { continue }
            marks += GraphMath.points(program, runs: runs, in: graph.window).all
                .filter { point in graph.window.contains(x: point.x, y: point.y) && !crossings.contains { $0.x == point.x && $0.y == point.y } }
                .map { (point: $0, color: color) }
        }
        drawTangent(graph, plane: plane, look: look, in: ctx)
        let key = drawKey(graph, rect: rect, onDark: onDark, look: look, in: ctx)
        drawMarks(marks, plane: plane, clearOf: key, look: look, in: ctx)
        UIGraphicsPopContext()
        ctx.restoreGState()
        ctx.setStrokeColor(look.ink.withAlphaComponent(0.4).cgColor)
        ctx.setLineWidth(look.unit)
        ctx.stroke(rect.insetBy(dx: min(look.unit, rect.width) / 2, dy: min(look.unit, rect.height) / 2))
        ctx.restoreGState()
    }

    /// Fills between a curve and a level line.
    private static func shade(_ runs: [[SIMD2<Double>]], to edge: CGFloat, color: UIColor, plane: Plane, in ctx: CGContext) {
        ctx.setFillColor(color.cgColor)
        for run in runs {
            guard let first = run.first, let last = run.last else { continue }
            var outline = run.map { CGPoint(x: plane.x($0.x), y: plane.y($0.y)) }
            outline.append(CGPoint(x: plane.x(last.x), y: edge))
            outline.append(CGPoint(x: plane.x(first.x), y: edge))
            ctx.addLines(between: outline)
            ctx.closePath()
            ctx.fillPath()
        }
    }

    private static func drawArea(_ graph: Graph, programs: [GraphProgram?], plane: Plane, onDark: Bool, in ctx: CGContext) {
        guard let area = graph.area, let program = programs[area.function] else { return }
        // Only as much of it as can be seen.
        let low = max(min(area.from, area.to), graph.window.minX), high = min(max(area.from, area.to), graph.window.maxX)
        guard low < high else { return }
        var part = graph.window
        (part.minX, part.maxX) = (low, high)
        shade(GraphMath.runs(program, in: part), to: plane.y(0), color: graph.functions[area.function].tint.color(onDark: onDark).withAlphaComponent(0.3), plane: plane, in: ctx)
    }

    private static func drawTangent(_ graph: Graph, plane: Plane, look: Look, in ctx: CGContext) {
        guard let line = graph.tangentLine else { return }
        let window = graph.window
        var low = window.minX, high = window.maxX
        if line.slope != 0 {
            let foot = line.x + (window.minY - line.y) / line.slope, top = line.x + (window.maxY - line.y) / line.slope
            (low, high) = (max(low, min(foot, top)), min(high, max(foot, top)))
        }
        guard low < high else { return }
        ctx.addLines(between: [low, high].map { CGPoint(x: plane.x($0), y: plane.y(line.y + line.slope * ($0 - line.x))) })
        ctx.setStrokeColor(look.ink.cgColor)
        ctx.setLineWidth(1.25 * look.unit)
        ctx.strokePath()
        guard window.contains(x: line.x, y: line.y) else { return }
        let radius = 3.5 * look.unit
        ctx.setFillColor(look.ink.cgColor)
        ctx.fillEllipse(in: CGRect(x: plane.x(line.x) - radius, y: plane.y(line.y) - radius, width: radius * 2, height: radius * 2))
    }

    private static func strokeCurve(_ index: Int, side: Graph.Side?, color: UIColor, look: Look, in ctx: CGContext) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(2 * look.unit)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.butt)
        var dash = dashes[index % dashes.count]
        if let side { dash = side.isStrict ? [5, 4] : [] }
        ctx.setLineDash(phase: 0, lengths: dash.map { $0 * look.unit })
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    // MARK: Axes

    /// The distance between two lines of the grid: 1, 2 or 5 of some power of ten, and at least `room` points.
    static func step(for span: Double, across length: CGFloat, room: CGFloat = 36) -> Double {
        let least = span * Double(room / max(length, 1)), power = pow(10, log10(least).rounded(.down))
        return ([1, 2, 5].first { $0 * power >= least * 0.999 } ?? 10) * power
    }

    /// The multiples of `step` between two numbers, as how many of it each is.
    private static func lines(from low: Double, to high: Double, step: Double) -> [Double] {
        let first = (low / step).rounded(.up), last = (high / step).rounded(.down)
        guard first.isFinite, last.isFinite, first <= last, last - first < 400 else { return [] }
        return Array(stride(from: first, through: last, by: 1))
    }

    private static func drawGrid(_ plane: Plane, variable: String, look: Look, in ctx: CGContext) {
        let window = plane.window, rect = plane.rect, unit = look.unit
        let stepX = step(for: window.width, across: rect.width, room: 36 * unit), stepY = step(for: window.height, across: rect.height, room: 28 * unit)
        let columns = lines(from: window.minX, to: window.maxX, step: stepX), rows = lines(from: window.minY, to: window.maxY, step: stepY)
        for column in columns {
            let x = plane.x(column * stepX)
            ctx.addLines(between: [CGPoint(x: x, y: rect.minY), CGPoint(x: x, y: rect.maxY)])
        }
        for row in rows {
            let y = plane.y(row * stepY)
            ctx.addLines(between: [CGPoint(x: rect.minX, y: y), CGPoint(x: rect.maxX, y: y)])
        }
        ctx.setStrokeColor(look.ink.withAlphaComponent(0.13).cgColor)
        ctx.setLineWidth(0.75 * unit)
        ctx.strokePath()

        // Where an axis is out of sight its numbers keep to the side it is past.
        let axisX = min(max(plane.x(0), rect.minX), rect.maxX), axisY = min(max(plane.y(0), rect.minY), rect.maxY)
        if window.minX <= 0, window.maxX >= 0 { ctx.addLines(between: [CGPoint(x: axisX, y: rect.minY), CGPoint(x: axisX, y: rect.maxY)]) }
        if window.minY <= 0, window.maxY >= 0 { ctx.addLines(between: [CGPoint(x: rect.minX, y: axisY), CGPoint(x: rect.maxX, y: axisY)]) }
        ctx.setStrokeColor(look.ink.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(1.2 * unit)
        ctx.strokePath()

        let gap = 3 * unit, letter = MathFormula(variable, size: 13 * unit, display: false, textFont: UIFont.systemFont(ofSize: 13 * unit))
        // The letter stands at the right end of its axis, on the other side from the numbers.
        let below = axisY + gap + 13 * unit < rect.maxY
        if let letter {
            let y = below ? max(axisY - gap - letter.descent, rect.minY + letter.ascent + gap) : axisY - gap - letter.descent - 12 * unit
            letter.draw(in: ctx, at: CGPoint(x: rect.maxX - gap - letter.width, y: y), color: look.ink.cgColor)
        }
        for column in columns where column != 0 {
            let text = look.words(GraphNumber.text(column * stepX), size: 9, faint: 0.75), size = text.size()
            let x = plane.x(column * stepX) - size.width / 2
            // Long numbers go under every other line.
            if size.width + gap * 2 > plane.x(stepX) - plane.x(0), column.truncatingRemainder(dividingBy: 2) != 0 { continue }
            guard x > rect.minX + gap, x + size.width < rect.maxX - gap else { continue }
            text.draw(at: CGPoint(x: x, y: below ? axisY + gap / 2 : rect.maxY - gap / 2 - size.height))
        }
        for row in rows where row != 0 {
            let text = look.words(GraphNumber.text(row * stepY), size: 9, faint: 0.75), size = text.size()
            let y = plane.y(row * stepY) - size.height / 2, left = axisX - gap - size.width
            guard y > rect.minY + gap / 2, y + size.height < rect.maxY - gap else { continue }
            text.draw(at: CGPoint(x: left > rect.minX + gap / 2 ? left : min(axisX + gap, rect.maxX - gap - size.width), y: y))
        }
    }

    // MARK: Key

    /// Each function beside a piece of its line, and where the sliders stand. Returns the part of the graph it covers.
    private static func drawKey(_ graph: Graph, rect: CGRect, onDark: Bool, look: Look, in ctx: CGContext) -> CGRect {
        guard !graph.functions.isEmpty else { return .null }
        let unit = look.unit, size = 12 * unit, inset = 5 * unit, line = 20 * unit, widest = rect.width * 0.62 - line - inset * 3
        let font = UIFont.systemFont(ofSize: size)
        guard widest > size else { return .null }
        struct Entry {
            var formula: MathFormula?
            var plain: NSAttributedString?
            var size: CGSize
            var scale: CGFloat
        }
        func entry(_ latex: String, plain: String) -> Entry {
            guard let formula = MathFormula(latex, size: size, display: false, textFont: font), formula.width > 0 else {
                let plain = look.words(plain), all = plain.size()
                return Entry(plain: plain, size: CGSize(width: min(all.width, widest), height: all.height), scale: 1)
            }
            let scale = min(1, widest / formula.width)
            return Entry(formula: formula, size: CGSize(width: formula.width * scale, height: (formula.ascent + formula.descent) * scale), scale: scale)
        }
        func plain(_ value: Double) -> String { GraphNumber.text(value).replacingOccurrences(of: "−", with: "-") }
        func measure(_ value: Double) -> String {
            let (text, isExact) = GraphNumber.measured(value)
            return (isExact ? "=" : "\\approx ") + text.replacingOccurrences(of: "−", with: "-")
        }
        var entries = graph.functions.map { entry($0.latex, plain: $0.latex) }
        let values = graph.letters.map { "\($0.name) = \(plain($0.value))" }
        if !values.isEmpty { entries.append(entry(values.joined(separator: ",\\; "), plain: values.joined(separator: ", "))) }
        if let tangent = graph.tangentLine {
            let slope = measure(tangent.slope), place = plain(tangent.x)
            entries.append(entry("\\mathrm{slope}\(slope),\\; \(graph.functions[graph.tangent?.function ?? 0].variable)=\(place)", plain: "slope \(slope), \(place)"))
        }
        if let area = graph.area, let value = graph.areaValue {
            let variable = graph.functions[area.function].variable, size = measure(value)
            entries.append(entry("\\int_{\(plain(area.from))}^{\(plain(area.to))}y\\,d\(variable)\(size)", plain: "area \(size)"))
        }

        let gap = 4 * unit, height = entries.map(\.size.height).reduce(0, +) + gap * CGFloat(entries.count - 1) + inset * 2
        let plate = CGRect(x: rect.minX + inset, y: rect.minY + inset, width: (entries.map(\.size.width).max() ?? 0) + line + inset * 3, height: height)
        ctx.setFillColor(look.ground.withAlphaComponent(0.88).cgColor)
        ctx.fill(plate)
        ctx.setStrokeColor(look.ink.withAlphaComponent(0.25).cgColor)
        ctx.setLineWidth(0.75 * unit)
        ctx.stroke(plate)
        var y = plate.minY + inset
        for (index, entry) in entries.enumerated() {
            if index < graph.functions.count {
                ctx.addLines(between: [CGPoint(x: plate.minX + inset, y: y + entry.size.height / 2), CGPoint(x: plate.minX + inset + line, y: y + entry.size.height / 2)])
                strokeCurve(index, side: graph.functions[index].side, color: graph.functions[index].tint.color(onDark: onDark), look: look, in: ctx)
            }
            let x = plate.minX + inset * 2 + line
            if let formula = entry.formula {
                formula.draw(in: ctx, at: CGPoint(x: x, y: y + formula.ascent * entry.scale), color: look.ink.cgColor, scale: entry.scale)
            } else if let plain = entry.plain {
                plain.draw(with: CGRect(origin: CGPoint(x: x, y: y), size: entry.size), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            }
            y += entry.size.height + gap
        }
        return plate
    }

    // MARK: Points

    /// A dot at each point, and its place in numbers for the first few there is room for.
    private static func drawMarks(_ marks: [(point: GraphPoint, color: UIColor)], plane: Plane, clearOf key: CGRect, look: Look, in ctx: CGContext) {
        let unit = look.unit, radius = 3 * unit
        var taken: [CGRect] = key.isNull ? [] : [key]
        let dots = marks.map { CGPoint(x: plane.x($0.point.x), y: plane.y($0.point.y)) }
        for (dot, mark) in zip(dots, marks) {
            let circle = CGRect(x: dot.x - radius, y: dot.y - radius, width: radius * 2, height: radius * 2)
            ctx.setFillColor(mark.color.cgColor)
            ctx.fillEllipse(in: circle)
            ctx.setStrokeColor(look.ground.cgColor)
            ctx.setLineWidth(unit)
            ctx.strokeEllipse(in: circle.insetBy(dx: -unit / 2, dy: -unit / 2))
        }
        var labels = 0
        for (dot, mark) in zip(dots, marks) where labels < 12 {
            let text = look.words(mark.point.label, size: 9.5, weight: .medium), size = text.size(), off = radius + 2 * unit
            let places = [CGPoint(x: dot.x + off, y: dot.y - off - size.height), CGPoint(x: dot.x - off - size.width, y: dot.y - off - size.height),
                          CGPoint(x: dot.x + off, y: dot.y + off), CGPoint(x: dot.x - off - size.width, y: dot.y + off)]
            let boxes = places.map { CGRect(origin: $0, size: size) }
            guard let box = boxes.first(where: { box in plane.rect.contains(box) && !taken.contains { $0.intersects(box) } }) else { continue }
            taken.append(box)
            labels += 1
            ctx.setFillColor(look.ground.withAlphaComponent(0.75).cgColor)
            ctx.fill(box)
            text.draw(at: box.origin)
        }
    }
}

extension GraphPoint {
    /// "(2, 0)", or "≈ (1.41, 0)" when that isn't quite where it is.
    var label: String { (isExact ? "" : "≈ ") + "(\(GraphNumber.text(x)), \(GraphNumber.text(y)))" }
}

extension Graph {
    /// Where any two of the curves meet in sight. Nothing when there is so much of it that the marks would hide the curves.
    var crossings: [GraphPoint] {
        var found: [GraphPoint] = []
        for (index, one) in functions.enumerated() {
            for other in functions[(index + 1)...] {
                for point in GraphMath.crossings(one, other, letters: letters, in: window) where !found.contains(where: { $0.x == point.x && $0.y == point.y }) { found.append(point) }
            }
        }
        return found.count > GraphMath.mostPoints ? [] : found.sorted { $0.x < $1.x }
    }

    var tangentLine: GraphTangent? {
        guard let tangent, let program = GraphProgram(functions[tangent.function].code, letters: letters) else { return nil }
        return GraphMath.tangent(program, at: tangent.x, in: window)
    }

    var areaValue: Double? {
        guard let area, let program = GraphProgram(functions[area.function].code, letters: letters) else { return nil }
        return GraphMath.area(program, from: area.from, to: area.to)
    }

    /// The functions as VoiceOver reads them.
    var spoken: String {
        guard !functions.isEmpty else { return String(localized: "Graph") }
        return String(localized: "Graph of \(functions.map(\.spoken).formatted(.list(type: .and)))")
    }

    /// The zeros and turning points in sight, a line for each function that has some, then where they meet, the tangent and the area.
    var spokenPoints: String {
        var lines = zip(functions, programs).compactMap { function, program -> String? in
            guard let program else { return nil }
            let points = GraphMath.points(program, runs: GraphMath.runs(program, in: window), in: window)
            let roots = points.roots.map { ($0.isExact ? "" : "≈ ") + GraphNumber.text($0.x) }
            let turns = points.turns.filter { window.contains(x: $0.x, y: $0.y) }.map(\.label)
            var said: [String] = functions.count > 1 ? [function.spoken] : []
            if !roots.isEmpty { said.append(String(localized: "Zeros: \(roots.formatted(.list(type: .and)))")) }
            if !turns.isEmpty { said.append(String(localized: "Turning points: \(turns.formatted(.list(type: .and)))")) }
            return roots.isEmpty && turns.isEmpty ? nil : said.joined(separator: ". ")
        }
        let meetings = crossings.map(\.label)
        if !meetings.isEmpty { lines.append(String(localized: "Intersections: \(meetings.formatted(.list(type: .and)))")) }
        if let line = tangentLine { lines.append(String(localized: "Tangent at \(GraphNumber.text(line.x)), slope \(GraphNumber.measured(line.slope).text)")) }
        if let area, let value = areaValue {
            lines.append(String(localized: "Area from \(GraphNumber.text(area.from)) to \(GraphNumber.text(area.to)): \(GraphNumber.measured(value).text)"))
        }
        return lines.joined(separator: "\n")
    }
}

extension Graph.Function {
    var spoken: String { MathFormula.spoken(latex) ?? latex }
}
