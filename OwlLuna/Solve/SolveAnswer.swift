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
}

/// What the checker on this device made of an answer.
struct SolveCheck: Decodable, Equatable, Sendable {
    enum Status: String, Decodable, Sendable { case checked, unchecked, mismatch }
    var status: Status
    var reason: String

    static let failed = SolveCheck(status: .unchecked, reason: "")

    /// The line under the answer on the page.
    var label: String {
        switch status {
        case .checked: String(localized: "✓ Checked")
        case .unchecked: String(localized: "Not checked")
        case .mismatch: String(localized: "✗ Didn't check out")
        }
    }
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
        let label = solved.check.label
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
