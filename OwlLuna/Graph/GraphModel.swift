import Foundation
import Observation

/// What `graphMath` in `math/` makes of something to draw: the steps of a function, or why it can't be drawn.
struct GraphReading: Decodable, Sendable, Equatable {
    var latex: String?
    var x: String?
    /// The letters that need a slider.
    var letters: [String]?
    var code: String?
    var reason: String?
    /// For an inequality.
    var side: Graph.Side?

    var function: Graph.Function? {
        guard let latex, let code else { return nil }
        return Graph.Function(latex: latex, variable: x ?? "x", code: code, side: side)
    }
}

/// A graph while it is being made: what is typed for each function, and what that came to.
@MainActor
@Observable
final class GraphModel {
    struct Row: Identifiable {
        let id = UUID()
        var text: String
        var tint: TextBox.Tint
        /// The last thing typed here that could be drawn, which stays on the graph while more is typed.
        fileprivate(set) var function: Graph.Function?
        /// Why what is typed can't be drawn.
        fileprivate(set) var reason: String?
        /// The text `function` or `reason` came from.
        fileprivate var readText: String?

        var isBlank: Bool { text.allSatisfy(\.isWhitespace) }
        /// Whether it is a curve with a slope and an area, and not the edge of an inequality.
        var isCurve: Bool { function != nil && function?.side == nil }
        fileprivate var isReady: Bool { isBlank || readText == text && reason == nil && function != nil }
    }

    private(set) var rows: [Row]
    private(set) var window: Graph.Window
    var showsPoints: Bool
    /// The row with the tangent, and where it touches.
    private(set) var tangentRow: Row.ID?
    private(set) var tangentX = 0.0
    /// The row with the area, and what it goes between.
    private(set) var areaRow: Row.ID?
    private(set) var areaFrom = 0.0
    private(set) var areaTo = 1.0
    /// Why there is no derivative, to be said once.
    var noDerivative: String?
    /// Width over height of the graph on the page.
    let ratio: Double
    /// Every letter met so far, so that a slider is still where it was when its letter comes back.
    private var letters: [Graph.Letter]
    @ObservationIgnored private let original: Graph?
    /// Until someone moves the graph it goes to where there is something to see.
    @ObservationIgnored private var isWindowChosen: Bool
    @ObservationIgnored private let reader: @Sendable (String) async -> GraphReading
    @ObservationIgnored private let deriver: @Sendable (String, String) async -> GraphReading

    /// Opens `graph`, or starts one with the formulas in `latex`. `deriver` is given a formula and the letter along its axis.
    init(_ graph: Graph? = nil, latex: String = "", ratio: Double = 4.0 / 3,
         reader: @escaping @Sendable (String) async -> GraphReading = { await SolveChecker.shared.graph($0) },
         deriver: @escaping @Sendable (String, String) async -> GraphReading = { await SolveChecker.shared.derivative($0, along: $1) }) {
        let ratio = ratio.isFinite && ratio > 0 ? ratio : 4.0 / 3
        original = graph
        self.ratio = ratio
        self.reader = reader
        self.deriver = deriver
        letters = graph?.letters ?? []
        showsPoints = graph?.showsPoints ?? true
        window = graph?.window ?? .usual(ratio: ratio)
        isWindowChosen = graph != nil
        if let graph {
            rows = graph.functions.map { Row(text: $0.latex, tint: $0.tint, function: $0, readText: $0.latex) }
        } else {
            rows = zip(GraphModel.formulas(in: latex), GraphModel.tints + GraphModel.tints).map { Row(text: $0, tint: $1) }
        }
        if let tangent = graph?.tangent { (tangentRow, tangentX) = (rows[tangent.function].id, tangent.x) }
        if let area = graph?.area { (areaRow, areaFrom, areaTo) = (rows[area.function].id, area.from, area.to) }
    }

    private static let tints: [TextBox.Tint] = [.cobalt, .tomato, .moss, .plum, .ink]

    /// Handwriting with several equations is read as one block with a line for each.
    static func formulas(in latex: String) -> [String] {
        let whole = SolveAnswer.clean(latex)
        guard whole.contains("\\begin{") else { return [whole] }
        let lines = whole.replacingOccurrences(of: #"\\(begin|end)\{[a-z]+\*?\}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&", with: "").components(separatedBy: "\\\\")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty ? [whole] : Array(lines.prefix(Graph.mostFunctions))
    }

    // MARK: What it comes to

    /// The letters in what is drawn now, in the order they were met.
    var sliders: [Graph.Letter] {
        let words = Set(rows.compactMap(\.function).flatMap { $0.code.split(separator: " ") })
        return letters.filter { words.contains(Substring("$" + $0.name)) }
    }

    var graph: Graph {
        let drawn = rows.filter { $0.function != nil }
        let functions = drawn.compactMap { row -> Graph.Function? in
            var function = row.function
            function?.tint = row.tint
            return function
        }
        let tangent = drawn.firstIndex { $0.id == tangentRow && $0.isCurve }.map { Graph.Tangent(function: $0, x: tangentX) }
        let area = drawn.firstIndex { $0.id == areaRow && $0.isCurve }.map { Graph.Area(function: $0, from: areaFrom, to: areaTo) }
        return Graph(functions: functions, letters: sliders, window: window, showsPoints: showsPoints, tangent: tangent, area: area)
    }

    /// Whether everything typed is on the graph, and it would be read back as it is.
    var canSave: Bool {
        guard rows.allSatisfy(\.isReady) else { return false }
        let graph = graph
        return Graph(json: graph.json) == graph
    }

    var hasTooManyLetters: Bool { sliders.count > Graph.mostLetters }

    /// Whether closing now would throw something away.
    var isChanged: Bool {
        guard let original else { return !rows.allSatisfy(\.isBlank) }
        return graph != original || !rows.allSatisfy(\.isReady)
    }

    /// Whether a curve has so many points to mark that none are.
    var isCrowded: Bool {
        guard showsPoints else { return false }
        let graph = graph
        return graph.programs.contains { program in
            program.map { GraphMath.points($0, runs: GraphMath.runs($0, in: graph.window), in: graph.window).isCrowded } ?? false
        }
    }

    // MARK: Changes

    var canAdd: Bool { rows.count < Graph.mostFunctions }

    func add() {
        guard canAdd else { return }
        let used = rows.map(\.tint)
        rows.append(Row(text: "", tint: Self.tints.first { !used.contains($0) } ?? .cobalt))
    }

    /// The last row is only emptied, so that there is always one to type in.
    func remove(_ id: Row.ID) {
        rows.removeAll { $0.id == id }
        // The next curve to have one finds a place of its own.
        if tangentRow == id { tangentRow = nil }
        if areaRow == id { areaRow = nil }
        if rows.isEmpty { add() }
    }

    /// Adds the derivative of a row under it, or says why it has none.
    func addDerivative(of id: Row.ID) async {
        guard canAdd, let function = rows.first(where: { $0.id == id })?.function else { return }
        let reading = await deriver(SolveAnswer.clean(function.latex), function.variable)
        // More may have been typed or added meanwhile.
        guard canAdd, let index = rows.firstIndex(where: { $0.id == id }), rows[index].function == function else { return }
        guard let latex = reading.latex, reading.function != nil else { return noDerivative = reading.reason ?? String(localized: "This has no derivative that can be worked out here.") }
        let used = rows.map(\.tint), row = Row(text: latex, tint: Self.tints.first { !used.contains($0) } ?? .cobalt)
        rows.insert(row, at: index + 1)
        // As it was worked out, and not read again: y' = t doesn't say that it goes along x.
        take(reading, for: latex, at: index + 1)
    }

    /// Puts the tangent on a row's curve, or takes it off.
    func toggleTangent(_ id: Row.ID) {
        guard tangentRow != id else { return tangentRow = nil }
        // In the middle, or where there is a curve to touch.
        let places = [0.5, 0.6, 0.75, 0.4, 0.25].map { GraphNumber.stepped(window.minX + window.width * $0, over: window.width) }
        let program = rows.first { $0.id == id }?.function.flatMap { GraphProgram($0.code, letters: letters) }
        if tangentRow == nil { tangentX = places.first { place in program.map { GraphMath.tangent($0, at: place, in: window) != nil } ?? false } ?? places[0] }
        tangentRow = id
    }

    func toggleArea(_ id: Row.ID) {
        guard areaRow != id else { return areaRow = nil }
        if areaRow == nil {
            areaFrom = window.minX < 0 && window.maxX > 0 ? 0 : GraphNumber.stepped(window.minX + window.width / 4, over: window.width)
            areaTo = GraphNumber.stepped(areaFrom + (window.maxX - areaFrom) / 4, over: window.width)
        }
        areaRow = id
    }

    /// A dragged tangent stops at places that are short to write.
    func slideTangent(to x: Double) { touch(at: min(max(GraphNumber.stepped(x, over: window.width), window.minX), window.maxX)) }

    func touch(at x: Double) { tangentX = Self.kept(x) }

    func measure(from: Double, to: Double) { (areaFrom, areaTo) = (Self.kept(from), Self.kept(to)) }

    private static func kept(_ value: Double) -> Double { value.isFinite ? min(max(value, -Graph.Letter.limit), Graph.Letter.limit) : 0 }

    func write(_ text: String, in id: Row.ID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].text = text
    }

    func paint(_ tint: TextBox.Tint, _ id: Row.ID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].tint = tint
    }

    /// Reads what is typed in a row. An answer that comes after more was typed is dropped.
    func read(_ id: Row.ID) async {
        guard let row = rows.first(where: { $0.id == id }), row.readText != row.text else { return }
        let text = row.text
        var reading: GraphReading?
        if !row.isBlank { reading = await reader(SolveAnswer.clean(text)) }
        guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].text == text else { return }
        take(reading, for: text, at: index)
    }

    /// Puts what a row's text came to on the graph, or why it can't be there. Nil is for a blank row.
    private func take(_ reading: GraphReading?, for text: String, at index: Int) {
        rows[index].readText = text
        rows[index].reason = nil
        guard let reading else { return rows[index].function = nil }
        guard let function = reading.function else { return rows[index].reason = reading.reason ?? String(localized: "This can't be graphed.") }
        rows[index].function = function
        for name in reading.letters ?? [] where !letters.contains(where: { $0.name == name }) { letters.append(Graph.Letter(name: name)) }
        // Too deep or too long for a page to keep, or something only a newer reader writes.
        if GraphProgram(function.code, letters: letters) == nil || max(function.code.utf8.count, function.latex.utf8.count) > Graph.longestCode {
            rows[index].function = nil
            rows[index].reason = String(localized: "This can't be graphed.")
        }
        if !isWindowChosen { look() }
    }

    /// A typed value past the ends of the slider moves them.
    func set(_ name: String, to value: Double) {
        guard let index = letters.firstIndex(where: { $0.name == name }) else { return }
        letters[index] = letters[index].set(to: value)
    }

    /// A dragged one stops at them.
    func slide(_ name: String, to value: Double) {
        guard let letter = letters.first(where: { $0.name == name }) else { return }
        set(name, to: min(max(GraphNumber.stepped(value, over: letter.high - letter.low), letter.low), letter.high))
    }

    func show(_ window: Graph.Window) {
        self.window = window.kept
        isWindowChosen = true
    }

    func fit() {
        let programs = graph.programs.compactMap { $0 }
        if !programs.isEmpty { show(GraphMath.fitted(programs, ratio: ratio)) }
    }

    func reset() { show(.usual(ratio: ratio)) }

    private func look() {
        let programs = graph.programs.compactMap { $0 }, usual = Graph.Window.usual(ratio: ratio)
        window = programs.isEmpty || GraphMath.shows(programs, in: usual) ? usual : GraphMath.fitted(programs, ratio: ratio)
    }
}
