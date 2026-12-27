import PencilKit
import XCTest
@testable import OwlLuna

/// What was sent, one after another.
private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    var bodies: [String] { lock.withLock { all } }
    func add(_ body: String) { lock.withLock { all.append(body) } }
}

/// Circled maths, from OpenAI's reply to a checked answer on the page. Nothing here reaches the network.
@MainActor
final class SolveTests: XCTestCase {
    private func roots(_ values: String...) -> SolveAnswer {
        SolveAnswer(kind: .solutions, solutions: values.map { .init(variable: "x", latex: $0) }, latex: "")
    }

    private func reply(_ text: String, status: String = "completed", type: String = "output_text") throws -> Data {
        let part = type == "refusal" ? ["type": type, "refusal": text] : ["type": type, "text": text]
        return try JSONSerialization.data(withJSONObject: ["status": status, "output": [["type": "reasoning"], ["type": "message", "content": [part]]]])
    }

    private func client(_ data: Data, status: Int = 200, seen: @escaping @Sendable (URLRequest) -> Void = { _ in }) -> SolveClient {
        SolveClient(key: "sk-test-0000000000000000") { request in
            seen(request)
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func failure(_ work: () async throws -> Void) async -> SolveError? {
        do { try await work(); return nil } catch { return error as? SolveError }
    }

    func testTheCheckerRunsInTheApp() async {
        let checker = SolveChecker.shared
        var status = await checker.check("x^2-5x+6=0", roots("2", "3")).status
        XCTAssertEqual(status, .checked)
        status = await checker.check("x^2-5x+6=0", roots("2")).status
        XCTAssertEqual(status, .mismatch)
        status = await checker.check("\\int x\\,dx", SolveAnswer(kind: .other, solutions: [], latex: "x")).status
        XCTAssertEqual(status, .unchecked)
    }

    func testReadsAndSolves() async throws {
        let read = try await client(reply(#"{"status":"math","latex":"$x^2=4$"}"#)).read([Data([1])])
        XCTAssertEqual(read, "x^2=4")
        let text = #"{"answer":{"kind":"solutions","solutions":[{"variable":"x","latex":"2"},{"variable":"x","latex":"-2"}],"latex":""},"steps":[{"text":"Take roots.","latex":"x=\\pm 2"}]}"#
        let found = try await client(reply(text)).solve("x^2=4")
        XCTAssertEqual(found.answer, roots("2", "-2"))
        XCTAssertEqual(found.steps.count, 1)
    }

    func testWrittenLinesComeBackForEachPicture() async throws {
        let two = [Data([1]), Data([2])]
        let lines = try await client(reply(#"{"pieces":[{"kind":"math","lines":["$x^2=4$"," "]},{"kind":"math","lines":[]}]}"#)).transcribe(two)
        XCTAssertEqual(lines, [["x^2=4"], []])
        let chemistry = try await client(reply(#"{"pieces":[{"kind":"drawing","lines":["C-C"]},{"kind":"math","lines":["H-O-H"]}]}"#)).transcribe(two)
        XCTAssertEqual(chemistry, [nil, nil], "a structure is a drawing, even one read as maths")
        let short = try client(reply(#"{"pieces":[{"kind":"math","lines":["x"]}]}"#))
        let found = await failure { _ = try await short.transcribe(two) }
        XCTAssertEqual(found, .badReply, "there is no telling which picture it is about")
        let none = try await short.transcribe([])
        XCTAssertTrue(none.isEmpty)
    }

    func testEveryReadingSettlesCharactersThatLookAlike() async throws {
        let seen = Seen(), pictures = [Data([1])]
        let client = client(Data(), status: 502) { request in seen.add(String(decoding: request.httpBody ?? Data(), as: UTF8.self)) }
        _ = await failure { _ = try await client.read(pictures) }
        _ = await failure { _ = try await client.transcribe(pictures) }
        _ = await failure { _ = try await client.readWork(pictures) }
        XCTAssertEqual(seen.bodies.count, 3)
        for body in seen.bodies {
            XCTAssertTrue(body.contains("write 1 and not i unless the problem plainly uses i"))
            XCTAssertTrue(body.contains("A character that is clear stays as it is"), "or a mistake would be hidden")
        }
    }

    func testTheKeyIsOnlyInTheHeader() async throws {
        let sent = expectation(description: "sent")
        let client = client(try reply(#"{"status":"math","latex":"x"}"#)) { request in
            XCTAssertEqual(request.url?.host(), "api.openai.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-0000000000000000")
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertFalse(body.contains("sk-test"))
            XCTAssertTrue(body.contains("\"store\":false"))
            sent.fulfill()
        }
        _ = try await client.read([Data([1])])
        await fulfillment(of: [sent], timeout: 1)
    }

    func testSaysWhatWentWrong() async throws {
        func error(_ status: Int, _ code: String) -> SolveError { SolveClient.failure(status, Data(#"{"error":{"code":"\#(code)"}}"#.utf8)) }
        XCTAssertEqual(error(401, "invalid_api_key"), .wrongKey)
        XCTAssertEqual(error(429, "credit_balance_exhausted"), .noCredit)
        XCTAssertEqual(error(429, "project_spend_limit_exceeded"), .spendLimit)
        XCTAssertEqual(error(429, "rate_limit_exceeded"), .busy)
        XCTAssertEqual(error(404, "model_not_found"), .noModel)
        XCTAssertEqual(SolveClient.failure(502, Data("<html>".utf8)), .server(502))
        let refused = try client(reply("No", type: "refusal")), cut = try client(reply("{", status: "incomplete")), odd = try client(reply("[]"))
        let none = try client(reply(#"{"status":"no_math","latex":""}"#))
        var found = await failure { _ = try await refused.solve("1") }
        XCTAssertEqual(found, .refused)
        found = await failure { _ = try await cut.solve("1") }
        XCTAssertEqual(found, .tooLong)
        found = await failure { _ = try await odd.solve("1") }
        XCTAssertEqual(found, .badReply)
        found = await failure { _ = try await none.read([Data([1])]) }
        XCTAssertEqual(found, .noMath)
        for text in [#"{"status":"chemistry","latex":""}"#, #"{"status":"math","latex":"O=C=O"}"#] {
            let chemistry = try client(reply(text))
            found = await failure { _ = try await chemistry.read([Data([1])]) }
            XCTAssertEqual(found, .chemistry)
        }
    }

    func testTheAnswerStaysOnThePageAndLosesItsCheckWhenEdited() throws {
        let page = CGSize(width: 612, height: 792)
        let solved = SolvedProblem(problem: "x^2=4", answer: roots("2", "-2"), steps: [], check: SolveCheck(status: .checked, reason: ""))
        for ink in [CGRect(x: 40, y: 60, width: 200, height: 40), CGRect(x: 400, y: 740, width: 200, height: 40), CGRect(x: 0, y: 0, width: 612, height: 792)] {
            let item = PageItem.solution(solved, near: ink, pageSize: page)
            let frame = CGRect(x: item.center.x - item.size.width / 2, y: item.center.y - item.size.height / 2, width: item.size.width, height: item.size.height)
            XCTAssertTrue(CGRect(origin: .zero, size: page).contains(frame), "\(frame)")
        }
        var item = PageItem.solution(solved, near: CGRect(x: 40, y: 60, width: 200, height: 40), pageSize: page)
        let label = solved.check.label
        XCTAssertTrue(try XCTUnwrap(item.text).string.hasSuffix(label))
        XCTAssertTrue(try XCTUnwrap(item.text).hasFormulas)
        item = try XCTUnwrap(PageItem(json: item.json))
        var box = try XCTUnwrap(item.text)
        box.string = "$$x = 5$$\n" + label
        item.content = .text(box)
        item.dropCheckAfterEdit()
        XCTAssertEqual(item.text?.string, "$$x = 5$$")
        XCTAssertNil(item.raw["solve"])
    }

    func testTheCheckGoesHoweverTheAnswerIsEdited() {
        let solved = SolvedProblem(problem: "x^2=4", answer: roots("2"), steps: [], check: SolveCheck(status: .checked, reason: ""))
        let label = solved.check.label
        for (typed, left) in [("$$x = 2$$\n\(label) so it works", "$$x = 2$$\nso it works"), (label, ""), ("\n" + label, ""), ("a \(label)\n", "a\n"), ("b", "b")] {
            var item = PageItem.solution(solved, near: CGRect(x: 40, y: 60, width: 200, height: 40), pageSize: CGSize(width: 612, height: 792))
            item.content = .text(TextBox(string: typed))
            item.dropCheckAfterEdit()
            XCTAssertEqual(item.text?.string, left)
        }
    }

    func testTicksStayOnTheirLinesWhenTheCheckGoes() {
        let solved = SolvedProblem(problem: "x^2=4", answer: roots("2"), steps: [], check: SolveCheck(status: .checked, reason: ""))
        var item = PageItem.solution(solved, near: CGRect(x: 40, y: 60, width: 200, height: 40), pageSize: CGSize(width: 612, height: 792))
        var box = TextBox(string: "$$x = 2$$\n\(solved.check.label)\nfirst\nsecond")
        box.checked = [2]
        item.content = .text(box)
        item.dropCheckAfterEdit()
        XCTAssertEqual(item.text?.string, "$$x = 2$$\nfirst\nsecond")
        XCTAssertEqual(item.text?.checked, [1])
    }

    func testTheAnswerKeepsOffOtherWriting() {
        let page = CGSize(width: 612, height: 792), ink = CGRect(x: 40, y: 300, width: 150, height: 40), next = CGRect(x: 40, y: 350, width: 150, height: 40)
        let solved = SolvedProblem(problem: "x^2=4", answer: roots("2"), steps: [], check: SolveCheck(status: .checked, reason: ""))
        let item = PageItem.solution(solved, near: ink, pageSize: page, writing: [ink, next], items: [CGRect(origin: .zero, size: page)])
        let frame = CGRect(x: item.center.x - item.size.width / 2, y: item.center.y - item.size.height / 2, width: item.size.width, height: item.size.height)
        XCTAssertFalse(frame.intersects(ink))
        XCTAssertFalse(frame.intersects(next))
    }

    func testNothingBreaksOutOfItsFormula() {
        XCTAssertEqual(SolveAnswer.clean("5\\ "), "5")
        XCTAssertEqual(SolveAnswer.clean("5\\\\"), "5\\\\")
        XCTAssertEqual(SolveAnswer.clean("$$x$\n+1$"), "x +1")
        let box = TextBox(string: "$$\(SolveAnswer.clean("5\\$ ")) $$\nChecked")
        XCTAssertEqual(MathRun.find(in: box.string as NSString).map(\.source), ["5 "])
    }

    func testAPaidAnswerIsKept() async throws {
        let data = try reply(#"{"answer":{"kind":"solutions","solutions":[{"variable":"x","latex":"2"}],"latex":""},"steps":[]}"#)
        let model = SolveModel(ink: [], client: { [client = client(data)] in client })
        model.problem = "x=2"
        model.solve()
        for _ in 0..<200 where model.phase == .solving { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.phase, .solved)
        XCTAssertEqual(model.solved?.check.status, .checked)
        model.editProblem()
        XCTAssertTrue(model.canGoBack)
        model.problem = "x=3"
        XCTAssertFalse(model.canGoBack)
        model.problem = "x=2"
        model.goBack()
        XCTAssertEqual(model.phase, .solved)
    }

    func testKeys() {
        XCTAssertEqual(SolveKey.tidied("  sk-proj-abcdefghijklmnop\n"), "sk-proj-abcdefghijklmnop")
        XCTAssertNil(SolveKey.tidied("hello"))
        XCTAssertNil(SolveKey.tidied("sk-abc def ghi jkl mno pqr"))
        XCTAssertNil(SolveKey.tidied("sk-abcdefghijklmnopq\nX-Other: 1"))
    }

    func testPaleInkIsDrawnDark() throws {
        let points = [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 50)].enumerated().map {
            PKStrokePoint(location: $0.element, timeOffset: Double($0.offset), size: CGSize(width: 6, height: 6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .yellow), path: PKStrokePath(controlPoints: points, creationDate: .now))
        XCTAssertNotNil(SolveInk.png(of: PKDrawing(strokes: [stroke])).flatMap(UIImage.init(data:)))
        XCTAssertNil(SolveInk.png(of: PKDrawing()))
    }
}
