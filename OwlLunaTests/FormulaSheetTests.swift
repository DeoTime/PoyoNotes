import SwiftData
import XCTest
@testable import OwlLuna

/// Formulas pinned in a course's notebooks, and formula boxes edited as LaTeX.
@MainActor
final class FormulaSheetTests: XCTestCase {
    private var container: ModelContainer?
    private let paper = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter)

    private func makeStore() throws -> LibraryStore {
        let schema = LibraryIndex.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        self.container = container
        return LibraryStore(root: temporaryRoot(self), context: container.mainContext)
    }

    private func makeNotebook(_ title: String, in store: LibraryStore, folder: FolderRecord?, locked: Bool = false) async throws -> UUID {
        var manifest = NotebookManifest(title: title, defaults: paper, pages: [paper.newPage()])
        manifest.library.folderID = folder?.id
        manifest.library.isLocked = locked
        try await NotebookPackage(root: store.root, id: manifest.id).create(manifest)
        store.index(manifest)
        return manifest.id
    }

    func testFormulasPinnedAnywhereInACourseAreOnItsSheet() async throws {
        let store = try makeStore()
        let functions = try XCTUnwrap(store.createFolder(name: "Functions", cloth: .jade)), unit = try XCTUnwrap(store.createFolder(name: "Unit 1", cloth: .moss, parent: functions))
        let data = try XCTUnwrap(store.createFolder(name: "Data", cloth: .rose))
        let open = try await makeNotebook("Homework", in: store, folder: unit), notes = try await makeNotebook("Notes", in: store, folder: functions)
        let other = try await makeNotebook("Data notes", in: store, folder: data), secret = try await makeNotebook("Diary", in: store, folder: functions, locked: true)
        await store.pin(["$x^{2}=4$", ""], in: open).value
        await store.pin(["x^2 = 4", "\\sin^2 x+\\cos^2 x=1"], in: notes).value
        await store.pin(["\\bar{x}"], in: other).value
        await store.pin(["s"], in: secret).value

        let document = try await NotebookDocument.open(open, root: store.root)
        let found = await store.formulas(around: document)
        XCTAssertEqual(found.map(\.formula.latex), ["x^{2}=4", "\\sin^2 x+\\cos^2 x=1"], "each once, the notebook's own first, none from elsewhere or behind a lock")
        XCTAssertEqual(found.map(\.notebooks), [[open, notes], [notes]])

        await store.rename(found[1], to: " Pythagoras ").value
        var again = await store.formulas(around: document)
        XCTAssertEqual(again.last?.formula.name, "Pythagoras")
        await store.unpin(found[1]).value
        again = await store.formulas(around: document)
        XCTAssertEqual(again.count, 1)
    }

    func testAFormulaPinnedInTwoNotebooksIsNamedAndRemovedInBoth() async throws {
        let store = try makeStore(), course = try XCTUnwrap(store.createFolder(name: "Functions", cloth: .jade))
        let homework = try await makeNotebook("Homework", in: store, folder: course), notes = try await makeNotebook("Notes", in: store, folder: course)
        await store.pin(["x^{2}=4", "a+b"], in: homework).value
        await store.pin(["x^2 = 4"], in: notes).value
        let document = try await DocumentRegistry.shared.open(homework, root: store.root, scene: nil) { _ in }
        addTeardownBlock { @MainActor in DocumentRegistry.shared.unregister(homework, document: document) }
        let package = NotebookPackage(root: store.root, id: notes)

        var found = await store.formulas(around: document)
        XCTAssertEqual(found.count, 2)
        var shared = try XCTUnwrap(found.first { $0.notebooks.count == 2 })
        XCTAssertEqual(shared.notebooks, [homework, notes], "the one that is shown first")
        await store.rename(CourseFormula(notebooks: [notes], formula: shared.formula), to: "Roots").value
        found = await store.formulas(around: document)
        shared = try XCTUnwrap(found.first { $0.notebooks.count == 2 })
        XCTAssertEqual(shared.formula.name, "Roots", "a name given in the other notebook shows")

        await store.rename(shared, to: "Square roots").value
        XCTAssertEqual(document.manifest.formulas.first { $0.key == shared.formula.key }?.name, "Square roots")
        var there = try await package.readManifest().manifest
        XCTAssertEqual(there.formulas.map(\.name), ["Square roots"])

        await store.unpin(shared).value
        found = await store.formulas(around: document)
        XCTAssertEqual(found.map(\.formula.latex), ["a+b"], "the other notebook's pin doesn't take its place")
        there = try await package.readManifest().manifest
        XCTAssertTrue(there.formulas.isEmpty)
    }

    func testANotebookInNoFolderHasOnlyItsOwn() async throws {
        let store = try makeStore()
        let one = try await makeNotebook("One", in: store, folder: nil), two = try await makeNotebook("Two", in: store, folder: nil)
        await store.pin(["a+b"], in: one).value
        await store.pin(["c+d"], in: two).value
        let document = try await NotebookDocument.open(one, root: store.root)
        let found = await store.formulas(around: document)
        XCTAssertEqual(found.map(\.formula.latex), ["a+b"])
    }

    func testPinningTheSameFormulaAgainChangesNothing() async throws {
        let store = try makeStore(), id = try await makeNotebook("One", in: store, folder: nil), package = NotebookPackage(root: store.root, id: id)
        await store.pin(["x²"], in: id).value
        let first = try await package.readManifest().manifest
        await store.pin(["x^{2}"], in: id).value
        let second = try await package.readManifest().manifest
        XCTAssertEqual(second.formulas, first.formulas)
        XCTAssertEqual(second.formulas.count, 1)
    }

    func testWhatALaterBuildWroteIsKept() throws {
        var manifest = NotebookManifest(title: "Later", defaults: paper, pages: [paper.newPage()])
        let id = UUID()
        manifest.extra["formulas"] = .array([.object(["kind": .string("table")]),
                                             .object(["id": .string(id.uuidString), "latex": .string("x"), "colour": .string("rose")])])
        XCTAssertEqual(manifest.formulas.map(\.id), [id])
        manifest.formulas[0].name = "Unknown"
        let saved = try XCTUnwrap(manifest.extra["formulas"]?.arrayValue)
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved[1].objectValue?["colour"], .string("rose"))
        manifest.formulas = []
        XCTAssertEqual(manifest.extra["formulas"]?.arrayValue?.count, 1)
    }

    // MARK: Boxes of formulas

    func testOnlyABoxOfFormulasIsEditedAsFormulas() {
        XCTAssertEqual(TextBox(string: "$$x^2$$\n$$y$$").onlyFormulas, ["x^2", "y"])
        XCTAssertNil(TextBox(string: "So $$x^2$$").onlyFormulas)
        XCTAssertNil(TextBox(string: "$x^2$").onlyFormulas, "set in a line of text")
        XCTAssertNil(TextBox(string: "Notes").onlyFormulas)
        XCTAssertEqual(TextBox(string: "Pay \\$5, $a$ and $b$").formulas, ["a", "b"])
    }

    func testAnEditedFormulaKeepsItsCornerAndIsAsWideAsItNeeds() throws {
        let box = TextBox(string: TextBox.formulas(["x"]))
        let item = PageItem(content: .text(box), center: CGPoint(x: 120, y: 100), size: CGSize(width: 40, height: 40))
        let edited = item.holding(["x^2+2x+1=0"], pageWidth: 612)
        XCTAssertEqual(edited.text?.string, TextBox.formulas(["x^2+2x+1=0"]))
        XCTAssertEqual(edited.id, item.id)
        XCTAssertGreaterThan(edited.size.width, 40)
        XCTAssertEqual(edited.center.x - edited.size.width / 2, 100, accuracy: 0.01)
        XCTAssertEqual(edited.center.y - edited.size.height / 2, 80, accuracy: 0.01)
    }

    func testTheEditorTakesALineForEachFormulaAndSaysWhatCannotBeSet() {
        XCTAssertEqual(FormulaEditor.lines(" $x^2$ \n\n y=1\n"), ["x^2", "y=1"])
        XCTAssertTrue(FormulaEditor.isReady("x^2\n\\frac{1}{2}"))
        XCTAssertFalse(FormulaEditor.isReady("x^2\n\\nosuchcommand"))
        XCTAssertFalse(FormulaEditor.isReady(" \n"))
    }
}
