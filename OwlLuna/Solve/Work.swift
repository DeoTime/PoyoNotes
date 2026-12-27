import Observation
import PencilKit
import SwiftUI

/// What a line of work says: its mathematics or chemical formulas, and any wording on it.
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

/// A mistake that OpenAI found: its line, counted from 1, or 0 for none. In mathematics that is the first one only.
struct WorkExplanation: Decodable, Equatable, Sendable {
    var line: Int
    var why: String
    /// The line put right, in LaTeX and, where it isn't mathematics, in words.
    var fixed: String
    var words: String?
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

/// Takes circled work to a verdict on every line. Mathematics is checked on this device, or by OpenAI where that can't be done, and the first
/// mistake is explained when that is asked for. Any other subject is checked by OpenAI alone, which names every mistake it finds.
@MainActor
@Observable
final class WorkModel {
    struct Line: Identifiable, Sendable {
        let id = UUID()
        var text: WorkText
        /// Whether it was read as having LaTeX in it, which keeps its field there while it is typed in.
        var isFormula = true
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
        /// The line put right in words, where it isn't mathematics.
        var words = ""
    }

    let reading: InkAsk
    let explaining: InkAsk
    private(set) var lines: [Line] = []
    private(set) var isChecking = false
    /// Whether it is mathematics, which is all that this device can check by itself.
    private(set) var isMaths = true

    /// OpenAI's answer, with the lines and checks it was about: it says nothing about any others.
    private var explained: (texts: [WorkText], checks: [LineCheck], reply: [WorkExplanation])?
    /// What OpenAI was last asked about.
    private var asked: (texts: [WorkText], checks: [LineCheck])?
    @ObservationIgnored private let ink: [PKDrawing]
    /// That part of the page with what is printed on it, such as the question. Only sent for work that isn't mathematics.
    @ObservationIgnored private let page: Data?
    /// The pictures the lines were read from.
    @ObservationIgnored private var pictures: [Data] = []
    @ObservationIgnored private var checking: Task<Void, Never>?
    /// OpenAI is asked by itself once for each reading. After a line is changed it takes a tap, or every correction would cost something.
    @ObservationIgnored private var asksItself = false

    /// `ink` is one drawing for each page. Marks go on the last of them.
    init(ink: [PKDrawing], page: Data? = nil, client: @escaping @MainActor () -> SolveClient? = { SolveKey.shared.value.map { SolveClient(key: $0) } }) {
        self.ink = ink
        self.page = page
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
            let pictures = await SolveInk.pictures(of: pieces)
            let found = try await client.readWork(pictures)
            var lines: [Line] = []
            for (line, ink) in zip(found.lines, WorkInk.split(pieces, among: found.lines)) {
                let picture = await SolveInk.pictures(of: ink.map { [$0] } ?? []).first.flatMap { UIImage(data: $0) }
                lines.append(Line(text: line.text, isFormula: found.isMaths || !line.text.latex.isEmpty, picture: picture,
                                  place: line.picture == marked ? ink?.bounds : nil))
            }
            return (isMaths: found.isMaths, lines: lines, pictures: pictures)
        } done: { [weak self] read in
            guard let self else { return }
            self.isMaths = read.isMaths
            self.lines = read.lines
            self.pictures = read.pictures
            self.asksItself = true
            self.check()
        }
    }

    // MARK: Putting the reading right

    func latex(of id: UUID) -> String { lines.first { $0.id == id }?.text.latex ?? "" }

    func words(of id: UUID) -> String { lines.first { $0.id == id }?.text.words ?? "" }

    func edit(_ id: UUID, _ latex: String) { put(latex, in: \.latex, of: id) }

    func edit(_ id: UUID, words: String) { put(words, in: \.words, of: id) }

    private func put(_ text: String, in part: WritableKeyPath<WorkText, String>, of id: UUID) {
        guard let index = lines.firstIndex(where: { $0.id == id }), lines[index].text[keyPath: part] != text else { return }
        lines[index].text[keyPath: part] = text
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
        let asked = texts, isMaths = isMaths
        checking = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let checks = await isMaths ? SolveChecker.shared.work(asked) : asked.map { _ in LineCheck.failed }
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
            if check.status == .unchecked, canBeWrong(index), !isQuestion(index) { return true }
        }
        return false
    }

    /// Whether a line says something that could be wrong. In mathematics words alone don't. False for a line that is gone, which its row
    /// on screen may still ask about.
    func canBeWrong(_ index: Int) -> Bool {
        guard lines.indices.contains(index) else { return false }
        let text = lines[index].text
        return !SolveAnswer.clean(text.latex).isEmpty || (!isMaths && !text.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// Whether a line of mathematics has only words on it.
    func isWording(_ index: Int) -> Bool { isMaths && lines.indices.contains(index) && !canBeWrong(index) && !lines[index].text.words.isEmpty }

    /// Whether it is the first mathematics there is and says nothing that could be wrong, such as an integral with no answer or a system to solve.
    func isQuestion(_ index: Int) -> Bool {
        guard isMaths, canBeWrong(index), index == lines.indices.first(where: { canBeWrong($0) }) else { return false }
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
        guard isMaths else { return mistakes.contains { $0.line == index } ? .wrong : canBeWrong(index) ? .fine : nil }
        // An answer about a line that this device proved right, or that isn't there, says nothing about the others.
        guard let line = reply.first?.line, line == 0 || line - 1 == mistake?.line else { return nil }
        // Nobody has looked at words, or at what couldn't be read, unless OpenAI names that very line.
        guard let mistake, index >= mistake.line else { return canBeWrong(index) ? .fine : nil }
        return index == mistake.line ? .wrong : .afterMistake
    }

    // MARK: The mistakes

    func explain() {
        guard isChecked, !isAsking else { return }
        // What is still out is about lines that have been changed since.
        explaining.cancel()
        let asked = texts, checks = checks, isMaths = isMaths, pictures = pictures, page = page
        self.asked = (asked, checks)
        explaining.ask { client in
            try await isMaths ? [client.explainWork(asked, checks)] : client.judgeWork(asked, pictures, page: page)
        } done: { [weak self] reply in
            self?.explained = (asked, checks, reply)
        }
    }

    /// Whether the lines as they are now have been explained.
    var isExplained: Bool { explained.map { $0.texts == texts && $0.checks == checks } ?? false }

    /// The mistakes, for the sheet and for the marks on the page: the first one in mathematics, where the lines after it are no surer than it is,
    /// and all of them in any other subject, where one line may have nothing to do with the next.
    var mistakes: [Mistake] {
        guard !isMaths else { return mistake.map { [$0] } ?? [] }
        guard isExplained, let reply = explained?.reply else { return [] }
        return reply.map { found in
            Mistake(line: found.line - 1, isCertain: false, isExplained: !found.why.isEmpty, why: SolveAnswer.clean(found.why),
                    fixed: SolveAnswer.clean(found.fixed), words: found.words ?? "")
        }
    }

    /// The first mistake.
    var mistake: Mistake? {
        guard isMaths else { return mistakes.first }
        let checks = checks, reply = isExplained ? explained?.reply.first : nil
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

    /// The marks for the page: a cross by every line that is proved wrong, a question mark by every other mistake, and a note that says why.
    func marks(circled: CGRect, on page: CircledPage) -> [PageItem] {
        let mistakes = mistakes
        guard !mistakes.isEmpty else { return [] }
        var items: [PageItem] = []
        for (index, line) in lines.enumerated() {
            guard let place = line.place else { continue }
            if checks[index].status == .wrong {
                items.append(.mark("✗", by: place, pageSize: page.size))
            } else if mistakes.contains(where: { $0.line == index }) {
                items.append(.mark("?", by: place, pageSize: page.size))
            }
        }
        items.append(.markNote(mistakes.map { Self.note($0) }.joined(separator: "\n"), on: page))
        for index in items.indices { items[index].workMark = circled }
        return items
    }

    private static func note(_ mistake: Mistake) -> String {
        let number = mistake.line + 1
        if !mistake.isCertain { return String(localized: "Line \(number) may be wrong: \(mistake.why)") }
        if mistake.why.isEmpty { return String(localized: "Line \(number) doesn't follow.") }
        return String(localized: "Line \(number): \(mistake.why)")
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
