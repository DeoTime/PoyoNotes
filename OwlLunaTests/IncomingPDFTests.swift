import XCTest
import SwiftData
import UniformTypeIdentifiers
@testable import OwlLuna

/// PDFs shared from Files, dropped on the shelf or dropped on the app's icon come in through the same import, and the
/// copies made for the app go once they are in.
@MainActor
final class IncomingPDFTests: XCTestCase {
    private var container: ModelContainer?

    private func makeStore() throws -> LibraryStore {
        let schema = LibraryIndex.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        self.container = container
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
