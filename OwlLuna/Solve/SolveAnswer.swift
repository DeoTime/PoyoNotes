import CoreGraphics
import Foundation

/// The answer to a problem, in the parts the checker needs. What is shown and put on the page is made from these same
/// parts, so that what was checked is what is read.
struct SolveAnswer: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case solutions, expression, none, other
        case allReals = "all_reals"
    }

    struct Solution: Codable, Equatable, Sendable {
        var variable: String
        var latex: String
    }

    var kind: Kind
    var solutions: [Solution]
    var latex: String

    /// The answer as formulas, one to a line.
    var formulas: [String] {
        switch kind {
        case .solutions:
            let all = solutions.map { "\(Self.clean($0.variable)) = \(Self.clean($0.latex))" }
            return all.count == 2 ? [all.joined(separator: " \\quad\\text{or}\\quad ")] : all
        case .expression: return ["= \(Self.clean(latex))"]
        case .none: return ["\\text{No real solutions}"]
        case .allReals: return ["\\text{True for every real number}"]
        case .other: return [Self.clean(latex)]
        }
    }

    /// Whether there is anything in it to show.
    var isEmpty: Bool {
        switch kind {
        case .solutions: solutions.isEmpty || solutions.contains { Self.clean($0.variable).isEmpty || Self.clean($0.latex).isEmpty }
        case .expression, .other: Self.clean(latex).isEmpty
        case .none, .allReals: false
        }
    }

    /// LaTeX on one line and without dollar signs, which would end the formula on the page early.
    static func clean(_ latex: String) -> String {
        var line = latex.replacingOccurrences(of: "\\$", with: "").replacingOccurrences(of: "$", with: "")
            .components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        // Half of a control space or a line break, which would swallow what comes after it.
        if line.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1 { line.removeLast() }
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// Whether a hint already says what the answer is.
    func isGiven(by hint: SolveStep) -> Bool {
        /// With one way of writing a minus sign and a simple fraction.
        func plain(_ text: String) -> String {
            Self.clean(text).replacingOccurrences(of: "[−–]", with: "-", options: .regularExpression)
                .replacingOccurrences(of: #"\\[dt]?frac\s*(?:\{\s*(-?[\w.]+)\s*\}\s*\{\s*(-?[\w.]+)\s*\}|(\d)(\d))"#, with: "$1$3/$2$4", options: .regularExpression)
        }
        func bare(_ text: String) -> String { plain(text).filter { !$0.isWhitespace } }
        /// x=2 isn't given by x=20, x=2y or x=2.5.
        func says(_ value: String, in text: String) -> Bool {
            let spaced = value.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s*")
            return text.range(of: spaced + #"(?![\p{L}\p{N}+\-*/^_(]|\.\p{N})"#, options: .regularExpression) != nil
        }
        let text = plain(hint.text), formula = bare(hint.latex)
        // "x is 2" and "you get 2" say as much as an equals sign.
        let worded = text.replacingOccurrences(of: #"\s*(?:=|\b(?:is equal to|is|equals|gets?|gives?)\b:?)\s*"#, with: "=", options: [.regularExpression, .caseInsensitive])
        func mentions(_ phrases: String...) -> Bool {
            phrases.contains { (text + " " + hint.latex).range(of: $0, options: .caseInsensitive) != nil }
        }
        switch kind {
        case .solutions:
            return solutions.contains { solution in
                let value = bare(solution.variable) + "=" + bare(solution.latex)
                return says(value, in: worded) || says(value, in: formula)
            }
        case .expression:
            let value = bare(latex)
            return says("=" + value, in: worded) || formula.components(separatedBy: "=").contains(value)
                || text.components(separatedBy: "=").contains { $0.trimmingCharacters(in: .whitespaces) == value }
        case .other: return [text, formula].contains { $0.contains(bare(latex)) }
        case .none: return mentions("no solution", "no real solution", "no real root")
        case .allReals: return mentions("all real numbers", "every real number", "always true")
        }
    }

    /// The problem with each value of the answer put into it, or after it, so that its units can be checked as one line.
    func substituted(into problem: String) -> [String] {
        let problem = problem.trimmingCharacters(in: CharacterSet(charactersIn: " =?"))
        return switch kind {
        case .solutions: solutions.map { Self.putting($0.latex, for: $0.variable, in: problem) }
        case .expression: ["\(problem) = \(latex)"]
        case .other, .none, .allReals: [problem]
        }
    }

    /// LaTeX with a value in place of a letter. The same letter in a unit, a command or a longer name such as v_x is left alone.
    static func putting(_ value: String, for letter: String, in latex: String) -> String {
        let letter = clean(letter), all = Array(latex)
        /// The end of the braces, command or character at `start`.
        func end(of start: Int) -> Int {
            var i = start
            while i < all.count, all[i] == " " { i += 1 }
            guard i < all.count else { return all.count }
            if all[i] == "\\" {
                i += 1
                let name = i
                while i < all.count, all[i].isLetter { i += 1 }
                return min(i == name ? i + 1 : i, all.count)
            }
            guard all[i] == "{" else { return i + 1 }
            var depth = 0
            while i < all.count {
                if all[i] == "\\" { i += 1 } else if all[i] == "{" { depth += 1 } else if all[i] == "}" { depth -= 1 }
                i += 1
                if depth == 0 { break }
            }
            return min(i, all.count)
        }
        var out = "", i = 0
        while i < all.count {
            var next = all[i] == "\\" ? end(of: i) : i + 1
            let token = String(all[i..<next])
            if ["\\mathrm", "\\text", "\\operatorname", "\\begin", "\\end", "_"].contains(token) {
                next = end(of: next)
                out += String(all[i..<next])
            } else if token == letter, all[next...].first(where: { $0 != " " }) != "_" {
                out += "\\left(\(value)\\right)"
            } else {
                out += token
            }
            i = next
        }
        return out
    }
}

/// What the checker on this device made of an answer, or OpenAI where this device can't check it.
struct SolveCheck: Decodable, Equatable, Sendable {
    enum Status: String, Decodable, Sendable { case checked, unchecked, mismatch }
    private enum CodingKeys: String, CodingKey { case status, reason }
    var status: Status
    var reason: String
    /// Whether OpenAI says so. It can be wrong about it, unlike this device.
    var isOpenAI = false

    static let failed = SolveCheck(status: .unchecked, reason: "")

    /// The line under the answer on the page.
    var label: String {
        switch status {
        case .checked: isOpenAI ? String(localized: "✓ Checked by OpenAI") : String(localized: "✓ Checked")
        case .unchecked: String(localized: "Not checked")
        case .mismatch: isOpenAI ? String(localized: "✗ OpenAI thinks this is wrong") : String(localized: "✗ Didn't check out")
        }
    }
}

/// What the checker on this device made of one line of working.
struct LineCheck: Decodable, Equatable, Sendable {
    /// `start` is a line that is taken as written, as the first one is.
    enum Status: String, Decodable, Sendable { case start, follows, wrong, unchecked }
    var status: Status
    var reason: String
    /// The line it was compared with, counted from 0.
    var from: Int?

    static let failed = LineCheck(status: .unchecked, reason: "")

    /// The same with what the units of the line showed: they can prove it wrong, never right.
    func with(_ units: UnitCheck?) -> LineCheck {
        guard status != .wrong, let units, units.status == .wrong else { return self }
        return LineCheck(status: .wrong, reason: units.reason.isEmpty ? String(localized: "The units don't match.") : units.reason)
    }

    /// The line to explain: the first this device proved wrong, or one before it that a model doubts and this device couldn't check.
    static func firstWrong(_ checks: [LineCheck], model: Int?) -> (line: Int, isCertain: Bool)? {
        let own = checks.firstIndex { $0.status == .wrong }
        if let model, checks.indices.contains(model), checks[model].status == .unchecked, model < own ?? checks.count { return (model, false) }
        return own.map { ($0, true) }
    }
}

/// Whether the units in a line agree with each other.
struct UnitCheck: Decodable, Equatable, Sendable {
    enum Status: String, Decodable, Sendable {
        case ok, wrong, unread
        case missing = "none"
    }
    var status: Status
    var reason: String

    static let failed = UnitCheck(status: .unread, reason: "")
}

struct SolveStep: Decodable, Equatable, Sendable {
    var text: String
    var latex: String
}

struct SolvedProblem: Equatable, Sendable {
    var problem: String
    var answer: SolveAnswer
    var steps: [SolveStep]
    var check: SolveCheck
    /// From a nudge to a push. None of them says what the answer is.
    var hints: [SolveStep] = []
    /// Nil when there are no units in it.
    var units: UnitCheck?

    /// Whether the answer was found to be wrong, by its value or by its units.
    var isDisproved: Bool { check.status == .mismatch || units?.status == .wrong }

    /// The line under the answer on the page.
    var label: String { units?.status == .wrong ? String(localized: "✗ Units don't match") : check.label }
}

extension PageItem {
    /// Where something made from `ink` goes: under it, beside it or over it, wherever it covers nothing. Where that can't be, as
    /// on a photo of a worksheet, it at least keeps off the `writing`.
    static func clearOrigin(for size: CGSize, near ink: CGRect, pageSize: CGSize, writing: [CGRect] = [], items: [CGRect] = []) -> CGPoint {
        let edge: CGFloat = 12, gap: CGFloat = 14
        func onPage(_ origin: CGPoint) -> CGPoint {
            CGPoint(x: min(max(origin.x, edge), max(pageSize.width - edge - size.width, edge)),
                    y: min(max(origin.y, edge), max(pageSize.height - edge - size.height, edge)))
        }
        let places = [CGPoint(x: ink.minX, y: ink.maxY + gap), CGPoint(x: ink.maxX + gap, y: ink.midY - size.height / 2),
                      CGPoint(x: ink.minX, y: ink.minY - gap - size.height)].map(onPage)
        func isClear(_ origin: CGPoint, of rects: [CGRect]) -> Bool {
            let frame = CGRect(origin: origin, size: size)
            return !rects.contains { $0.intersects(frame) }
        }
        return places.first { isClear($0, of: [ink] + writing + items) } ?? places.first { isClear($0, of: [ink] + writing) }
            ?? places.first { isClear($0, of: [ink]) } ?? places[0]
    }

    /// The answer in a text box with what the check made of it, set where `clearOrigin` finds room.
    static func solution(_ solved: SolvedProblem, near ink: CGRect, pageSize: CGSize, writing: [CGRect] = [], items: [CGRect] = []) -> PageItem {
        let label = solved.label
        var box = TextBox(string: solved.answer.formulas.map { "$$\($0) $$" }.joined(separator: "\n") + "\n" + label)
        box.fontSize = 20
        let edge: CGFloat = 12
        let room = max(pageSize.width - edge * 2, 60)
        let width = min(max(box.naturalWidth(limit: room), 60), room)
        let size = CGSize(width: width, height: box.height(width: width))
        let origin = clearOrigin(for: size, near: ink, pageSize: pageSize, writing: writing, items: items)
        var item = PageItem(content: .text(box), center: CGPoint(x: origin.x + width / 2, y: origin.y + size.height / 2), size: size)
        item.raw["solve"] = .string(label)
        return item
    }

    /// Takes the check's words off an answer that was changed by hand, wherever in it they are now: they were never about the new one.
    mutating func dropCheckAfterEdit() {
        // Marks that were rewritten are the user's own from then on.
        workMark = nil
        guard let label = raw["solve"]?.stringValue else { return }
        raw["solve"] = nil
        guard var box = text else { return }
        var kept: [String] = [], ticked: Set<Int> = []
        for (index, line) in box.string.components(separatedBy: "\n").enumerated() {
            var line = line
            if line.contains(label) {
                line = line.replacingOccurrences(of: label, with: "").trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
            }
            if box.checked.contains(index) { ticked.insert(kept.count) }
            kept.append(line)
        }
        box.string = kept.joined(separator: "\n")
        box.checked = ticked
        content = .text(box)
    }
}
