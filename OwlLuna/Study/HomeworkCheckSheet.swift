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
    @State private var checker: HomeworkChecker
    /// The first and the last page, counted from 1.
    @State private var first: Int
    @State private var last: Int
    /// The pages between them with something written on them. Nil while they are being looked for.
    @State private var answered: [HomeworkChecker.Page]?
    @State private var isStarting = false
    @State private var problem: String?

    init(session: EditorSession, item: Homework, openPage: @escaping (UUID) -> Void) {
        self.session = session
        self.item = item
        self.openPage = openPage
        let document = session.document, store = AppModel.shared.library
        let range = HomeworkPages.range(of: item, among: store.homework, pages: document.pages.map(\.id))
        _first = State(initialValue: range.lowerBound + 1)
        _last = State(initialValue: max(range.upperBound, range.lowerBound + 1))
        _checker = State(initialValue: HomeworkChecker(picture: { await document.homeworkPicture($0) }, save: { store.setCheck($0, of: item.id) }))
    }

    private var document: NotebookDocument { session.document }
    private var check: HomeworkCheck? { store.check(of: item.id) }
    private var range: Range<Int> { (first - 1)..<max(last, first) }

    /// The pages that were written on and haven't been looked at yet.
    private var rest: [HomeworkChecker.Page] {
        let seen = Set(check?.pages ?? [])
        return (answered ?? []).filter { !seen.contains($0.id) }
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
            answered = await document.answeredPages(range)
        }
        .onDisappear { checker.cancel() }
        .notice("Something went wrong", message: Binding(get: { problem }, set: { problem = $0 }))
    }

    private func close() {
        if checker.phase == .working { checker.cancel() } else { dismiss() }
    }

    @ViewBuilder
    private var content: some View {
        switch checker.phase {
        case .needsKey:
            SolveKeyNeeded(why: "This uses your own OpenAI account, and each page costs a little. The pages you have written on are sent to OpenAI as pictures.") { begin(rest) }
        case .working: working
        case .idle, .failed: report
        }
    }

    private var working: some View {
        VStack(spacing: Space.x3) {
            ProgressView(value: Double(checker.done), total: Double(max(checker.total, 1))) { Text("Checking your homework…").foregroundStyle(Color.ink) }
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
                    if error == .wrongKey { SolveKeyField { begin(rest) } }
                }
                if let check { HomeworkResults(check: check, pages: document.pages.map(\.id), open: open, change: change, keep: canKeep ? keep : nil) }
                setup
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.x4)
        }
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
                        Text("Nothing is written on these pages yet.")
                    } else {
                        Text("Only the pages you have written on are sent to OpenAI, as pictures. Each one costs a little.") + Text(verbatim: " ") + Text("\(answered.count) pages")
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
                Button("Check Again from the Start") { begin(answered ?? [], afresh: true) }
                    .buttonStyle(.owlLuna)
                    .accessibilityIdentifier("homework.check.again")
            }
        }
        .disabled(answered?.isEmpty ?? true || isStarting)
    }

    private func begin(_ pages: [HomeworkChecker.Page], afresh: Bool = false) {
        guard !pages.isEmpty, !isStarting else { return }
        isStarting = true
        let sent = Set((answered ?? []).map(\.id)), range = range
        Task {
            let printed = await document.printedText(range, without: sent)
            isStarting = false
            checker.start(pages, addingTo: afresh ? nil : check, topics: courseTopics, printed: printed)
        }
    }

    /// The topics that mistakes in the same course have already.
    private var courseTopics: [String] {
        let tree = FolderTree(folders: folders)
        guard let course = item.courseID.flatMap({ tree.course(of: $0) }) else { return [] }
        return MistakeAnalysis(store.homework.inside(course, of: tree)).topics.prefix(40).map(\.value)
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

    private func keep(_ mistake: HomeworkMistake) {
        document.perform {
            let size = document.pages.first { $0.id == mistake.pageID }?.size ?? .zero
            let area = mistake.region ?? CGRect(origin: .zero, size: size)
            guard var draft = await session.wrongDraft(on: mistake.pageID, area: area, ink: nil) else {
                return problem = String(localized: "The page it is on has been deleted.")
            }
            draft.answer = mistake.answer
            draft.reason = mistake.known.reason.rawValue
            do {
                try await flashcards.keepWrong(draft)
                store.changeMistake(mistake.id, in: item.id) { $0.isKept = true }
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
    let open: (HomeworkMistake) -> Void
    let change: (UUID, (inout HomeworkMistake) -> Void) -> Void
    let keep: ((HomeworkMistake) -> Void)?

    private struct Leaf: Identifiable {
        let id: UUID
        let number: Int
        let mistakes: [HomeworkMistake]
    }

    /// The pages with mistakes on them. One that has been deleted since is left out.
    private var leaves: [Leaf] {
        let groups = Dictionary(grouping: check.mistakes, by: \.pageID)
        return pages.enumerated().compactMap { index, id in groups[id].map { Leaf(id: id, number: index + 1, mistakes: $0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            if check.counted.isEmpty {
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
        }
        .accessibilityIdentifier("homework.check.results")
    }

    private func row(_ mistake: HomeworkMistake) -> some View {
        HomeworkMistakeRow(mistake: mistake, open: { open(mistake) }, change: { change(mistake.id, $0) }, keep: keep.map { keep in { keep(mistake) } })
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
