import Foundation
import JavaScriptCore

/// Checks an answer against its problem on this device, with ordinary algebra and no model: see `math/` in the repository.
/// It says "checked" only for what it can prove.
actor SolveChecker {
    static let shared = SolveChecker()
    private var context: JSContext?

    func check(_ problem: String, _ answer: SolveAnswer) -> SolveCheck {
        guard let given = try? JSONEncoder().encode(answer), let data = call("checkMath", [problem, String(decoding: given, as: UTF8.self)]),
              let check = try? JSONDecoder().decode(SolveCheck.self, from: data) else { return .failed }
        return check
    }

    /// Whether each line of working follows from the ones before it, in the same order.
    func lines(_ lines: [WorkText]) -> [LineCheck] {
        guard let given = try? JSONEncoder().encode(lines), let data = call("checkLines", [String(decoding: given, as: UTF8.self)]),
              let checks = try? JSONDecoder().decode([LineCheck].self, from: data), checks.count == lines.count
        else { return lines.map { _ in .failed } }
        return checks
    }

    /// Whether the units in a line agree. Nil when it has none.
    func units(_ latex: String) -> UnitCheck? {
        guard latex.contains("\\mathrm{") else { return nil }
        return call("checkUnits", [latex]).flatMap { try? JSONDecoder().decode(UnitCheck.self, from: $0) } ?? UnitCheck.failed
    }

    /// Whether the units of an answer fit its problem: the first of its values that doesn't, when there are several.
    func units(_ problem: String, _ answer: SolveAnswer) -> UnitCheck? {
        let checks = answer.substituted(into: problem).compactMap { units($0) }
        return checks.first { $0.status == .wrong } ?? checks.first { $0.status != .ok } ?? checks.first
    }

    /// Reads something to draw, typed or in LaTeX, into the steps `GraphProgram` works through.
    func graph(_ source: String) -> GraphReading {
        call("graphMath", [source]).flatMap { try? JSONDecoder().decode(GraphReading.self, from: $0) } ?? GraphReading()
    }

    /// The derivative of something to draw, ready to be drawn itself. `axis` is the letter to go by where the source doesn't say.
    func derivative(_ source: String, along axis: String = "") -> GraphReading { read("deriveMath", [source, axis]) ?? GraphReading() }

    /// What a chemical formula weighs, or whether a reaction balances.
    func chemistry(_ source: String) -> ChemReading { read("chemMath", [source]) ?? ChemReading() }

    func elements() -> [ChemElement] { read("elementTable", []) ?? [] }

    /// The parts of a triangle that are missing. `given` is what was typed for a, b, c, A, B and C.
    func triangle(_ given: [String: String], radians: Bool) -> TriangleReading { typed("triangleMath", given, radians: radians) ?? TriangleReading() }

    func vectors(_ given: [VectorEntry], radians: Bool) -> VectorReading { typed("vectorMath", given, radians: radians) ?? VectorReading() }

    private func typed<Given: Encodable, Reply: Decodable>(_ name: String, _ given: Given, radians: Bool) -> Reply? {
        guard let data = try? JSONEncoder().encode(given) else { return nil }
        return read(name, [String(decoding: data, as: UTF8.self), radians])
    }

    private func read<Reply: Decodable>(_ name: String, _ arguments: [Any]) -> Reply? {
        call(name, arguments).flatMap { try? JSONDecoder().decode(Reply.self, from: $0) }
    }

    private func call(_ name: String, _ arguments: [Any]) -> Data? {
        guard let context = context ?? load(), let function = context.objectForKeyedSubscript(name), !function.isUndefined, let reply = function.call(withArguments: arguments), reply.isString else { return nil }
        return reply.toString()?.data(using: .utf8)
    }

    private func load() -> JSContext? {
        guard let url = Bundle.main.url(forResource: "MathCheck", withExtension: "txt"),
              let source = try? String(contentsOf: url, encoding: .utf8), let context = JSContext() else { return nil }
        context.evaluateScript(source)
        guard context.exception == nil else { return nil }
        self.context = context
        return context
    }
}
