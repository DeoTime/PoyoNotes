import Foundation

/// A function as a list of steps on a stack, made from the code the parser in `math/` writes: "$a x 2 ^ *" is ax². It is worked
/// out here rather than in JavaScript, so that a page can be drawn on any thread, and fast enough to follow a slider.
struct GraphProgram: Sendable {
    private enum Call: String, Sendable {
        case abs, sqrt, sin, cos, tan, sec, csc, cot, arcsin, arccos, arctan, ln, exp
    }

    private enum Step: Sendable {
        case number(Double), variable, add, subtract, multiply, divide, power, negate, root, oddRoot, call(Call)
    }

    private let steps: [Step]
    private let depth: Int

    /// Nil for a word it doesn't know, a letter that has no slider, or steps that don't come to one number.
    init?(_ code: String, letters: [Graph.Letter]) {
        var steps: [Step] = [], height = 0, depth = 0
        for word in code.split(separator: " ") {
            guard let (step, takes) = Self.step(word, letters: letters), height >= takes else { return nil }
            height += 1 - takes
            depth = max(depth, height)
            steps.append(step)
        }
        guard height == 1, depth <= 64 else { return nil }
        self.steps = steps
        self.depth = depth
    }

    /// What a word does, and how many numbers it takes off the stack.
    private static func step(_ word: Substring, letters: [Graph.Letter]) -> (Step, Int)? {
        switch word {
        case "x": return (.variable, 0)
        case "pi": return (.number(.pi), 0)
        case "e": return (.number(M_E), 0)
        case "+": return (.add, 2)
        case "-": return (.subtract, 2)
        case "*": return (.multiply, 2)
        case "/": return (.divide, 2)
        case "^": return (.power, 2)
        case "neg": return (.negate, 1)
        case "root": return (.root, 2)
        case "rootq": return (.oddRoot, 3)
        default:
            if let call = Call(rawValue: String(word)) { return (.call(call), 1) }
            if word.first == "$" {
                let name = String(word.dropFirst())
                return letters.first { $0.name == name }.map { (.number($0.value), 0) }
            }
            return number(word).map { (.number($0), 0) }
        }
    }

    /// Only digits, a point, a sign and an exponent: `Double` would read "nan" and "inf" as numbers too.
    private static func number(_ word: Substring) -> Double? {
        guard word.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 || $0 == 45 || $0 == 43 || $0 == 101 }) else { return nil }
        return Double(word).flatMap { $0.isFinite ? $0 : nil }
    }

    /// Its height at `x`. Not finite where it has none, as left of nought for a square root.
    func callAsFunction(_ x: Double) -> Double {
        withUnsafeTemporaryAllocation(of: Double.self, capacity: depth) { stack -> Double in
            var top = -1
            for step in steps {
                switch step {
                case .number(let value):
                    top += 1
                    stack[top] = value
                case .variable:
                    top += 1
                    stack[top] = x
                case .add:
                    top -= 1
                    stack[top] += stack[top + 1]
                case .subtract:
                    top -= 1
                    stack[top] -= stack[top + 1]
                case .multiply:
                    top -= 1
                    stack[top] *= stack[top + 1]
                case .divide:
                    top -= 1
                    stack[top] /= stack[top + 1]
                case .power:
                    top -= 1
                    stack[top] = pow(stack[top], stack[top + 1])
                case .negate:
                    stack[top] = -stack[top]
                case .root:
                    top -= 1
                    stack[top] = Self.root(of: stack[top], stack[top + 1])
                case .oddRoot:
                    top -= 2
                    stack[top] = Self.power(of: stack[top], stack[top + 1], over: stack[top + 2])
                case .call(let call):
                    stack[top] = Self.work(out: call, stack[top])
                }
            }
            return stack[0]
        }
    }

    /// The nth root, which an odd n takes of a negative number too.
    private static func root(of value: Double, _ n: Double) -> Double {
        if n == 2 { return value.squareRoot() }
        if n == 3 { return cbrt(value) }
        return value < 0 && isOdd(n) ? -pow(-value, 1 / n) : pow(value, 1 / n)
    }

    /// The power p/q for an odd q, which a negative number has as well.
    private static func power(of value: Double, _ p: Double, over q: Double) -> Double {
        let size = pow(abs(value), p / q)
        return value < 0 && isOdd(p) ? -size : size
    }

    private static func isOdd(_ number: Double) -> Bool { abs(number.truncatingRemainder(dividingBy: 2)) == 1 }

    private static func work(out call: Call, _ value: Double) -> Double {
        switch call {
        case .abs: abs(value)
        case .sqrt: value.squareRoot()
        case .sin: sin(value)
        case .cos: cos(value)
        case .tan: tan(value)
        case .sec: 1 / cos(value)
        case .csc: 1 / sin(value)
        case .cot: 1 / tan(value)
        case .arcsin: asin(value)
        case .arccos: acos(value)
        case .arctan: atan(value)
        case .ln: log(value)
        case .exp: exp(value)
        }
    }
}

/// Something worth marking on a curve, in the numbers it is shown with.
struct GraphPoint: Sendable, Hashable {
    var x: Double
    var y: Double
    var isRoot = false
    var isTurn = false
    /// Off when the numbers were rounded to be shown.
    var isExact: Bool
}

/// What a curve has to mark, from left to right. Nothing when there is so much of it that the marks would hide the curve.
struct GraphPoints: Sendable, Hashable {
    var all: [GraphPoint] = []
    var isCrowded = false

    var roots: [GraphPoint] { all.filter(\.isRoot) }
    var turns: [GraphPoint] { all.filter(\.isTurn) }
}

/// Where a tangent touches its curve, and how steep it is.
struct GraphTangent: Sendable, Hashable {
    var x: Double
    var y: Double
    var slope: Double
}

/// Curves worked out for drawing. The points are measured from the curve and not proved, so they are never called checked.
enum GraphMath {
    static let mostPoints = 60

    /// The curve in unbroken runs, from one side of the window to the other. It breaks where it has no value and where it jumps.
    static func runs(_ f: GraphProgram, in window: Graph.Window, samples: Int = 640) -> [[SIMD2<Double>]] {
        var runs: [[SIMD2<Double>]] = [], run: [SIMD2<Double>] = []
        func end() {
            if run.count > 1 { runs.append(run) }
            run = []
        }
        var last = SIMD2(x: window.minX, y: f(window.minX))
        if last.y.isFinite { run.append(last) }
        for index in 1...max(samples, 1) {
            let x = window.minX + window.width * Double(index) / Double(max(samples, 1))
            let point = SIMD2(x: x, y: f(x))
            switch (last.y.isFinite, point.y.isFinite) {
            case (true, false):
                let edge = edge(of: f, from: last, to: point.x)
                if edge.x > last.x { run.append(edge) }
                end()
            case (false, true):
                let edge = edge(of: f, from: point, to: last.x)
                if edge.x < point.x { run.append(edge) }
                run.append(point)
            case (true, true):
                let shows = max(last.y, point.y) >= window.minY && min(last.y, point.y) <= window.maxY
                let jumps = shows && abs(point.y - last.y) > window.height / 8 || last.y * point.y < 0
                if jumps, let (before, after) = gap(in: f, from: last, to: point) {
                    if before.x > last.x { run.append(before) }
                    end()
                    if after.x < point.x { run.append(after) }
                }
                run.append(point)
            case (false, false):
                break
            }
            last = point
        }
        end()
        return runs
    }

    /// Where the curve begins or ends between a point on it and a place that has none, so that √x starts on the axis.
    private static func edge(of f: GraphProgram, from point: SIMD2<Double>, to empty: Double) -> SIMD2<Double> {
        var inside = point, outside = empty
        for _ in 0..<40 {
            let x = (inside.x + outside) / 2, y = f(x)
            if y.isFinite { inside = SIMD2(x: x, y: y) } else { outside = x }
        }
        return inside
    }

    /// The two sides of a break between two points, or nil when the curve only climbs steeply. Halved towards the bigger step,
    /// a real curve's step shrinks and a break's doesn't.
    private static func gap(in f: GraphProgram, from start: SIMD2<Double>, to end: SIMD2<Double>) -> (SIMD2<Double>, SIMD2<Double>)? {
        var a = start, b = end
        for _ in 0..<40 {
            let x = (a.x + b.x) / 2, middle = SIMD2(x: x, y: f(x))
            guard middle.y.isFinite else { return (edge(of: f, from: a, to: x), edge(of: f, from: b, to: x)) }
            if x <= a.x || x >= b.x { break }
            if abs(middle.y - a.y) > abs(b.y - middle.y) { b = middle } else { a = middle }
        }
        return abs(b.y - a.y) > abs(end.y - start.y) / 2 ? (a, b) : nil
    }

    /// Zeros, turning points and where the curve meets the vertical axis. Heights outside the window are among them.
    static func points(_ f: GraphProgram, runs: [[SIMD2<Double>]], in window: Graph.Window) -> GraphPoints {
        var roots: [Double] = [], turns: [SIMD2<Double>] = []
        func isCrowded() -> Bool { roots.count + turns.count > mostPoints }
        for run in runs {
            for index in run.indices {
                let point = run[index], before = index > 0 ? run[index - 1] : nil, after = index + 1 < run.count ? run[index + 1] : nil
                if let before, before.y * point.y < 0 {
                    roots.append(root(of: f, from: before, to: point))
                } else if point.y == 0 {
                    // Not one of a stretch of zeros.
                    if before?.y != 0, after?.y != 0 { roots.append(point.x) }
                } else if before == nil || after == nil, abs(point.y) < window.height * 1e-6, point.x > window.minX, point.x < window.maxX {
                    // Where √(x - 0.1) begins its height is only nearly nought.
                    roots.append(point.x)
                }
                if isCrowded() { return GraphPoints(isCrowded: true) }
            }
            // Which way the curve last went, and the point that step ended at. Steps too small to be more than rounding don't count.
            var way = 0.0, step = 0.0, at = 0
            for index in run.indices.dropFirst() {
                let rise = run[index].y - run[index - 1].y
                guard abs(rise) > max(window.height * 1e-12, abs(run[index].y) * 1e-14) else { continue }
                if way * rise < 0, index - at <= 24 {
                    let turn = top(of: f, from: run[at - 1].x, to: run[index].x, way: way)
                    // Beside a break that was too small to see, the search runs off towards it.
                    let beyond = abs(turn.y - run[at].y)
                    if turn.y.isFinite, beyond <= 4 * max(abs(rise), abs(step)) { turns.append(turn) }
                    if isCrowded() { return GraphPoints(isCrowded: true) }
                }
                (way, step, at) = (rise > 0 ? 1 : -1, rise, index)
            }
        }
        return GraphPoints(all: tidied(f, roots: roots, turns: turns, in: window))
    }

    /// Where two curves meet, from left to right.
    static func crossings(_ one: Graph.Function, _ other: Graph.Function, letters: [Graph.Letter], in window: Graph.Window) -> [GraphPoint] {
        guard let f = GraphProgram(one.code, letters: letters), let apart = GraphProgram("\(one.code) \(other.code) -", letters: letters) else { return [] }
        let up = GraphNumber.places(for: window.height), flat = window.height * 1e-9, gaps = runs(apart, in: window)
        // One curve written in two ways is apart only by rounding, and meets itself nowhere in particular.
        let isSame = gaps.allSatisfy { run in run.allSatisfy { point in abs(point.y) <= max(flat, abs(f(point.x)) * 1e-12) } }
        if isSame { return [] }
        return points(apart, runs: gaps, in: window).roots.compactMap { root in
            let height = f(root.x), y = GraphNumber.rounded(height, to: up + 2), isExact = root.isExact && abs(y - height) <= flat
            guard height.isFinite, window.contains(x: root.x, y: height) else { return nil }
            return GraphPoint(x: root.x, y: isExact ? y : GraphNumber.about(height, to: up), isExact: isExact)
        }
    }

    /// The line that touches the curve at `x`, or nil at a corner, a break and where it is upright. Measured from the curve, like its points.
    static func tangent(_ f: GraphProgram, at x: Double, in window: Graph.Window) -> GraphTangent? {
        let y = f(x), reach = max(1, abs(x)), wide = max(min(window.width * 1e-4, reach * 1e-3), reach * 1e-5), close = wide / 8
        func slopes(_ step: Double) -> (before: Double, after: Double) { ((y - f(x - step)) / step, (f(x + step) - y) / step) }
        let far = slopes(wide), near = slopes(close)
        guard [y, far.before, far.after, near.before, near.after].allSatisfy(\.isFinite) else { return nil }
        let first = (far.before + far.after) / 2, second = (near.before + near.after) / 2
        // What is left of the error falls with the square of the step.
        let slope = second + (second - first) / 63, least = max(window.height / window.width, abs(slope)) * 1e-3
        // Closer in, a smooth curve's two sides agree better and a corner's don't.
        let bend = abs(near.after - near.before)
        if bend <= least || bend < abs(far.after - far.before) / 2, abs(second - first) <= max(least, abs(second) / 5) { return GraphTangent(x: x, y: y, slope: slope) }
        // One such as x^{4/3} settles more slowly, so each side is followed to where it is going.
        guard let left = settled(far.before, near.before, slopes(close / 8).before), let right = settled(far.after, near.after, slopes(close / 8).after) else { return nil }
        let middle = (left + right) / 2
        return abs(left - right) <= max(window.height / window.width, abs(middle)) * 1e-3 ? GraphTangent(x: x, y: y, slope: middle) : nil
    }

    /// What three slopes, each measured eight times closer in than the last, are going towards. Nil when they aren't settling.
    private static func settled(_ a: Double, _ b: Double, _ c: Double) -> Double? {
        guard c.isFinite else { return nil }
        if a == b { return c }
        let ratio = (c - b) / (b - a)
        return ratio >= 0 && ratio <= 0.75 ? c + (c - b) * ratio / (1 - ratio) : nil
    }

    /// The area between the curve and the axis, less where it is below. Nil where the curve has no value or runs off without end.
    static func area(_ f: GraphProgram, from start: Double, to end: Double) -> Double? {
        guard start != end else { return 0 }
        guard start < end else { return area(f, from: end, to: start).map { -$0 } }
        let pieces = 64, width = (end - start) / Double(pieces)
        let places = (0...pieces * 2).map { start + width * Double($0) / 2 }, heights = places.map { f($0) }
        guard heights.allSatisfy(\.isFinite) else { return nil }
        let sizes = heights.map { abs($0) }, tallest = sizes.max() ?? 0
        if tallest > 0, let index = sizes.firstIndex(of: tallest) {
            // A height that is gone right beside it was measured next to a break, and not on a hill.
            let beside = [f(places[index] - width * 1e-6), f(places[index] + width * 1e-6)]
            guard beside.contains(where: { abs($0) > tallest / 2 }) else { return nil }
        }
        let tolerance = max(1e-12 * (end - start) * tallest, .leastNormalMagnitude)
        var left = 200_000
        /// Simpson's rule on a piece, halved until halving changes nothing.
        func measured(_ a: Double, _ b: Double, _ low: Double, _ middle: Double, _ high: Double, _ whole: Double, _ depth: Int) -> Double? {
            left -= 1
            let m = (a + b) / 2, before = f((a + m) / 2), after = f((m + b) / 2)
            guard left > 0, depth > 0, before.isFinite, after.isFinite else { return nil }
            let one = (m - a) / 6 * (low + 4 * before + middle), other = (b - m) / 6 * (middle + 4 * after + high), change = one + other - whole
            if abs(change) <= 15 * tolerance { return one + other + change / 15 }
            guard let first = measured(a, m, low, before, middle, one, depth - 1), let second = measured(m, b, middle, after, high, other, depth - 1) else { return nil }
            return first + second
        }
        var total = 0.0
        for index in 0..<pieces {
            let a = start + width * Double(index), low = heights[index * 2], middle = heights[index * 2 + 1], high = heights[index * 2 + 2]
            guard let piece = measured(a, a + width, low, middle, high, width / 6 * (low + 4 * middle + high), 44) else { return nil }
            total += piece
        }
        return total
    }

    private static func root(of f: GraphProgram, from start: SIMD2<Double>, to end: SIMD2<Double>) -> Double {
        var a = start.x, b = end.x
        for _ in 0..<60 {
            let middle = (a + b) / 2, height = f(middle)
            if height == 0 { return middle }
            if (height < 0) == (start.y < 0) { a = middle } else { b = middle }
        }
        return (a + b) / 2
    }

    /// The highest point between two others, or the lowest when `way` is down.
    private static func top(of f: GraphProgram, from start: Double, to end: Double, way: Double) -> SIMD2<Double> {
        var a = start, b = end
        for _ in 0..<60 {
            let third = (b - a) / 3, left = f(a + third) * way, right = f(b - third) * way
            if left <= right { a += third }
            if right <= left { b -= third }
            guard left.isFinite, right.isFinite else { break }
        }
        let x = (a + b) / 2
        return SIMD2(x: x, y: f(x))
    }

    /// The points in numbers that can be read, one for each place: a turning point on the axis is a zero as well.
    private static func tidied(_ f: GraphProgram, roots: [Double], turns: [SIMD2<Double>], in window: Graph.Window) -> [GraphPoint] {
        let near = window.width * 1e-6, flat = window.height * 1e-9
        let across = GraphNumber.places(for: window.width), up = GraphNumber.places(for: window.height)
        var points: [GraphPoint] = []
        for turn in turns {
            let x = GraphNumber.rounded(turn.x, to: across + 2), height = turn.y, y = GraphNumber.rounded(height, to: up + 2)
            let isExact = abs(x - turn.x) <= near / 100 && abs(f(x) - y) <= flat
            points.append(GraphPoint(x: isExact ? x : GraphNumber.about(turn.x, to: across), y: isExact ? y : GraphNumber.about(height, to: up),
                                     isRoot: abs(height) <= flat, isTurn: true, isExact: isExact))
        }
        for root in roots where !turns.contains(where: { abs($0.x - root) <= near && abs($0.y) <= flat }) {
            let x = GraphNumber.rounded(root, to: across + 2), isExact = abs(x - root) <= near && abs(f(x)) <= flat / 1000
            points.append(GraphPoint(x: isExact ? x : GraphNumber.about(root, to: across), y: 0, isRoot: true, isExact: isExact))
        }
        let start = f(0)
        if window.minX <= 0, window.maxX >= 0, start.isFinite, !(roots + turns.map(\.x)).contains(where: { abs($0) <= near }) {
            let y = GraphNumber.rounded(start, to: up + 2), isExact = abs(y - start) <= flat / 1000
            points.append(GraphPoint(x: 0, y: isExact ? y : GraphNumber.about(start, to: up), isExact: isExact))
        }
        return points.sorted { $0.x < $1.x }
    }

    // MARK: Choosing the window

    /// Whether enough of any curve can be seen for the window to be worth keeping.
    static func shows(_ programs: [GraphProgram], in window: Graph.Window) -> Bool {
        programs.contains { f in
            (0..<200).filter { window.contains(x: window.minX, y: f(window.minX + window.width * (Double($0) + 0.5) / 200)) }.count >= 20
        }
    }

    /// A window round what the curves have to show: their zeros, turning points and height at nought, or else most of their heights.
    static func fitted(_ programs: [GraphProgram], ratio: Double = 4.0 / 3) -> Graph.Window {
        let usual = Graph.Window.usual(ratio: ratio)
        var marks: [GraphPoint] = []
        for reach in [10.0, 100, 1000] {
            let window = Graph.Window(minX: -reach, maxX: reach, minY: -reach, maxY: reach)
            let found = programs.map { points($0, runs: runs($0, in: window), in: window) }
            if found.contains(where: \.isCrowded) { break }
            marks = found.flatMap(\.all)
            if marks.contains(where: { $0.isRoot || $0.isTurn }) { break }
        }
        let across = span(marks.map(\.x), padding: 0.75, or: usual.width)
        if across.isGuessed, !marks.isEmpty, marks.allSatisfy({ usual.contains(x: usual.minX, y: $0.y) }) {
            return Graph.Window(minX: across.low, maxX: across.high, minY: usual.minY, maxY: usual.maxY).kept
        }
        var heights = marks.map(\.y)
        if heights.isEmpty {
            let window = Graph.Window(minX: across.low, maxX: across.high, minY: usual.minY, maxY: usual.maxY)
            let all = programs.flatMap { runs($0, in: window).joined() }.map(\.y).sorted()
            // Without the few that run off beside a break.
            if !all.isEmpty { heights = [all[all.count / 50], all[all.count - 1 - all.count / 50]] }
        }
        let up = span(heights + [0], padding: 0.5, or: (across.high - across.low) / ratio)
        return Graph.Window(minX: across.low, maxX: across.high, minY: up.low, maxY: up.high).kept
    }

    /// Room for all the values with some to spare, or `width` about the only one there is.
    private static func span(_ values: [Double], padding: Double, or width: Double) -> (low: Double, high: Double, isGuessed: Bool) {
        let low = values.min() ?? 0, high = values.max() ?? 0, room = high - low
        guard room > 1e-6 else { return (low - width / 2, low + width / 2, true) }
        return (low - room * padding, high + room * padding, false)
    }
}

/// Numbers as they stand on a graph. They keep a point in every language, as the formulas beside them do.
enum GraphNumber {
    /// How many decimals tell two places apart in a window this wide.
    static func places(for width: Double) -> Int {
        guard width.isFinite, width > 0 else { return 2 }
        return min(max(2 - Int((log10(width / 5)).rounded(.down)), 0), 9)
    }

    static func rounded(_ value: Double, to places: Int) -> Double {
        let scale = pow(10, Double(places)), whole = (value * scale).rounded()
        return whole.isFinite ? (whole == 0 ? 0 : whole / scale) : value
    }

    /// Rounded too, but to its first figures when it would come out as nought.
    static func about(_ value: Double, to places: Int) -> Double {
        let near = rounded(value, to: places)
        guard near == 0, abs(value) > 1e-12 else { return near }
        return rounded(value, to: 1 - Int(log10(abs(value)).rounded(.down)))
    }

    /// A measured value as it is shown, and whether that is all of it.
    static func measured(_ value: Double) -> (text: String, isExact: Bool) {
        let near = rounded(value, to: 4)
        if abs(near - value) <= 1e-8 * max(1, abs(value)) { return (text(near), true) }
        return (text(about(value, to: 3)), false)
    }

    /// A slider's value, at the nearest of about two hundred stops or more along it.
    static func stepped(_ value: Double, over width: Double) -> Double {
        guard width.isFinite, width > 0 else { return value }
        let scale = pow(10, 2 - (log10(width)).rounded(.down)), whole = (value * scale).rounded()
        return whole.isFinite ? (whole == 0 ? 0 : whole / scale) : value
    }

    static func text(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        guard value != 0 else { return "0" }
        guard (1e-4..<1e6).contains(abs(value)) else {
            let parts = String(format: "%.2e", value).split(separator: "e")
            guard parts.count == 2, let power = Int(parts[1]) else { return String(value) }
            let raised = String(power).map { String(superscripts[$0] ?? $0) }.joined()
            return trimmed(String(parts[0])) + "×10" + raised
        }
        return trimmed(String(format: "%.9f", value))
    }

    /// A typed number, or nil. A comma is taken for a point.
    static func read(_ text: String) -> Double? {
        let plain = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        guard !plain.isEmpty, plain.allSatisfy({ "0123456789.-".contains($0) }) else { return nil }
        return Double(plain).flatMap { $0.isFinite ? $0 : nil }
    }

    private static let superscripts: [Character: Character] = ["-": "⁻", "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶",
                                                               "7": "⁷", "8": "⁸", "9": "⁹"]

    private static func trimmed(_ number: String) -> String {
        var text = number
        if text.contains(".") {
            while text.last == "0" { text.removeLast() }
            if text.last == "." { text.removeLast() }
        }
        return text.replacingOccurrences(of: "-", with: "−")
    }
}
