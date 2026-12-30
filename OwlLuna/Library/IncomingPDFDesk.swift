import SwiftUI
import SwiftData

/// PDFs waiting to be told where they go, chosen in the library or from another app, and those coming in once they are.
@MainActor
@Observable
final class IncomingPDFDesk {
    /// Where the pages went, for the slip.
    struct Added: Identifiable {
        let id = UUID()
        /// The notebook the slip opens; nil when several came in, or none.
        let notebook: UUID?
        let message: String
        let firstPage: UUID?
        var symbol = "doc.richtext"
        /// Stays until it is closed, for news that mustn't be missed.
        var stays = false
        /// What didn't go as asked, under the message.
        var detail: String?
    }

    /// Nil while there is no key for OpenAI.
    @ObservationIgnored var client: @MainActor () -> SolveClient? = { SolveKey.shared.value.map { SolveClient(key: $0) } }

    /// The PDFs the sheet asks about, in the order they came.
    private(set) var asking: [URL] = []
    /// Their file names, kept while the sheet closes.
    private(set) var names: [String] = []
    /// The folder that was on show when they came, which the sheet starts with.
    private(set) var shelf: UUID?
    private(set) var showsSheet = false
    /// From when the sheet is asked for until it is out of the way, so nothing else tries to show itself meanwhile.
    private(set) var isSheetUp = false
    /// What was chosen in the sheet, carried out once that has gone: a locked PDF asks for its password at once.
    @ObservationIgnored private var answer: (() -> Void)?
    /// Stands in for the sheet saying that it has gone.
    @ObservationIgnored private var patience: Task<Void, Never>?
    private(set) var run: PDFImportRun?
    /// Files of notebooks coming in, apart from any PDF going into a notebook.
    private(set) var notebookRun: PDFImportRun?
    @ObservationIgnored private var notebookTally = Tally()
    var added: Added?

    /// Opens a notebook at a page, or goes to the page if the notebook is on show.
    @ObservationIgnored var open: (UUID, UUID?) -> Void = { _, _ in }
    @ObservationIgnored var isOnShow: (UUID) -> Bool = { _ in false }

    /// Whether the sheet waits for the screen in front to be free. Not while the last PDFs are still coming in, or have news to tell.
    var waits: Bool { !asking.isEmpty && !isSheetUp && run == nil }

    /// PDFs chosen, shared in, opened from Files or dropped on the icon. More that come while the sheet is up join those in it.
    func receive(_ urls: [URL], on shelf: UUID?) {
        guard !urls.isEmpty else { return }
        if asking.isEmpty { names = [] }
        if asking.isEmpty || !isSheetUp { self.shelf = shelf }
        asking += urls
        names += urls.map(\.lastPathComponent)
    }

    func ask() {
        guard !asking.isEmpty, !isSheetUp else { return }
        showsSheet = true
        isSheetUp = true
    }

    /// The sheet has gone from the screen, and what was chosen in it is done.
    func sheetGone() {
        guard isSheetUp, !showsSheet else { return }
        patience?.cancel()
        isSheetUp = false
        defer { answer = nil }
        answer?()
    }

    /// Lowers the sheet if it is up, then does `work`. A screen that goes with the sheet never says that the sheet has gone, so that isn't waited for long.
    private func lower(then work: (() -> Void)? = nil) {
        guard isSheetUp else {
            work?()
            return
        }
        answer = work
        showsSheet = false
        patience?.cancel()
        patience = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { sheetGone() }
        }
    }

    /// A file that was sent but isn't there: said the way one is that couldn't be read.
    func miss(_ url: URL, _ error: any Error) {
        openRun().add([url]) { _, _, _ in throw error }
    }

    /// The run under way, or one whose news hasn't been read yet, which then tells of both; otherwise a new one.
    private func openRun() -> PDFImportRun {
        let run = run.flatMap { $0.isFinished && !$0.hasNews ? nil : $0 } ?? PDFImportRun()
        self.run = run
        return run
    }

    /// Makes a notebook of each waiting PDF in a folder, named after its file, or `title` when there is only one. With `spaced` their questions are
    /// moved apart for the answers.
    func makeNotebooks(on shelf: UUID?, title: String, spaced: Bool = false, store: LibraryStore) {
        let urls = take()
        guard !urls.isEmpty else { return }
        let given = title.trimmingCharacters(in: .whitespacesAndNewlines), own = urls.count > 1 || given.isEmpty ? nil : given
        lower { [self] in
            let run = openRun(), tally = Tally()
            run.add(urls) { url, password, progress in
                defer { IncomingPDFs.discard(url) }
                tally.notebooks.append(try await store.importPDF(from: url, folder: store.folder(shelf), title: own, password: password, progress: progress,
                                                                 spread: spaced ? self.spread(tally) : nil))
            }
            Task {
                await run.finish()
                made(tally.notebooks, trouble: tally.news, store: store)
            }
        }
    }

    /// Adds every waiting PDF's pages after the notebook's last page, in the order they came.
    func add(to id: UUID, title: String, spaced: Bool = false, store: LibraryStore) {
        let urls = take()
        guard !urls.isEmpty else { return }
        lower { [self] in
            let run = openRun(), tally = Tally()
            run.add(urls) { url, password, progress in
                defer { IncomingPDFs.discard(url) }
                tally.pages += try await store.addPDF(from: url, to: id, password: password, progress: progress, spread: spaced ? self.spread(tally) : nil)
            }
            Task {
                await run.finish()
                added(tally.pages, to: id, title: store.record(id)?.title ?? title, trouble: tally.news)
            }
        }
    }

    /// Room for answers. Whatever goes wrong is told on the slip, and the pages come in as they are.
    private func spread(_ tally: Tally) -> PDFImport.Spread {
        { [client] pages, assets, progress in
            guard let client = client() else {
                tally.trouble = String(localized: "There is no room for answers in it yet, as there is no OpenAI key. Add one in Settings › Solve, then choose Space to Answer in the notebook's title menu.")
                return pages
            }
            let found = await PageSpacer().run(pages, assets: assets, client: client, progress: progress)
            tally.wentThrough = true
            if !found.pieces.isEmpty { tally.madeRoom = true }
            if !found.uncut.isEmpty { tally.hasUncut = true }
            if let error = found.error {
                tally.trouble = String(localized: "Some pages have no room for answers yet. \(error.message)")
            } else if !found.missed.isEmpty {
                tally.trouble = String(localized: "Some pages have no room for answers, as OpenAI made nothing of them. Space to Answer in the notebook's title menu can try them again.")
            }
            return found.pages(for: pages)
        }
    }

    /// The sheet was closed without an answer: nothing comes in and the copies made for the app go.
    func sheetClosed() {
        guard showsSheet else { return }
        for url in take() { IncomingPDFs.discard(url) }
        lower()
    }

    func endRun(_ ended: PDFImportRun) {
        if run === ended { run = nil }
        if notebookRun === ended { notebookRun = nil }
    }

    /// Files of notebooks, chosen in the library or opened from another app: each comes in whole on `shelf`, and the
    /// slip says what came of them. A copy made for the app goes once it is in.
    func bringIn(_ files: [URL], shelf: UUID?, store: LibraryStore) {
        guard !files.isEmpty else { return }
        // Files that come while others are still coming in join them, and one slip tells of them all.
        let going = notebookRun.flatMap { $0.isFinished ? nil : $0 }
        // One whose news hasn't been read yet tells of these too.
        let run = notebookRun.flatMap { $0.isFinished && !$0.hasNews ? nil : $0 } ?? PDFImportRun(noun: .files)
        if going == nil { notebookTally = Tally() }
        let tally = notebookTally
        notebookRun = run
        run.add(files) { url, _, progress in
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                IncomingPDFs.discard(url)
            }
            // Unpacking is the first half, adding to the library the second.
            let summary = try await store.importNotebooks(from: url, shelf: shelf) { step in
                guard step.total > 0 else { return }
                let part = Double(step.done) / Double(step.total) / 2
                progress(step.step == .adding ? 0.5 + part : part)
            }
            tally.summary.add(summary)
            tally.files += 1
        }
        guard going == nil else { return }
        Task {
            await run.finish()
            guard tally.files > 0 else { return }
            let summary = tally.summary
            await AppModel.shared.flashcards.load()
            let only = summary.arrived.count == 1 ? summary.arrived[0] : nil
            let message = summary.importMessage(title: only.flatMap { store.record($0)?.title.orUntitled })
            AccessibilityNotification.Announcement(message).post()
            added = Added(notebook: only, message: message, firstPage: nil, symbol: "book.closed", stays: summary.unreadable > 0)
        }
    }

    private func take() -> [URL] {
        defer { asking = [] }
        return asking
    }

    private func made(_ notebooks: [UUID], trouble: String?, store: LibraryStore) {
        guard let first = notebooks.first, let record = store.record(first) else { return }
        let title = record.title.orUntitled, only = notebooks.count == 1
        let message = switch (only, record.folder?.name) {
        case (true, let course?): String(localized: "“\(title)” is in \(course)")
        case (true, nil): String(localized: "“\(title)” is in the library")
        case (false, let course?): String(localized: "Imported \(notebooks.count) PDFs into \(course)")
        case (false, nil): String(localized: "Imported \(notebooks.count) PDFs")
        }
        announce(message, trouble)
        added = Added(notebook: only ? first : nil, message: message, firstPage: nil, stays: trouble != nil, detail: trouble)
    }

    private func added(_ pages: [UUID], to id: UUID, title: String, trouble: String?) {
        guard !pages.isEmpty else { return }
        let message = String(localized: "Added \(pages.count) pages to “\(title.orUntitled)”")
        announce(message, trouble)
        let isShown = isOnShow(id)
        if isShown { open(id, pages.first) }
        if !isShown || trouble != nil {
            added = Added(notebook: isShown ? nil : id, message: message, firstPage: pages.first, stays: trouble != nil, detail: trouble)
        }
    }

    private func announce(_ message: String, _ trouble: String?) {
        AccessibilityNotification.Announcement([message, trouble].compactMap { $0 }.joined(separator: "\n")).post()
    }

    @MainActor
    private final class Tally {
        var pages: [UUID] = []
        var notebooks: [UUID] = []
        var summary = LibraryBackup.Summary()
        var files = 0
        /// What went wrong with making room for answers.
        var trouble: String?
        /// Whether a PDF was gone through, whether any page was given room, and whether any had nowhere to be cut.
        var wentThrough = false, madeRoom = false, hasUncut = false

        /// What the slip says of the room for answers, once all the PDFs are in.
        var news: String? {
            if let trouble { return trouble }
            guard wentThrough, !madeRoom else { return nil }
            return hasUncut ? String(localized: "There is no room for answers, as some pages have no blank line across them to move them apart at. The pages are as they were.")
                : String(localized: "No question needs more room than it has, so the pages are as they were.")
        }
    }

    // MARK: What is offered

    static func offer(_ records: [NotebookRecord], store: LibraryStore) -> IncomingPDFOffer {
        IncomingPDFOffer(records.map { IncomingPDFOffer.Notebook($0, takesPages: store.takesPages($0)) })
    }
}

extension View {
    /// The sheet that asks where PDFs go, and those coming in, over this screen while it is in front; what is said of them stands beside `leading`.
    func incomingPDFs(_ desk: IncomingPDFDesk, active: Bool, leading: CGFloat = 0, edge: VerticalEdge = .bottom) -> some View {
        modifier(IncomingPDFStage(desk: desk, active: active, leading: leading, edge: edge))
    }
}

private struct IncomingPDFStage: ViewModifier {
    let desk: IncomingPDFDesk
    let active: Bool
    let leading: CGFloat
    let edge: VerticalEdge
    @State private var front = FrontSpot()

    private static let barFoot: CGFloat = 56

    func body(content: Content) -> some View {
        content
            .background(FrontProbe(spot: front))
            .overlay(alignment: edge == .top ? .top : .bottom) {
                if active {
                    IncomingPDFNews(desk: desk, edge: edge)
                        .padding(.leading, leading)
                        .padding(.top, edge == .top ? Self.barFoot : 0)
                }
            }
            .background {
                // On a view of its own: two sheets on one view don't both open.
                Color.clear.sheet(isPresented: Binding(get: { active && desk.showsSheet }, set: { if !$0 { desk.sheetClosed() } }),
                                  onDismiss: desk.sheetGone) {
                    ImportPDFSheet(desk: desk)
                        .presentationCornerRadius(Radius.sheet)
                        .appModels()
                }
            }
            .task(id: active && desk.waits) { await askOnceInFront() }
    }

    /// Nothing else is put away for the sheet: a sheet or a card already up is finished with first.
    private func askOnceInFront() async {
        while active, desk.waits, !Task.isCancelled {
            if front.isFront { return desk.ask() }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

/// Whether the screen a view stands on is in front, with nothing presented over it.
@MainActor
private final class FrontSpot {
    weak var view: UIView?

    var isFront: Bool {
        guard let view, var top = view.window?.rootViewController else { return false }
        while let presented = top.presentedViewController {
            if presented.isBeingDismissed { return false }
            top = presented
        }
        return view.isDescendant(of: top.view)
    }
}

private struct FrontProbe: UIViewRepresentable {
    let spot: FrontSpot

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        spot.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { spot.view = view }
}

/// Over the screen in front: the pages going in, then the slip saying where they went.
private struct IncomingPDFNews: View {
    let desk: IncomingPDFDesk
    let edge: VerticalEdge
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            // A notice can't show itself while the sheet is up, so what these have to say waits for it.
            if !desk.isSheetUp {
                if let run = desk.run { PDFImportStatus(run: run, edge: edge) { desk.endRun(run) }.id(ObjectIdentifier(run)) }
                if let run = desk.notebookRun { PDFImportStatus(run: run, edge: edge) { desk.endRun(run) }.id(ObjectIdentifier(run)) }
            }
            ZStack {
                if let added = desk.added {
                    IncomingPDFSlip(added: added) {
                        desk.added = nil
                        if let notebook = added.notebook { desk.open(notebook, added.firstPage) }
                    } dismiss: {
                        desk.added = nil
                    }
                    .padding(edge == .bottom ? .bottom : .top, Space.x4)
                    .transition(reduceMotion ? .opacity : .move(edge: edge == .bottom ? .bottom : .top).combined(with: .opacity))
                }
            }
            .animation(Motion.adaptive(Motion.standard, reduceMotion: reduceMotion), value: desk.added?.id)
        }
        .task(id: desk.added?.id) {
            guard let added = desk.added, !added.stays, !voiceOver, !LaunchOptions.keepsUndoVisible else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { desk.added = nil }
        }
    }
}

/// The library's slip for pages added to a notebook, with Open in place of Undo.
private struct IncomingPDFSlip: View {
    let added: IncomingPDFDesk.Added
    let open: () -> Void
    let dismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.x2)) : AnyLayout(HStackLayout(spacing: Space.x3))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                Image(systemName: added.symbol)
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(added.message)
                        .font(.subheadline)
                        .foregroundStyle(Color.ink)
                    if let detail = added.detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(Color.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            HStack(spacing: Space.x1) {
                if added.notebook != nil {
                    Button("Open", action: open)
                        .buttonStyle(.owlLuna(.primary, compact: true))
                        .accessibilityIdentifier("incomingPDF.slip.open")
                }
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.textSecondary)
                .accessibilityLabel(Text("Dismiss"))
            }
        }
        .padding(.leading, Space.x4)
        .padding(.trailing, Space.x1)
        .padding(.vertical, stacked ? Space.x3 : Space.x1)
        .frame(maxWidth: 520)
        .board(in: RoundedRectangle.bar)
        .padding(.horizontal, Space.x4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("incomingPDF.slip")
    }
}
