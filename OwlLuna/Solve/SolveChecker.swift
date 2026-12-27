import Foundation
import JavaScriptCore

/// Checks an answer against its problem on this device, with ordinary algebra and no model: see `math/` in the repository.
/// It says "checked" only for what it can prove.
actor SolveChecker {
    static let shared = SolveChecker()
    private var context: JSContext?

    func check(_ problem: String, _ answer: SolveAnswer) -> SolveCheck {
        guard let given = try? JSONEncoder().encode(answer), let data = call("checkMath", [problem, String(decoding: given, as: UTF8.self)]),
              let check = try? JSONDecoder().decode(SolveCheck.self, from: data)
        else { return .failed }
        return check
    }

    /// Reads something to draw, typed or in LaTeX, into the steps `GraphProgram` works through.
    func graph(_ source: String) -> GraphReading {
        call("graphMath", [source]).flatMap { try? JSONDecoder().decode(GraphReading.self, from: $0) } ?? GraphReading()
    }

    private func call(_ name: String, _ arguments: [Any]) -> Data? {
        guard let context = context ?? load(), let function = context.objectForKeyedSubscript(name), !function.isUndefined,
              let reply = function.call(withArguments: arguments), reply.isString else { return nil }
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
