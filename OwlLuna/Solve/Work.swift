import Observation
import PencilKit
import SwiftUI

/// What a line of working says: its mathematics, and any wording on it.
struct WorkText: Codable, Equatable, Sendable {
    var latex: String
    var words: String
}

/// A line of working as it was read.
struct WorkReading: Equatable, Sendable {
    var text: WorkText
    /// The picture it is in, counted from 0.
    var picture: Int
    /// Where it is there, in thousandths of the picture's sides. Nil when what came back made no sense.
    var box: CGRect?
}

/// What OpenAI made of some working: the first line with a mistake, counted from 1, or 0 for none.
struct WorkExplanation: Decodable, Equatable, Sendable {
    var line: Int
    var why: String
    var fixed: String
}

enum WorkInk {
    /// The ink of each line. A model places a line only roughly, so every stroke goes to the line its middle is in, or else to the
    /// nearest one above or below.
    static func split(_ pieces: [PKDrawing], among lines: [WorkReading]) -> [PKDrawing?] {
        var strokes = [[PKStroke]](repeating: [], count: lines.count)
        for (number, piece) in pieces.enumerated() {
            guard let frame = SolveInk.frame(of: piece) else { continue }
            var boxes: [(line: Int, box: CGRect)] = []
            for (index, line) in lines.enumerated() where line.picture == number {
                guard let box = line.box else { continue }
                boxes.append((index, CGRect(x: frame.minX + box.minX * frame.width / 1000, y: frame.minY + box.minY * frame.height / 1000,
                                            width: box.width * frame.width / 1000, height: box.height * frame.height / 1000)))
            }
            for stroke in SolveInk.pens(in: piece) {
                let bounds = stroke.renderBounds, middle = CGPoint(x: bounds.midX, y: bounds.midY)
                func gap(_ box: CGRect) -> CGFloat { max(box.minY - middle.y, middle.y - box.maxY, 0) }
                func rank(_ box: CGRect) -> (Int, CGFloat, CGFloat) { (box.contains(middle) ? 0 : 1, gap(box), abs(box.midY - middle.y)) }
                guard let near = boxes.min(by: { rank($0.box) < rank($1.box) }), gap(near.box) <= max(near.box.height / 2, 12) else { continue }
                strokes[near.line].append(stroke)
            }
        }
        return strokes.map { $0.isEmpty ? nil : PKDrawing(strokes: $0) }
    }
}

/// Takes circled working to a verdict on every line, checked on this device or by OpenAI where that can't be done, and to an explanation of
/// the first mistake when it is asked for.
@MainActor
@Observable
final class WorkModel {
    struct Line: Identifiable, Sendable {
        let id = UUID()
        var text: WorkText
        /// The line's own ink, to compare the reading with.
        var picture: UIImage?
        /// Where its ink is on the page that marks go on. Nil when it is on another page or couldn't be found.
        var place: CGRect?
        /// Nil until it has been checked once.
        var check: LineCheck?
    }

    struct Mistake: Equatable {
        /// Counted from 0.
        var line: Int
        /// Whether this device proved it, rather than OpenAI thinking so.
        var isCertain: Bool
        /// Whether the words are OpenAI's. They are this device's own until it is asked.
        var isExplained = false
        var why: String
        var fixed: String
    }

    let reading: InkAsk
    let explaining: InkAsk
    private(set) var lines: [Line] = []
    private(set) var isChecking = false

    /// OpenAI's answer, with the lines and checks it was about: it says nothing about any others.
    private var explained: (texts: [WorkText], checks: [LineCheck], reply: WorkExplanation)?
    /// What OpenAI was last asked about.
    private var asked: (texts: [WorkText], checks: [LineCheck])?
    @ObservationIgnored private let ink: [PKDrawing]
    @ObservationIgnored private var checking: Task<Void, Never>?
    /// OpenAI is asked by itself once for each reading. After a line is changed it takes a tap, or every correction would cost something.
    @ObservationIgnored private var asksItself = false

    /// `ink` is one drawing for each page. Marks go on the last of them.
    init(ink: [PKDrawing], client: @escaping @MainActor () -> SolveClient? = { SolveKey.shared.value.map { SolveClient(key: $0) } }) {
        self.ink = ink
        reading = InkAsk(client: client)
        explaining = InkAsk(client: client)
    }

    var texts: [WorkText] { lines.map(\.text) }
    var checks: [LineCheck] { lines.map { $0.check ?? .failed } }
    var isChecked: Bool { !isChecking && !lines.isEmpty }

    func read() {
        // Pages with nothing to picture are left out here, so that a picture's number finds its page.
        let pieces = ink.filter { SolveInk.frame(of: $0) != nil }
        let marked = ink.last.flatMap(SolveInk.frame(of:)) == nil ? -1 : pieces.count - 1
        reading.ask { client in
            let found = try await client.readWork(await SolveInk.pictures(of: pieces))
            var lines: [Line] = []
            for (line, ink) in zip(found, WorkInk.split(pieces, among: found)) {
                let picture = await SolveInk.pictures(of: ink.map { [$0] } ?? []).first.flatMap { UIImage(data: $0) }
                lines.append(Line(text: line.text, picture: picture, place: line.picture == marked ? ink?.bounds : nil))
            }
            return lines
        } done: { [weak self] lines in
            self?.lines = lines
            self?.asksItself = true
            self?.check()
        }
    }

    // MARK: Putting the reading right

    func latex(of id: UUID) -> String { lines.first { $0.id == id }?.text.latex ?? "" }

    func edit(_ id: UUID, _ latex: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }), lines[index].text.latex != latex else { return }
        lines[index].text.latex = latex
        asksItself = false
        // A breath, so that every letter typed isn't checked.
        check(after: .milliseconds(300))
    }

    func remove(_ id: UUID) {
        lines.removeAll { $0.id == id }
        asksItself = false
        check()
    }

    private func check(after pause: Duration = .zero) {
        checking?.cancel()
        isChecking = !lines.isEmpty
        let asked = texts
        checking = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let checks = await SolveChecker.shared.work(asked)
            guard !Task.isCancelled, let self, self.texts == asked else { return }
            for (index, check) in checks.enumerated() { self.lines[index].check = check }
            self.isChecking = false
            if self.asksItself, self.isUnsettled { self.explain() }
            self.asksItself = false
        }
    }

    // MARK: What this device can't check

    /// Whether a line that this device couldn't check may hold the first mistake. Words can't, and neither can a line that couldn't be read
    /// or a question by itself: asking about those would only cost something.
    var isUnsettled: Bool {
        for (index, check) in checks.enumerated() {
            if check.status == .wrong { return false }
            if check.status == .unchecked, hasMaths(index), !isQuestion(index) { return true }
        }
        return false
    }

    /// False for a line that is gone, which its row on screen may still ask about.
    private func hasMaths(_ index: Int) -> Bool { lines.indices.contains(index) && !SolveAnswer.clean(lines[index].text.latex).isEmpty }

    /// Whether a line has only words on it.
    func isWording(_ index: Int) -> Bool { lines.indices.contains(index) && !hasMaths(index) && !lines[index].text.words.isEmpty }

    /// Whether it is the first mathematics there is and says nothing that could be wrong, such as an integral with no answer or a system to solve.
    func isQuestion(_ index: Int) -> Bool {
        guard hasMaths(index), index == lines.indices.first(where: { hasMaths($0) }) else { return false }
        let latex = lines[index].text.latex
        return latex.contains("\\begin{cases}") || !Self.saysEqual(latex)
    }

    /// Whether it has an equals sign that isn't in braces, as the one under a sum is.
    static func saysEqual(_ latex: String) -> Bool {
        var depth = 0, isEscaped = false
        for character in latex {
            if isEscaped { isEscaped = false; continue }
            switch character {
            case "\\": isEscaped = true
            case "{": depth += 1
            case "}": depth -= 1
            case "=" where depth == 0: return true
            default: break
            }
        }
        return false
    }

    /// Whether OpenAI is looking at the lines as they are now.
    var isAsking: Bool { explaining.phase == .working && isAboutThese }

    /// Whether OpenAI couldn't be asked about the lines as they are now.
    var askingFailed: Bool { [.failed, .needsKey].contains(explaining.phase) && isAboutThese }

    /// Whether what OpenAI was last asked was about the lines as they are now.
    private var isAboutThese: Bool { asked.map { $0.texts == texts && $0.checks == checks } ?? false }

    /// What OpenAI made of a line that this device couldn't check.
    enum Opinion { case fine, wrong, afterMistake }

    func opinion(of index: Int) -> Opinion? {
        guard isExplained, let reply = explained?.reply, checks.indices.contains(index), checks[index].status == .unchecked else { return nil }
        // An answer about a line that this device proved right, or that isn't there, says nothing about the others.
        guard reply.line == 0 || reply.line - 1 == mistake?.line else { return nil }
        // Nobody has looked at words, or at what couldn't be read, unless OpenAI names that very line.
        guard let mistake, index >= mistake.line else { return hasMaths(index) ? .fine : nil }
        return index == mistake.line ? .wrong : .afterMistake
    }

    // MARK: The mistake

    func explain() {
        guard isChecked, !isAsking else { return }
        // What is still out is about lines that have been changed since.
        explaining.cancel()
        let asked = texts, checks = checks
        self.asked = (asked, checks)
        explaining.ask { client in
            try await client.explainWork(asked, checks)
        } done: { [weak self] reply in
            self?.explained = (asked, checks, reply)
        }
    }

    /// Whether the lines as they are now have been explained.
    var isExplained: Bool { explained.map { $0.texts == texts && $0.checks == checks } ?? false }

    /// The first mistake, for the sheet and for the marks on the page.
    var mistake: Mistake? {
        let checks = checks, reply = isExplained ? explained?.reply : nil
        guard let found = LineCheck.firstWrong(checks, model: reply.map { $0.line - 1 }) else { return nil }
        // Words about another line would only mislead.
        guard let reply, reply.line - 1 == found.line, !reply.why.isEmpty else {
            return Mistake(line: found.line, isCertain: found.isCertain, why: checks[found.line].reason, fixed: "")
        }
        return Mistake(line: found.line, isCertain: found.isCertain, isExplained: true, why: SolveAnswer.clean(reply.why), fixed: SolveAnswer.clean(reply.fixed))
    }

    /// Whether closing now would throw away something that was paid for.
    var holdsWork: Bool { reading.phase == .working || explaining.phase == .working || !lines.isEmpty }

    func cancel() {
        checking?.cancel()
        reading.cancel()
        explaining.cancel()
    }

    /// The marks for the page: a cross by every line that is wrong, and a note about the first.
    func marks(circled: CGRect, on page: CircledPage) -> [PageItem] {
        guard let mistake else { return [] }
        var items: [PageItem] = []
        for (index, line) in lines.enumerated() {
            guard let place = line.place else { continue }
            if checks[index].status == .wrong {
                items.append(.mark("✗", by: place, pageSize: page.size))
            } else if index == mistake.line {
                items.append(.mark("?", by: place, pageSize: page.size))
            }
        }
        let number = mistake.line + 1
        let words = if !mistake.isCertain { String(localized: "Line \(number) may be wrong: \(mistake.why)") }
            else if mistake.why.isEmpty { String(localized: "Line \(number) doesn't follow.") }
            else { String(localized: "Line \(number): \(mistake.why)") }
        items.append(.markNote(words, on: page))
        for index in items.indices { items[index].workMark = circled }
        return items
    }
}

extension SolveChecker {
    /// A verdict on each line of working, its units included.
    func work(_ texts: [WorkText]) -> [LineCheck] {
        // A line that couldn't be read is sent as it is, with nothing on it: it still stands between the two beside it.
        let asked = texts.map { WorkText(latex: SolveAnswer.clean($0.latex), words: $0.words) }
        return lines(asked).enumerated().map { index, check in
            var line = asked[index].latex
            // "= 5 km" is about what the line before it came to.
            if line.hasPrefix("="), index > 0 { line = (asked[index - 1].latex.components(separatedBy: "=").last ?? "") + line }
            return check.with(units(line))
        }
    }
}

extension PageItem {
    /// The working a mark was made for, as it was circled. Nil for everything that isn't a mark.
    var workMark: CGRect? {
        get {
            guard let values = raw["workMark"]?.arrayValue?.compactMap(\.doubleValue), values.count == 4, values.allSatisfy(\.isFinite) else { return nil }
            return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
        set { raw["workMark"] = newValue.map { .array([$0.minX, $0.minY, $0.width, $0.height].map { .number(Double($0)) }) } }
    }

    /// Whether it marks this working, which may have been circled a little differently or corrected since.
    func marksWork(in circled: CGRect) -> Bool {
        guard let mark = workMark else { return false }
        let shared = mark.intersection(circled)
        guard !shared.isNull else { return false }
        return shared.width * shared.height >= min(mark.width * mark.height, circled.width * circled.height) / 2
    }

    /// A mark beside a line of writing: before it, or after it where there is no room.
    static func mark(_ sign: String, by line: CGRect, pageSize: CGSize) -> PageItem {
        var box = TextBox(string: sign)
        box.fontSize = min(max(line.height * 0.7, 18), 34)
        box.isBold = true
        box.tint = .tomato
        let width = max(box.naturalWidth(limit: 60), minimumSide), height = box.height(width: width), edge: CGFloat = 2, gap: CGFloat = 4
        let before = line.minX - gap - width
        let x = before >= edge ? before : min(line.maxX + gap, pageSize.width - edge - width)
        let y = min(max(line.midY - height / 2, edge), max(pageSize.height - edge - height, edge))
        return PageItem(content: .text(box), center: CGPoint(x: x + width / 2, y: y + height / 2), size: CGSize(width: width, height: height))
    }

    /// A few words about the working, wherever the page has room by it.
    static func markNote(_ words: String, on page: CircledPage) -> PageItem {
        var box = TextBox(string: words)
        box.fontSize = 15
        box.tint = .tomato
        let limit = min(320, max(page.size.width - 24, 60)), width = max(box.naturalWidth(limit: limit), 60)
        let size = CGSize(width: width, height: box.height(width: width)), origin = page.room(size)
        return PageItem(content: .text(box), center: CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2), size: size)
    }
}

extension [PageItem] {
    /// Adds items to a page. Marks on some working take the place of the ones an earlier check left on it.
    mutating func add(_ items: [PageItem]) {
        if let circled = items.lazy.compactMap(\.workMark).first { removeAll { $0.marksWork(in: circled) } }
        append(contentsOf: items)
    }
}
