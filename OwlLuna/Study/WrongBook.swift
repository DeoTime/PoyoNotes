import SwiftUI
import SwiftData

/// Which courses' questions the book shows.
enum WrongCourse: Hashable, Sendable {
    case all, course(UUID)
    /// Questions from notebooks that are in no folder.
    case unfiled
}

/// Finding wrong questions among the cards.
enum WrongFilter {
    /// The questions of a course that went wrong for a reason, in the order they came. No reason is every one.
    static func cards(_ cards: [DeckCard], course: WrongCourse = .all, reason: WrongQuestion.Reason? = nil, courseOf: (UUID) -> UUID?) -> [DeckCard] {
        cards.filter { item in
            guard let wrong = item.card.wrong, reason == nil || wrong.reason == reason?.rawValue else { return false }
            return switch course {
            case .all: true
            case .course(let id): courseOf(item.notebook) == id
            case .unfiled: courseOf(item.notebook) == nil
            }
        }
    }

    /// Every wrong question on the shelves, the first due first. A locked notebook's stay out of it, unless it is `open` now.
    @MainActor
    static func questions(in library: FlashcardLibrary, records: [NotebookRecord], open: UUID? = nil) -> [DeckCard] {
        let notebooks = StudyCard.notebooks(in: records)
        let shown = open.map { notebooks.contains($0) ? notebooks : notebooks + [$0] } ?? notebooks
        return library.all(in: shown).filter { $0.card.wrong != nil }
    }

    /// The course each notebook is in.
    @MainActor
    static func courses(of records: [NotebookRecord], tree: FolderTree) -> [UUID: UUID] {
        var courses: [UUID: UUID] = [:]
        for record in records { courses[record.id] = tree.course(of: record.folder?.id) }
        return courses
    }
}

/// The wrong questions on the desk, beside the flashcards. The book opens from it.
struct WrongBookCard: View {
    let records: [NotebookRecord]
    var asRow = false
    /// Opens a notebook at the page a question came from.
    let onOpenPage: (UUID, UUID) -> Void
    @Environment(FlashcardLibrary.self) private var library
    @State private var isOpen = false

    var body: some View {
        let questions = WrongFilter.questions(in: library, records: records)
        let today = ActivityFile.dayKey(for: .now, calendar: .current)
        let due = questions.filter { $0.card.isDue(on: today) }.count
        let count = String(localized: "\(questions.count) wrong questions")
        let detail = due > 0 ? String(localized: "\(due) due today") : String(localized: "None due today")
        Button { isOpen = true } label: {
            DeskCardLayout(asRow: asRow) {
                WrongBookMark(width: asRow ? 40 : 50).frame(width: asRow ? 48 : 60, height: asRow ? 40 : 48)
            } text: {
                Text("Wrong Questions").eyebrowStyle(Color.accentColor)
                Text(count).modifier(DeskTitle(asRow: asRow, lines: 1))
                Text(detail).font(.subheadline.monospacedDigit()).foregroundStyle(Color.textSecondary)
            } accessory: {
                DeskAccessory(systemName: due > 0 ? "arrow.forward" : "checkmark")
            }
        }
        .buttonStyle(DeskCardButtonStyle())
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(count). \(detail)"))
        .accessibilityHint(Text("Opens the book of wrong questions"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("desk.wrong")
        .wrongBook(isPresented: $isOpen, openPage: onOpenPage)
    }
}

/// An index card with a cross on it.
struct WrongBookMark: View {
    var width: CGFloat = 50

    var body: some View {
        MiniCard(width: width)
            .overlay {
                Image(systemName: "xmark")
                    .font(.system(size: width * 0.26, weight: .bold))
                    .foregroundStyle(CardStock.headRule)
                    .offset(y: width * 0.08)
            }
            .rotationEffect(.degrees(-4))
            .accessibilityHidden(true)
    }
}

extension View {
    /// The book of wrong questions in a sheet. `openPage` is called once it is out of the way.
    func wrongBook(isPresented: Binding<Bool>, course: WrongCourse = .all, open: UUID? = nil, openPage: @escaping (UUID, UUID) -> Void) -> some View {
        sheet(isPresented: isPresented) {
            WrongBook(course: course, open: open) { notebook, page in
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    openPage(notebook, page)
                }
            }
            .presentationCornerRadius(Radius.sheet)
            .appModels()
            .presentationBackground(Color.surface)
        }
    }
}

/// The book of wrong questions: look through them by course and by reason, retry them, or print them to work through on paper.
struct WrongBook: View {
    /// The notebook that is open behind the book, whose questions are shown even if it is a locked one.
    let open: UUID?
    let openPage: (UUID, UUID) -> Void
    @Environment(FlashcardLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Query private var records: [NotebookRecord]
    @Query(sort: \FolderRecord.sortIndex) private var folders: [FolderRecord]
    @State private var course: WrongCourse
    @State private var reason: WrongQuestion.Reason?
    /// The questions whose answers are out.
    @State private var turned: Set<UUID> = []
    @State private var draft: WrongDraft?
    @State private var reviewing: ReviewDeck?
    @State private var practising: PracticeRequest?
    @State private var changes = LibraryChangeCenter()

    init(course: WrongCourse = .all, open: UUID? = nil, openPage: @escaping (UUID, UUID) -> Void) {
        self.open = open
        self.openPage = openPage
        _course = State(initialValue: course)
    }

    private var today: String { ActivityFile.dayKey(for: .now, calendar: .current) }

    var body: some View {
        let tree = FolderTree(folders: folders), courses = WrongFilter.courses(of: records, tree: tree)
        let all = WrongFilter.questions(in: library, records: records, open: open)
        let shown = WrongFilter.cards(all, course: course, reason: reason) { courses[$0] }
        NavigationStack {
            Group {
                if all.isEmpty { empty } else { list(shown, all: all, courses: courses, tree: tree) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surface)
            .navigationTitle("Wrong Questions")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.owlLuna(.secondary, inBar: true))
                        .accessibilityIdentifier("wrongbook.done")
                }
                .boardBackground()
            }
        }
        .overlay(alignment: .bottom) { slip }
        .task(id: changes.current?.id) {
            guard changes.current != nil, !voiceOver else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { changes.dismiss() }
        }
        .onChange(of: draft != nil || reviewing != nil || practising != nil) { _, covered in if covered { changes.dismiss() } }
        .sheet(item: $draft) { draft in
            WrongQuestionSheet(draft: draft)
                .presentationCornerRadius(Radius.sheet)
                .appModels()
                .presentationBackground(Color.surface)
        }
        .sheet(item: $practising) { request in
            PracticeSheetView(request: request)
                .presentationCornerRadius(Radius.sheet)
                .appModels()
                .presentationDetents([.medium, .large])
                .presentationBackground(Color.surface)
        }
        .fullScreenCover(item: $reviewing) { deck in
            CardReview(due: deck.due, all: deck.all, openPage: go).appModels()
        }
        .notice("Something went wrong", isPresented: Binding(get: { library.lastError != nil }, set: { if !$0 { library.clearError() } }),
                message: Text(library.lastError ?? "")) {
            Button("OK", role: .cancel) {}
        }
    }

    private func go(to notebook: UUID, page: UUID) {
        dismiss()
        openPage(notebook, page)
    }

    /// The slip's Undo puts the question back in its place, with its schedule.
    private func delete(_ item: DeckCard) {
        let library = library
        let index = library.cards(in: item.notebook).firstIndex { $0.id == item.id } ?? 0
        library.remove([item.id], from: item.notebook)
        changes.post(String(localized: "Deleted a wrong question"), symbol: "trash") { library.restore(item.card, at: index, in: item.notebook) }
    }

    private var slip: some View {
        ZStack {
            if let change = changes.current {
                LibrarySlipView(change: change) { changes.dismiss() }
                    .padding(.bottom, Space.x4)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.adaptive(Motion.standard, reduceMotion: reduceMotion), value: changes.current?.id)
    }

    // MARK: The questions

    private func list(_ shown: [DeckCard], all: [DeckCard], courses: [UUID: UUID], tree: FolderTree) -> some View {
        Ledger {
            Section {
                summary(shown, tree: tree)
                filters(all: all, courses: courses, tree: tree)
            }
            Section {
                if shown.isEmpty {
                    Text("None of your wrong questions match.")
                        .foregroundStyle(Color.textSecondary)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("wrongbook.none")
                }
                // The newest first: it is the one most likely looked for.
                ForEach(shown.sorted { $0.card.createdAt > $1.card.createdAt }) { item in
                    row(item, course: courses[item.notebook].map(tree.name(of:)))
                }
            }
        }
    }

    private func row(_ item: DeckCard, course: String?) -> some View {
        WrongRow(item: item, course: course, today: today, isTurned: turned.contains(item.id), canChange: library.canChange(item.notebook)) {
            if turned.remove(item.id) == nil { turned.insert(item.id) }
        } edit: {
            draft = WrongDraft(editing: item.card, in: item.notebook)
        } openPage: {
            if let page = item.card.pageID { go(to: item.notebook, page: page) }
        } delete: {
            delete(item)
        }
    }

    private func summary(_ shown: [DeckCard], tree: FolderTree) -> some View {
        let day = today, due = shown.filter { $0.card.isDue(on: day) }
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.x3))
                                                         : AnyLayout(HStackLayout(spacing: Space.x3))
        return VStack(alignment: .leading, spacing: Space.x3) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(shown.count) wrong questions")
                    .displayFont(26, relativeTo: .title2)
                    .foregroundStyle(Color.ink)
                Text(due.isEmpty ? String(localized: "None due today") : String(localized: "\(due.count) due today"))
                    .metaStyle(.footnote)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("wrongbook.summary")
            layout {
                Button { reviewing = ReviewDeck(due: due, all: shown) } label: { Label(due.isEmpty ? "Retry Anyway" : "Retry", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.owlLuna(.primary))
                    .accessibilityIdentifier("wrongbook.retry")
                Button { practising = PracticeRequest(questions: shown, title: title(tree)) } label: { Label("Practice Sheet", systemImage: "printer") }
                    .buttonStyle(.owlLuna)
                    .accessibilityIdentifier("wrongbook.practice")
            }
            .disabled(shown.isEmpty)
        }
        .padding(.vertical, Space.x2)
    }

    /// What a practice sheet of the questions on show is called.
    private func title(_ tree: FolderTree) -> String {
        guard case .course(let id) = course else { return String(localized: "Practice Sheet") }
        return String(localized: "\(tree.name(of: id)) Practice Sheet")
    }

    private func name(_ course: WrongCourse, tree: FolderTree) -> String {
        switch course {
        case .all: String(localized: "All Courses")
        case .course(let id): tree.name(of: id)
        case .unfiled: String(localized: "No Course")
        }
    }

    private func filters(all: [DeckCard], courses: [UUID: UUID], tree: FolderTree) -> some View {
        let held = Set(all.map { courses[$0.notebook].map(WrongCourse.course) ?? WrongCourse.unfiled })
        let named = tree.children(of: nil).map { WrongCourse.course($0) }
        var choices: [WrongCourse] = [.all]
        choices += named.filter { held.contains($0) || $0 == course }
        if held.contains(.unfiled) { choices.append(.unfiled) }
        return FlowLayout(spacing: Space.x2) {
            OwlLunaMenu(Text("Course")) {
                OwlLunaPicker(selection: $course) {
                    ForEach(choices, id: \.self) { Text(name($0, tree: tree)).tag($0) }
                }
            } label: { WrongFilterLabel(name: name(course, tree: tree)) }
                .buttonStyle(.owlLuna(.secondary, compact: true))
                .accessibilityLabel(Text("Course: \(name(course, tree: tree))"))
                .accessibilityIdentifier("wrongbook.course")
            OwlLunaMenu(Text("Reason")) {
                OwlLunaPicker(selection: $reason) {
                    Text("Any Reason").tag(WrongQuestion.Reason?.none)
                    ForEach(WrongQuestion.Reason.allCases) { Text($0.name).tag(WrongQuestion.Reason?.some($0)) }
                }
            } label: { WrongFilterLabel(name: reason?.name ?? String(localized: "Any Reason")) }
                .buttonStyle(.owlLuna(.secondary, compact: true))
                .accessibilityLabel(Text("Reason: \(reason?.name ?? String(localized: "Any Reason"))"))
                .accessibilityIdentifier("wrongbook.reason")
        }
    }

    private var empty: some View {
        EmptyPlate("No Wrong Questions Yet", systemImage: "book.closed", message: Text(WrongBook.howTo))
            .padding(Space.x6)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("wrongbook.empty")
    }

    static var howTo: String { String(localized: "Draw round a question with the lasso, printed or written, and tap Wrong Question to keep it here.") }
}

private struct WrongFilterLabel: View {
    let name: String

    var body: some View {
        HStack(spacing: Space.x1) {
            Text(name).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption.weight(.semibold)).accessibilityHidden(true)
        }
    }
}

/// One wrong question: the question as it was cut, what is known about it, and the answer once it is asked for.
private struct WrongRow: View {
    let item: DeckCard
    let course: String?
    let today: String
    let isTurned: Bool
    let canChange: Bool
    let turn: () -> Void
    let edit: () -> Void
    let openPage: () -> Void
    let delete: () -> Void
    @Environment(FlashcardLibrary.self) private var library
    @Environment(\.colorScheme) private var scheme
    @State private var image: UIImage?

    private var facts: String {
        let reason = item.card.wrong?.reason.flatMap(WrongQuestion.Reason.init(rawValue:))?.name
        return [course ?? String(localized: "No Course"), reason, item.card.dueText(today: today)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.x2) {
            Button(action: turn) {
                VStack(alignment: .leading, spacing: Space.x2) {
                    question
                    Text(facts).font(.footnote.monospacedDigit()).foregroundStyle(Color.textSecondary)
                    if isTurned { answer } else { Text("Show Answer").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(item.card.front.spoken). \(facts)"))
            .accessibilityValue(isTurned ? Text(item.card.answerSide.spoken) : Text(verbatim: ""))
            .accessibilityHint(isTurned ? Text("Hides the answer") : Text("Shows the answer"))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("wrongbook.question")
            options
        }
        .padding(.vertical, Space.x1)
        .task(id: item.card.front.image) { image = await library.image(item.card.front.image, in: item.notebook) }
        .ledgerSwipe {
            if canChange { Button(role: .destructive, action: delete) { Label("Delete", systemImage: "trash") } }
        }
    }

    @ViewBuilder
    private var question: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clippingCut()
                .frame(maxWidth: 420, maxHeight: 170, alignment: .leading)
        } else if item.card.front.image != nil {
            Color.clear.frame(height: 80)
        }
        if !item.card.front.text.isEmpty { Text(item.card.front.text).foregroundStyle(Color.ink) }
    }

    @ViewBuilder
    private var answer: some View {
        let side = item.card.answerSide
        if TextBox(string: side.text).hasFormulas {
            FormulaText(string: side.text, alignment: .leading, onDark: scheme == .dark)
        } else {
            Text(side.text).foregroundStyle(Color.ink)
        }
    }

    private var options: some View {
        OwlLunaMenu(Text("Wrong Question")) {
            if canChange { Button(action: edit) { Label("Edit…", systemImage: "square.and.pencil") }.accessibilityIdentifier("wrongbook.edit") }
            if item.card.pageID != nil { Button(action: openPage) { Label("Open Its Page", systemImage: "book") } }
            if canChange { Button(role: .destructive, action: delete) { Label("Delete", systemImage: "trash") } }
        } label: {
            Label("Question Options", systemImage: "ellipsis")
        }
        .buttonStyle(.plateIcon)
        .accessibilityIdentifier("wrongbook.options")
    }
}
