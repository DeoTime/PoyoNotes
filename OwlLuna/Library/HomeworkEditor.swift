import SwiftUI
import SwiftData

/// Adds or changes a piece of homework: what it is, its course, the day it is due and the page it is done on.
struct HomeworkEditor: View {
    let draft: HomeworkDraft
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var item: Homework
    @State private var choosingPage = false
    @State private var confirmingDelete = false
    @FocusState private var focused: Bool

    init(draft: HomeworkDraft) {
        self.draft = draft
        _item = State(initialValue: draft.item)
    }

    private var title: String { item.title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x5) {
                    TextField("Homework", text: $item.title, prompt: Text("Such as page 84, questions 1 to 9").foregroundStyle(Color.textSecondary))
                        .focused($focused)
                        .submitLabel(.done)
                        .accessibilityLabel(Text("Homework"))
                        .accessibilityIdentifier("homework.title")
                        .padding(.vertical, Space.x2)
                        .owlLunaField(focused: focused) { focused = true }
                    HomeworkCourseRow(course: $item.courseID)
                    HomeworkDueRow(due: $item.due)
                    page
                    if !draft.isNew {
                        Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete Homework", systemImage: "trash") }
                            .buttonStyle(.owlLuna(.secondary))
                            .accessibilityIdentifier("homework.delete")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.x5)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.surface)
            .navigationTitle(draft.isNew ? Text("Add Homework") : Text("Edit Homework"))
            .navigationBarTitleDisplayMode(.inline)
            .barGround(.surface)
            .toolbar {
                CancelToolbarItem { dismiss() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .buttonStyle(.owlLuna(.primary, inBar: true))
                        .disabled(title.isEmpty)
                        .accessibilityIdentifier("homework.save")
                }
                .boardBackground()
            }
        }
        .notice("Delete this homework?", isPresented: $confirmingDelete, message: Text("The page it is done on stays as it is.")) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                store.deleteHomework(item.id)
                dismiss()
            }
        }
        .sheet(isPresented: $choosingPage) { picker }
        .onAppear { if draft.isNew { focused = true } }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
    }

    private func save() {
        guard !title.isEmpty else { return }
        item.title = title
        // It may have been checked in another window meanwhile.
        if let check = store.check(of: item.id) { item.check = check }
        store.putHomework(item)
        dismiss()
    }

    // MARK: Its page

    private var page: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Text("Done On").metaStyle(.footnote).accessibilityAddTraits(.isHeader)
            if let record = store.notebook(of: item) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.title.orUntitled).font(.body.weight(.medium)).foregroundStyle(Color.ink)
                    Text(item.pageID == nil ? String(localized: "Opens where you left it") : String(localized: "Opens at the page you chose"))
                        .font(.footnote)
                        .foregroundStyle(Color.textSecondary)
                }
                .accessibilityElement(children: .combine)
                FlowLayout(spacing: Space.x2) {
                    Button("Change…") { choosingPage = true }
                    Button("Remove") {
                        item.notebookID = nil
                        item.pageID = nil
                    }
                }
                .buttonStyle(.owlLuna(.secondary, compact: true))
            } else {
                Button { choosingPage = true } label: { Label("Choose a Page…", systemImage: "book") }
                    .buttonStyle(.owlLuna(.secondary, compact: true))
                    .accessibilityIdentifier("homework.page")
            }
        }
    }

    private var picker: some View {
        NavigationStack {
            LinkNotebookPicker(current: nil, choose: take)
                .background(Color.desk)
                .navigationTitle(Text("Choose a Page"))
                .navigationBarTitleDisplayMode(.inline)
                .barGround(.desk)
                .toolbar { CancelToolbarItem { choosingPage = false } }
        }
        .presentationCornerRadius(Radius.sheet)
        .appModels()
    }

    /// Homework with no course yet takes the notebook's.
    private func take(_ link: PageLink) {
        if case .notebook(let id, let page, _) = link.destination {
            item.notebookID = id
            item.pageID = page
            if item.courseID == nil { item.courseID = store.record(id)?.folder?.id }
        }
        choosingPage = false
    }
}

/// The course or unit homework is for, chosen by its path.
private struct HomeworkCourseRow: View {
    @Binding var course: UUID?
    @Query(sort: \FolderRecord.sortIndex) private var folders: [FolderRecord]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let tree = FolderTree(folders: folders), chosen = folders.first { $0.id == course }
        let name = chosen.map { tree.path(of: $0.id) } ?? String(localized: "No Course")
        VStack(alignment: .leading, spacing: Space.x1) {
            // The menu says it too.
            Text("Course").metaStyle(.footnote).accessibilityHidden(true)
            OwlLunaMenu(Text("Course")) {
                OwlLunaPicker(selection: $course) {
                    Label("No Course", systemImage: "tray").tag(UUID?.none)
                    ForEach(tree.ordered.compactMap { id in folders.first { $0.id == id } }) { folder in
                        Label { Text(tree.path(of: folder.id)) } icon: { SpineChip(cloth: folder.cloth, width: 12) }.tag(UUID?.some(folder.id))
                    }
                }
            } label: {
                ChoiceChip {
                    HStack(spacing: Space.x2) {
                        if let chosen { SpineChip(cloth: chosen.cloth) }
                        Text(name).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1).truncationMode(.head)
                    }
                }
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel(Text("Course"))
            .accessibilityValue(Text(name))
            .accessibilityIdentifier("homework.course")
        }
    }
}

/// The day homework is due: the days most is set for, or any other from the calendar.
private struct HomeworkDueRow: View {
    @Binding var due: String?
    @State private var picksDay: Bool
    private let days = HomeworkDays(today: DailyJournal.dayKey(for: .now))

    init(due: Binding<String?>) {
        _due = due
        let known = [days.today, days.tomorrow, days.nextWeek]
        _picksDay = State(initialValue: due.wrappedValue.map { !known.contains($0) } ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack(spacing: Space.x2) {
                Text("Due").accessibilityAddTraits(.isHeader)
                if let day = due.flatMap(DailyJournal.spokenDay) { Text(day) }
            }
            .metaStyle(.footnote)
            FlowLayout(spacing: Space.x2) {
                chip("No Date", day: nil)
                chip("Today", day: days.today)
                chip("Tomorrow", day: days.tomorrow)
                chip("Next Week", day: days.nextWeek)
                choice("Other Day", isChosen: picksDay) {
                    due = due ?? days.tomorrow
                    picksDay = true
                }
                .accessibilityIdentifier("homework.due.other")
            }
            // The one calendar the system draws for us, in our colours.
            if picksDay {
                DatePicker("Due", selection: date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .tint(Color.accentColor)
                    .frame(maxWidth: 360)
            }
        }
    }

    private var date: Binding<Date> {
        Binding(get: { due.flatMap { DailyJournal.date(fromKey: $0) } ?? .now }, set: { due = DailyJournal.dayKey(for: $0) })
    }

    private func chip(_ name: LocalizedStringKey, day: String?) -> some View {
        choice(name, isChosen: !picksDay && due == day) {
            due = day
            picksDay = false
        }
    }

    private func choice(_ name: LocalizedStringKey, isChosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.x1) {
                Text(name)
                if isChosen { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
            }
        }
        .buttonStyle(.owlLuna(isChosen ? .primary : .secondary, compact: true))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
