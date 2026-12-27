import CoreGraphics
import Foundation

/// Graphs drawn on one pair of axes: the functions, where their sliders stand and which part of the plane shows.
struct Graph: Sendable, Hashable {
    /// `latex` is what was written and `code` what it came to, for `GraphProgram`.
    struct Function: Sendable, Hashable {
        var latex: String
        /// The letter along the horizontal axis.
        var variable = "x"
        var code: String
        var tint = TextBox.Tint.cobalt
        /// Set for an inequality: which side of the curve is shaded.
        var side: Side?
    }

    enum Side: String, Sendable, Decodable {
        case below = "<", upToAndBelow = "<=", above = ">", upToAndAbove = ">="

        var isAbove: Bool { self == .above || self == .upToAndAbove }
        /// Whether the curve itself is left out, which its dashes say.
        var isStrict: Bool { self == .below || self == .above }
    }

    /// The straight line that touches a curve, given as its place among the functions.
    struct Tangent: Sendable, Hashable {
        var function: Int
        var x: Double
    }

    /// What lies between a curve and the horizontal axis from one place to another.
    struct Area: Sendable, Hashable {
        var function: Int
        var from: Double
        var to: Double
    }

    /// Any other letter in a function, which a slider moves.
    struct Letter: Sendable, Hashable {
        var name: String
        var value: Double = 1
        var low: Double = -10
        var high: Double = 10
    }

    /// The part of the plane that shows.
    struct Window: Sendable, Hashable {
        var minX, maxX, minY, maxY: Double
    }

    static let mostFunctions = 6, mostLetters = 8, longestCode = 4000

    var functions: [Function]
    /// Kept so that every number in them can be saved: a notebook with one that is infinite can't be.
    var letters: [Letter] {
        didSet { letters = letters.map(\.kept) }
    }
    var window: Window {
        didSet { window = window.kept }
    }
    /// Whether zeros, turning points and where it meets the vertical axis are marked.
    var showsPoints: Bool
    var tangent: Tangent?
    var area: Area?

    init(functions: [Function], letters: [Letter] = [], window: Window = .usual(), showsPoints: Bool = true, tangent: Tangent? = nil, area: Area? = nil) {
        self.functions = functions
        self.letters = letters.map(\.kept)
        self.window = window.kept
        self.showsPoints = showsPoints
        self.tangent = tangent.flatMap { functions.indices.contains($0.function) && Self.isSound($0.x) ? $0 : nil }
        self.area = area.flatMap { functions.indices.contains($0.function) && Self.isSound($0.from) && Self.isSound($0.to) ? $0 : nil }
    }

    private static func isSound(_ value: Double) -> Bool { value.isFinite && abs(value) <= Letter.limit }

    /// Each function ready to work out, nil for one whose code can't be run.
    var programs: [GraphProgram?] { functions.map { GraphProgram($0.code, letters: letters) } }
}

extension Graph.Letter {
    static let limit = 1e9

    fileprivate var isSound: Bool {
        !name.isEmpty && name.utf8.count <= 40 && !name.contains(" ") && [value, low, high].allSatisfy { $0.isFinite && abs($0) <= Self.limit }
            && low < high && low <= value && value <= high
    }

    fileprivate var kept: Graph.Letter { isSound ? self : set(to: value.isFinite ? value : 1) }

    /// The slider moved, its ends making way for a value past them.
    func set(to newValue: Double) -> Graph.Letter {
        guard newValue.isFinite else { return self }
        var copy = self
        copy.value = min(max(newValue, -Self.limit), Self.limit)
        if !low.isFinite || !high.isFinite || low >= high { (copy.low, copy.high) = (-10, 10) }
        copy.low = max(min(copy.low, copy.value), -Self.limit)
        copy.high = min(max(copy.high, copy.value), Self.limit)
        return copy
    }
}

extension Graph.Window {
    /// Ten each way from the middle, and as much up and down as keeps the squares of the grid square.
    static func usual(ratio: Double = 4.0 / 3) -> Graph.Window {
        Graph.Window(minX: -10, maxX: 10, minY: -10 / ratio, maxY: 10 / ratio)
    }

    var width: Double { maxX - minX }
    var height: Double { maxY - minY }

    func contains(x: Double, y: Double) -> Bool { x >= minX && x <= maxX && y >= minY && y <= maxY }

    /// Finite, the right way round and neither too small nor too large to draw, whatever a pinch or a file made of it.
    var kept: Graph.Window {
        let (left, right) = Self.kept(minX, maxX), (foot, top) = Self.kept(minY, maxY)
        return Graph.Window(minX: left, maxX: right, minY: foot, maxY: top)
    }

    /// A side that is right already is left exactly as it is, so that reading a graph doesn't change it.
    private static func kept(_ low: Double, _ high: Double) -> (Double, Double) {
        guard low.isFinite, high.isFinite, abs(low) <= 1e12, abs(high) <= 1e12 else { return (-10, 10) }
        let middle = (low + high) / 2, least = max(1e-6, abs(middle) * 1e-6), most = 1e9
        if high - low >= least * 0.999, high - low <= most * 1.001, abs(middle) <= most { return (low, high) }
        let held = min(max(middle, -most), most), half = min(max(high - low, least), most) / 2
        return (held - half, held + half)
    }

    /// Moved by parts of its own width and height.
    func moved(x: Double, y: Double) -> Graph.Window {
        Graph.Window(minX: minX + x * width, maxX: maxX + x * width, minY: minY + y * height, maxY: maxY + y * height).kept
    }

    /// Showing `factor` times less of the plane, with the point at `x`, `y` held still: parts of the window from its left and its foot.
    func zoomed(by factor: Double, x: Double = 0.5, y: Double = 0.5) -> Graph.Window {
        guard factor.isFinite, factor > 0 else { return self }
        let atX = minX + x * width, atY = minY + y * height
        return Graph.Window(minX: atX + (minX - atX) / factor, maxX: atX + (maxX - atX) / factor,
                            minY: atY + (minY - atY) / factor, maxY: atY + (maxY - atY) / factor).kept
    }
}

// MARK: Storage

extension Graph {
    /// Nil for anything out of shape, so that the item stays as it was read. Whether the code runs is found out when it is drawn.
    init?(json: JSONValue) {
        guard let view = json["view"]?.arrayValue?.compactMap(\.doubleValue), view.count == 4,
              let stored = json["functions"]?.arrayValue, (1...Self.mostFunctions).contains(stored.count) else { return nil }
        let functions = stored.compactMap(Function.init(json:)), values = json["letters"]?.arrayValue ?? []
        let letters = values.compactMap(Letter.init(json:)), window = Window(minX: view[0], maxX: view[1], minY: view[2], maxY: view[3])
        guard functions.count == stored.count, letters.count == values.count, letters.count <= Self.mostLetters, window == window.kept else { return nil }
        let tangent = json["tangent"].flatMap(Tangent.init(json:)), area = json["area"].flatMap(Area.init(json:))
        self.init(functions: functions, letters: letters, window: window, showsPoints: json["points"]?.boolValue ?? true, tangent: tangent, area: area)
        guard (self.tangent == nil) == (json["tangent"] == nil), (self.area == nil) == (json["area"] == nil) else { return nil }
    }

    var json: JSONValue {
        var object: [String: JSONValue] = ["view": .array([window.minX, window.maxX, window.minY, window.maxY].map(JSONValue.number)), "points": .bool(showsPoints),
                                           "functions": .array(functions.map(\.json)), "letters": .array(letters.map(\.json))]
        // Left out when there are none, so that a graph from before them is stored as it was.
        if let tangent { object["tangent"] = .object(["function": .number(Double(tangent.function)), "x": .number(tangent.x)]) }
        if let area { object["area"] = .object(["function": .number(Double(area.function)), "from": .number(area.from), "to": .number(area.to)]) }
        return .object(object)
    }
}

extension Graph.Tangent {
    fileprivate init?(json: JSONValue) {
        guard let function = json["function"]?.intValue, let x = json["x"]?.doubleValue else { return nil }
        self.init(function: function, x: x)
    }
}

extension Graph.Area {
    fileprivate init?(json: JSONValue) {
        guard let function = json["function"]?.intValue, let from = json["from"]?.doubleValue, let to = json["to"]?.doubleValue else { return nil }
        self.init(function: function, from: from, to: to)
    }
}

extension Graph.Function {
    fileprivate init?(json: JSONValue) {
        guard let latex = json["latex"]?.stringValue, let code = json["code"]?.stringValue,
              latex.utf8.count <= Graph.longestCode, code.utf8.count <= Graph.longestCode else { return nil }
        let side = json["side"]?.stringValue.flatMap(Graph.Side.init(rawValue:))
        guard (side == nil) == (json["side"] == nil) else { return nil }
        self.init(latex: latex, variable: json["x"]?.stringValue ?? "x", code: code,
                  tint: json["tint"]?.stringValue.flatMap(TextBox.Tint.init(rawValue:)) ?? .ink, side: side)
    }

    fileprivate var json: JSONValue {
        var object: [String: JSONValue] = ["latex": .string(latex), "x": .string(variable), "code": .string(code), "tint": .string(tint.rawValue)]
        if let side { object["side"] = .string(side.rawValue) }
        return .object(object)
    }

    /// Whether it is an equation with nothing in it named as the height, drawn as its left side minus its right.
    var isDifference: Bool {
        let sides = latex.split(separator: "=", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard sides.count == 2 else { return false }
        let name = #"^(?!\\(sin|cos|tan|sec|csc|cot|arc|ln|log|exp|sqrt|frac))([A-Za-z]|\\[a-z]+)'*(\s*_\s*(\w|\{\w+\}))?\s*'*\s*(\(.*\))?$"#
        let isNamed = sides[0].range(of: name, options: .regularExpression) != nil
        return !(isNamed && sides[0] != variable) && sides[1] != "y"
    }
}

extension Graph.Letter {
    fileprivate init?(json: JSONValue) {
        guard let name = json["name"]?.stringValue, let value = json["value"]?.doubleValue,
              let low = json["low"]?.doubleValue, let high = json["high"]?.doubleValue else { return nil }
        self.init(name: name, value: value, low: low, high: high)
        guard isSound else { return nil }
    }

    fileprivate var json: JSONValue {
        .object(["name": .string(name), "value": .number(value), "low": .number(low), "high": .number(high)])
    }
}
