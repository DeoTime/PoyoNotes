import XCTest
import PencilKit
@testable import OwlLuna

/// Graphs: working out a function, finding its points, making one in the sheet, and keeping it on a page.
@MainActor
final class GraphTests: XCTestCase {
    private let paper = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter)

    private func program(_ code: String, _ letters: [Graph.Letter] = []) throws -> GraphProgram {
        try XCTUnwrap(GraphProgram(code, letters: letters), code)
    }

    private func points(_ code: String, in window: Graph.Window = .usual()) throws -> GraphPoints {
        let f = try program(code)
        return GraphMath.points(f, runs: GraphMath.runs(f, in: window), in: window)
    }

    private func parabola(_ value: Double = 1.5) -> Graph {
        Graph(functions: [.init(latex: "y=ax^{2}", code: "$a x 2 ^ *")], letters: [.init(name: "a", value: value)])
    }

    private func item(_ graph: Graph, at centre: CGPoint = CGPoint(x: 300, y: 300)) -> PageItem {
        PageItem(content: .graph(graph), center: centre, size: CGSize(width: 320, height: 240))
    }

    private func makeDocument() async throws -> NotebookDocument {
        let root = temporaryRoot(self)
        let manifest = NotebookManifest(title: "Functions", defaults: paper, pages: [paper.newPage()])
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        document.undoManager.groupsByEvent = false
        return document
    }

    private func step(_ document: NotebookDocument, _ action: () -> Void) {
        document.undoManager.beginUndoGrouping()
        action()
        document.undoManager.endUndoGrouping()
    }

    // MARK: Working out

    func testEveryStepIsWorkedOut() throws {
        let values: [(code: String, x: Double, y: Double)] = [
            ("x", 3, 3), ("2.5", 3, 2.5), ("1e3", 0, 1000), ("pi", 0, .pi), ("e", 0, M_E), ("x 1 +", 3, 4), ("x 1 -", 3, 2), ("x 2 *", 3, 6), ("x 2 /", 3, 1.5),
            ("x 2 ^", -3, 9), ("x neg", 3, -3), ("x abs", -3, 3), ("x sqrt", 9, 3), ("x sin", .pi / 2, 1), ("x cos", 0, 1), ("x tan", .pi / 4, 1),
            ("x sec", 0, 1), ("x csc", .pi / 2, 1), ("x cot", .pi / 4, 1), ("x arcsin", 1, .pi / 2), ("x arccos", 1, 0), ("x arctan", 1, .pi / 4),
            ("x ln", M_E, 1), ("x exp", 1, M_E), ("x 2 root", 16, 4), ("x 3 root", -8, -2), ("x 5 root", -32, -2), ("x 4 root", 16, 2),
            ("x 2 3 rootq", -8, 4), ("x 1 3 rootq", -8, -2), ("x -1 3 rootq", 8, 0.5),
        ]
        for value in values { XCTAssertEqual(try program(value.code)(value.x), value.y, accuracy: 1e-12, value.code) }
        XCTAssertFalse(try program("x 4 root")(-16).isFinite, "an even root of a negative number has no height")
        XCTAssertFalse(try program("1 x /")(0).isFinite)
        XCTAssertEqual(try program("$a x 2 ^ * $b +", [.init(name: "a", value: 2), .init(name: "b", value: -1)])(3), 17)
    }

    func testCodeThatCannotRunIsRefused() {
        for code in ["", "+", "x +", "x x", "x foo", "$a", "nan", "inf", "0x10", "x 2 rootq", String(repeating: "x ", count: 70) + String(repeating: "+ ", count: 69)] {
            XCTAssertNil(GraphProgram(code, letters: []), code)
        }
    }

    // MARK: Curves

    func testACurveBreaksOnlyWhereItHasABreak() throws {
        func runs(_ code: String) throws -> [[SIMD2<Double>]] { GraphMath.runs(try program(code), in: .usual()) }
        XCTAssertEqual(try runs("1 x 2 - /").count, 2)
        XCTAssertEqual(try runs("x tan").count, 7)
        XCTAssertEqual(try runs("1000 x 9 ^ *").count, 1, "steep isn't broken")
        let root = try runs("x sqrt")
        XCTAssertEqual(root.count, 1)
        XCTAssertEqual(try XCTUnwrap(root.first?.first).x, 0, accuracy: 1e-9, "it begins on the axis, not at the next sample")
        XCTAssertTrue(try runs("0 x x * - 1 - sqrt").isEmpty)
    }

    func testZerosAndTurningPoints() throws {
        let two = try points("x 2 ^ 5 x * - 6 +")
        XCTAssertEqual(two.roots.map(\.x), [2, 3])
        XCTAssertEqual(two.turns, [GraphPoint(x: 2.5, y: -0.25, isTurn: true, isExact: true)])
        XCTAssertEqual(two.all.first, GraphPoint(x: 0, y: 6, isExact: true), "where it meets the vertical axis")
        XCTAssertEqual(try points("x 2 - 2 ^").all.last, GraphPoint(x: 2, y: 0, isRoot: true, isTurn: true, isExact: true), "it touches the axis there")
        let corner = try points("x 1 - abs 2 -")
        XCTAssertEqual(corner.roots.map(\.x), [-1, 3])
        XCTAssertEqual(corner.turns.map(\.x), [1])
        XCTAssertEqual(try points("3").all, [GraphPoint(x: 0, y: 3, isExact: true)])
        XCTAssertTrue(try points("1 x 2 - /").roots.isEmpty, "a break isn't a zero")
        let surd = try XCTUnwrap(points("x 2 ^ 2 -").roots.last)
        XCTAssertEqual(surd.label, "≈ (1.41, 0)")
        XCTAssertFalse(surd.isExact)
        XCTAssertTrue(try points("x sin", in: .init(minX: -1e6, maxX: 1e6, minY: -2, maxY: 2)).isCrowded)
    }

    func testFittingFindsWhatThereIsToSee() throws {
        let thrown = try program("-5 x 2 ^ * 20 x * +")
        XCTAssertFalse(GraphMath.shows([thrown], in: .usual()))
        let window = GraphMath.fitted([thrown])
        XCTAssertTrue(window.contains(x: 0, y: 0) && window.contains(x: 2, y: 20) && window.contains(x: 4, y: 0))
        XCTAssertEqual(GraphMath.fitted([try program("x")]), .usual())
    }

    func testAWindowStaysWithinWhatCanBeSaved() throws {
        var graph = parabola()
        for _ in 0..<400 { graph.window = graph.window.zoomed(by: 10, x: 0.9, y: 0.1) }
        XCTAssertGreaterThan(graph.window.width, 0)
        XCTAssertNotNil(Graph(json: graph.json))
        for _ in 0..<400 { graph.window = graph.window.zoomed(by: 0.1).moved(x: 5, y: -5) }
        XCTAssertNotNil(Graph(json: graph.json))
        XCTAssertNoThrow(try graph.json.serialized())
        graph.window = .init(minX: .nan, maxX: .infinity, minY: 4, maxY: -4)
        graph.letters = [.init(name: "a", value: .infinity, low: .nan, high: 0)]
        XCTAssertNoThrow(try graph.json.serialized())
        XCTAssertNotNil(Graph(json: graph.json))
    }

    func testNumbersAreWrittenShort() {
        XCTAssertEqual([0, 1, -2.5, 0.1 * 3, 1e-9, 2.5e7].map(GraphNumber.text), ["0", "1", "−2.5", "0.3", "1×10⁻⁹", "2.5×10⁷"])
        XCTAssertEqual(GraphNumber.read("−2,5"), -2.5)
        XCTAssertNil(GraphNumber.read("-"))
        XCTAssertNil(GraphNumber.read("nan"))
        XCTAssertEqual(GraphNumber.stepped(1.2345, over: 20), 1.2)
        XCTAssertEqual(GraphNumber.stepped(0.012345, over: 0.2), 0.012)
    }

    func testAnEquationWithoutAHeightIsADifference() {
        for latex in ["x^{2}-5x+6=0", "\\sin(x)=\\frac{1}{2}"] { XCTAssertTrue(Graph.Function(latex: latex, code: "x").isDifference, latex) }
        for latex in ["y=x^{2}", "f(x)=2x", "x^{2}", "h=-5t^{2}", "x+1=y"] { XCTAssertFalse(Graph.Function(latex: latex, code: "x").isDifference, latex) }
    }

    // MARK: On a page

    func testAGraphSurvivesTheManifest() throws {
        var page = paper.newPage()
        page.items = [item(parabola()), PageItem(content: .sticker("star"), center: CGPoint(x: 90, y: 90), size: CGSize(width: 64, height: 64))]
        // What a newer version might keep inside.
        var items = try XCTUnwrap(page.extra["items"]?.arrayValue), stored = try XCTUnwrap(items[0].objectValue)
        var inside = try XCTUnwrap(stored["graph"]?.objectValue)
        inside["shading"] = .string("under")
        stored["graph"] = .object(inside)
        items[0] = .object(stored)
        page.extra["items"] = .array(items)

        var decoded = try XCTUnwrap(ManifestCodec.decodePage(ManifestCodec.encodePage(page)))
        XCTAssertEqual(decoded.items[0].graph, parabola())
        XCTAssertEqual(decoded.items[0].size, CGSize(width: 320, height: 240))
        XCTAssertFalse(decoded.items[0].isOverInk, "it can be written on")
        decoded.items[1].center.x = 200
        XCTAssertEqual(decoded.items[0].json["graph"]?["shading"], .string("under"), "moving something else leaves the graph as it was")
    }

    func testADamagedGraphIsKeptAndNotDrawn() throws {
        let good = try XCTUnwrap(parabola().json.objectValue), function = try XCTUnwrap(good["functions"]?.arrayValue?.first)
        let letter: JSONValue = .object(["name": .string("a"), "value": .number(1), "low": .number(5), "high": .number(-5)])
        let damage: [(String, JSONValue)] = [("view", .array([])), ("view", .array(["a", "b", "c", "d"].map(JSONValue.string))),
                                            ("view", .array([1, -1, 0, 1].map(JSONValue.number))), ("letters", .array([letter])), ("functions", .array([])),
                                            ("functions", .array(Array(repeating: function, count: 7)))]
        for (key, value) in damage {
            var broken = good
            broken[key] = value
            var stored = try XCTUnwrap(item(parabola()).json.objectValue)
            stored["graph"] = .object(broken)
            let read = try XCTUnwrap(PageItem(json: .object(stored)))
            XCTAssertEqual(read.content, .unknown, key)
            XCTAssertEqual(read.json, .object(stored), key)
        }
    }

    func testASliderChangesTheThumbnailsKeyAndScalingKeepsTheShape() {
        var page = paper.newPage()
        page.items = [item(parabola(1))]
        let key = page.appearanceKey
        page.items = page.items.map { old in
            var item = old
            item.content = .graph(parabola(2))
            return item
        }
        XCTAssertNotEqual(page.appearanceKey, key)
        let large = item(parabola()).scaled(by: 1.5, limit: 2000)
        XCTAssertEqual(large.size.width / large.size.height, 4.0 / 3, accuracy: 0.001)
        XCTAssertEqual(large.graph, parabola())
    }

    func testAddingAndChangingAreOneUndoStepEach() async throws {
        let document = try await makeDocument(), session = EditorSession(document: document)
        session.newGraph()
        let draft = try XCTUnwrap(session.graphDraft)
        step(document) { XCTAssertTrue(session.saveGraph(parabola(1), from: draft)) }
        let placed = try XCTUnwrap(document.pages[0].items.first)
        XCTAssertEqual(placed.graph, parabola(1))

        session.selection = ItemSelection(pageID: document.pages[0].id, itemID: placed.id)
        session.editGraph()
        let change = try XCTUnwrap(session.graphDraft)
        XCTAssertEqual(change.graph, parabola(1))
        step(document) { XCTAssertTrue(session.saveGraph(parabola(3), from: change)) }
        XCTAssertEqual(document.pages[0].items.map(\.graph), [parabola(3)])
        XCTAssertEqual(document.undoManager.undoActionName, "Edit Graph")
        document.undoManager.undo()
        XCTAssertEqual(document.pages[0].items.map(\.graph), [parabola(1)])
        document.undoManager.undo()
        XCTAssertTrue(document.pages[0].items.isEmpty)
        XCTAssertFalse(session.saveGraph(parabola(4), from: change), "the graph went away while it was being changed")
    }

    // MARK: Drawing

    /// The colour of one pixel, counted from the top left.
    private func pixel(_ image: UIImage, x: Int, y: Int) throws -> [UInt8] {
        let cgImage = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cgImage, in: CGRect(x: -x, y: y - cgImage.height + 1, width: cgImage.width, height: cgImage.height))
        return Array(bytes.prefix(3))
    }

    private func drawn(_ graph: Graph, _ size: CGSize = CGSize(width: 320, height: 240), onDark: Bool = false) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { GraphArt.draw(graph, in: $0.cgContext, rect: CGRect(origin: .zero, size: size), onDark: onDark) }
    }

    func testTheCurveIsDrawnInItsColourOnItsOwnPaper() throws {
        // y = 3 runs level, at 7.5 - 3 of the 15 units down.
        let graph = Graph(functions: [.init(latex: "y=3", code: "3", tint: .tomato)], showsPoints: false)
        let red = try pixel(drawn(graph), x: 300, y: 72)
        XCTAssertTrue(red[0] > 150 && red[2] < 110, "\(red) isn't tomato")
        XCTAssertEqual(try pixel(drawn(graph), x: 300, y: 205), [255, 255, 255])
        XCTAssertLessThan(try pixel(drawn(graph, onDark: true), x: 300, y: 205)[0], 80)
        for size in [CGSize(width: 24, height: 18), CGSize(width: 1, height: 1), CGSize(width: 1200, height: 900)] { _ = drawn(parabola(), size) }
    }

    func testAPDFHoldsShapesAndAnSVGHoldsTheGraph() throws {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792), image = Data("/Subtype /Image".utf8), assets = FileManager.default.temporaryDirectory
        let picture = UIGraphicsPDFRenderer(bounds: page).pdfData { $0.beginPage(); drawn(parabola()).draw(at: .zero) }
        let graph = UIGraphicsPDFRenderer(bounds: page).pdfData {
            $0.beginPage()
            PageItemRenderer.draw([item(parabola())], pageSize: page.size, assets: assets, in: $0.cgContext, size: page.size)
        }
        XCTAssertGreaterThan(graph.count, 1000)
        if picture.range(of: image) != nil { XCTAssertNil(graph.range(of: image), "the curve stays sharp in print") }

        var sheet = paper.newPage()
        let empty = PageSVG.data(for: sheet, ink: PKDrawing(), assets: assets, title: "Page")
        sheet.items = [item(parabola())]
        XCTAssertGreaterThan(PageSVG.data(for: sheet, ink: PKDrawing(), assets: assets, title: "Page").count, empty.count + 1000)
    }

    func testVoiceOverHearsThePoints() {
        let graph = Graph(functions: [.init(latex: "y=x^{2}-5x+6", code: "x 2 ^ 5 x * - 6 +")])
        XCTAssertTrue(graph.spokenPoints.contains("2") && graph.spokenPoints.contains("(2.5, −0.25)"), graph.spokenPoints)
        XCTAssertTrue(graph.spoken.hasPrefix("Graph of"), graph.spoken)
    }

    // MARK: Calculus and inequalities

    private func parabolaWithWork() -> Graph {
        Graph(functions: [.init(latex: "y=x^{2}", code: "x 2 ^"), .init(latex: "y<x+2", code: "x 2 +", tint: .moss, side: .below)],
              tangent: .init(function: 0, x: 1), area: .init(function: 0, from: 0, to: 3))
    }

    func testTangentsAndAreasAreMeasured() throws {
        let window = Graph.Window.usual()
        let line = try XCTUnwrap(GraphMath.tangent(try program("x 3 ^"), at: 2, in: window))
        XCTAssertEqual(line.slope, 12, accuracy: 1e-7)
        XCTAssertEqual(line.y, 8)
        XCTAssertEqual(try XCTUnwrap(GraphMath.tangent(try program("x sin"), at: 0, in: window)).slope, 1, accuracy: 1e-9)
        let untouched: [(String, Double)] = [("x abs", 0), ("x sqrt", 0), ("1 x /", 0), ("x 3 root", 0), ("x sqrt", -1)]
        for (code, x) in untouched {
            XCTAssertNil(GraphMath.tangent(try program(code), at: x, in: window), "\(code) has no tangent at \(x)")
        }
        let level: [(String, Double)] = [("x 4 3 rootq", 0), ("x 5 3 rootq", 0), ("x x abs *", 0), ("x 4 3 rootq x +", 1)]
        for (code, slope) in level {
            XCTAssertEqual(try XCTUnwrap(GraphMath.tangent(try program(code), at: 0, in: window), code).slope, slope, accuracy: 1e-6, code)
        }
        XCTAssertEqual(try XCTUnwrap(GraphMath.area(try program("x 2 ^"), from: 0, to: 3)), 9, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(GraphMath.area(try program("x 2 ^"), from: 3, to: 0)), -9, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(GraphMath.area(try program("x sin"), from: 0, to: 2 * .pi)), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(GraphMath.area(try program("x sqrt"), from: 0, to: 4)), 16.0 / 3, accuracy: 1e-8)
        XCTAssertEqual(GraphMath.area(try program("0"), from: -1, to: 1), 0)
        let broken: [(String, Double, Double)] = [("1 x /", -1, 2), ("x tan", 0, 3), ("x sqrt", -1, 1), ("1 x /", -1.2, 2), ("1 x 0.3 - /", 0.1, 0.5)]
        for (code, from, to) in broken {
            XCTAssertNil(GraphMath.area(try program(code), from: from, to: to), "\(code) has a break")
        }
        let steep = try XCTUnwrap(GraphMath.area(try program("x exp"), from: -50, to: 30))
        XCTAssertEqual(steep / exp(30), 1, accuracy: 1e-9, "a steep curve has no break")
        XCTAssertEqual(GraphNumber.measured(2.0000000001).text, "2")
        XCTAssertFalse(GraphNumber.measured(1.0 / 3).isExact)
    }

    func testWhereCurvesMeet() {
        XCTAssertEqual(parabolaWithWork().crossings, [GraphPoint(x: -1, y: 1, isExact: true), GraphPoint(x: 2, y: 4, isExact: true)])
        let same = Graph(functions: [.init(latex: "y=x", code: "x"), .init(latex: "y=1x", code: "1 x *")])
        XCTAssertTrue(same.crossings.isEmpty, "one on top of the other has no place where it meets it")
        let thirds = Graph(functions: [.init(latex: "y=(x+1)/3", code: "x 1 + 3 /"), .init(latex: "y=x/3+1/3", code: "x 3 / 1 3 / +")])
        XCTAssertTrue(thirds.crossings.isEmpty, "nor where they differ by rounding")
        let steep = Graph(functions: [.init(latex: "y=x^{20}", code: "x 20 ^"), .init(latex: "y=x^{20}+x", code: "x 20 ^ x +")])
        XCTAssertEqual(steep.crossings.map(\.x), [0])
        let spoken = parabolaWithWork().spokenPoints
        XCTAssertTrue(spoken.contains("(2, 4)") && spoken.contains("slope 2") && spoken.contains("9"), spoken)
    }

    func testWorkOnAGraphIsStoredAndAnOlderGraphIsAsItWas() throws {
        let graph = parabolaWithWork()
        XCTAssertEqual(Graph(json: graph.json), graph)
        let plain = try XCTUnwrap(parabola().json.objectValue)
        XCTAssertEqual(Set(plain.keys), ["view", "points", "functions", "letters"])
        XCTAssertEqual(plain["functions"]?.arrayValue?.first?.objectValue.map { Set($0.keys) }, ["latex", "x", "code", "tint"])
        let damage: [(String, JSONValue)] = [("tangent", .object(["function": .number(4), "x": .number(1)])), ("area", .object(["function": .number(0)]))]
        for (key, value) in damage {
            var broken = plain
            broken[key] = value
            XCTAssertNil(Graph(json: .object(broken)), key)
        }
        XCTAssertNil(Graph(functions: graph.functions, tangent: .init(function: 0, x: .infinity)).tangent)
    }

    func testAnInequalityIsShadedOnItsSide() throws {
        func graph(_ side: Graph.Side) -> Graph { Graph(functions: [.init(latex: "y", code: "0", tint: .tomato, side: side)], showsPoints: false) }
        // Well clear of the lines of the grid, above the axis and below it.
        let above = CGPoint(x: 300, y: 72), below = CGPoint(x: 300, y: 200)
        let sides: [(Graph.Side, CGPoint, CGPoint)] = [(.above, above, below), (.upToAndBelow, below, above)]
        for (side, shaded, clear) in sides {
            let image = drawn(graph(side))
            XCTAssertEqual(try pixel(image, x: Int(clear.x), y: Int(clear.y)), [255, 255, 255], side.rawValue)
            let colour = try pixel(image, x: Int(shaded.x), y: Int(shaded.y))
            XCTAssertTrue(colour[0] > colour[2], "\(colour) isn't shaded for \(side.rawValue)")
        }
    }

    func testCalculusFollowsItsRow() async throws {
        let model = GraphModel(latex: "\\begin{cases}y=x^2\\\\y=x\\end{cases}") { source in
            switch source {
            case "y=x^2": GraphReading(latex: "y=x^{2}", x: "x", letters: [], code: "x 2 ^")
            case "y'=2x": GraphReading(latex: "y'=2x", x: "x", letters: [], code: "2 x *")
            default: GraphReading(latex: "y=x", x: "x", letters: [], code: "x")
            }
        } deriver: { source, _ in
            source == "y=x^{2}" ? GraphReading(latex: "y'=2x", x: "x", letters: [], code: "2 x *") : GraphReading(reason: "No.")
        }
        await read(model)
        let first = model.rows[0].id, second = model.rows[1].id
        await model.addDerivative(of: first)
        XCTAssertEqual(model.graph.functions.map(\.latex), ["y=x^{2}", "y'=2x", "y=x"])
        XCTAssertFalse(model.graph.functions[1].isDifference)
        await model.addDerivative(of: second)
        XCTAssertEqual(model.noDerivative, "No.")
        XCTAssertEqual(model.rows.count, 3)

        model.toggleTangent(second)
        model.touch(at: 4)
        model.toggleArea(second)
        model.measure(from: 0, to: 2)
        XCTAssertEqual(model.graph.tangent, Graph.Tangent(function: 2, x: 4))
        XCTAssertEqual(try XCTUnwrap(model.graph.areaValue), 2, accuracy: 1e-9)
        XCTAssertTrue(model.canSave)
        model.remove(first)
        XCTAssertEqual(model.graph.tangent?.function, 1, "it stays with its curve")
        model.toggleArea(second)
        XCTAssertNil(model.graph.area)
        model.remove(second)
        XCTAssertNil(model.graph.tangent)
        XCTAssertNil(model.tangentRow, "the next curve finds a place of its own")

        let reopened = self.model(parabolaWithWork())
        XCTAssertEqual(reopened.graph, parabolaWithWork())
        XCTAssertFalse(reopened.isChanged)
    }

    func testTheScriptReadsInequalitiesAndDerivatives() async throws {
        let shaded = await SolveChecker.shared.graph("y > x^2")
        XCTAssertEqual(shaded.function?.side, .above)
        let slope = await SolveChecker.shared.derivative("y=x^3")
        let latex = try XCTUnwrap(slope.latex)
        XCTAssertEqual(try program(XCTUnwrap(slope.code))(2), 12)
        let again = await SolveChecker.shared.graph(latex)
        XCTAssertEqual(again.code, slope.code, "a derivative can be typed as it is written")

        let model = GraphModel(latex: "y=tx")
        await read(model)
        await model.addDerivative(of: model.rows[0].id)
        await read(model)
        await model.addDerivative(of: model.rows[1].id)
        XCTAssertEqual(model.graph.functions.map(\.code), ["$t x *", "$t", "0"], "each goes along x, as the first does")
    }

    // MARK: The sheet

    /// Reads a few formulas as the script would, without it.
    private func model(_ graph: Graph? = nil, latex: String = "") -> GraphModel {
        GraphModel(graph, latex: latex) { source in
            switch source {
            case "y=ax^2": GraphReading(latex: "y=ax^{2}", x: "x", letters: ["a"], code: "$a x 2 ^ *")
            case "y=bx": GraphReading(latex: "y=bx", x: "x", letters: ["b"], code: "$b x *")
            case "y=100x^2+500": GraphReading(latex: "y=100x^{2}+500", x: "x", letters: [], code: "100 x 2 ^ * 500 +")
            default: GraphReading(reason: "Solve it for y first.")
            }
        }
    }

    private func read(_ model: GraphModel) async {
        for row in model.rows { await model.read(row.id) }
    }

    func testTypingMakesAGraph() async throws {
        let model = model(latex: "y=ax^2")
        XCTAssertFalse(model.canSave)
        await read(model)
        XCTAssertTrue(model.canSave)
        XCTAssertEqual(model.sliders.map(\.name), ["a"])
        model.set("a", to: 25)
        XCTAssertEqual(model.sliders.first, Graph.Letter(name: "a", value: 25, low: -10, high: 25), "a typed value makes room for itself")
        model.slide("a", to: 400)
        XCTAssertEqual(model.sliders.first?.value, 25, "a dragged one doesn't")

        let id = model.rows[0].id
        model.write("x^2+y^2=1", in: id)
        await read(model)
        XCTAssertEqual(model.rows[0].reason, "Solve it for y first.")
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.graph.functions.count, 1, "the last good curve stays while more is typed")
        model.write("y=bx", in: id)
        await read(model)
        XCTAssertEqual(model.sliders.map(\.name), ["b"])
        model.write("y=ax^2", in: id)
        await read(model)
        XCTAssertEqual(model.sliders.first?.value, 25, "a letter that comes back is where it was")
    }

    func testRowsAreAddedColouredAndTakenAway() async {
        let model = model(latex: "\\begin{cases}y=ax^2\\\\y=bx\\end{cases}")
        XCTAssertEqual(model.rows.map(\.text), ["y=ax^2", "y=bx"])
        await read(model)
        XCTAssertEqual(model.graph.functions.count, 2)
        while model.canAdd { model.add() }
        XCTAssertEqual(model.rows.count, Graph.mostFunctions)
        XCTAssertEqual(Set(model.rows.prefix(5).map(\.tint)).count, 5)
        XCTAssertTrue(model.canSave, "rows left empty don't matter")
        for row in model.rows { model.remove(row.id) }
        XCTAssertEqual(model.rows.map(\.text), [""], "there is always one to type in")
        XCTAssertFalse(model.canSave)
    }

    func testANewGraphGoesToItsCurveUntilItIsMoved() async {
        let model = model(latex: "y=100x^2+500")
        await read(model)
        XCTAssertTrue(model.window.contains(x: 0, y: 500))
        let chosen = Graph.Window(minX: 0, maxX: 4, minY: 0, maxY: 3)
        model.show(chosen)
        model.write("y=ax^2", in: model.rows[0].id)
        await read(model)
        XCTAssertEqual(model.window, chosen)

        let saved = self.model(parabola())
        await read(saved)
        XCTAssertFalse(saved.isChanged)
        XCTAssertEqual(saved.graph, parabola())
        saved.set("a", to: 2)
        XCTAssertTrue(saved.isChanged)
    }

    /// The parser itself, in the app's own JavaScriptCore.
    func testTheScriptReadsAFunction() async throws {
        let reading = await SolveChecker.shared.graph("y=ax^2")
        let function = try XCTUnwrap(reading.function, reading.reason ?? "no function")
        XCTAssertEqual(reading.letters, ["a"])
        XCTAssertEqual(try program(function.code, [.init(name: "a", value: 2)])(3), 18)
        let refused = await SolveChecker.shared.graph("x^2+y^2=1")
        XCTAssertNil(refused.function)
        XCTAssertNotNil(refused.reason)
    }
}
