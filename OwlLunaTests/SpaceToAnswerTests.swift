import PDFKit
import PencilKit
import XCTest
@testable import OwlLuna

/// Answers as OpenAI would, and keeps what was sent.
private final class FakeReader: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String] = []
    /// Given what was sent and how many came before it. Nil for a server's failure.
    private let answer: @Sendable (String, Int) -> String?

    init(_ answer: @escaping @Sendable (String, Int) -> String?) { self.answer = answer }

    var sent: [String] { lock.withLock { bodies } }

    var client: SolveClient {
        SolveClient(key: "sk-test-0000000000000000") { [self] request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            let before = lock.withLock { () -> Int in
                bodies.append(body)
                return bodies.count - 1
            }
            guard let text = answer(body, before) else {
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 502, httpVersion: nil, headerFields: nil)!)
            }
            let message: [String: Any] = ["type": "message", "content": [["type": "output_text", "text": text]]]
            let reply: [String: Any] = ["status": "completed", "output": [message]]
            return (try JSONSerialization.data(withJSONObject: reply), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
}

/// Room for answers on a PDF of questions: where a page can be cut, how its pieces are laid out, and what then draws, reads and undoes them.
@MainActor
final class SpaceToAnswerTests: XCTestCase {
    private let size = PageSize.letter.points

    /// Where the four questions of a sheet begin; they are one line each.
    private static let questions: [CGFloat] = [120, 150, 180, 210]

    /// A sheet with a title, four questions close together and a page number, `count` times over.
    private func sheet(_ count: Int = 1, border: Bool = false, in folder: URL) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).pdf"
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).writePDF(to: folder.appending(path: name)) { context in
            for page in 1...count {
                context.beginPage()
                ("Exercise sheet" as NSString).draw(at: CGPoint(x: 72, y: 60), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 20)])
                for (index, y) in Self.questions.enumerated() {
                    ("\(index + 1). Question number \(index + 1) here" as NSString).draw(at: CGPoint(x: 72, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
                }
                ("\(page)" as NSString).draw(at: CGPoint(x: 302, y: 748), withAttributes: [.font: UIFont.systemFont(ofSize: 11)])
                if border { UIBezierPath(rect: CGRect(x: 30, y: 30, width: 552, height: 740)).stroke() }
            }
        }
        return name
    }

    /// One page with `draw` on it.
    private func sheet(in folder: URL, _ draw: (CGContext) -> Void) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).pdf"
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).writePDF(to: folder.appending(path: name)) { context in
            context.beginPage()
            draw(context.cgContext)
        }
        return name
    }

    private func write(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 12) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size)])
    }

    private func spread(_ file: String, assets: URL, columns: Bool = false) throws -> PageSpread {
        try XCTUnwrap(PageSpread(try XCTUnwrap(PageSpacer.gaps(on: page(file), assets: assets)), columns: columns))
    }

    /// Whether a line printed at `y` is on these pages once, at its own size.
    private func isOnce(_ y: CGFloat, x: CGFloat = 72, in pages: [[PDFSlice]]) -> Bool {
        let shown = pages.compactMap { $0.onPage(CGRect(x: x, y: y + 4, width: 100, height: 6)) }
        return shown.count == 1 && abs(shown[0].height - 6) < 0.01
    }

    private func page(_ file: String, _ index: Int = 0) -> NotebookPage {
        var page = NotebookPage(background: .pdf(file: file, index: index), paperColor: .white, size: size)
        page.hasPDFLinksRead = true
        return page
    }

    private func slice(_ y: CGFloat, _ height: CGFloat, to target: CGFloat) -> PDFSlice {
        PDFSlice(source: CGRect(x: 0, y: y, width: size.width, height: height), target: CGRect(x: 0, y: target, width: size.width, height: height))
    }

    /// The place right below each question.
    private func places(_ spread: PageSpread) throws -> [Int] {
        try Self.questions.map { y in try XCTUnwrap(spread.places.indices.first { spread.places[$0].gap.top > y + 6 }) }
    }

    private func pixels(_ page: NotebookPage, assets: URL) throws -> [UInt8] {
        let image = PageRenderer.image(of: page, ink: PKDrawing(), assets: assets, width: size.width, scale: 1)
        let cg = try XCTUnwrap(image.cgImage)
        var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &pixels, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return pixels
    }

    // MARK: Cutting and laying out

    func testAPageIsCutBetweenItsLinesAndNowhereElse() throws {
        let assets = temporaryRoot(self).url, page = page(try sheet(in: assets))
        let gaps = try XCTUnwrap(PageSpacer.gaps(on: page, assets: assets))
        XCTAssertEqual(gaps.size, size)
        XCTAssertNil(gaps.lane)
        for y in Self.questions {
            XCTAssertFalse(gaps.across.contains { $0.top < y + 7 && $0.bottom > y + 7 }, "the line at \(y) stays whole")
        }
        let spread = try XCTUnwrap(PageSpread(gaps))
        XCTAssertEqual(Set(try places(spread)).count, 4)
        XCTAssertGreaterThan(spread.foot, 600, "the page's number stays at its foot")
    }

    func testRoomIsLeftBelowAQuestionAndNothingElseChanges() throws {
        let assets = temporaryRoot(self).url, page = page(try sheet(in: assets))
        let spread = try XCTUnwrap(PageSpread(try XCTUnwrap(PageSpacer.gaps(on: page, assets: assets)))), places = try places(spread)
        XCTAssertNil(spread.pages([:]))
        XCTAssertNil(spread.pages([places[0]: 4]), "there is that much already")
        let one = try XCTUnwrap(spread.pages([places[0]: 100]))
        XCTAssertEqual(one.count, 1)
        let first = try XCTUnwrap(one[0].onPage(CGRect(x: 72, y: 122, width: 100, height: 10))), second = try XCTUnwrap(one[0].onPage(CGRect(x: 72, y: 152, width: 100, height: 10)))
        XCTAssertEqual(first.minY, 122, accuracy: 0.01)
        XCTAssertEqual(second.minY, 152 + 100 - spread.places[places[0]].gap.height, accuracy: 0.01, "what was blank counts as part of the room")
        XCTAssertEqual(try XCTUnwrap(one[0].onPage(CGRect(x: 302, y: 750, width: 6, height: 8))).minY, 750, accuracy: 0.01)

        let several = try XCTUnwrap(spread.pages(Dictionary(uniqueKeysWithValues: places.map { ($0, 300) })))
        XCTAssertGreaterThan(several.count, 1)
        for y in Self.questions + [60] {
            let shown = several.compactMap { $0.onPage(CGRect(x: 72, y: y + 4, width: 100, height: 6)) }
            XCTAssertEqual(shown.count, 1, "everything is there once")
            XCTAssertEqual(shown.first?.height ?? 0, 6, accuracy: 0.01, "at its own size")
        }
        for slices in several {
            for slice in slices { XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01).contains(slice.target)) }
        }
    }

    func testABorderRunsOnThroughTheRoom() throws {
        let assets = temporaryRoot(self).url, plain = page(try sheet(border: true, in: assets))
        let spread = try XCTUnwrap(PageSpread(try XCTUnwrap(PageSpacer.gaps(on: plain, assets: assets)))), places = try places(spread)
        var page = plain
        page.pdfSlices = try XCTUnwrap(spread.pages([places[1]: 200]))[0]
        let shown = try pixels(page, assets: assets), width = Int(size.width)
        for y in 60..<766 {
            let darkest = (27...33).map { shown[(y * width + $0) * 4] }.min() ?? 255
            XCTAssertLessThan(darkest, 200, "the border has a hole at \(y)")
        }
    }

    func testAListWithoutBlankLinesHasAPlaceUnderEachQuestion() throws {
        let assets = temporaryRoot(self).url, lines = (0..<12).map { 100 + CGFloat($0) * 14.4 }
        let file = try sheet(in: assets) { _ in for (index, y) in lines.enumerated() { write("\(index + 1)) Expand (x + 2)(y - 5) fully, giving every step.", 72, y) } }
        let spread = try spread(file, assets: assets)
        let places = lines.compactMap { y in spread.places.indices.first { spread.places[$0].gap.middle > y + 11 } }
        XCTAssertEqual(Set(places).count, 12)
        let pages = try XCTUnwrap(spread.pages(Dictionary(uniqueKeysWithValues: places.map { ($0, 104) })))
        XCTAssertGreaterThan(pages.count, 1)
        for y in lines { XCTAssertTrue(isOnce(y, in: pages), "the line at \(y)") }
    }

    func testWhatStandsAtTheFootStaysThere() throws {
        let assets = temporaryRoot(self).url
        let file = try sheet(in: assets) { ctx in
            write("1. Solve this", 72, 100)
            write("2. And solve this", 72, 130)
            ctx.fill(CGRect(x: 60, y: 744, width: 492, height: 1))
            write("4", 302, 750, size: 9)
            // As at the edge of a scan.
            ctx.fill(CGRect(x: 0, y: 787, width: size.width, height: 5))
        }
        let spread = try spread(file, assets: assets), first = try XCTUnwrap(spread.places.indices.first { spread.places[$0].gap.top > 106 })
        let pages = try XCTUnwrap(spread.pages([first: 150]))
        XCTAssertEqual(pages.count, 1)
        for y in [CGFloat(743), 752, 788] { XCTAssertEqual(try XCTUnwrap(pages[0].onPage(CGRect(x: 302, y: y, width: 4, height: 3))).minY, y, accuracy: 0.01) }
    }

    func testTheLastLineOfAFullPageGetsRoomToo() throws {
        let assets = temporaryRoot(self).url, lines = stride(from: CGFloat(60), through: 720, by: 30).map { $0 }
        let file = try sheet(in: assets) { _ in for (index, y) in lines.enumerated() { write("\(index + 1). Work this out", 72, y) } }
        let spread = try spread(file, assets: assets), last = try XCTUnwrap(spread.places.indices.last)
        XCTAssertGreaterThan(spread.places[last].gap.top, 728)
        let pages = try XCTUnwrap(spread.pages(Dictionary(uniqueKeysWithValues: spread.places.indices.map { ($0, 78) })))
        for y in lines { XCTAssertTrue(isOnce(y, in: pages), "the line at \(y)") }
        let shown = try XCTUnwrap(pages.last?.onPage(CGRect(x: 72, y: 724, width: 100, height: 6)))
        XCTAssertLessThan(shown.maxY, size.height - 70, "it isn't taken for the page's number")
    }

    func testPalePrintBelowTheLastQuestionIsKept() throws {
        let assets = temporaryRoot(self).url, rules = (0..<5).map { 250 + CGFloat($0) * 26 }
        let file = try sheet(in: assets) { ctx in
            write("1. Solve this", 72, 100)
            write("2. Write about it", 72, 200)
            ctx.setFillColor(gray: 0.87, alpha: 1)
            for y in rules { ctx.fill(CGRect(x: 72, y: y, width: 468, height: 1)) }
        }
        let spread = try spread(file, assets: assets), first = try XCTUnwrap(spread.places.indices.first { spread.places[$0].gap.top > 106 })
        let pages = try XCTUnwrap(spread.pages([first: 160]))
        for y in rules { XCTAssertEqual(pages.compactMap { $0.onPage(CGRect(x: 72, y: y, width: 468, height: 1)) }.count, 1, "the rule at \(y)") }
    }

    func testTwoColumnsOutOfStepAreCutEachOnTheirOwn() throws {
        let assets = temporaryRoot(self).url, lines = (0..<9).map { 60 + CGFloat($0) * 30 }
        // Only the upper part of the page has anything on it.
        let file = try sheet(in: assets) { _ in
            for (index, y) in lines.enumerated() {
                write("\(index + 1). Factorise x² - 9x + 20", 60, y)
                write("\(index + 10). Expand (x + 3)(x - 8)", 324, y + 13)
            }
        }
        let spread = try spread(file, assets: assets, columns: true)
        XCTAssertEqual(spread.rows.map(\.count).max(), 2)
        var wanted: [Int: CGFloat] = [:]
        let columns = try XCTUnwrap(spread.rows.first { $0.count == 2 })
        for (column, top) in zip(columns, [CGFloat(0), 13]) {
            let places = spread.strands[column].places
            for y in lines {
                let below = y + top + 11
                wanted[try XCTUnwrap(places.first { spread.places[$0].gap.middle > below })] = 104
            }
        }
        XCTAssertEqual(wanted.count, 18, "each question has a place of its own")
        let pages = try XCTUnwrap(spread.pages(wanted))
        for y in lines {
            XCTAssertTrue(isOnce(y, in: pages))
            XCTAssertTrue(isOnce(y + 13, x: 330, in: pages))
        }
    }

    func testAPaleHintBetweenQuestionsStaysWholeAndIsDrawnOnce() throws {
        let assets = temporaryRoot(self).url
        let file = try sheet(in: assets) { ctx in
            write("1. Solve this", 72, 100)
            write("2. And solve this", 72, 160)
            UIBezierPath(rect: CGRect(x: 30, y: 30, width: 552, height: 730)).stroke()
            // Small and grey, as a hint is: nothing in it is as long as a rule.
            ctx.setFillColor(gray: 0.87, alpha: 1)
            for x in stride(from: 80, to: 200, by: 9) { ctx.fill(CGRect(x: x, y: 122, width: 6, height: 8)) }
        }
        let spread = try spread(file, assets: assets), first = try XCTUnwrap(spread.places.indices.first { spread.places[$0].gap.top > 106 })
        XCTAssertFalse(spread.places[first].gap.isBlank)
        let pages = try XCTUnwrap(spread.pages([first: 150])), slices = pages.flatMap { $0 }
        XCTAssertEqual(slices.filter { !$0.isStrip && $0.source.minY <= 122 && $0.source.maxY >= 130 }.count, 1, "in one piece")
        XCTAssertFalse(slices.contains { $0.isStrip && $0.source.minY < 130 && $0.source.maxY > 122 && $0.source.minX < 200 && $0.source.maxX > 80 }, "and not drawn out")
        XCTAssertTrue(slices.contains(where: \.isStrip), "the border runs on")
    }

    func testAFullLineBelowTwoColumnsIsNeverTorn() throws {
        let assets = temporaryRoot(self).url, below: [CGFloat] = [300, 330, 360]
        let file = try sheet(in: assets) { ctx in
            for row in 0..<7 {
                for x in [60, 330] { ctx.fill(CGRect(x: x, y: 60 + row * 30, width: 200, height: 9)) }
            }
            // Words, with a space between two of them right in the middle of the lane.
            for y in below { for x in [60, 180, 297] { ctx.fill(CGRect(x: CGFloat(x), y: y, width: x == 180 ? 113 : x == 60 ? 116 : 250, height: 9)) } }
        }
        let spread = try spread(file, assets: assets, columns: true)
        XCTAssertEqual(spread.rows.map(\.count).max(), 2)
        let pages = try XCTUnwrap(spread.pages(Dictionary(uniqueKeysWithValues: spread.places.indices.map { ($0, 78) })))
        for y in below {
            let whole = pages.flatMap { $0 }.filter { !$0.isStrip && $0.source.minY <= y && $0.source.maxY >= y + 9 }
            XCTAssertEqual(whole.map(\.source.width), [size.width], "the line at \(y)")
        }
    }

    func testPartsThatMeetLeaveNoSeam() throws {
        let assets = temporaryRoot(self).url
        let file = try sheet(in: assets) { ctx in
            ctx.setFillColor(gray: 0.5, alpha: 1)
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        var page = page(file)
        page.pdfSlices = [slice(0, 200.4, to: 0), slice(200.4, size.height - 200.4, to: 200.4)]
        let shown = try pixels(page, assets: assets), width = Int(size.width), grays = (190..<210).map { shown[($0 * width + 300) * 4] }
        XCTAssertLessThanOrEqual(Int(grays.max() ?? 0) - Int(grays.min() ?? 0), 1)
    }

    func testAContentsEntryFindsItsOwnColumn() throws {
        let assets = temporaryRoot(self).url, file = try sheet(in: assets), plain = page(file), half = size.width / 2
        func part(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat, to target: CGFloat) -> PDFSlice {
            PDFSlice(source: CGRect(x: x, y: y, width: half, height: height), target: CGRect(x: x, y: target, width: half, height: height))
        }
        let pages = plain.spread(over: [[part(0, 0, 170, to: 0), part(half, 0, size.height, to: 0)], [part(0, 170, size.height - 170, to: 36)]])
        let printed = try XCTUnwrap(PDFDocument(url: assets.appending(path: file))?.page(at: 0))
        func shown(_ x: CGFloat, _ y: CGFloat) -> UUID? { pages.showing(PDFDestination(page: printed, at: CGPoint(x: x, y: size.height - y)), on: printed) }
        XCTAssertEqual(shown(50, 300), pages[1].id)
        XCTAssertEqual(shown(400, 300), pages[0].id)
        XCTAssertEqual(shown(50, 60), pages[0].id)
    }

    func testOneSliceOfAllOfItDrawsThePageAsItIs() throws {
        let assets = temporaryRoot(self).url, plain = page(try sheet(border: true, in: assets))
        var whole = plain
        whole.pdfSlices = [slice(0, size.height, to: 0)]
        XCTAssertEqual(try pixels(plain, assets: assets), try pixels(whole, assets: assets))
    }

    // MARK: What is kept

    func testSlicesAreKeptWithThePageAndTellPicturesOfItApart() throws {
        let plain = page("a.pdf")
        XCTAssertTrue(plain.pdfSlices.isEmpty)
        var cut = plain
        cut.pdfSlices = [slice(0, 200, to: 0), slice(200, 100, to: 400)]
        XCTAssertEqual(cut.duplicated().pdfSlices, cut.pdfSlices)
        XCTAssertNotEqual(cut.appearanceKey, plain.appearanceKey)
        XCTAssertNotEqual(HandwritingIndexer.header(for: cut), HandwritingIndexer.header(for: plain))
        XCTAssertEqual(HandwritingIndexer.header(for: plain), "#ink:none+pdf\n", "what was read before there were slices stays current")
        cut.pdfSlices = []
        XCTAssertEqual(cut, plain)
    }

    func testTheFirstPageStaysThePageAndLinksGoWithTheirPrint() {
        var page = page("a.pdf")
        page.inkHash = "x"
        func link(_ y: CGFloat) -> PageItem {
            var item = PageItem(content: .link(PageLink(.web(URL(string: "https://example.com")!))), center: CGPoint(x: 100, y: y), size: CGSize(width: 50, height: 10))
            item.isPDFLink = true
            return item
        }
        page.items = [link(100), link(250)]
        let pages = page.spread(over: [[slice(0, 200, to: 0)], [slice(200, 592, to: 36)]])
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].id, page.id)
        XCTAssertNotEqual(pages[1].id, page.id)
        XCTAssertNil(pages[1].inkHash)
        XCTAssertEqual(pages.map { $0.items.map(\.center.y) }, [[100], [86]])
        XCTAssertTrue(pages.allSatisfy(\.hasPDFLinksRead), "they aren't read from the PDF a second time")
    }

    func testOnlyTheWordsAPageShowsAreOnIt() throws {
        let assets = temporaryRoot(self).url, file = try sheet(in: assets)
        let sheet = try XCTUnwrap(PDFDocument(url: assets.appending(path: file))?.page(at: 0))
        // Question 1 where it was, question 2 further down; the others are on another page.
        let slices = [slice(0, 142, to: 0), slice(142, 30, to: 442)]
        let text = try XCTUnwrap(PDFText.string(on: sheet, pageSize: size, slices: slices))
        XCTAssertTrue(text.contains("number 2"))
        XCTAssertFalse(text.contains("number 3"))
        XCTAssertEqual(PDFText.word(on: sheet, at: CGPoint(x: 105, y: 457), pageSize: size, slices: slices)?.text, "Question")
        XCTAssertNil(PDFText.word(on: sheet, at: CGPoint(x: 105, y: 300), pageSize: size, slices: slices), "in the room between them")
        let found = NotebookFind.pdfRects(for: SearchQuery("number"), on: sheet, pageSize: size, slices: slices)
        XCTAssertEqual(found.rects.count, 2)
        XCTAssertEqual(found.rects.map(\.midY).max() ?? 0, 457, accuracy: 5)
        let line = PDFText.line(on: sheet, under: stride(from: CGFloat(75), through: 180, by: 5).map { CGPoint(x: $0, y: 457) }, pageSize: size, slices: slices)
        XCTAssertEqual(line?.midY ?? 0, 457, accuracy: 5)
    }

    // MARK: Asking

    /// Room below the first question on every page.
    private func room(_ rows: Int, on page: NotebookPage, assets: URL, columns: Bool = false) throws -> String {
        let spread = try XCTUnwrap(PageSpread(try XCTUnwrap(PageSpacer.gaps(on: page, assets: assets))))
        return #"{"columns":\#(columns),"places":[{"line":\#(try places(spread)[0] + 1),"rows":\#(rows)}]}"#
    }

    func testEachPageIsAskedAboutAndSpreadOut() async throws {
        let assets = temporaryRoot(self).url, file = try sheet(5, in: assets), pages = (0..<5).map { page(file, $0) }
        let answer = try room(20, on: pages[0], assets: assets), reader = FakeReader { _, _ in answer }
        let spacer = PageSpacer(), found = await spacer.run(pages, assets: assets, client: reader.client)
        XCTAssertEqual(reader.sent.count, 5)
        XCTAssertNil(found.error)
        XCTAssertEqual(found.pieces.count, 5)
        XCTAssertEqual(spacer.done, 5)
        XCTAssertFalse(spacer.isWorking)
        XCTAssertEqual(found.pages(for: pages).filter { page in pages.contains { $0.id == page.id } }.map(\.id), pages.map(\.id), "in their order")
        XCTAssertTrue(found.pages(for: pages).allSatisfy { !$0.pdfSlices.isEmpty })
        XCTAssertTrue(reader.sent.contains { $0.contains("The beginning of the page after") })
    }

    func testAPageWithNoQuestionsStaysAsItIs() async throws {
        let assets = temporaryRoot(self).url, page = page(try sheet(in: assets))
        let found = await PageSpacer().run([page], assets: assets, client: FakeReader { _, _ in #"{"columns":false,"places":[]}"# }.client)
        XCTAssertTrue(found.pieces.isEmpty)
        XCTAssertNil(found.error)
        XCTAssertTrue(found.missed.isEmpty)
        XCTAssertEqual(found.pages(for: [page]), [page])
    }

    func testALineThatIsntThereIsNoAnswer() async throws {
        let assets = temporaryRoot(self).url, page = page(try sheet(in: assets))
        let found = await PageSpacer().run([page], assets: assets, client: FakeReader { _, _ in #"{"columns":false,"places":[{"line":99,"rows":4}]}"# }.client)
        XCTAssertEqual(found.missed, [page.id])
        XCTAssertNil(found.error, "it was about this page, not the connection")
    }

    func testAPageWithNowhereToCutItIsToldApartFromOneWithRoomEnough() async throws {
        let assets = temporaryRoot(self).url, reader = FakeReader { _, _ in #"{"columns":false,"places":[]}"# }
        // No row of it is free.
        let file = try sheet(in: assets) { ctx in
            for column in 0..<60 {
                for row in 0..<27 { ctx.fill(CGRect(x: 20 + column * 9, y: row * 30 + column % 3 * 10, width: 6, height: 20)) }
            }
        }
        let page = page(file)
        let found = await PageSpacer().run([page], assets: assets, client: reader.client)
        XCTAssertEqual(found.uncut, [page.id])
        XCTAssertNil(found.error)
        XCTAssertTrue(reader.sent.isEmpty, "nothing to pay for")
        let empty = NotebookPage(background: .pdf(file: try sheet(in: assets) { _ in }, index: 0), paperColor: .white, size: size)
        let none = await PageSpacer().run([empty], assets: assets, client: reader.client)
        XCTAssertTrue(none.uncut.isEmpty)
    }

    func testBeingStoppedIsntTakenForAnAnswer() async throws {
        let assets = temporaryRoot(self).url, page = page(try sheet(in: assets)), spacer = PageSpacer()
        let client = SolveClient(key: "sk-test-0000000000000000") { _ in
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        let running = Task { await spacer.run([page], assets: assets, client: client) }
        await waitUntil { spacer.isWorking }
        spacer.cancel()
        let found = await running.value
        XCTAssertTrue(found.isStopped)
        XCTAssertNil(found.error)
        XCTAssertTrue(found.pieces.isEmpty)
    }

    func testAFailureStopsTheRestAndKeepsWhatThereIs() async throws {
        let assets = temporaryRoot(self).url, file = try sheet(9, in: assets), pages = (0..<9).map { page(file, $0) }
        let answer = try room(10, on: pages[0], assets: assets), reader = FakeReader { _, before in before < 3 ? answer : nil }
        let found = await PageSpacer().run(pages, assets: assets, client: reader.client)
        XCTAssertEqual(found.error, .server(502))
        XCTAssertEqual(found.pieces.count, 3)
        XCTAssertLessThan(reader.sent.count, 9)
    }

    // MARK: In a notebook

    private func makeDocument(_ count: Int) async throws -> NotebookDocument {
        let root = temporaryRoot(self)
        var manifest = NotebookManifest(title: "Sheet", defaults: PageDefaults(template: .blank, paperColor: .white, pageSize: .letter), pages: [])
        let package = NotebookPackage(root: root, id: manifest.id)
        let folder = temporaryRoot(self).url, source = folder.appending(path: try sheet(count, in: folder))
        let file = try await package.importAsset(from: source, ext: "pdf")
        manifest.pages = (0..<count).map { page(file, $0) }
        try await package.create(manifest)
        return try await NotebookDocument.open(manifest.id, root: root)
    }

    func testOneUndoPutsThePagesBackAndRedoSpreadsThemAgain() async throws {
        let document = try await makeDocument(3), original = document.pages
        document.undoManager.groupsByEvent = false
        let halves = [[slice(0, 400, to: 0)], [slice(400, 392, to: 0)]]
        let pieces = [original[0].id: original[0].spread(over: halves), original[2].id: original[2].spread(over: halves)]
        document.undoManager.beginUndoGrouping()
        XCTAssertTrue(document.replacePages(pieces, actionName: "Space to Answer"))
        document.undoManager.endUndoGrouping()
        let spread = document.pages
        XCTAssertEqual(spread.count, 5)
        XCTAssertEqual([spread[0].id, spread[2].id, spread[3].id], original.map(\.id))

        document.undoManager.undo()
        XCTAssertEqual(document.pages, original)
        XCTAssertFalse(document.undoManager.canUndo)
        document.undoManager.redo()
        XCTAssertEqual(document.pages, spread)
        XCTAssertFalse(document.replacePages([UUID(): original], actionName: "Space to Answer"), "a page that isn't there")
    }

    func testPagesWithSomethingOnThemAreLeftAlone() async throws {
        let document = try await makeDocument(4), ids = document.pages.map(\.id)
        _ = await document.ink(ids[0])
        document.canvasDidChangeInk(ids[0], to: PKDrawing(strokes: [dot(at: CGPoint(x: 100, y: 300))]))
        document.updatePage(ids[1], actionName: "Add") { $0.items = [PageItem(content: .link(PageLink(.web(URL(string: "https://example.com")!))), center: CGPoint(x: 9, y: 9), size: CGSize(width: 9, height: 9))] }
        document.updatePage(ids[2], actionName: "Add") { $0.pdfSlices = [PDFSlice(source: CGRect(x: 0, y: 0, width: 9, height: 9), target: CGRect(x: 0, y: 0, width: 9, height: 9))] }
        let found = await document.untouchedPDFPages(0..<4)
        XCTAssertEqual(found.map(\.id), [ids[3]])
    }
}
