import XCTest
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
@testable import OwlLuna

/// PDFs shared from Files, dropped on the shelf or dropped on the app's icon come in through the same import, and the
/// copies made for the app go once they are in.
@MainActor
final class IncomingPDFTests: XCTestCase {
    /// Every one of them, as a store goes on reading what came in after a test has made the next.
    private var containers: [ModelContainer] = []

    private func makeStore() throws -> LibraryStore {
        let schema = LibraryIndex.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        containers.append(container)
        return LibraryStore(root: temporaryRoot(self), context: container.mainContext)
    }

    private func pdf(_ name: String, pages: Int, in folder: URL? = nil) throws -> URL {
        let folder = folder ?? temporaryRoot(self).url
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(name).pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: PageSize.letter.points)).writePDF(to: url) { context in
            for _ in 0..<pages { context.beginPage() }
        }
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    func testAFilePDFIsOneToImportAndALinkIsNot() throws {
        XCTAssertTrue(IncomingPDFs.isPDF(try pdf("Lecture", pages: 1)))
        XCTAssertFalse(IncomingPDFs.isPDF(URL(string: "owlluna://today")!))
        XCTAssertFalse(IncomingPDFs.isPDF(temporaryRoot(self).url.appending(path: "notes.txt")))
        XCTAssertTrue(IncomingPDFs.isPDF(temporaryRoot(self).url.appending(path: "Scan.PDF")))
    }

    func testAPDFThatComesBeforeItsCourseGoesInWhenTheCourseDoes() async throws {
        let store = try makeStore(), course = UUID()
        let id = try await store.importPDF(from: try pdf("Worksheet", pages: 1), folder: nil, folderID: course)
        XCTAssertNil(try store.context.fetch(FetchDescriptor<NotebookRecord>()).first?.folder)
        var file = FolderFile.read(store.root)
        file.folders.append(FolderEntry(id: course, name: "Physics", clothRaw: "moss", createdAt: .now, sortIndex: 0))
        try file.write(store.root)
        await LibraryIndex.refresh(root: store.root, context: store.context)
        let notebook = try XCTUnwrap(store.context.fetch(FetchDescriptor<NotebookRecord>()).first { $0.id == id })
        XCTAssertEqual(notebook.folder?.id, course)
    }

    /// A sheet of two questions with next to no room between them.
    private func questions() throws -> URL {
        let url = try pdf("Worksheet", pages: 1)
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: PageSize.letter.points)).writePDF(to: url) { context in
            context.beginPage()
            for (index, y) in [100, 130].enumerated() {
                ("\(index + 1). Solve this" as NSString).draw(at: CGPoint(x: 72, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
            }
        }
        return url
    }

    private func client(status: Int, _ places: String = "[]") -> SolveClient {
        SolveClient(key: "sk-test-0000000000000000") { request in
            let content = [["type": "output_text", "text": "{\"columns\":false,\"places\":\(places)}"]]
            let reply: [String: Any] = ["status": "completed", "output": [["type": "message", "content": content] as [String: Any]]]
            return (try JSONSerialization.data(withJSONObject: reply), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testAPDFComesInAsItIsWhenRoomForAnswersCantBeMadeAndTheSlipSaysSo() async throws {
        for answering in [nil, client(status: 502)] {
            let store = try makeStore(), desk = IncomingPDFDesk()
            desk.client = { answering }
            desk.receive([try questions()], on: nil)
            desk.ask()
            desk.makeNotebooks(on: nil, title: "", spaced: true, store: store)
            desk.sheetGone()
            await waitUntil { desk.added != nil }
            let added = try XCTUnwrap(desk.added)
            XCTAssertEqual(store.record(try XCTUnwrap(added.notebook))?.pageCount, 1)
            XCTAssertNotNil(added.detail)
            XCTAssertTrue(added.stays)
            XCTAssertEqual(desk.run?.hasNews, false, "the PDF itself did come in")
        }
    }

    func testRoomForAnswersIsMadeOnlyWhenAskedFor() async throws {
        let store = try makeStore(), desk = IncomingPDFDesk(), answering = client(status: 200, #"[{"line":2,"rows":28}]"#)
        for spaced in [false, true] {
            desk.client = { spaced ? answering : nil }
            desk.added = nil
            desk.receive([try questions()], on: nil)
            desk.ask()
            desk.makeNotebooks(on: nil, title: "", spaced: spaced, store: store)
            desk.sheetGone()
            await waitUntil { desk.added != nil }
            XCTAssertNil(desk.added?.detail)
            let id = try XCTUnwrap(desk.added?.notebook), manifest = try await NotebookPackage(root: store.root, id: id).readManifest().manifest
            XCTAssertEqual(manifest.pages.contains { !$0.pdfSlices.isEmpty }, spaced)
        }
    }

    /// Gives one after the other.
    private final class Turns {
        private var clients: [SolveClient]
        init(_ clients: [SolveClient]) { self.clients = clients }
        func next() -> SolveClient? { clients.isEmpty ? nil : clients.removeFirst() }
    }

    func testTheSlipSaysThereWasNothingToDoOnlyWhenThatHoldsForAllOfThem() async throws {
        let answers = ["[]", #"[{"line":2,"rows":28}]"#]
        for (places, isQuiet) in [([answers[0], answers[0]], false), ([answers[1], answers[0]], true), ([answers[0], answers[1]], true)] {
            let store = try makeStore(), desk = IncomingPDFDesk()
            let turns = Turns(places.map { client(status: 200, $0) })
            desk.client = { turns.next() }
            desk.receive([try questions(), try questions()], on: nil)
            desk.ask()
            desk.makeNotebooks(on: nil, title: "", spaced: true, store: store)
            desk.sheetGone()
            await waitUntil { desk.added != nil }
            XCTAssertEqual(try XCTUnwrap(desk.added).detail == nil, isQuiet)
        }
    }

    func testTheSystemsInboxCopyGoesAfterImportAndAChosenFileStays() async throws {
        let store = try makeStore()
        let root = temporaryRoot(self).url
        let inboxes = [root.appending(path: "Inbox", directoryHint: .isDirectory), root.appending(path: "tmp/com.owais.OwlLuna-Inbox", directoryHint: .isDirectory)]
        let holding = root.appending(path: "Incoming", directoryHint: .isDirectory)
        let shared = try pdf("Shared", pages: 2, in: inboxes[0]), opened = try pdf("Opened", pages: 1, in: inboxes[1])
        let chosen = try pdf("Chosen", pages: 1)

        let run = PDFImportRun()
        run.add([shared, opened, chosen]) { url, password, progress in
            defer { IncomingPDFs.discard(url, inboxes: inboxes, holding: holding) }
            try await store.importPDF(from: url, folder: nil, password: password, progress: progress)
        }
        await run.finish()

        XCTAssertTrue(run.missed.isEmpty)
        XCTAssertEqual(try store.context.fetchCount(FetchDescriptor<NotebookRecord>()), 3)
        XCTAssertFalse(exists(shared), "the copy the system made is the app's to remove")
        XCTAssertFalse(exists(opened))
        XCTAssertTrue(exists(inboxes[1]), "the system's own folder is left to it")
        XCTAssertTrue(exists(chosen), "a file the user chose is never touched")
    }

    /// A folder like the app's own, with the inbox the system leaves files in.
    private func makeHome() -> (home: URL, inbox: URL) {
        let home = temporaryRoot(self).url
        return (home, home.appending(path: "tmp/dev.test-Inbox", directoryHint: .isDirectory))
    }

    func testASharedFileIsTakenAtOnceAndSurvivesTheInboxBeingEmptied() async throws {
        let (home, inbox) = makeHome()
        let shared = try pdf("Worksheet", pages: 2, in: inbox)
        let taken = try XCTUnwrap(IncomingPDFs.take(shared, home: home))
        XCTAssertEqual(taken.lastPathComponent, "Worksheet.pdf")
        XCTAssertFalse(exists(shared), "the system's copy is moved")
        XCTAssertNil(IncomingPDFs.take(shared, home: home), "and can't be taken twice")
        try FileManager.default.removeItem(at: inbox)
        let store = try makeStore()
        try await store.importPDF(from: taken, folder: nil)
        XCTAssertEqual(try store.context.fetchCount(FetchDescriptor<NotebookRecord>()), 1)
        IncomingPDFs.discard(taken)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appending(path: "tmp").path(percentEncoded: false)), [], "nothing is left behind")

        let own = try pdf("Mine", pages: 1, in: home.appending(path: "Documents", directoryHint: .isDirectory))
        XCTAssertTrue(exists(try XCTUnwrap(IncomingPDFs.take(own, home: home))))
        XCTAssertTrue(exists(own), "only the system's copies are moved")
    }

    func testAFileOpenedWhereItIsIsCopiedOffTheMainThread() async throws {
        let (home, _) = makeHome(), own = try pdf("Mine", pages: 1)
        XCTAssertNil(IncomingPDFs.take(own, home: home), "it may have to be downloaded first")
        let copy = try await IncomingPDFs.waitFor(own, tries: 1, home: home)
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: own))
        XCTAssertTrue(exists(own))
    }

    func testAFileThatComesLateOrToAnotherInboxIsFound() async throws {
        let (home, inbox) = makeHome()
        let late = inbox.appending(path: "Late.pdf"), source = try pdf("Late", pages: 1)
        let arrival = Task {
            try await Task.sleep(for: .milliseconds(500))
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: source, to: late)
        }
        let found = try await IncomingPDFs.waitFor(late, tries: 50, home: home)
        try await arrival.value
        XCTAssertTrue(exists(found))

        let elsewhere = try pdf("Signed", pages: 1, in: home.appending(path: "tmp/io.example.signed-Inbox", directoryHint: .isDirectory))
        let other = try await IncomingPDFs.waitFor(inbox.appending(path: "Signed.pdf"), tries: 1, home: home)
        XCTAssertTrue(exists(other))
        XCTAssertFalse(exists(elsewhere))

        _ = try pdf("Old", pages: 1, in: home.appending(path: "Documents/Inbox", directoryHint: .isDirectory))
        XCTAssertNotNil(IncomingPDFs.justArrived("Old.pdf", in: home))
        XCTAssertNil(IncomingPDFs.justArrived("Old.pdf", in: home, now: .now.addingTimeInterval(120)), "one from before is another file")
    }

    func testAFileThatNeverComesSaysWhereItWasLookedFor() async throws {
        let (home, inbox) = makeHome()
        let places: [(url: URL, folder: String?)] = [
            (inbox.appending(path: "Gone.pdf"), "tmp/dev.test-Inbox"),
            (URL(filePath: "/private/var/mobile/Containers/Data/Application/Other/tmp/Gone.pdf"), nil),
        ]
        for (url, folder) in places {
            do {
                _ = try await IncomingPDFs.waitFor(url, tries: 1, home: home)
                XCTFail("there is no such file")
            } catch let missing as IncomingPDFs.Missing {
                XCTAssertEqual(missing.folder, folder)
                XCTAssertNotEqual(missing.code, 0)
            }
        }
        XCTAssertTrue(IncomingPDFs.Missing.isOne(CocoaError(.fileReadNoSuchFile)))
        XCTAssertFalse(IncomingPDFs.Missing.isOne(CocoaError(.fileWriteOutOfSpace)), "which says so itself")

        let desk = IncomingPDFDesk()
        for name in ["Gone", "Away"] {
            let url = inbox.appending(path: "\(name).pdf")
            desk.miss(url, IncomingPDFs.Missing(url, home: home, reason: CocoaError(.fileReadNoSuchFile)))
            await desk.run?.finish()
        }
        let run = try XCTUnwrap(desk.run)
        XCTAssertTrue(run.hasNews, "which is said")
        XCTAssertEqual(run.missed.map(\.name), ["Gone", "Away"], "the second doesn't take the first off the screen")
        XCTAssertTrue(run.missed.allSatisfy { $0.reason.contains("tmp/dev.test-Inbox, 260") && $0.error.localizedDescription.contains("tmp/dev.test-Inbox, 260") })
    }

    func testANotebookIsMadeInTheChosenCourseUnderTheNameTyped() async throws {
        let store = try makeStore(), biology = try XCTUnwrap(store.createFolder(name: "Biology", cloth: .jade))
        let desk = IncomingPDFDesk()
        desk.receive([try pdf("Scan 0041", pages: 2)], on: biology.id)
        XCTAssertEqual(desk.shelf, biology.id, "the sheet starts with the course on show")
        XCTAssertTrue(desk.waits)
        desk.ask()
        XCTAssertTrue(desk.showsSheet)
        desk.makeNotebooks(on: biology.id, title: " Worksheet 3 ", store: store)
        XCTAssertFalse(desk.showsSheet)
        XCTAssertNil(desk.run, "it starts once the sheet has gone, as a locked one asks for its password at once")
        desk.sheetGone()
        XCTAssertNotNil(desk.run)
        await waitUntil { desk.added != nil }
        let record = try XCTUnwrap(store.record(try XCTUnwrap(desk.added?.notebook)))
        XCTAssertEqual(record.title, "Worksheet 3")
        XCTAssertEqual(record.folder?.id, biology.id)
        XCTAssertEqual(record.pageCount, 2)
        XCTAssertEqual(desk.added?.message, "“Worksheet 3” is in Biology")
    }

    func testSeveralPDFsBecomeANotebookEachUnderTheirOwnNames() async throws {
        let store = try makeStore(), desk = IncomingPDFDesk()
        desk.receive([try pdf("Lecture 1", pages: 1)], on: nil)
        desk.ask()
        desk.receive([try pdf("Lecture 2", pages: 1)], on: nil)
        XCTAssertEqual(desk.names, ["Lecture 1.pdf", "Lecture 2.pdf"], "one that comes while the sheet is up joins the first")
        desk.makeNotebooks(on: nil, title: "Lecture 1", store: store)
        await waitUntil { desk.added != nil }
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<NotebookRecord>()).map(\.title).sorted(), ["Lecture 1", "Lecture 2"])
        XCTAssertNil(desk.added?.notebook, "with two there is no one notebook to open")
        XCTAssertEqual(desk.added?.message, "Imported 2 PDFs")
    }

    func testPagesGoIntoTheNotebookChosen() async throws {
        let store = try makeStore(), desk = IncomingPDFDesk()
        let id = try await store.importPDF(from: try pdf("Notes", pages: 1), folder: nil)
        desk.receive([try pdf("Handout", pages: 2)], on: nil)
        desk.ask()
        desk.add(to: id, title: "Notes", store: store)
        await waitUntil { desk.added != nil }
        XCTAssertEqual(store.record(id)?.pageCount, 3)
        XCTAssertEqual(desk.added?.notebook, id)
        XCTAssertEqual(try store.context.fetchCount(FetchDescriptor<NotebookRecord>()), 1)
    }

    func testClosingTheSheetBringsNothingInAndAnAnswerIsntTakenForClosing() async throws {
        let (home, inbox) = makeHome(), desk = IncomingPDFDesk(), store = try makeStore()
        let taken = try XCTUnwrap(IncomingPDFs.take(try pdf("Handout", pages: 1, in: inbox), home: home)), own = try pdf("Mine", pages: 1)
        desk.receive([taken, own], on: nil)
        desk.ask()
        desk.sheetClosed()
        XCTAssertFalse(exists(taken), "the copy made for the app goes")
        XCTAssertTrue(exists(own), "a chosen file is not the app's to remove")
        XCTAssertFalse(desk.waits)
        desk.sheetGone()

        desk.receive([own], on: nil)
        desk.ask()
        desk.makeNotebooks(on: nil, title: "", store: store)
        desk.receive([own], on: nil)
        desk.sheetClosed()
        XCTAssertEqual(desk.asking, [own], "one that comes as the sheet closes is asked about next")
        XCTAssertFalse(desk.waits, "but not over the one going away")
        // Nothing says that it has gone, as when its screen goes with it.
        await waitUntil { desk.added != nil }
        let run = try XCTUnwrap(desk.run)
        desk.endRun(run)
        XCTAssertTrue(desk.waits)
    }

    /// The real sheet over a real window: what a locked PDF asks can't show itself while the sheet is there.
    func testTheSheetShowsAndALockedPDFAsksForItsPasswordAfterIt() async throws {
        let store = try makeStore(), desk = IncomingPDFDesk()
        let locked = temporaryRoot(self).url.appending(path: "Locked.pdf"), format = UIGraphicsPDFRendererFormat()
        try FileManager.default.createDirectory(at: locked.deletingLastPathComponent(), withIntermediateDirectories: true)
        format.documentInfo = [kCGPDFContextUserPassword as String: "owl", kCGPDFContextOwnerPassword as String: "owl"]
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: PageSize.letter.points), format: format).writePDF(to: locked) { $0.beginPage() }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Color.clear.incomingPDFs(desk, active: true))
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
        }
        func presented() -> UIViewController? { window.rootViewController?.presentedViewController }
        func settled() -> Bool { presented().map { $0.transitionCoordinator == nil && $0.viewIfLoaded?.window != nil } ?? false }

        desk.receive([locked], on: nil)
        await waitUntil(20) { desk.showsSheet && settled() }
        let sheet = try XCTUnwrap(presented(), "the sheet asks where it goes")
        desk.makeNotebooks(on: nil, title: "", store: store)
        await waitUntil(20) { desk.run?.asking != nil }
        XCTAssertFalse(desk.isSheetUp)
        XCTAssertEqual(desk.run?.asking?.name, "Locked")
        await waitUntil(20) { presented() != nil && presented() !== sheet && settled() }
        XCTAssertNotNil(presented(), "the password is asked for")
        XCTAssertFalse(presented() === sheet)
        desk.run?.answer("owl")
        await waitUntil(20) { desk.added != nil }
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<NotebookRecord>()).map(\.title), ["Locked"])

        desk.receive([try pdf("Next", pages: 1)], on: nil)
        await waitUntil(20) { desk.showsSheet && settled() }
        XCTAssertTrue(desk.showsSheet, "and the next one is asked about")
        desk.sheetClosed()
        await waitUntil(20) { presented() == nil && !desk.isSheetUp }
        XCTAssertNil(presented())
        XCTAssertFalse(desk.waits)
    }

    func testNewsOfAFileThatNeverCameIsKeptWhenAnotherIsImported() async throws {
        let store = try makeStore(), desk = IncomingPDFDesk(), home = temporaryRoot(self).url, gone = home.appending(path: "Gone.pdf")
        desk.receive([try pdf("Handout", pages: 1)], on: nil)
        desk.ask()
        desk.miss(gone, IncomingPDFs.Missing(gone, home: home, reason: CocoaError(.fileReadNoSuchFile)))
        await desk.run?.finish()
        desk.makeNotebooks(on: nil, title: "", store: store)
        desk.sheetGone()
        await waitUntil { desk.added != nil }
        XCTAssertEqual(desk.run?.missed.map(\.name), ["Gone"])
        XCTAssertEqual(desk.run?.hasNews, true)
        desk.receive([try pdf("Later", pages: 1)], on: nil)
        XCTAssertFalse(desk.waits, "the news is read before the next question")
    }

    func testACopyThatCouldntBeReadGoesTooWithItsDropFolder() throws {
        let root = temporaryRoot(self).url
        let inboxes = [root.appending(path: "Inbox", directoryHint: .isDirectory)], holding = root.appending(path: "Incoming", directoryHint: .isDirectory)
        let folder = holding.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dropped = folder.appending(path: "Broken.pdf")
        try Data("not a pdf".utf8).write(to: dropped)

        IncomingPDFs.discard(dropped, inboxes: inboxes, holding: holding)
        XCTAssertFalse(exists(dropped))
        XCTAssertFalse(exists(folder), "the folder made for the drop goes with it")
        XCTAssertTrue(exists(holding))
    }

    func testDroppedProvidersAreCopiedUnderTheirNamesAndOtherTypesLeftOut() async throws {
        let holding = temporaryRoot(self).url.appending(path: "Incoming", directoryHint: .isDirectory)
        let first = try pdf("Lecture 3 notes", pages: 1), second = try pdf("Syllabus", pages: 2)
        let text = temporaryRoot(self).url.appending(path: "notes.txt")
        try Data("hello".utf8).write(to: text)
        // A drag from Files names each file; a provider made from a URL doesn't on its own.
        let providers = [first, text, second].map { url in
            let provider = NSItemProvider(contentsOf: url)!
            provider.suggestedName = url.lastPathComponent
            return provider
        }

        let copies = await IncomingPDFs.receive(providers, holding: holding)

        XCTAssertEqual(copies.map(\.lastPathComponent), ["Lecture 3 notes.pdf", "Syllabus.pdf"])
        XCTAssertEqual(copies.map { IncomingPDFs.isCopy($0, holding: holding) }, [true, true])
        XCTAssertEqual(try copies.map { try Data(contentsOf: $0) }, try [first, second].map { try Data(contentsOf: $0) })
        XCTAssertTrue(exists(first), "the dropped file itself is never touched")
    }
}
