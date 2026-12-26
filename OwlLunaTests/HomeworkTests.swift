import XCTest
import SwiftData
@testable import OwlLuna

/// Homework: `homework.json`, what the store does with it, the parts its list is in, and a course's page.
@MainActor
final class HomeworkTests: XCTestCase {
    private var containers: [ModelContainer] = []
    private let paper = PageDefaults(template: .grid, paperColor: .white, pageSize: .letter)
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore(root: StorageRoot? = nil) throws -> LibraryStore {
        let schema = LibraryIndex.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        containers.append(container)
        return LibraryStore(root: root ?? temporaryRoot(self), context: container.mainContext)
    }

    private func makeNotebook(_ title: String, in store: LibraryStore, folder: FolderRecord? = nil) async throws -> NotebookRecord {
        var manifest = NotebookManifest(title: title, defaults: paper, pages: [paper.newPage()])
        manifest.library.folderID = folder?.id
        try await NotebookPackage(root: store.root, id: manifest.id).create(manifest)
        store.index(manifest)
        return try XCTUnwrap(store.record(manifest.id))
    }

    /// The homework on disk, once everything the store has to write is written.
    private func saved(_ store: LibraryStore) async -> [Homework] {
        await store.finishWritingShelves()
        return HomeworkFile.read(store.root).homework
    }

    // MARK: The file

    func testTheHomeworkFileKeepsWhatItCannotRead() throws {
        let root = temporaryRoot(self)
        try FileManager.default.createDirectory(at: root.library, withIntermediateDirectories: true)
        let id = UUID(), course = UUID()
        let json = """
        {"version": 2, "homework": [
          {"id": "\(id.uuidString)", "title": "p. 84", "course": "\(course.uuidString)", "due": "2027-01-08", "createdAt": "2026-10-01T09:00:00.000Z", "marks": 10},
          {"title": "no id"},
          {"id": "\(UUID().uuidString)", "title": "Worksheet", "due": "2027-02-30", "course": 7}
        ]}
        """
        try Data(json.utf8).write(to: root.homeworkFile)
        var file = HomeworkFile.read(root)
        XCTAssertEqual(file.homework.map(\.title), ["p. 84", "Worksheet"])
        XCTAssertEqual(file.homework[0].id, id)
        XCTAssertEqual(file.homework[0].courseID, course)
        XCTAssertEqual(file.homework[0].due, "2027-01-08")
        XCTAssertNil(file.homework[1].due, "a day that doesn't exist is no day")
        XCTAssertNil(file.homework[1].courseID)
        XCTAssertEqual(file.opaque.count, 1)

        file.homework[0].title = "p. 85"
        try file.write(root)
        let written = try JSONValue.parse(Data(contentsOf: root.homeworkFile))
        XCTAssertEqual(written["version"], .number(2), "a key beside the homework is kept")
        let homework = try XCTUnwrap(written["homework"]?.arrayValue)
        XCTAssertEqual(homework.count, 3)
        XCTAssertEqual(homework[0]["title"], .string("p. 85"))
        XCTAssertEqual(homework[0]["marks"], .number(10), "and so is one inside a piece of homework")
        XCTAssertEqual(homework[1]["due"], .string("2027-02-30"), "what couldn't be read is written back as it was")
        XCTAssertEqual(homework[1]["course"], .number(7))
        XCTAssertEqual(homework[2], .object(["title": .string("no id")]))

        try Data("[1, 2]".utf8).write(to: root.homeworkFile)
        XCTAssertEqual(HomeworkFile.read(root), HomeworkFile(), "a file that isn't an object is set aside")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.homeworkFile.appendingPathExtension("corrupt").path(percentEncoded: false)))
    }

    func testEverythingAboutHomeworkIsReadBack() throws {
        var item = Homework(title: "p. 84", courseID: UUID(), due: "2027-01-08", notebookID: UUID(), pageID: UUID(), createdAt: start)
        item.doneAt = start.addingTimeInterval(60)
        item.changedAt = start.addingTimeInterval(60)
        let file = HomeworkFile(homework: [item], removed: [UUID(): start])
        let read = try XCTUnwrap(HomeworkFile(file.encoded()))
        XCTAssertEqual(read.homework, [item])
        XCTAssertEqual(read.removed, file.removed)
    }

    func testOnlyWhatChangedIsWrittenOverAFileThatHasMovedOn() throws {
        let first = Homework(title: "First", createdAt: start), second = Homework(title: "Second", createdAt: start)
        var elsewhere = first
        elsewhere.title = "First, changed elsewhere"
        elsewhere.changedAt = start.addingTimeInterval(500)
        let arrived = Homework(title: "Arrived", createdAt: start)
        var file = HomeworkFile(homework: [elsewhere, second, arrived])

        var edited = second
        edited.title = "Second, edited"
        file.apply(from: [first, second], to: [first, edited], at: start.addingTimeInterval(100))
        XCTAssertEqual(file.homework.map(\.title), ["First, changed elsewhere", "Second, edited", "Arrived"])
        XCTAssertEqual(file.homework.map(\.changedAt), [start.addingTimeInterval(500), start.addingTimeInterval(100), nil], "only the edited one is stamped")

        file.apply(from: [first, edited], to: [edited], at: start.addingTimeInterval(200))
        XCTAssertEqual(file.homework.map(\.title), ["Second, edited", "Arrived"])
        XCTAssertGreaterThan(try XCTUnwrap(file.removed[first.id]), start.addingTimeInterval(500), "a delete comes after every change the file has seen")
    }

    func testMergingTwoCopiesTakesTheLaterChangeOfEach() {
        let one = Homework(title: "One", createdAt: start), two = Homework(title: "Two", createdAt: start)
        var oneLater = one, twoLater = two
        oneLater.due = "2027-01-08"
        oneLater.changedAt = start.addingTimeInterval(10)
        twoLater.doneAt = start.addingTimeInterval(20)
        twoLater.changedAt = start.addingTimeInterval(20)
        let extra = Homework(title: "Three", createdAt: start)
        let here = HomeworkFile(homework: [oneLater, two]), there = HomeworkFile(homework: [one, twoLater, extra])
        XCTAssertEqual(here.merged(with: there).homework, [oneLater, twoLater, extra])
        XCTAssertEqual(Set(there.merged(with: here).homework), Set(here.merged(with: there).homework), "whichever side merges")
    }

    func testDeletedHomeworkStaysDeletedUnlessEditedSince() {
        var item = Homework(title: "p. 84", createdAt: start)
        let deleted = HomeworkFile(removed: [item.id: start.addingTimeInterval(100)])
        XCTAssertEqual(deleted.merged(with: HomeworkFile(homework: [item])).homework, [])
        XCTAssertEqual(HomeworkFile(homework: [item]).merged(with: deleted).homework, [])
        item.changedAt = start.addingTimeInterval(200)
        XCTAssertEqual(deleted.merged(with: HomeworkFile(homework: [item])).homework, [item])
    }

    // MARK: Days

    func testHomeworkIsGroupedByTheDayItIsDue() {
        let days = HomeworkDays(today: "2026-12-30")
        XCTAssertEqual(days.tomorrow, "2026-12-31")
        XCTAssertEqual(days.nextWeek, "2027-01-06", "counted over the end of the year")
        func group(_ due: String?, done: Bool = false) -> HomeworkGroup {
            var item = Homework(title: "p. 84", due: due)
            if done { item.doneAt = start }
            return .of(item, days: days)
        }
        XCTAssertEqual(group("2026-12-29"), .overdue)
        XCTAssertEqual(group("2026-12-30"), .today)
        XCTAssertEqual(group("2026-12-31"), .soon)
        XCTAssertEqual(group("2027-01-06"), .soon)
        XCTAssertEqual(group("2027-01-07"), .later)
        XCTAssertEqual(group(nil), .undated)
        XCTAssertEqual(group("2026-12-29", done: true), .done, "done is done, however late")
    }

    func testHomeworkToDoIsSoonestFirst() {
        let undated = Homework(title: "Undated", createdAt: start), late = Homework(title: "Late", due: "2027-01-08", createdAt: start)
        let soon = Homework(title: "Soon", due: "2026-12-31", createdAt: start.addingTimeInterval(1))
        let soonToo = Homework(title: "Soon too", due: "2026-12-31", createdAt: start)
        var done = Homework(title: "Done", due: "2026-12-01", createdAt: start)
        done.doneAt = start
        let all = [undated, late, soon, soonToo, done]
        XCTAssertEqual(all.toDo.map(\.title), ["Soon too", "Soon", "Late", "Undated"])
        XCTAssertEqual(all.finished.map(\.title), ["Done"])
    }

    func testADueDayDoesNotMoveWithTheTimeZone() throws {
        for zone in ["Pacific/Auckland", "America/Los_Angeles"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let date = try XCTUnwrap(DailyJournal.date(fromKey: "2027-01-08", calendar: calendar))
            XCTAssertEqual(DailyJournal.dayKey(for: date, calendar: calendar), "2027-01-08", zone)
        }
        let read = try XCTUnwrap(HomeworkFile(HomeworkFile(homework: [Homework(title: "p. 84", due: "2027-01-08")]).encoded()))
        XCTAssertEqual(read.homework.first?.due, "2027-01-08")
    }

    // MARK: The store

    func testHomeworkIsSavedTickedAndDeleted() async throws {
        let store = try makeStore()
        var item = Homework(title: "p. 84")
        store.putHomework(item)
        store.putHomework(Homework(title: "Worksheet"))
        item.title = "p. 85"
        store.putHomework(item)
        XCTAssertEqual(store.homework.map(\.title), ["p. 85", "Worksheet"], "changed homework keeps its place")
        store.setHomework(item.id, done: true)
        var file = await saved(store)
        XCTAssertEqual(file.map(\.title), ["p. 85", "Worksheet"], "waiting for the shelves waits for the homework")
        XCTAssertNotNil(file.first?.doneAt)
        store.setHomework(item.id, done: false)
        store.deleteHomework(store.homework[1].id)
        file = await saved(store)
        XCTAssertEqual(file.map(\.title), ["p. 85"])
        XCTAssertNil(file.first?.doneAt)

        let relaunched = try makeStore(root: store.root)
        await relaunched.loadHomework()
        XCTAssertEqual(relaunched.homework.map(\.id), [item.id])
        XCTAssertNil(store.lastError)
    }

    func testACourseShowsTheHomeworkOfTheUnitsInsideIt() throws {
        let store = try makeStore()
        let maths = try XCTUnwrap(store.createFolder(name: "Maths", cloth: .cobalt)), art = try XCTUnwrap(store.createFolder(name: "Art", cloth: .rose))
        let unit = try XCTUnwrap(store.createFolder(name: "Unit 3", cloth: .cobalt, parent: maths))
        store.saveHomework([Homework(title: "Course", courseID: maths.id), Homework(title: "Unit", courseID: unit.id),
                            Homework(title: "Sketch", courseID: art.id), Homework(title: "Nowhere")])
        let tree = store.folderTree()
        XCTAssertEqual(store.homework.inside(maths.id, of: tree).map(\.title), ["Course", "Unit"])
        XCTAssertEqual(store.homework.inside(unit.id, of: tree).map(\.title), ["Unit"])
        XCTAssertEqual(store.homework.inside(art.id, of: tree).map(\.title), ["Sketch"])
    }

    func testDeletingACourseMovesItsHomeworkUpAndUndoPutsItBack() async throws {
        let store = try makeStore()
        let maths = try XCTUnwrap(store.createFolder(name: "Maths", cloth: .cobalt))
        let unit = try XCTUnwrap(store.createFolder(name: "Unit 3", cloth: .cobalt, parent: maths)), unitID = unit.id
        let item = Homework(title: "p. 84", courseID: unitID)
        store.putHomework(item)

        let deletedUnit = store.deleteFolder(unit)
        XCTAssertEqual(store.homework.first?.courseID, maths.id)
        store.restoreFolder(deletedUnit)
        XCTAssertEqual(store.homework.first?.courseID, unitID)
        var file = await saved(store)
        XCTAssertEqual(file.first?.courseID, unitID)

        store.putHomework(Homework(id: item.id, title: "p. 84", courseID: maths.id))
        let deletedCourse = store.deleteFolder(maths)
        XCTAssertEqual(store.homework.map(\.courseID), [nil], "at the top level there is no course to move up to")
        store.restoreFolder(deletedCourse)
        file = await saved(store)
        XCTAssertEqual(file.map(\.courseID), [deletedCourse.entry.id])
    }

    func testHomeworkWhoseCourseIsGoneIsKept() throws {
        let store = try makeStore()
        let gone = UUID()
        store.putHomework(Homework(title: "p. 84", courseID: gone))
        XCTAssertFalse(store.folderTree().rows().contains { $0.id == gone })
        XCTAssertEqual(store.homework.map(\.courseID), [gone], "it falls into place should the folder come back")
    }

    func testAMissingOrTrashedNotebookIsNotOffered() async throws {
        let store = try makeStore()
        let maths = try XCTUnwrap(store.createFolder(name: "Maths", cloth: .cobalt)), art = try XCTUnwrap(store.createFolder(name: "Art", cloth: .rose))
        let notes = try await makeNotebook("Notes", in: store, folder: maths)
        let item = Homework(title: "p. 84", courseID: maths.id, notebookID: notes.id)
        store.putHomework(item)
        XCTAssertEqual(store.notebook(of: item)?.id, notes.id)
        XCTAssertNil(store.notebook(of: Homework(title: "p. 84", notebookID: UUID())))
        XCTAssertNil(store.notebook(of: Homework(title: "p. 84")))

        store.move([notes], to: art)
        XCTAssertEqual(store.homework.first?.courseID, maths.id, "homework stays in its course when its notebook moves")
        store.moveToTrash([notes])
        XCTAssertNil(store.notebook(of: item))
        await store.finishWritingNotebooks()
    }

    func testTickingHomeworkOffCanBeUndone() throws {
        let store = try makeStore(), changes = LibraryChangeCenter()
        let item = Homework(title: "p. 84")
        store.putHomework(item)
        changes.finish(item, in: store)
        XCTAssertNotNil(store.homework.first?.doneAt)
        XCTAssertEqual(changes.current?.message, "“p. 84” is done")
        changes.current?.undo()
        XCTAssertNil(try XCTUnwrap(store.homework.first).doneAt)
    }

    func testTheDeskHasOnlyWhatIsDueSoon() {
        let days = HomeworkDays(today: "2026-12-30")
        var done = Homework(title: "Done", due: "2026-12-30")
        done.doneAt = start
        let all = [Homework(title: "Next week", due: "2027-01-06"), Homework(title: "Late", due: "2026-12-01"), Homework(title: "Far off", due: "2027-02-01"),
                   Homework(title: "Undated"), done]
        XCTAssertEqual(HomeworkCard.due(in: all, days: days).map(\.title), ["Late", "Next week"])
    }

    func testHomeworkIsNamedAfterItsFolderExceptOnThatFoldersPage() throws {
        let store = try makeStore()
        let maths = try XCTUnwrap(store.createFolder(name: "Maths", cloth: .cobalt))
        let unit = try XCTUnwrap(store.createFolder(name: "Unit 3", cloth: .moss, parent: maths))
        let folders = [maths, unit], tree = store.folderTree()
        let item = Homework(title: "p. 84", courseID: unit.id)
        XCTAssertEqual(HomeworkPlace(item, folders: folders, tree: tree)?.name, "Maths › Unit 3")
        XCTAssertEqual(HomeworkPlace(item, folders: folders, tree: tree, on: maths.id)?.name, "Unit 3")
        XCTAssertNil(HomeworkPlace(item, folders: folders, tree: tree, on: unit.id))
        XCTAssertNil(HomeworkPlace(Homework(title: "p. 84", courseID: UUID()), folders: folders, tree: tree))
    }

    func testABackupBringsBackMissingHomeworkOnly() async throws {
        let store = try makeStore()
        let maths = try XCTUnwrap(store.createFolder(name: "Maths", cloth: .cobalt))
        let kept = Homework(title: "Kept", courseID: maths.id), lost = Homework(title: "Lost", courseID: maths.id, due: "2027-01-08")
        store.saveHomework([kept, lost])
        let backup = try await store.makeBackup()
        addTeardownBlock { try? FileManager.default.removeItem(at: backup.deletingLastPathComponent()) }

        let fresh = try makeStore()
        let summary = try await fresh.restoreBackup(from: backup)
        XCTAssertEqual(summary.homework, 2)
        XCTAssertFalse(summary.isEmpty)
        XCTAssertEqual(fresh.homework.map(\.title), ["Kept", "Lost"])
        XCTAssertEqual(fresh.homework.map(\.courseID), [maths.id, maths.id])

        var edited = kept
        edited.title = "Kept and edited"
        store.putHomework(edited)
        store.deleteHomework(lost.id)
        let again = try await store.restoreBackup(from: backup)
        XCTAssertEqual(again.homework, 1, "only the homework the library no longer has is added")
        XCTAssertEqual(store.homework.map(\.title), ["Kept and edited", "Lost"])
        let file = HomeworkFile.read(store.root)
        XCTAssertNil(file.removed[lost.id], "and it isn't taken for deleted any more")
    }
}
