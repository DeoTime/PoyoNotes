import Foundation

/// A mistake that was found in a piece of homework.
struct HomeworkMistake: Codable, Sendable, Hashable, Identifiable {
    /// What kind of mistake it is, in the order they are listed.
    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case concept, method, calculation, careless, misread, units, fact, language, unfinished, other
        var id: String { rawValue }
    }

    var id = UUID()
    var pageID: UUID
    /// The question's number as it is on the page, or an empty string.
    var question: String
    /// A `Kind`, kept as it was written so that one a newer build knows survives this one.
    var kind: String
    /// What the question is about, in a word or two.
    var topic: String
    var why: String
    /// The answer put right, in words and in LaTeX.
    var words: String
    var fixed: String
    /// The part of the page that holds the question and its answer, in page points.
    var region: CGRect?
    /// Set when the student says that it isn't one.
    var isDismissed: Bool?
    /// Its card in the book of wrong questions, which may have been deleted since.
    var keptCard: UUID?

    /// A kind that this build doesn't know counts as another kind of mistake.
    var known: Kind { Kind(rawValue: kind) ?? .other }
}

/// What came of checking a piece of homework, kept with it in `homework.json`.
struct HomeworkCheck: Codable, Sendable, Hashable {
    /// A page that has been looked at, and how many questions were answered on it.
    struct Page: Codable, Sendable, Hashable {
        var id: UUID
        var questions: Int
    }

    var checkedAt: Date
    /// The notebook the pages are in, which the homework may have been moved out of since.
    var notebook: UUID?
    /// A check that was cut short has fewer than were written on.
    var pages: [Page] = []
    var mistakes: [HomeworkMistake] = []

    init(checkedAt: Date, notebook: UUID? = nil) {
        self.checkedAt = checkedAt
        self.notebook = notebook
    }

    var questions: Int { pages.reduce(0) { $0 + $1.questions } }

    /// Puts what was found on some pages in place of what was known of them. What is known of the others stays.
    mutating func take(_ part: HomeworkCheck) {
        let again = Set(part.pages.map(\.id))
        checkedAt = part.checkedAt
        pages.removeAll { again.contains($0.id) }
        mistakes.removeAll { again.contains($0.pageID) }
        pages += part.pages
        mistakes += part.mistakes
    }

    /// The mistakes, less what the student said isn't one.
    var counted: [HomeworkMistake] { mistakes.filter { $0.isDismissed != true } }

    init?(json: JSONValue) {
        guard let data = try? json.serialized(pretty: false), let check = try? JSONDecoder().decode(HomeworkCheck.self, from: data) else { return nil }
        self = check
    }

    var json: JSONValue? { (try? JSONEncoder().encode(self)).flatMap { try? JSONValue.parse($0) } }
}

/// Which pages of a notebook a piece of homework is on.
enum HomeworkPages {
    /// From the page it was put down on to the last one before the next homework in that notebook. All of them when it is the only one there.
    static func range(of item: Homework, among homework: [Homework], pages: [UUID]) -> Range<Int> {
        let others = homework.filter { $0.id != item.id && $0.notebookID == item.notebookID }
        guard !others.isEmpty, let start = item.pageID.flatMap(pages.firstIndex(of:)) else { return 0..<pages.count }
        let next = others.compactMap { $0.pageID.flatMap(pages.firstIndex(of:)) }.filter { $0 > start }.min()
        return start..<(next ?? pages.count)
    }

    /// The homework of a notebook that a page may belong to: what begins nearest before it, and what has no page of its own.
    /// All of it when that says nothing.
    static func items(on page: UUID?, of notebook: UUID, in homework: [Homework], pages: [UUID]) -> [Homework] {
        let here = homework.filter { $0.notebookID == notebook }
        guard here.count > 1, let index = page.flatMap(pages.firstIndex(of:)) else { return here }
        let starts = here.map { item in item.pageID.flatMap(pages.firstIndex(of:)) }
        let nearest = starts.compactMap { $0 }.filter { $0 <= index }.max()
        let holding = zip(here, starts).filter { $0.1 == nil || $0.1 == nearest }.map { $0.0 }
        return holding.isEmpty ? here : holding
    }
}

/// What the mistakes in a course's homework add up to.
struct MistakeAnalysis: Equatable, Sendable {
    /// One piece of homework that was checked.
    struct Piece: Equatable, Sendable, Identifiable {
        let id: UUID
        let title: String
        let notebook: UUID?
        /// The day it was due, or else when it was put down. Checking it again later doesn't move it.
        let date: Date
        let questions: Int
        /// Every one that was found, those that don't count too.
        let found: [HomeworkMistake]

        var mistakes: [HomeworkMistake] { found.filter { $0.isDismissed != true } }

        /// The part of its questions that had a mistake, from 0 to 1. One question may hold several, and each page may have a question 1.
        var share: Double {
            guard questions > 0 else { return mistakes.isEmpty ? 0 : 1 }
            var numbered = Set<String>(), rest = 0
            for mistake in mistakes {
                if mistake.question.isEmpty { rest += 1 } else { numbered.insert("\(mistake.pageID) \(mistake.question.lowercased())") }
            }
            return min(Double(numbered.count + rest) / Double(questions), 1)
        }
    }

    struct Count<Value: Hashable & Sendable>: Equatable, Sendable {
        let value: Value
        let count: Int
    }

    /// Oldest first.
    let pieces: [Piece]

    /// `isShown` leaves out the homework of a notebook that is locked.
    init(_ homework: [Homework], isShown: (UUID) -> Bool = { _ in true }) {
        pieces = homework.compactMap { item in
            guard let check = item.check else { return nil }
            let notebook = check.notebook ?? item.notebookID
            guard notebook.map(isShown) ?? true else { return nil }
            let due = item.due.flatMap { ActivityFile.date(forKey: $0, calendar: .current) }
            return Piece(id: item.id, title: item.title, notebook: notebook, date: due ?? item.createdAt, questions: check.questions, found: check.mistakes)
        }
        .sorted { $0.date < $1.date }
    }

    var questions: Int { pieces.reduce(0) { $0 + $1.questions } }
    var mistakes: [HomeworkMistake] { pieces.flatMap(\.mistakes) }

    /// The most common first.
    var kinds: [Count<HomeworkMistake.Kind>] {
        let counts = Dictionary(grouping: mistakes, by: \.known).mapValues(\.count)
        return HomeworkMistake.Kind.allCases.compactMap { kind in counts[kind].map { Count(value: kind, count: $0) } }
            .enumerated().sorted { ($0.element.count, $1.offset) > ($1.element.count, $0.offset) }.map(\.element)
    }

    var topics: [Count<String>] {
        let groups = Dictionary(grouping: mistakes.filter { !$0.topic.isEmpty }) { Self.key($0.topic) }
        return groups.values.map { Count(value: $0[0].topic, count: $0.count) }
            .sorted { $0.count == $1.count ? $0.value.localizedStandardCompare($1.value) == .orderedAscending : $0.count > $1.count }
    }

    /// The same topic however it was written.
    static func key(_ topic: String) -> String { topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// Whether the later half of the homework went better than the earlier one. Nil when there is too little of it to say, or no real difference.
    var isImproving: Bool? {
        guard pieces.count >= 4 else { return nil }
        func share(_ some: ArraySlice<Piece>) -> Double { some.reduce(0) { $0 + $1.share } / Double(some.count) }
        let half = pieces.count / 2, change = share(pieces.suffix(half)) - share(pieces.prefix(half))
        return abs(change) < 0.05 ? nil : change < 0
    }
}
