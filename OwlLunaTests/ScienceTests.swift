import XCTest
@testable import OwlLuna

/// The periodic table, reactions, triangles and vectors, read from the script in the app's own JavaScriptCore.
@MainActor
final class ScienceTests: XCTestCase {
    func testTheTableHasEveryElementInAPlaceOfItsOwn() async throws {
        let elements = await SolveChecker.shared.elements()
        XCTAssertEqual(elements.map(\.number), Array(1...118))
        XCTAssertEqual(Set(elements.map { [$0.place.column, $0.place.row] }).count, 118)
        for element in elements { XCTAssertTrue((0..<18).contains(element.place.column) && (0..<10).contains(element.place.row) && element.place.row != 7, element.symbol) }
        let carbon = try XCTUnwrap(elements.first { $0.symbol == "C" })
        XCTAssertEqual(carbon.shells, "[He] 2s² 2p²")
        XCTAssertEqual(carbon.kind, .nonmetal)
    }

    func testAFormulaIsTappedTogether() {
        var formula = ""
        for symbol in ["C", "H", "H", "H", "C", "H", "Cl"] { formula = ChemFormula.adding(symbol, to: formula) }
        XCTAssertEqual(formula, "CH3CHCl")
        XCTAssertEqual(ChemFormula.adding("C", to: "Cl"), "ClC", "chlorine isn't one more carbon")
        XCTAssertEqual(ChemFormula.adding("H", to: "Ca(OH)2"), "Ca(OH)2H")
        var steps: [String] = []
        while !formula.isEmpty {
            formula = ChemFormula.removingLast(from: formula)
            steps.append(formula)
        }
        XCTAssertEqual(steps, ["CH3CH", "CH3C", "CH3", "CH2", "CH", "C", ""])
    }

    func testReactionsAreReadAndBalanced() async throws {
        let rust = await SolveChecker.shared.chemistry("Fe + O2 -> Fe2O3")
        XCTAssertEqual(rust.status, .unbalanced)
        XCTAssertEqual(rust.balanced, "4\\mathrm{Fe}+3\\mathrm{O_{2}}\\rightarrow 2\\mathrm{Fe_{2}O_{3}}")
        XCTAssertEqual(rust.counts.map(\.agrees), [false, false])
        let water = await SolveChecker.shared.chemistry("H2O")
        XCTAssertEqual(water.status, .formula)
        XCTAssertEqual(try XCTUnwrap(water.substances.first?.mass), 18.015, accuracy: 0.001)
        XCTAssertNotNil(water.substances.first?.massText)
        let nonsense = await SolveChecker.shared.chemistry("?!")
        XCTAssertEqual(nonsense.status, .unread)
        XCTAssertFalse(nonsense.reason.isEmpty)
        for line in [rust.latex, rust.balanced ?? ""] + water.substances.compactMap(\.massLine) { XCTAssertNotNil(MathFormula.spoken(line), line) }
    }

    func testTrianglesAndVectorsAreSolvedInBothUnits() async throws {
        let degrees = await SolveChecker.shared.triangle(["a": "3", "b": "4", "c": "5"], radians: false)
        let radians = await SolveChecker.shared.triangle(["a": "3", "b": "4", "c": "5"], radians: true)
        XCTAssertEqual(try XCTUnwrap(degrees.triangles.first).angleC, 90, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(radians.triangles.first).angleC, .pi / 2, accuracy: 1e-9)
        let two = await SolveChecker.shared.triangle(["a": "6", "b": "8", "A": "40"], radians: false)
        XCTAssertEqual(two.triangles.count, 2)
        let wrong = await SolveChecker.shared.triangle(["a": "1", "b": "2", "c": "9"], radians: false)
        XCTAssertEqual(wrong.status, .impossible)

        let sum = await SolveChecker.shared.vectors([VectorEntry(first: "3", second: "0"), VectorEntry(isPolar: true, first: "4", second: "90")], radians: false)
        XCTAssertEqual(sum.status, .solved)
        XCTAssertEqual(try XCTUnwrap(sum.sum).size, 5, accuracy: 1e-9)
        let gap = await SolveChecker.shared.vectors([VectorEntry(), VectorEntry(first: "3", second: "4")], radians: false)
        XCTAssertEqual(gap.vectors.map(\.at), [1], "a vector keeps the letter of its row")
        for line in degrees.steps + two.steps + sum.steps { XCTAssertNotNil(MathFormula.spoken(line), line) }

        let corners = TriangleArt.corners(try XCTUnwrap(degrees.triangles.first), radians: false)
        XCTAssertEqual(hypot(corners[1].x - corners[2].x, corners[1].y - corners[2].y), 3, accuracy: 1e-6, "a lies across from A")
        let rect = CGRect(x: 0, y: 0, width: 300, height: 200)
        for point in TriangleArt.fitted(corners, in: rect) { XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(point)) }
        XCTAssertNotNil(PagePicture(size: rect.size) { TriangleArt.draw(degrees.triangles.first, radians: false, in: $0, rect: $1) })
        XCTAssertNotNil(PagePicture(size: rect.size) { TriangleArt.draw(sum, in: $0, rect: $1) })
    }

    func testWorkGoesOnThePageAsOneStep() async throws {
        let paper = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter), root = temporaryRoot(self)
        let manifest = NotebookManifest(title: "Science", defaults: paper, pages: [paper.newPage()])
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root), session = EditorSession(document: document)
        let picture = PagePicture(size: CGSize(width: 300, height: 200)) { TriangleArt.draw(nil, radians: false, in: $0, rect: $1) }
        let added = await session.addWork(picture, lines: ["a=3", "b=4"], actionName: "Add Triangle")
        XCTAssertTrue(added)
        let items = document.pages[0].items
        XCTAssertEqual(items.count, 2)
        XCTAssertNotNil(items[0].assetFile)
        XCTAssertEqual(items[1].text?.hasFormulas, true)
        XCTAssertGreaterThanOrEqual(items[1].center.y - items[1].size.height / 2, items[0].center.y + items[0].size.height / 2, "the working is under the drawing")
        for item in items { XCTAssertTrue(CGRect(origin: .zero, size: document.pages[0].size).contains(item.center)) }
        let nothing = await session.addWork(lines: [], actionName: "Nothing")
        XCTAssertFalse(nothing)
    }
}
