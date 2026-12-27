import XCTest
@testable import OwlLuna

/// Circuits: what fits where, how wires join up, and keeping one on a page.
@MainActor
final class CircuitTests: XCTestCase {
    private let paper = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter)

    private func place(_ x: Int, _ y: Int) -> Circuit.Place { Circuit.Place(x: x, y: y) }

    /// A cell and a labelled resistor in a loop.
    private func loop() -> Circuit {
        var circuit = Circuit(parts: [.init(kind: .cell, start: place(4, 4)), .init(kind: .resistor, start: place(6, 8), turn: 2, label: "R_1 = 10")], hasZigzags: true)
        for wire in Circuit.path(from: place(6, 4), to: place(6, 8), levelFirst: true) + Circuit.path(from: place(4, 8), to: place(4, 4), levelFirst: false) { circuit.add(wire) }
        return circuit
    }

    func testPartsKeepClearOfEachOther() throws {
        let circuit = Circuit(parts: [.init(kind: .lamp, start: place(4, 4))])
        XCTAssertFalse(circuit.fits(.init(kind: .lamp, start: place(4, 4))))
        XCTAssertFalse(circuit.fits(.init(kind: .lamp, start: place(5, 4))), "it would lie half over the other")
        XCTAssertFalse(circuit.fits(.init(kind: .lamp, start: place(5, 3), turn: 1)), "it would cross it")
        XCTAssertTrue(circuit.fits(.init(kind: .lamp, start: place(6, 4))), "end to end")
        XCTAssertTrue(circuit.fits(.init(kind: .lamp, start: place(4, 5))))
        XCTAssertTrue(circuit.fits(.init(kind: .lamp, start: place(5, 4)), at: 0), "its own place is free to it")
        XCTAssertFalse(circuit.fits(.init(kind: .lamp, start: place(Circuit.columns, 4))), "off the grid")
        XCTAssertEqual(try XCTUnwrap(circuit.room(for: .resistor, after: circuit.parts[0])).start, place(6, 4), "on from the last")
    }

    func testWiresJoinUpAndMakeWayForParts() {
        var circuit = Circuit()
        circuit.add(.init(start: place(2, 2), end: place(6, 2)))
        circuit.add(.init(start: place(9, 2), end: place(5, 2)))
        XCTAssertEqual(circuit.wires, [.init(start: place(2, 2), end: place(9, 2))], "one that runs along another becomes part of it")
        circuit.add(.init(start: place(4, 2), end: place(4, 6)))
        XCTAssertEqual(circuit.joints, [place(4, 2)], "a branch is marked")
        circuit.add(.init(start: place(2, 4), end: place(8, 4)))
        XCTAssertEqual(circuit.joints, [place(4, 2)], "a crossing isn't")

        for turn in [0, 2] {
            var wired = Circuit()
            wired.add(.init(start: place(2, 2), end: place(9, 2)))
            wired.parts = [.init(kind: .fuse, start: place(turn == 0 ? 5 : 7, 2), turn: turn)]
            wired.cut()
            XCTAssertEqual(wired.wires, [.init(start: place(2, 2), end: place(5, 2)), .init(start: place(7, 2), end: place(9, 2))])
        }
        // Two wires that meet under a part, and one that ends there.
        var met = Circuit()
        met.add(.init(start: place(2, 2), end: place(6, 2)))
        met.add(.init(start: place(6, 2), end: place(9, 2)))
        met.parts = [.init(kind: .fuse, start: place(5, 2))]
        met.cut()
        XCTAssertEqual(met.wires, [.init(start: place(2, 2), end: place(5, 2)), .init(start: place(7, 2), end: place(9, 2))])
        met.add(.init(start: place(6, 2), end: place(6, 5)))
        XCTAssertEqual(met.wires.count, 3, "one across it is left")
        XCTAssertEqual(Circuit.path(from: place(1, 1), to: place(1, 4), levelFirst: true), [.init(start: place(1, 1), end: place(1, 4))])
        XCTAssertTrue(Circuit.path(from: place(1, 1), to: place(1, 1), levelFirst: true).isEmpty)
        XCTAssertTrue(loop().joints.isEmpty)
    }

    func testBuildingAndUndoing() throws {
        let model = CircuitModel()
        XCTAssertFalse(model.canSave)
        XCTAssertTrue(model.add(.battery))
        XCTAssertTrue(model.add(.lamp))
        XCTAssertEqual(model.circuit.parts[1].start, model.circuit.parts[0].end)
        for letter in ["R", "R_", "R_1"] { model.label(letter) }
        XCTAssertEqual(model.pickedPart?.label, "R_1")
        model.undo()
        XCTAssertEqual(model.circuit.parts[1].label, "", "a label is one step")

        let start = model.circuit.parts[1].start
        model.beginMove()
        model.move(1, to: start.moved(0, 1))
        model.move(1, to: start.moved(0, 3))
        model.move(1, to: model.circuit.parts[0].start)
        model.endMove()
        XCTAssertEqual(model.circuit.parts[1].start, start.moved(0, 3), "it stays where it last fitted")
        model.undo()
        XCTAssertEqual(model.circuit.parts[1].start, start, "a drag is one step")

        model.pick = .part(1)
        model.turn()
        XCTAssertEqual(model.pickedPart?.turn, 1)
        model.remove()
        XCTAssertEqual(model.circuit.parts.map(\.kind), [.battery])
        let steps = model.circuit
        model.beginMove()
        model.endMove()
        XCTAssertEqual(model.circuit, steps)
        while model.canUndo { model.undo() }
        XCTAssertFalse(model.isChanged)
        while model.add(.resistor) {}
        XCTAssertLessThanOrEqual(model.circuit.parts.count, Circuit.mostParts)
        XCTAssertTrue(model.canSave)
    }

    func testMoreWireThanIsStoredIsTakenBack() {
        // Short pieces that don't touch, as many as are stored, with a longer one to be cut in two.
        var full = Circuit()
        full.wires = [.init(start: place(0, 16), end: place(6, 16))]
        for y in 0..<16 { for x in stride(from: 0, to: 24, by: 2) { full.wires.append(.init(start: place(x, y), end: place(x + 1, y))) } }
        for y in stride(from: 0, to: 16, by: 2) { full.wires.append(.init(start: place(24, y), end: place(24, y + 1))) }
        full.wires = Array(full.wires.prefix(Circuit.mostWires))
        XCTAssertEqual(full.wires.count, Circuit.mostWires)
        full.parts = [.init(kind: .lamp, start: place(20, 16))]
        let model = CircuitModel(full)
        model.beginMove()
        model.move(0, to: place(2, 16))
        model.endMove()
        XCTAssertTrue(model.isFull)
        XCTAssertEqual(model.circuit, full)
        XCTAssertFalse(model.canUndo)
        model.isFull = false
        model.connect(place(12, 16), place(16, 16), levelFirst: true)
        XCTAssertTrue(model.isFull)
        XCTAssertEqual(model.circuit, full)
        XCTAssertTrue(model.canSave)
    }

    func testACircuitSurvivesTheManifest() throws {
        var page = paper.newPage()
        page.items = [PageItem(content: .circuit(loop()), center: CGPoint(x: 300, y: 300), size: CGSize(width: 200, height: 160))]
        let decoded = try XCTUnwrap(ManifestCodec.decodePage(ManifestCodec.encodePage(page)))
        XCTAssertEqual(decoded.items.first?.circuit, loop())

        let good = try XCTUnwrap(loop().json.objectValue)
        let far: JSONValue = .object(["kind": .string("lamp"), "x": .number(900), "y": .number(1), "turn": .number(0)])
        let strange: JSONValue = .object(["kind": .string("transistor"), "x": .number(1), "y": .number(1), "turn": .number(0)])
        let damage: [(String, JSONValue)] = [("parts", .array([far])), ("parts", .array([strange])), ("wires", .array([.array([1, 1, 3, 4].map(JSONValue.number))])), ("wires", .null)]
        for (key, value) in damage {
            var broken = good
            broken[key] = value
            var stored = try XCTUnwrap(page.items[0].json.objectValue)
            stored["circuit"] = .object(broken)
            let read = try XCTUnwrap(PageItem(json: .object(stored)))
            XCTAssertEqual(read.content, .unknown, key)
            XCTAssertEqual(read.json, .object(stored), "what can't be read is kept")
        }
    }

    func testAddingAndChangingAreOneUndoStepEach() async throws {
        let root = temporaryRoot(self), manifest = NotebookManifest(title: "Circuits", defaults: paper, pages: [paper.newPage()])
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root), session = EditorSession(document: document)
        document.undoManager.groupsByEvent = false
        func step(_ action: () -> Void) {
            document.undoManager.beginUndoGrouping()
            action()
            document.undoManager.endUndoGrouping()
        }
        session.newCircuit()
        let draft = try XCTUnwrap(session.circuitDraft)
        step { XCTAssertTrue(session.saveCircuit(loop(), from: draft)) }
        let placed = try XCTUnwrap(document.pages[0].items.first)
        XCTAssertEqual(placed.circuit, loop())

        session.selection = ItemSelection(pageID: document.pages[0].id, itemID: placed.id)
        session.editCircuit()
        let change = try XCTUnwrap(session.circuitDraft)
        var larger = loop()
        larger.parts.append(.init(kind: .motor, start: place(12, 4)))
        step { XCTAssertTrue(session.saveCircuit(larger, from: change)) }
        let changed = try XCTUnwrap(document.pages[0].items.first)
        XCTAssertEqual(changed.circuit, larger)
        XCTAssertGreaterThan(changed.size.width, placed.size.width, "it grows, and its parts stay as large as they were")
        XCTAssertEqual(changed.size.width / CircuitArt.frame(of: larger).width, placed.size.width / CircuitArt.frame(of: loop()).width, accuracy: 0.01)
        XCTAssertTrue(session.saveCircuit(larger, from: change))
        XCTAssertEqual(document.pages[0].items.first, changed, "Done with nothing changed leaves it be")
        document.undoManager.undo()
        XCTAssertEqual(document.pages[0].items.first?.circuit, loop())
        document.undoManager.undo()
        XCTAssertTrue(document.pages[0].items.isEmpty)
        XCTAssertFalse(session.saveCircuit(larger, from: change))
    }

    func testACircuitThatGrowsStaysOnThePage() async throws {
        let size = CircuitArt.size(of: loop(), room: CircuitArt.room(on: PageSize.letter.points))
        var page = paper.newPage()
        page.items = [PageItem(content: .circuit(loop()), center: CGPoint(x: page.size.width - size.width / 2, y: size.height / 2), size: size)]
        let root = temporaryRoot(self), manifest = NotebookManifest(title: "Edge", defaults: paper, pages: [page])
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root), session = EditorSession(document: document)
        session.selection = ItemSelection(pageID: page.id, itemID: page.items[0].id)
        session.editCircuit()
        var larger = loop()
        larger.parts.append(.init(kind: .motor, start: place(12, 12)))
        let draft = try XCTUnwrap(session.circuitDraft)
        XCTAssertTrue(session.saveCircuit(larger, from: draft))
        let item = try XCTUnwrap(document.pages[0].items.first)
        XCTAssertGreaterThan(item.size.width, size.width)
        XCTAssertLessThanOrEqual(item.center.x + item.size.width / 2, page.size.width + 0.01)
        XCTAssertGreaterThanOrEqual(item.center.y - item.size.height / 2, -0.01)
    }

    func testEveryPartIsDrawnAndLabelsHaveRoom() {
        let plain = Circuit(parts: [.init(kind: .resistor, start: place(4, 4), turn: 1)])
        var labelled = plain
        labelled.parts[0].label = "a long label beside it"
        XCTAssertGreaterThan(CircuitArt.frame(of: labelled).width, CircuitArt.frame(of: plain).width + 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 60, height: 40)
        let empty = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in }
        var seen = Set<Data>()
        for kind in Circuit.Kind.allCases {
            let data = UIGraphicsImageRenderer(size: size, format: format).pngData { CircuitArt.drawSample(kind, zigzags: false, in: $0.cgContext, size: size, onDark: false) }
            XCTAssertNotEqual(data, empty, kind.rawValue)
            XCTAssertTrue(seen.insert(data).inserted, "\(kind.rawValue) looks like another part")
        }
        for size in [CGSize(width: 24, height: 24), CGSize(width: 1, height: 1), CGSize(width: 900, height: 700)] {
            _ = UIGraphicsImageRenderer(size: size, format: format).image { CircuitArt.draw(loop(), in: $0.cgContext, rect: CGRect(origin: .zero, size: size)) }
        }
        XCTAssertTrue(loop().spoken.contains(Circuit.Kind.resistor.title))
    }
}
