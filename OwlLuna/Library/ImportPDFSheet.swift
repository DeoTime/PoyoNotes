import SwiftUI
import SwiftData

/// Where PDFs go, asked the same way however they came: a new notebook in a course, or after the last page of one there is.
struct ImportPDFSheet: View {
    private enum Place: Hashable { case newNotebook, notebook }

    let desk: IncomingPDFDesk
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var store
    @Query(filter: #Predicate<NotebookRecord> { $0.deletedAt == nil }) private var records: [NotebookRecord]
    @Query(sort: \FolderRecord.sortIndex) private var folders: [FolderRecord]
    @State private var place = Place.newNotebook
    @State private var title: String
    @State private var course: UUID?
    @State private var notebook: UUID?
    @State private var search = ""
    /// Room for answers. It isn't remembered, as each time costs something.
    @State private var spaced = false
    @State private var key = SolveKey.shared
    @State private var folderDesk = FolderDesk()
    @FocusState private var searching: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Grows with the rows' words, so a symbol stays inside it and every row's words start in one line.
    @ScaledMetric(relativeTo: .callout) private var iconColumn: CGFloat = 28

    init(desk: IncomingPDFDesk) {
        self.desk = desk
        _title = State(initialValue: desk.names.first.map { ($0 as NSString).deletingPathExtension } ?? "")
        _course = State(initialValue: desk.shelf)
    }

    var body: some View {
        let tree = FolderTree(folders: folders)
        let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let offered = IncomingPDFDesk.offer(records, store: store).all.compactMap { byID[$0] }
        let adds = place == .notebook && !offered.isEmpty
        let shown = adds ? matching(offered, tree: tree) : []
        let target = shown.first { $0.id == notebook }
        NavigationStack {
            Ledger {
                // Pinned, the largest words would leave no room for the rows.
                if dynamicTypeSize.isAccessibilitySize {
                    Section {
                        file
                        if !offered.isEmpty { choice }
                    }
                }
                space
                if adds { notebookRows(shown, tree: tree) } else { newNotebookRows(tree) }
            }
            .safeAreaInset(edge: .top, spacing: 0) { head(choosing: !offered.isEmpty, searching: adds) }
            .scrollDismissesKeyboard(.immediately)
            .background(Color.desk)
            .navigationTitle(desk.names.count > 1 ? Text("Import \(desk.names.count) PDFs") : Text("Import PDF"))
            .barGround(.desk)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                CancelToolbarItem { dismiss() }
                ToolbarItem(placement: .confirmationAction) {
                    Button(adds ? "Add" : "Import") {
                        if let target {
                            desk.add(to: target.id, title: target.title, spaced: spaced, store: store)
                        } else {
                            desk.makeNotebooks(on: chosenCourse?.id, title: title, spaced: spaced, store: store)
                        }
                    }
                    .buttonStyle(.owlLuna(.primary, inBar: true))
                    .disabled(adds && target == nil)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("importPDF.confirm")
                }
                .boardBackground()
            }
            .folderCards(folderDesk, folders: folders) { course = $0.id }
            .onAppear { if notebook == nil { notebook = offered.first { desk.isOnShow($0.id) }?.id } }
        }
    }

    /// The course chosen, unless it has been deleted since.
    private var chosenCourse: FolderRecord? { folders.first { $0.id == course } }

    /// The file and which of the two ways it goes, then the search, over the rows.
    @ViewBuilder
    private func head(choosing: Bool, searching adds: Bool) -> some View {
        let pins = !dynamicTypeSize.isAccessibilitySize
        if pins || adds {
            VStack(alignment: .leading, spacing: Space.x3) {
                if pins {
                    file
                    if choosing { choice }
                }
                if adds {
                    OwlLunaSearchField("Search", text: $search, capsTextSize: false, identifier: "importPDF.search", focus: $searching)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.x4)
            .padding(.vertical, Space.x2)
            .background(Color.desk)
        }
    }

    private var file: some View {
        Label {
            Text(desk.names.formatted(.list(type: .and)))
                .lineLimit(2)
                .truncationMode(.middle)
        } icon: {
            Image(systemName: "doc.richtext").foregroundStyle(Color.textSecondary)
        }
        .font(.subheadline)
        .foregroundStyle(Color.ink)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("importPDF.file")
    }

    private var choice: some View {
        OwlLunaSegmentedPicker("Where it goes", selection: $place, options: [.newNotebook, .notebook],
                               identifier: { $0 == .notebook ? "importPDF.existing" : "importPDF.new" }) {
            Text($0 == .notebook ? "Add to a Notebook" : "New Notebook")
        }
    }

    private var space: some View {
        Section {
            VStack(alignment: .leading, spacing: Space.x3) {
                Toggle(isOn: $spaced) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Space to Answer").font(.callout).foregroundStyle(Color.ink)
                        Text("Moves the questions apart to leave room to write under each. Nothing else on the pages changes. They are sent to OpenAI with your own key, and each page costs a little.")
                            .font(.footnote).foregroundStyle(Color.textSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.owlLuna)
                .accessibilityIdentifier("importPDF.space")
                // Without one the PDF still comes in, and the slip says what is missing.
                if spaced, key.value == nil { SolveKeyField() }
            }
        }
    }

    // MARK: A new notebook

    @ViewBuilder
    private func newNotebookRows(_ tree: FolderTree) -> some View {
        let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if desk.names.count == 1 {
            Section {
                TextField("Name", text: $title)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(Color.ink)
                    .tint(Color.accentColor)
                    .submitLabel(.done)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, Space.x3)
                    .ledgerFlush()
                    .accessibilityIdentifier("importPDF.name")
            } header: {
                Text("Name")
            }
        }
        Section {
            courseRow(nil, depth: 0, path: nil)
            ForEach(tree.rows()) { row in
                if let folder = byID[row.id] { courseRow(folder, depth: row.depth, path: tree.path(of: row.id)) }
            }
            Button { folderDesk.create() } label: {
                self.row(chosen: false) { Image(systemName: "plus") } text: { Text("New Course…") }
            }
            .accessibilityIdentifier("importPDF.newCourse")
        } header: {
            // The one chosen can be further down than what is on show.
            HStack(spacing: Space.x3) {
                Text("Course")
                if let chosenCourse {
                    Text(tree.path(of: chosenCourse.id))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        } footer: {
            if desk.names.count > 1 { Text("Each PDF becomes a notebook named after its file.") }
        }
    }

    private func courseRow(_ folder: FolderRecord?, depth: Int, path: String?) -> some View {
        let chosen = chosenCourse?.id == folder?.id
        return Button { course = folder?.id } label: {
            row(chosen: chosen) {
                if let folder { SpineChip(cloth: folder.cloth, width: 12) } else { Image(systemName: "tray") }
            } text: {
                if let folder { Text(folder.name) } else { Text("No Course") }
            }
            .padding(.leading, CGFloat(depth) * Space.x5)
        }
        .accessibilityLabel(path.map { Text($0) } ?? Text("No Course"))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("importPDF.course.\(folder?.name ?? "")")
    }

    // MARK: A notebook there is

    @ViewBuilder
    private func notebookRows(_ shown: [NotebookRecord], tree: FolderTree) -> some View {
        if shown.isEmpty {
            Text("No notebooks match “\(search)”.")
                .font(.callout)
                .foregroundStyle(Color.textSecondary)
        }
        ForEach(shown) { record in
            let chosen = record.id == notebook
            Button { notebook = record.id } label: {
                row(chosen: chosen, iconWidth: max(iconColumn, 40)) {
                    RecordCover(record: record, width: CoverWidth.row, showsShadow: false).accessibilityHidden(true)
                } text: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.title.orUntitled).lineLimit(2)
                        HStack(spacing: Space.x2) {
                            if let folder = record.folder { Text(tree.path(of: folder.id)).lineLimit(1).truncationMode(.head) }
                            Text(record.pageCountText).monospacedDigit().layoutPriority(1)
                        }
                        .font(.footnote)
                        .foregroundStyle(Color.textSecondary)
                    }
                }
            }
            .accessibilityHint(Text("Adds the pages after its last page."))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("importPDF.notebook.\(record.title)")
        }
    }

    /// Those whose title or course holds every word typed.
    private func matching(_ records: [NotebookRecord], tree: FolderTree) -> [NotebookRecord] {
        let query = SearchQuery(search)
        guard !query.isEmpty else { return records }
        return records.filter { record in
            query.matches("\(record.title) \(record.folder.map { tree.path(of: $0.id) } ?? "")")
        }
    }

    /// A small cover or a symbol in one column, the words beside it, and a tick on the one chosen.
    private func row<Icon: View, Words: View>(chosen: Bool, iconWidth: CGFloat? = nil, @ViewBuilder icon: () -> Icon,
                                              @ViewBuilder text: () -> Words) -> some View {
        HStack(spacing: Space.x3) {
            icon().frame(width: iconWidth ?? iconColumn)
            text().frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "checkmark")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .opacity(chosen ? 1 : 0)
                .accessibilityHidden(true)
        }
        .font(.callout)
        .foregroundStyle(Color.ink)
    }
}
