import SwiftUI

/// Moves the questions on a notebook's PDF pages apart, to leave room for the answers: which pages, and how far it has got.
struct SpaceToAnswerSheet: View {
    let session: EditorSession
    @Environment(\.dismiss) private var dismiss
    @Environment(EditorWindow.self) private var window: EditorWindow?
    @State private var spacer = PageSpacer()
    /// The first and the last page, counted from 1.
    @State private var first: Int
    @State private var last: Int
    /// The PDF pages between them with nothing on them. Nil while they are being looked for.
    @State private var pages: [NotebookPage]?
    @State private var needsKey = false
    @State private var isBusy = false
    @State private var error: SolveError?
    @State private var news: String?
    @State private var round = 0

    private struct Look: Equatable {
        let range: Range<Int>
        let round: Int
    }

    init(session: EditorSession) {
        self.session = session
        let document = session.document, store = AppModel.shared.library, ids = document.pages.map(\.id)
        let homework = HomeworkPages.items(on: session.shownPage?.id, of: document.id, in: store.homework, pages: ids)
        let range = homework.count == 1 ? HomeworkPages.range(of: homework[0], among: store.homework, pages: ids) : 0..<ids.count
        _first = State(initialValue: range.lowerBound + 1)
        _last = State(initialValue: max(range.upperBound, range.lowerBound + 1))
    }

    private var document: NotebookDocument { session.document }
    private var range: Range<Int> { (first - 1)..<max(last, first) }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.surface)
                .navigationTitle("Space to Answer")
                .navigationBarTitleDisplayMode(.inline)
                .barGround(.surface)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(isBusy ? "Stop" : "Done") { if isBusy { spacer.cancel() } else { dismiss() } }
                            .buttonStyle(.owlLuna(.secondary, inBar: true))
                            .accessibilityIdentifier("space.close")
                    }
                    .boardBackground()
                }
        }
        .interactiveDismissDisabled(isBusy)
        .task(id: Look(range: range, round: round)) {
            pages = nil
            let found = await document.untouchedPDFPages(range)
            if !Task.isCancelled { pages = found }
        }
        .onDisappear { spacer.cancel() }
        // Closing waits for the pages under way, so no more are asked about.
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { note in
            guard let scene = note.object as? UIScene, scene.session.persistentIdentifier == window?.scene else { return }
            spacer.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .owlLunaCloseEditor)) { note in
            if (note.object as? UUID) == document.id { spacer.cancel() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if needsKey {
            SolveKeyNeeded(why: "This uses your own OpenAI account, and each page costs a little. The PDF pages you haven't written on are sent to OpenAI as pictures, with some of the printed text of the pages next to them.") { begin() }
        } else if isBusy {
            working
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x5) {
                    if let error {
                        Text(error.message).foregroundStyle(Color.tomato).fixedSize(horizontal: false, vertical: true)
                        if error == .wrongKey { SolveKeyField { begin() } }
                    }
                    if let news { Text(news).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true) }
                    Text("The questions move apart, over more pages where it takes them, to leave room to write under each. Nothing else on the pages changes, and one Undo puts them back.")
                        .foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                    setup
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.x4)
            }
        }
    }

    private var working: some View {
        VStack(spacing: Space.x3) {
            Group {
                if spacer.done == 0 {
                    ProgressView { Text("Making room for answers…").foregroundStyle(Color.ink) }
                } else {
                    ProgressView(value: Double(spacer.done), total: Double(max(spacer.total, 1))) { Text("Making room for answers…").foregroundStyle(Color.ink) }
                }
            }
            .frame(maxWidth: 360)
            Text("This can take a few minutes. Keep the app open: the pages that are done are kept if you stop.")
                .font(.footnote).foregroundStyle(Color.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.x6)
        .accessibilityIdentifier("space.working")
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Stepper(value: $first, in: 1...max(last, 1)) { Text("From page \(first)").foregroundStyle(Color.ink) }
                .accessibilityIdentifier("space.first")
            Stepper(value: $last, in: first...max(document.pages.count, first)) { Text("To page \(last)").foregroundStyle(Color.ink) }
                .accessibilityIdentifier("space.last")
            Group {
                if let pages {
                    if pages.isEmpty {
                        Text("There are no PDF pages here to make room on. Pages you have written on, and those that have their room already, are left as they are.")
                    } else {
                        Text("\(Text("These pages are sent to OpenAI as pictures, with some of the printed text of the pages next to them, and each costs a little. Pages you have written on are left as they are.")) \(Text("\(pages.count) pages"))")
                    }
                } else {
                    Text("Looking for pages…")
                }
            }
            .font(.footnote).foregroundStyle(Color.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            Button("Make Room") { begin() }
                .buttonStyle(.owlLuna(.primary))
                .disabled(pages?.isEmpty ?? true)
                .accessibilityIdentifier("space.start")
        }
        .padding(Space.x4)
        .plate(in: RoundedRectangle.plate, fill: .board)
    }

    private func begin() {
        guard let pages, !pages.isEmpty, !isBusy else { return }
        guard let key = SolveKey.shared.value else { return needsKey = true }
        needsKey = false
        error = nil
        news = nil
        isBusy = true
        let session = session, document = document, spacer = spacer
        // Closing waits for it, and a sync doesn't swap the notebook meanwhile: what was paid for would be lost.
        document.perform {
            let found = await spacer.run(pages, assets: document.package.assetsDirectory, client: SolveClient(key: key))
            // Something may have been put on a page meanwhile, or the page deleted.
            var pieces: [UUID: [NotebookPage]] = [:]
            for (id, pages) in found.pieces where await document.isUntouchedPDFPage(id) { pieces[id] = pages }
            let before = document.pages.count, isIn = session.makeSpace(pieces)
            last = min(last + max(document.pages.count - before, 0), max(document.pages.count, 1))
            isBusy = false
            round += 1
            error = found.error
            if !found.pieces.isEmpty, !isIn {
                news = String(localized: "The pages couldn't be changed, as the notebook was changed meanwhile. Try again.")
            } else if !found.missed.isEmpty {
                news = String(localized: "OpenAI made nothing of some pages, and they are as they were. You can try them again.")
            } else if found.error == nil {
                if isIn {
                    // More pages are announced by the editor.
                    if document.pages.count == before { AccessibilityNotification.Announcement(String(localized: "The questions have moved apart")).post() }
                    dismiss()
                } else if !found.isStopped {
                    news = found.uncut.isEmpty ? String(localized: "No question on these pages needs more room than it has.")
                        : String(localized: "Some of these pages have no blank line across them to move them apart at. No question on the others needs more room than it has.")
                }
            }
        }
    }
}
