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
    /// Set once it is in the book of wrong questions.
    var isKept: Bool?

    /// A kind that this build doesn't know counts as another kind of mistake.
    var known: Kind { Kind(rawValue: kind) ?? .other }
}

/// What came of checking a piece of homework, kept with it in `homework.json`.
struct HomeworkCheck: Codable, Sendable, Hashable {
    var checkedAt: Date
    /// The pages that have been looked at. A check that was cut short has fewer than were written on.
    var pages: [UUID] = []
    /// How many questions were answered on them.
    var questions = 0
    var mistakes: [HomeworkMistake] = []

    init(checkedAt: Date) { self.checkedAt = checkedAt }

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

    /// The homework of a notebook that a page belongs to, or its only one.
    static func item(on page: UUID?, of notebook: UUID, in homework: [Homework], pages: [UUID]) -> Homework? {
        let here = homework.filter { $0.notebookID == notebook }
        guard here.count > 1, let index = page.flatMap(pages.firstIndex(of:)) else { return here.first }
        let holding = here.filter { range(of: $0, among: homework, pages: pages).contains(index) }
        // One without a page of its own holds them all, so the one that begins latest is the nearest.
        return holding.max { range(of: $0, among: homework, pages: pages).lowerBound < range(of: $1, among: homework, pages: pages).lowerBound } ?? here.first
    }
}

/// What the mistakes in a course's homework add up to.
struct MistakeAnalysis: Equatable, Sendable {
    /// One piece of homework that was checked.
    struct Piece: Equatable, Sendable, Identifiable {
        let id: UUID
        let title: String
        let notebook: UUID?
        let checkedAt: Date
        let questions: Int
        let mistakes: [HomeworkMistake]

        /// The part of its questions that had a mistake, from 0 to 1. One question may hold several.
        var share: Double {
            guard questions > 0 else { return mistakes.isEmpty ? 0 : 1 }
            var numbered = Set<String>(), rest = 0
            for mistake in mistakes {
                if mistake.question.isEmpty { rest += 1 } else { numbered.insert(mistake.question.lowercased()) }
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
            guard let check = item.check, item.notebookID.map(isShown) ?? true else { return nil }
            return Piece(id: item.id, title: item.title, notebook: item.notebookID, checkedAt: check.checkedAt, questions: check.questions, mistakes: check.counted)
        }
        .sorted { $0.checkedAt < $1.checkedAt }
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
