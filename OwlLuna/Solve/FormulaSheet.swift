import SwiftData
import SwiftUI

/// A formula kept for a course's formula sheet. It lives in the notebook it was pinned in, so it is synced, backed up and
/// deleted with that.
struct PinnedFormula: Identifiable, Hashable, Sendable {
    var id = UUID()
    var latex: String
    var name = ""
    var pinnedAt = Date.now
    /// Everything else a later build wrote about it.
    var raw: [String: JSONValue] = [:]

    init(latex: String) { self.latex = latex }

    init?(json: JSONValue) {
        guard let object = json.objectValue, let id = object["id"]?.uuidValue, let latex = object["latex"]?.stringValue, !latex.isEmpty else { return nil }
        self.id = id
        self.latex = latex
        name = object["name"]?.stringValue ?? ""
        pinnedAt = object["at"]?.dateValue ?? .distantPast
        raw = object
    }

    var json: JSONValue {
        var object = raw
        object["id"] = .string(id.uuidString)
        object["latex"] = .string(latex)
        object["name"] = name.isEmpty ? nil : .string(name)
        object["at"] = ManifestCodec.encodeDate(pinnedAt)
        return .object(object)
    }

    /// The same for two formulas that are only typed differently.
    var key: String { MathRun.key(latex) ?? latex }
}

extension NotebookManifest {
    /// Entries this version can't read stay in the manifest untouched, before the rest.
    var formulas: [PinnedFormula] {
        get { extra["formulas"]?.arrayValue?.compactMap(PinnedFormula.init(json:)) ?? [] }
        set {
            let unreadable = extra["formulas"]?.arrayValue?.filter { PinnedFormula(json: $0) == nil } ?? []
            let all = unreadable + newValue.map(\.json)
            extra["formulas"] = all.isEmpty ? nil : .array(all)
        }
    }
}

/// A formula on a course's sheet, and every notebook it is pinned in, the one whose pin is shown first.
struct CourseFormula: Identifiable, Hashable, Sendable {
    var notebooks: [UUID]
    var formula: PinnedFormula
    var id: UUID { formula.id }
}

extension LibraryStore {
    /// Formulas the notebook has already are left as they are.
    @discardableResult
    func pin(_ lines: [String], in notebook: UUID) -> Task<Void, Never> {
        let new = lines.map(SolveAnswer.clean).filter { !$0.isEmpty }.map(PinnedFormula.init(latex:))
        return changeFormulas(in: notebook) { formulas in
            var known = Set(formulas.map(\.key))
            formulas += new.filter { known.insert($0.key).inserted }
        }
    }

    /// Taken out of every notebook it is pinned in, or another's pin would show in its place.
    @discardableResult
    func unpin(_ formula: CourseFormula) -> Task<Void, Never> {
        let key = formula.formula.key
        return changeFormulas(in: formula.notebooks) { formulas in formulas.removeAll { $0.key == key } }
    }

    @discardableResult
    func rename(_ formula: CourseFormula, to name: String) -> Task<Void, Never> {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines), key = formula.formula.key
        return changeFormulas(in: formula.notebooks) { formulas in
            for index in formulas.indices where formulas[index].key == key { formulas[index].name = name }
        }
    }

    /// Done when every notebook is written, so that the sheet isn't read again before.
    private func changeFormulas(in notebooks: [UUID], _ change: @escaping @Sendable (inout [PinnedFormula]) -> Void) -> Task<Void, Never> {
        let writes = notebooks.map { changeFormulas(in: $0, change) }
        return Task { for write in writes { await write.value } }
    }

    /// The date goes up with it, so that a sync takes the change to the other devices.
    private func changeFormulas(in notebook: UUID, _ change: @escaping @Sendable (inout [PinnedFormula]) -> Void) -> Task<Void, Never> {
        let now = Date.now
        return update(notebook) { manifest in
            var formulas = manifest.formulas
            change(&formulas)
            guard formulas != manifest.formulas else { return }
            manifest.formulas = formulas
            manifest.modifiedAt = max(manifest.modifiedAt, now)
        }
    }

    /// The course a notebook is in, by its folder: a folder at the top. nil for a notebook in none.
    fileprivate func course(of document: NotebookDocument) -> (id: UUID, name: String)? {
        let tree = folderTree()
        return tree.course(of: document.manifest.library.folderID).map { (id: $0, name: tree.name(of: $0)) }
    }

    /// Every formula pinned in the notebooks of this one's course, its own first and then the newest, each once and under
    /// the first name it has. A notebook in no folder has only its own. The trash and notebooks still locked are left out.
    func formulas(around document: NotebookDocument) async -> [CourseFormula] {
        var found = document.manifest.formulas.sorted { $0.pinnedAt > $1.pinnedAt }.map { CourseFormula(notebooks: [document.id], formula: $0) }
        if let course = course(of: document) {
            let folders = folderTree().subtree(course.id), open = document.id
            let records = (try? context.fetch(FetchDescriptor<NotebookRecord>(predicate: #Predicate { $0.deletedAt == nil }))) ?? []
            let ids = records.filter { record in
                record.id != open && record.folder.map { folders.contains($0.id) } == true && (!record.isLocked || NotebookLock.shared.isUnlocked(record.id))
            }.map(\.id)
            var others: [CourseFormula] = []
            for id in ids {
                // One that is open may hold a pin that isn't on disk yet.
                var formulas = DocumentRegistry.shared.document(for: id)?.manifest.formulas
                if formulas == nil { formulas = try? await NotebookPackage(root: root, id: id).readManifest().manifest.formulas }
                others += (formulas ?? []).map { CourseFormula(notebooks: [id], formula: $0) }
            }
            found += others.sorted { $0.formula.pinnedAt > $1.formula.pinnedAt }
        }
        var sheet: [CourseFormula] = [], places: [String: Int] = [:]
        for pin in found {
            guard let place = places[pin.formula.key] else {
                places[pin.formula.key] = sheet.count
                sheet.append(pin)
                continue
            }
            let known = sheet[place].notebooks
            sheet[place].notebooks += pin.notebooks.filter { !known.contains($0) }
            if sheet[place].formula.name.isEmpty { sheet[place].formula.name = pin.formula.name }
        }
        return sheet
    }
}

/// The formulas pinned in a course's notebooks. A tap puts one on the page.
struct FormulaSheet: View {
    let session: EditorSession
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var formulas: [CourseFormula]?
    @State private var naming: CourseFormula?
    @State private var isNaming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Group {
                if let formulas {
                    if formulas.isEmpty { empty } else { list(formulas) }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surface)
            .navigationTitle("Formula Sheet")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.owlLuna(.secondary, inBar: true))
                        .accessibilityIdentifier("formulas.done")
                }
                .boardBackground()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
        .task { await load() }
        .notice("Name Formula", isPresented: $isNaming, message: Text("Leave it empty to show only the formula.")) {
            TextField("Name", text: $name)
        } actions: {
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let naming { change { store.rename(naming, to: name) } }
            }
        }
    }

    private var empty: some View {
        ScrollView {
            EmptyPlate("No Formulas Yet", systemImage: "function",
                       message: Text("Select a formula on the page and tap Pin, or pin an answer from Solve. Formulas pinned in any notebook of a course are on its sheet."))
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func list(_ formulas: [CourseFormula]) -> some View {
        Ledger {
            Section {
                ForEach(formulas) { formula in
                    FormulaRow(formula: formula.formula, canAdd: !session.document.isReadOnly) { add(formula.formula) }
                        .ledgerSwipe {
                            Button { rename(formula) } label: { Label("Rename", systemImage: "pencil") }
                            Button(role: .destructive) { change { store.unpin(formula) } } label: { Label("Remove", systemImage: "trash") }
                        }
                        .heldMenu(Text("Formula")) {
                            Button { UIPasteboard.general.string = formula.formula.latex } label: { Label("Copy LaTeX", systemImage: "doc.on.doc") }
                            Button { rename(formula) } label: { Label("Rename", systemImage: "pencil") }
                            Button(role: .destructive) { change { store.unpin(formula) } } label: { Label("Remove", systemImage: "trash") }
                        }
                }
            } header: {
                if let course = store.course(of: session.document) { Text(verbatim: course.name) } else { Text("This Notebook") }
            } footer: {
                Text(session.document.isReadOnly ? "This notebook can only be read, so formulas can't be added to it." : "Tap a formula to put it on the page.")
            }
        }
        .accessibilityIdentifier("formulas.list")
    }

    private func rename(_ formula: CourseFormula) {
        name = formula.formula.name
        naming = formula
        isNaming = true
    }

    private func change(_ make: () -> Task<Void, Never>) {
        let made = make()
        Task {
            await made.value
            await load()
        }
    }

    private func load() async { formulas = await store.formulas(around: session.document) }

    private func add(_ formula: PinnedFormula) {
        guard let page = session.shownPage else { return }
        var box = TextBox(string: TextBox.formulas([formula.latex]))
        box.fontSize = 20
        let room = max(page.sheetSize.width * 0.8, 60), width = min(max(box.naturalWidth(limit: room), PageItem.minimumWidth), room)
        session.addItem(.text(box), size: CGSize(width: width, height: box.height(width: width)), actionName: String(localized: "Add Formula"))
        dismiss()
        AccessibilityNotification.Announcement(String(localized: "Formula added to the page")).post()
    }
}

private struct FormulaRow: View {
    let formula: PinnedFormula
    let canAdd: Bool
    let add: () -> Void

    var body: some View {
        Button(action: add) {
            VStack(alignment: .leading, spacing: Space.x1) {
                if !formula.name.isEmpty { Text(verbatim: formula.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink) }
                // It would take the row's taps for scrolling.
                SolveFormula(latex: formula.latex, size: 20).allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(!canAdd)
        .accessibilityLabel(Text(verbatim: [formula.name, MathFormula.spoken(formula.latex) ?? formula.latex].filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityIdentifier("formulas.row")
    }
}
