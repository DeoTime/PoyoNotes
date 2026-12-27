import PencilKit
import XCTest
@testable import OwlLuna

/// A circled table, from its cells to statistics and onto the page.
@MainActor
final class StatsTests: XCTestCase {
    private func data(_ values: Double...) -> [Stats.Point] { values.map { Stats.Point(x: $0, y: 1) } }

    func testOneVariable() throws {
        let summary = try XCTUnwrap(Stats.summary(of: data(9, 2, 4, 5, 4, 7, 4, 5)))
        XCTAssertEqual(summary.count, 8)
        XCTAssertEqual(summary.mean, 5, accuracy: 1e-12)
        XCTAssertEqual(summary.median, 4.5)
        XCTAssertEqual(summary.modes, [4])
        XCTAssertEqual(summary.populationDeviation, 2, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(summary.sampleDeviation), 2.13809, accuracy: 1e-5)
        XCTAssertEqual(summary.lower, 4)
        XCTAssertEqual(summary.upper, 6)
        let odd = try XCTUnwrap(Stats.summary(of: data(1, 2, 3, 4, 5, 6, 7)))
        XCTAssertEqual([odd.lower, odd.median, odd.upper], [2, 4, 6], "the middle value is in neither half")
        XCTAssertEqual(odd.modes, [])
    }

    func testFewValues() throws {
        XCTAssertNil(Stats.summary(of: []))
        let one = try XCTUnwrap(Stats.summary(of: data(3)))
        XCTAssertNil(one.sampleDeviation)
        XCTAssertNil(one.lower)
        XCTAssertEqual(one.modes, [])
        XCTAssertEqual(try XCTUnwrap(Stats.summary(of: data(3, 3))).modes, [3])
        XCTAssertEqual(try XCTUnwrap(Stats.summary(of: data(1, 1, 2, 2, 3))).modes, [1, 2])
        XCTAssertEqual(try XCTUnwrap(Stats.summary(of: data(0.1, 0.1, 0.1))).populationDeviation, 0)
    }

    func testFrequenciesAreTheListTheyStandFor() {
        let counted = [Stats.Point(x: 1, y: 3), Stats.Point(x: 9, y: 0), Stats.Point(x: 2, y: 2), Stats.Point(x: 5, y: 1)]
        XCTAssertEqual(Stats.summary(of: counted), Stats.summary(of: data(1, 1, 1, 2, 2, 5)))
        let table = StatsTable([.init(name: "x", cells: ["1", "2", "3"]), .init(name: "f", cells: ["2", "-1", "1.5"])])
        XCTAssertEqual(table.likelyKind, .frequencies)
        XCTAssertEqual(table.numbers(.frequencies, x: 0, y: 1).wrong, [.init(row: 1, column: 1), .init(row: 2, column: 1)])
    }

    func testLineOfBestFit() throws {
        let line = try XCTUnwrap(Stats.fit([0, 1, 2, 5].map { Stats.Point(x: $0, y: 2 * $0 + 1) }))
        XCTAssertEqual(try XCTUnwrap(line.slope), 2, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(line.intercept), 1, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(line.r), 1, accuracy: 1e-12)
        let upright = try XCTUnwrap(Stats.fit([Stats.Point(x: 0.1, y: 1), Stats.Point(x: 0.1, y: 2), Stats.Point(x: 0.1, y: 4)]))
        XCTAssertNil(upright.slope)
        XCTAssertNil(upright.r)
        let flat = try XCTUnwrap(Stats.fit([Stats.Point(x: 1, y: 0.3), Stats.Point(x: 2, y: 0.3)]))
        XCTAssertEqual(flat.slope, 0)
        XCTAssertEqual(flat.intercept, 0.3)
        XCTAssertNil(flat.r)
        XCTAssertNil(Stats.fit([Stats.Point(x: 1, y: 1)]))
    }

    func testReadingCells() {
        let read: [(String, Double)] = [("-3", -3), ("\u{2212}3", -3), ("1/2", 0.5), ("1,200", 1200), (" 2.5 ", 2.5), (".5", 0.5), ("+4", 4), ("-1/4", -0.25)]
        for (text, value) in read { XCTAssertEqual(Stats.number(text), value, text) }
        for text in ["", "10\u{2013}20", "10-20", "45%", "1,20", "x", "1/0", "1/2/3", "1e5", "nan", "inf", "0x10", "1 2"] { XCTAssertNil(Stats.number(text), text) }
    }

    func testATableIsEvenedOutAndEmptyRowsPassedOver() {
        var table = StatsTable([.init(name: "$x$", cells: ["1", "2", "", "4"]), .init(name: "y", cells: ["2", " 4 "]), .init(name: "", cells: [])])
        XCTAssertEqual(table.columns.count, 2)
        XCTAssertEqual(table.columns[0].name, "x")
        XCTAssertEqual(table.columns[1].cells, ["2", "4", "", ""])
        XCTAssertEqual(table.numbers(.single, x: 0, y: 1).points.map(\.x), [1, 2, 4])
        let pairs = table.numbers(.pairs, x: 0, y: 1)
        XCTAssertEqual(pairs.points.count, 2)
        XCTAssertEqual(pairs.wrong, [.init(row: 3, column: 1)], "half a pair is a mistake to put right")
        table[.init(row: 3, column: 1)] = "8"
        table[.init(row: 40, column: 9)] = "8"
        XCTAssertEqual(table.numbers(.pairs, x: 0, y: 1).points.last, Stats.Point(x: 4, y: 8))
        XCTAssertEqual(table[.init(row: 40, column: 0)], "")
        table.removeRow(2)
        table.addRow()
        XCTAssertEqual(table.columns.map(\.cells.count), [4, 4])
        XCTAssertEqual(StatsTable([.init(name: "", cells: ["1", "2"])]).likelyKind, .single)
        XCTAssertEqual(StatsTable([.init(name: "h", cells: ["1", "2"]), .init(name: "w", cells: ["1", "2"])]).likelyKind, .pairs)
    }

    func testEveryValueIsInOneBarAndEdgesGoRight() {
        XCTAssertEqual((0..<5).map(Stats.width), [1, 2, 2.5, 5, 10])
        XCTAssertEqual(Stats.width(-1), 0.5, accuracy: 1e-12)
        let tenths = Stats.bars(of: data(0.1, 0.2, 0.3, 0.3, 0.4), step: -4)
        XCTAssertEqual(tenths.map(\.count), [1, 1, 2, 1])
        for values in [data(2, 4, 4, 4, 5, 5, 7, 9), data(5), data(0, 0), data(-3, -1, 2), data(1e14, 1e14 + 1, 1e14 + 2), data(0.001, 900)] {
            let bars = Stats.bars(of: values, step: Stats.likelyStep(for: values))
            XCTAssertEqual(bars.reduce(0) { $0 + $1.count }, Double(values.count))
            XCTAssertLessThan(bars.count, 30)
        }
        XCTAssertEqual(Stats.bars(of: data(0, 1000), step: 0), [], "too many to draw")
    }

    func testNumbersInWords() {
        XCTAssertEqual([5, -0.5, 2.138089, 1_200, 0, 0.0001234, 1e-15].map(Stats.text), ["5", "-0.5", "2.1381", "1200", "0", "0.0001234", "0"])
        let rows = Stats.rows(.pairs, [Stats.Point(x: 0, y: -1), Stats.Point(x: 1, y: 1)])
        XCTAssertTrue(rows.contains { $0.value == "y = 2x − 1" })
    }

    func testAWrongCellHoldsTheResultsBack() async throws {
        let reply = #"{"status":"table","columns":[{"name":"h","cells":["1","2","3"]},{"name":"w","cells":["2","4","6?"]}]}"#
        let message: [String: Any] = ["type": "message", "content": [["type": "output_text", "text": reply]]]
        let answer: [String: Any] = ["status": "completed", "output": [message]]
        let data = try JSONSerialization.data(withJSONObject: answer)
        let client = SolveClient(key: "sk-test-0000000000000000") { request in
            (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let model = StatsModel(ink: [PKDrawing(strokes: [stroke(from: .zero, to: CGPoint(x: 40, y: 40))])], client: { client })
        model.read()
        await waitUntil { model.table.rows == 3 }
        XCTAssertEqual(model.kind, .single, "the second column isn't all numbers")
        model.kind = .pairs
        XCTAssertEqual(model.wrong, [.init(row: 2, column: 1)])
        XCTAssertTrue(model.rows.isEmpty)
        model.table[.init(row: 2, column: 1)] = "6"
        XCTAssertTrue(model.rows.contains { $0.value == "y = 2x" })
        let picture = try XCTUnwrap(StatsChart(model: model).picture(width: 320))
        XCTAssertEqual(picture.size.width, 320, accuracy: 1)
        XCTAssertGreaterThan(picture.size.height, 200)
    }

    func testTheChartAndItsNumbersGoOnThePageTogether() async throws {
        let defaults = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter)
        let manifest = NotebookManifest(title: "Data", defaults: defaults, pages: [defaults.newPage()]), root = temporaryRoot(self)
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        let document = try await NotebookDocument.open(manifest.id, root: root)
        let page = CircledPage(canAdd: true, size: CGSize(width: 612, height: 792), room: { _ in CGPoint(x: 40, y: 100) }, add: { _, _ in true })
        let items = PageItem.stats([.init(name: "Mean", value: "5"), .init(name: "Median", value: "4.5")], file: "a.png", size: CGSize(width: 320, height: 200), on: page)
        document.updateItems(onPage: document.pages[0].id, actionName: "Add Stats") { $0.add(items) }
        XCTAssertEqual(document.pages[0].items.map { $0.assetFile ?? $0.text?.string }, ["a.png", "Mean: 5\nMedian: 4.5"])
        let picture = items[0], words = items[1]
        XCTAssertLessThan(picture.center.y + picture.size.height / 2, words.center.y - words.size.height / 2, "one under the other")
        document.undoManager.undo()
        XCTAssertFalse(document.pages[0].hasItems)
    }
}
