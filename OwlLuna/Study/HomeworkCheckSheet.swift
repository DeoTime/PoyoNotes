import SwiftData
import SwiftUI

/// Checks a piece of homework page by page: which pages to send, how far it has got, and the mistakes it found, sorted by page.
struct HomeworkCheckSheet: View {
    let session: EditorSession
    let item: Homework
    /// Shows a page of the notebook, once the sheet is out of the way.
    let openPage: (UUID) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(FlashcardLibrary.self) private var flashcards
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \FolderRecord.sortIndex) private var folders: [FolderRecord]
    @Query private var records: [NotebookRecord]
    @State private var checker: HomeworkChecker
    /// The first and the last page, counted from 1.
    @State private var first: Int
    @State private var last: Int
    /// The pages between them with something written on them. Nil while they are being looked for.
    @State private var answered: [HomeworkChecker.Page]?
    /// The mistakes on their way into the book of wrong questions, so that a second tap doesn't put one there twice.
    @State private var keeping: Set<UUID> = []
    @State private var problem: String?

    init(session: EditorSession, item: Homework, openPage: @escaping (UUID) -> Void) {
        self.session = session
        self.item = item
        self.openPage = openPage
        let document = session.document, store = AppModel.shared.library
        let range = HomeworkPages.range(of: item, among: store.homework, pages: document.pages.map(\.id))
        _first = State(initialValue: range.lowerBound + 1)
        _last = State(initialValue: max(range.upperBound, range.lowerBound + 1))
        _checker = State(initialValue: HomeworkChecker(picture: { await document.homeworkPicture($0) }, save: { store.addChecked($0, of: document.id, to: item.id) }))
    }

    private var document: NotebookDocument { session.document }
    /// What is known of this notebook's pages. The homework may have been checked in another before it was moved here.
    private var check: HomeworkCheck? { store.check(of: item.id).flatMap { $0.notebook == document.id ? $0 : nil } }
    private var range: Range<Int> { (first - 1)..<max(last, first) }

    /// The pages that were written on and haven't been looked at yet, or were to be looked at again and weren't. Those OpenAI made nothing of
    /// come last, so that they don't hold up the others.
    private var rest: [HomeworkChecker.Page] {
        let seen = Set(check?.pages.map(\.id) ?? []), pending = Set(checker.pending.map(\.id)), missed = checker.missed
        let left = (answered ?? []).filter { !seen.contains($0.id) || pending.contains($0.id) }
        return left.filter { !missed.contains($0.id) } + left.filter { missed.contains($0.id) }
    }

    /// The numbers of the pages OpenAI made nothing of.
    private var missedPages: String? {
        let numbers = document.pages.indices.filter { checker.missed.contains(document.pages[$0].id) }.map { ($0 + 1).formatted() }
        return numbers.isEmpty ? nil : numbers.formatted(.list(type: .and))
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.surface)
                .navigationTitle("Check Homework")
                .navigationBarTitleDisplayMode(.inline)
                .barGround(.surface)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(checker.phase == .working ? "Stop" : "Done", action: close)
                            .buttonStyle(.owlLuna(.secondary, inBar: true))
                            .accessibilityIdentifier("homework.check.close")
                    }
                    .boardBackground()
                }
        }
        .interactiveDismissDisabled(checker.phase == .working)
        .task(id: range) {
            answered = nil
            let found = await document.answeredPages(range), elsewhere = checkedElsewhere
            guard !Task.isCancelled else { return }
            answered = found.filter { !elsewhere.contains($0.id) }
        }
        .onDisappear { checker.cancel() }
        .notice("Something went wrong", message: Binding(get: { problem }, set: { problem = $0 }))
    }

    /// Homework that has no page of its own spans the notebook, less the pages that were checked for the others in it.
    private var checkedElsewhere: Set<UUID> {
        if let page = item.pageID, document.pages.contains(where: { $0.id == page }) { return [] }
        let others = store.homework.filter { $0.id != item.id && $0.notebookID == document.id }
        return Set(others.flatMap { $0.check?.pages.map(\.id) ?? [] })
    }

    private func close() {
        if checker.phase == .working { checker.cancel() } else { dismiss() }
    }

    @ViewBuilder
    private var content: some View {
        switch checker.phase {
        case .needsKey:
            SolveKeyNeeded(why: "This uses your own OpenAI account, and each page costs a little. The pages you have written on are sent to OpenAI as pictures, with the printed text of the other pages and the topics of your mistakes in this course.") { begin(checker.pending) }
        case .working: working
        case .idle, .failed: report
        }
    }

    private var working: some View {
        VStack(spacing: Space.x3) {
            Group {
                // Short homework is done in one go, so a bar would stand still until the end.
                if checker.done == 0 {
                    ProgressView { Text("Checking your homework…").foregroundStyle(Color.ink) }
                } else {
                    ProgressView(value: Double(checker.done), total: Double(max(checker.total, 1))) { Text("Checking your homework…").foregroundStyle(Color.ink) }
                }
            }
            .frame(maxWidth: 360)
            Text("This can take a few minutes. Keep the app open: what has been found so far is kept if you stop.")
                .font(.footnote).foregroundStyle(Color.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.x6)
        .accessibilityIdentifier("homework.check.working")
    }

    private var report: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.x5) {
                Text(verbatim: item.title).displayFont(24, relativeTo: .title2).foregroundStyle(Color.ink)
                if case .failed(let error) = checker.phase {
                    Text(error.message).foregroundStyle(Color.tomato).fixedSize(horizontal: false, vertical: true)
                    if error == .wrongKey { SolveKeyField { begin(checker.pending) } }
                }
                if let missedPages {
                    Text("OpenAI couldn't check these pages: \(missedPages). You can try them again.")
                        .foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                }
                if let check { results(check) }
                setup
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.x4)
        }
    }

    private func results(_ check: HomeworkCheck) -> HomeworkResults {
        var keeper: ((HomeworkMistake) -> Void)?
        if canKeep { keeper = { keep($0) } }
        return HomeworkResults(check: check, pages: document.pages.map(\.id), isPartial: !rest.isEmpty, kept: kept,
                               open: { open($0) }, change: { change($0, $1) }, keep: keeper)
    }

    // MARK: What to check

    private var setup: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Stepper(value: $first, in: 1...max(last, 1)) { Text("From page \(first)").foregroundStyle(Color.ink) }
                .accessibilityIdentifier("homework.check.first")
            Stepper(value: $last, in: first...max(document.pages.count, first)) { Text("To page \(last)").foregroundStyle(Color.ink) }
                .accessibilityIdentifier("homework.check.last")
            Group {
                if let answered {
                    if answered.isEmpty {
                        Text("You haven't written on these pages in this app yet. Writing that is part of a scan or a PDF can't be checked.")
                    } else {
                        let count = check == nil || rest.isEmpty ? answered.count : rest.count
                        Text("\(Text("The pages you have written on are sent to OpenAI as pictures, with the printed text of the other pages and the topics of your mistakes in this course. Each page costs a little.")) \(Text("\(count) pages"))")
                    }
                } else {
                    Text("Looking for what you have written…")
                }
            }
            .font(.footnote).foregroundStyle(Color.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            buttons
        }
        .padding(Space.x4)
        .plate(in: RoundedRectangle.plate, fill: .board)
    }

    private var buttons: some View {
        FlowLayout(spacing: Space.x3) {
            if check == nil {
                Button("Check Homework") { begin(rest) }
                    .buttonStyle(.owlLuna(.primary))
                    .accessibilityIdentifier("homework.check.start")
            } else {
                if !rest.isEmpty {
                    Button("Check the Rest") { begin(rest) }
                        .buttonStyle(.owlLuna(.primary))
                        .accessibilityIdentifier("homework.check.rest")
                }
                Button("Check These Pages Again") { begin(answered ?? []) }
                    .buttonStyle(.owlLuna)
                    .accessibilityIdentifier("homework.check.again")
            }
        }
        .disabled(answered?.isEmpty ?? true)
    }

    private func begin(_ pages: [HomeworkChecker.Page]) {
        let document = document, range = range, numbers = pages.map(\.number)
        checker.start(pages, topics: courseTopics) { await document.printedText(range, near: numbers) }
    }

    /// The topics that mistakes in the same course have already. What is in a locked notebook isn't told.
    private var courseTopics: [String] {
        let tree = FolderTree(folders: folders)
        guard let course = item.courseID.flatMap({ tree.course(of: $0) }) else { return [] }
        return MistakeAnalysis.of(course, tree: tree, store: store, records: records).topics.prefix(40).map(\.value)
    }

    // MARK: What was found

    private func open(_ mistake: HomeworkMistake) {
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            openPage(mistake.pageID)
        }
    }

    private func change(_ id: UUID, _ change: (inout HomeworkMistake) -> Void) { store.changeMistake(id, in: item.id, change) }

    private var canKeep: Bool { !document.isReadOnly && flashcards.canChange(document.id) }

    /// The cards of this notebook that are still there, so that a deleted one can be made again.
    private var kept: Set<UUID> { Set(flashcards.cards(in: document.id).map(\.id)) }

    private func keep(_ mistake: HomeworkMistake) {
        guard keeping.insert(mistake.id).inserted else { return }
        document.perform {
            defer { keeping.remove(mistake.id) }
            let size = document.pages.first { $0.id == mistake.pageID }?.size ?? .zero
            let area = mistake.region ?? CGRect(origin: .zero, size: size)
            guard var draft = await session.wrongDraft(on: mistake.pageID, area: area, ink: nil) else {
                return problem = String(localized: "The page it is on has been deleted.")
            }
            draft.answer = mistake.answer
            draft.reason = mistake.known.reason.rawValue
            do {
                let card = try await flashcards.keepWrong(draft).id
                store.changeMistake(mistake.id, in: item.id) { $0.keptCard = card }
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// The mistakes of one piece of homework, page by page.
private struct HomeworkResults: View {
    let check: HomeworkCheck
    /// The notebook's pages in their order.
    let pages: [UUID]
    /// Whether there are pages that haven't been looked at.
    let isPartial: Bool
    /// The cards there are for the book of wrong questions.
    let kept: Set<UUID>
    let open: (HomeworkMistake) -> Void
    let change: (UUID, (inout HomeworkMistake) -> Void) -> Void
    let keep: ((HomeworkMistake) -> Void)?

    private struct Leaf: Identifiable {
        let id: UUID
        let number: Int
        let mistakes: [HomeworkMistake]
    }

    /// The pages with mistakes on them.
    private var leaves: [Leaf] {
        let groups = Dictionary(grouping: check.mistakes, by: \.pageID)
        return pages.enumerated().compactMap { index, id in groups[id].map { Leaf(id: id, number: index + 1, mistakes: $0) } }
    }

    /// Those on pages that have been deleted since.
    private var lost: [HomeworkMistake] {
        let here = Set(pages)
        return check.mistakes.filter { !here.contains($0.pageID) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            if check.counted.isEmpty, isPartial {
                VerdictRow(symbol: "text.magnifyingglass", color: .textSecondary, title: "No mistakes so far",
                           reason: String(localized: "Some of the pages you have written on haven't been checked."))
            } else if check.counted.isEmpty {
                VerdictRow(symbol: "checkmark.seal.fill", color: .accentColor, title: "No mistakes found", reason: String(localized: "Only OpenAI checked it."))
            } else {
                VerdictRow(symbol: "text.magnifyingglass", color: .textSecondary, title: "Mistakes found",
                           reason: String(localized: "OpenAI found these and sorted them. It can be wrong, so look at each one."))
            }
            FigureRow(figures: [(String(localized: "Questions"), check.questions), (String(localized: "Mistakes"), check.counted.count)])
            ForEach(leaves) { leaf in
                Text("Page \(leaf.number)").font(.subheadline.weight(.semibold)).foregroundStyle(Color.textSecondary).accessibilityAddTraits(.isHeader)
                ForEach(leaf.mistakes) { mistake in row(mistake) }
            }
            if !lost.isEmpty {
                Text("Deleted Pages").font(.subheadline.weight(.semibold)).foregroundStyle(Color.textSecondary).accessibilityAddTraits(.isHeader)
                ForEach(lost) { mistake in HomeworkMistakeRow(mistake: mistake, open: nil, change: { change(mistake.id, $0) }) }
            }
        }
        .accessibilityIdentifier("homework.check.results")
    }

    private func row(_ mistake: HomeworkMistake) -> some View {
        HomeworkMistakeRow(mistake: mistake, open: { open(mistake) }, change: { change(mistake.id, $0) }, keep: keep.map { keep in { keep(mistake) } },
                           isKept: mistake.keptCard.map { kept.contains($0) } ?? false)
    }
}

/// Numbers side by side, each with its name under it.
struct FigureRow: View {
    let figures: [(name: String, value: Int)]

    init(figures: [(String, Int)]) { self.figures = figures.map { (name: $0.0, value: $0.1) } }

    var body: some View {
        FlowLayout(spacing: Space.x6) {
            ForEach(figures, id: \.name) { figure in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: figure.value.formatted()).displayFont(28, relativeTo: .title).foregroundStyle(Color.ink)
                    Text(verbatim: figure.name).font(.footnote).foregroundStyle(Color.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
