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

    var function: Graph.Function? {
        guard let latex, let code else { return nil }
        return Graph.Function(latex: latex, variable: x ?? "x", code: code)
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
        fileprivate var isReady: Bool { isBlank || readText == text && reason == nil && function != nil }
    }

    private(set) var rows: [Row]
    private(set) var window: Graph.Window
    var showsPoints: Bool
    /// Width over height of the graph on the page.
    let ratio: Double
    /// Every letter met so far, so that a slider is still where it was when its letter comes back.
    private var letters: [Graph.Letter]
    @ObservationIgnored private let original: Graph?
    /// Until someone moves the graph it goes to where there is something to see.
    @ObservationIgnored private var isWindowChosen: Bool
    @ObservationIgnored private let reader: @Sendable (String) async -> GraphReading

    /// Opens `graph`, or starts one with the formulas in `latex`.
    init(_ graph: Graph? = nil, latex: String = "", ratio: Double = 4.0 / 3,
         reader: @escaping @Sendable (String) async -> GraphReading = { await SolveChecker.shared.graph($0) }) {
        let ratio = ratio.isFinite && ratio > 0 ? ratio : 4.0 / 3
        original = graph
        self.ratio = ratio
        self.reader = reader
        letters = graph?.letters ?? []
        showsPoints = graph?.showsPoints ?? true
        window = graph?.window ?? .usual(ratio: ratio)
        isWindowChosen = graph != nil
        if let graph {
            rows = graph.functions.map { Row(text: $0.latex, tint: $0.tint, function: $0, readText: $0.latex) }
        } else {
            rows = zip(GraphModel.formulas(in: latex), GraphModel.tints + GraphModel.tints).map { Row(text: $0, tint: $1) }
        }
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
        let functions = rows.compactMap { row -> Graph.Function? in
            var function = row.function
            function?.tint = row.tint
            return function
        }
        return Graph(functions: functions, letters: sliders, window: window, showsPoints: showsPoints)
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
        if rows.isEmpty { add() }
    }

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
