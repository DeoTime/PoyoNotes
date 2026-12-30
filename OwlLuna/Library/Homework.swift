import SwiftUI
import SwiftData

extension HomeworkGroup {
    var title: String {
        switch self {
        case .overdue: String(localized: "Overdue")
        case .today: String(localized: "Today")
        case .soon: String(localized: "Next 7 Days")
        case .later: String(localized: "Later")
        case .undated: String(localized: "No Due Date")
        case .done: String(localized: "Done")
        }
    }
}

extension Homework {
    /// "Due tomorrow". What is overdue says so, never by its colour alone.
    func dueText(on days: HomeworkDays) -> String {
        if let doneAt { return String(localized: "Done on \(doneAt.formatted(.dayName))") }
        guard let due, let day = DailyJournal.spokenDay(due) else { return String(localized: "No due date") }
        if due < days.today { return String(localized: "Overdue since \(day)") }
        if due == days.today { return String(localized: "Due today") }
        if due == days.tomorrow { return String(localized: "Due tomorrow") }
        return String(localized: "Due \(day)")
    }
}

/// The folder a piece of homework is for, where a list holds the homework of several.
struct HomeworkPlace {
    let name: String
    let cloth: ClothColor

    /// Nil for homework of no folder, of one that is gone, and of `root`, whose page it stands on.
    init?(_ item: Homework, folders: [FolderRecord], tree: FolderTree, on root: UUID? = nil) {
        guard let id = item.courseID, id != root, let folder = folders.first(where: { $0.id == id }) else { return nil }
        name = tree.path(of: id, from: root)
        cloth = folder.cloth
    }
}

extension LibraryChangeCenter {
    /// Ticks homework off. It leaves the page it was ticked on, so the slip offers to put it back.
    func finish(_ item: Homework, in store: LibraryStore) {
        store.setHomework(item.id, done: true)
        post(String(localized: "“\(item.title)” is done"), symbol: "checkmark") { store.setHomework(item.id, done: false) }
    }
}

/// One piece of homework: the box that ticks it off, what it is and when it is due, and the page it is done on.
struct HomeworkRow: View {
    let item: Homework
    let days: HomeworkDays
    var place: HomeworkPlace?
    /// Opens its page. Nil when it has none, or its notebook is gone.
    var onOpen: (() -> Void)?
    let onTick: () -> Void
    let onChoose: () -> Void

    private var isDone: Bool { item.doneAt != nil }
    private var isOverdue: Bool { HomeworkGroup.of(item, days: days) == .overdue }

    var body: some View {
        HStack(spacing: Space.x1) {
            Button(action: onTick) {
                SelectionBox(isSelected: isDone)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(isDone ? Text("Mark “\(item.title)” as not done") : Text("Mark “\(item.title)” as done"))
            .accessibilityIdentifier("homework.tick.\(item.title)")
            Button(action: onChoose) {
                words
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("homework.\(item.title)")
            if let onOpen {
                Button(action: onOpen) {
                    Image(systemName: "book")
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Open Its Page"))
                .accessibilityIdentifier("homework.open.\(item.title)")
            }
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .padding(Space.x1)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(.body.weight(.medium))
                .foregroundStyle(isDone ? Color.textSecondary : Color.ink)
                .strikethrough(isDone)
            Text(item.dueText(on: days))
                .font(.footnote.weight(isOverdue ? .semibold : .regular))
                .foregroundStyle(isOverdue ? Color.ink : Color.textSecondary)
            if let place {
                HStack(spacing: Space.x2) {
                    SpineChip(cloth: place.cloth).scaleEffect(0.7)
                    Text(place.name).font(.footnote).foregroundStyle(Color.textSecondary)
                }
            }
        }
        .multilineTextAlignment(.leading)
    }
}

/// What a course's page has between its name and its notebooks: ways to bring something in, its homework, with that of the units inside it, and
/// then the questions got wrong.
struct CourseSection: View {
    let folder: FolderRecord
    let folders: [FolderRecord]
    let tree: FolderTree
    let onImportPDF: () -> Void
    let onOpen: (NotebookRecord, UUID?, String) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(LibraryChangeCenter.self) private var changes
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var today = DailyJournal.dayKey(for: .now)
    @State private var editing: HomeworkDraft?
    @State private var showsAll = false

    private static let shown = 5

    var body: some View {
        let toDo = store.homework.inside(folder.id, of: tree).toDo
        VStack(alignment: .leading, spacing: Space.x6) {
            VStack(alignment: .leading, spacing: Space.x3) {
                if !toDo.isEmpty {
                    ShelfLabel(title: String(localized: "Homework"))
                    board(toDo)
                }
                buttons
            }
            CourseWrongQuestions(courseID: folder.id)
            CourseMistakes(folder: folder, tree: tree)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .keepsDayCurrent($today, scenePhase: scenePhase)
        .homeworkEditor($editing)
        .homeworkList(isPresented: $showsAll, onOpen: onOpen)
    }

    private func board(_ toDo: [Homework]) -> some View {
        let days = HomeworkDays(today: today)
        return ShelfListBoard {
            ForEach(toDo.prefix(Self.shown)) { item in
                HomeworkRow(item: item, days: days, place: HomeworkPlace(item, folders: folders, tree: tree, on: folder.id),
                            onOpen: store.opening(item, with: onOpen)) {
                    withAnimation(Motion.adaptive(Motion.standard, reduceMotion: reduceMotion)) { changes.finish(item, in: store) }
                } onChoose: {
                    editing = HomeworkDraft(item: item, isNew: false)
                }
                .overlay(alignment: .top) { if item.id != toDo.first?.id { ShelfRule() } }
            }
            if toDo.count > Self.shown {
                Text("\(toDo.count - Self.shown) more in All Homework")
                    .metaStyle(.footnote)
                    .padding(Space.x3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { ShelfRule() }
            }
        }
    }

    private var buttons: some View {
        FlowLayout(spacing: Space.x2) {
            Button(action: onImportPDF) { Label("Import PDF", systemImage: "doc.richtext") }
                .accessibilityIdentifier("course.importPDF")
            Button { editing = HomeworkDraft(item: Homework(title: "", courseID: folder.id)) } label: { Label("Add Homework", systemImage: "plus") }
                .accessibilityIdentifier("homework.add")
            if !store.homework.isEmpty {
                Button("All Homework") { showsAll = true }
                    .accessibilityIdentifier("homework.all")
            }
        }
        .buttonStyle(.owlLuna(.secondary, compact: true))
    }
}

/// The homework that is overdue or due within a week, on the desk under the other cards.
struct HomeworkCard: View {
    let due: [Homework]
    let days: HomeworkDays
    var asRow = false
    @Binding var showsList: Bool
    let onOpen: (NotebookRecord, UUID?, String) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(LibraryChangeCenter.self) private var changes
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \FolderRecord.sortIndex) private var folders: [FolderRecord]
    @State private var editing: HomeworkDraft?

    /// What belongs on the desk, soonest first.
    static func due(in homework: [Homework], days: HomeworkDays) -> [Homework] {
        let near: Set<HomeworkGroup> = [.overdue, .today, .soon]
        return homework.toDo.filter { near.contains(HomeworkGroup.of($0, days: days)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
            rows
        }
        .background {
            if !asRow { RoundedRectangle.plate.fill(Color.surface).overlay { RoundedRectangle.plate.strokeBorder(Color.hairline, lineWidth: 1) } }
        }
        .homeworkEditor($editing)
        .homeworkList(isPresented: $showsList, onOpen: onOpen)
    }

    private var heading: some View {
        let title = due.isEmpty ? String(localized: "Nothing due soon") : String(localized: "\(due.count) tasks due soon")
        return Button { showsList = true } label: {
            HStack(spacing: Space.x4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Homework").eyebrowStyle(Color.accentColor)
                    Text(title).modifier(DeskTitle(asRow: asRow, lines: 1))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !asRow { DeskAccessory(systemName: "arrow.forward") }
            }
            .padding(.vertical, asRow ? Space.x1 : Space.x2 + 2)
            .padding(.leading, asRow ? 0 : Space.x3)
            .padding(.trailing, asRow ? 0 : Space.x4)
            .contentShape(Rectangle())
        }
        .buttonStyle(DeskCardButtonStyle())
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Homework: \(title)"))
        .accessibilityHint(Text("Shows all your homework"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("desk.homework")
    }

    private var rows: some View {
        let tree = FolderTree(folders: folders)
        return ForEach(due.prefix(3)) { item in
            HomeworkRow(item: item, days: days, place: HomeworkPlace(item, folders: folders, tree: tree),
                        onOpen: store.opening(item, with: onOpen)) {
                withAnimation(Motion.adaptive(Motion.standard, reduceMotion: reduceMotion)) { changes.finish(item, in: store) }
            } onChoose: {
                editing = HomeworkDraft(item: item, isNew: false)
            }
            .overlay(alignment: .top) { ShelfRule() }
        }
    }
}

extension LibraryStore {
    /// What opens the page a piece of homework is done on, or nil when there is none to open.
    func opening(_ item: Homework, with open: @escaping (NotebookRecord, UUID?, String) -> Void) -> (() -> Void)? {
        guard let record = notebook(of: item) else { return nil }
        return { open(record, item.pageID, "cover-\(record.id.uuidString)") }
    }
}

/// Every piece of homework in the library by when it is due, with what is done at the end.
struct HomeworkList: View {
    let onOpen: (NotebookRecord, UUID?, String) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \FolderRecord.sortIndex) private var folders: [FolderRecord]
    @State private var today = DailyJournal.dayKey(for: .now)
    @State private var editing: HomeworkDraft?

    var body: some View {
        NavigationStack {
            list
                .overlay {
                    if store.homework.isEmpty {
                        EmptyPlate("No Homework", systemImage: "checklist", message: Text("Add what you have been set, and it stands here by the day it is due.")) {
                            Button("Add Homework", action: add).buttonStyle(.owlLuna(.primary))
                        }
                    }
                }
                .background(Color.desk)
                .navigationTitle(Text("Homework"))
                .navigationBarTitleDisplayMode(.inline)
                .barGround(.desk)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Add Homework", action: add).buttonStyle(.owlLuna(.secondary, inBar: true))
                    }
                    .boardBackground()
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }.buttonStyle(.owlLuna(.primary, inBar: true))
                    }
                    .boardBackground()
                }
        }
        .keepsDayCurrent($today, scenePhase: scenePhase)
        .homeworkEditor($editing)
        .presentationDetents([.large])
    }

    private var list: some View {
        let days = HomeworkDays(today: today), tree = FolderTree(folders: folders)
        let groups = Dictionary(grouping: store.homework.toDo + store.homework.finished) { HomeworkGroup.of($0, days: days) }
        return Ledger {
            ForEach(HomeworkGroup.allCases.filter { groups[$0] != nil }, id: \.self) { group in
                Section {
                    ForEach(groups[group] ?? []) { item in
                        row(item, days: days, tree: tree).ledgerFlush()
                    }
                } header: {
                    Text(group.title)
                }
            }
        }
    }

    /// Ticked here, homework stays in the list under Done, where another tap takes the tick off.
    private func row(_ item: Homework, days: HomeworkDays, tree: FolderTree) -> some View {
        let open = store.opening(item) { record, page, source in
            dismiss()
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                onOpen(record, page, source)
            }
        }
        return HomeworkRow(item: item, days: days, place: HomeworkPlace(item, folders: folders, tree: tree), onOpen: open) {
            withAnimation(Motion.adaptive(Motion.standard, reduceMotion: reduceMotion)) { store.setHomework(item.id, done: item.doneAt == nil) }
        } onChoose: {
            editing = HomeworkDraft(item: item, isNew: false)
        }
    }

    private func add() { editing = HomeworkDraft(item: Homework(title: "")) }
}

/// Homework being added or changed.
struct HomeworkDraft: Identifiable {
    let id = UUID()
    let item: Homework
    var isNew = true
}

extension View {
    func homeworkEditor(_ draft: Binding<HomeworkDraft?>) -> some View {
        sheet(item: draft) { draft in HomeworkEditor(draft: draft).presentationCornerRadius(Radius.sheet).appModels() }
    }

    func homeworkList(isPresented: Binding<Bool>, onOpen: @escaping (NotebookRecord, UUID?, String) -> Void) -> some View {
        sheet(isPresented: isPresented) { HomeworkList(onOpen: onOpen).presentationCornerRadius(Radius.sheet).appModels() }
    }
}
