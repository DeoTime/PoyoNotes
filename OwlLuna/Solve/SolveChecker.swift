import Foundation
import JavaScriptCore

/// Checks an answer against its problem on this device, with ordinary algebra and no model: see `math/` in the repository.
/// It says "checked" only for what it can prove.
actor SolveChecker {
    static let shared = SolveChecker()
    private var run: JSValue?

    func check(_ problem: String, _ answer: SolveAnswer) -> SolveCheck {
        guard let run = self.run ?? load(), let given = try? JSONEncoder().encode(answer),
              let reply = run.call(withArguments: [problem, String(decoding: given, as: UTF8.self)]), reply.isString,
              let data = reply.toString()?.data(using: .utf8), let check = try? JSONDecoder().decode(SolveCheck.self, from: data)
        else { return .failed }
        return check
    }

    private func load() -> JSValue? {
        guard let url = Bundle.main.url(forResource: "MathCheck", withExtension: "txt"),
              let source = try? String(contentsOf: url, encoding: .utf8), let context = JSContext() else { return nil }
        context.evaluateScript(source)
        guard context.exception == nil, let function = context.objectForKeyedSubscript("checkMath"), !function.isUndefined else { return nil }
        run = function
        return function
    }
}
