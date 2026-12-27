import PencilKit
import XCTest
@testable import OwlLuna

/// OpenAI's replies, given one after another, and what was sent for them. Nothing reaches the network.
private final class FakeOpenAI: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [Data]
    private var bodies: [String] = []

    convenience init(_ replies: String...) { self.init(all: replies) }

    init(all replies: [String]) {
        self.replies = replies.map { text in
            let message: [String: Any] = ["type": "message", "content": [["type": "output_text", "text": text]]]
            let reply: [String: Any] = ["status": "completed", "output": [message]]
            return (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        }
    }

    var sent: [String] { lock.withLock { bodies } }

    var client: SolveClient {
        SolveClient(key: "sk-test-0000000000000000") { [self] request in
            let data = lock.withLock { () -> Data in
                bodies.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
                return replies.isEmpty ? Data() : replies.removeFirst()
            }
            return (data, HTTPURLResponse(url: request.url!, statusCode: data.isEmpty ? 502 : 200, httpVersion: nil, headerFields: nil)!)
        }
    }
}

/// Something a test's closures change.
@MainActor
private final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Hints, units, and circled working from OpenAI's reading to marks on the page.
@MainActor
final class WorkTests: XCTestCase {
    private let page = CGSize(width: 612, height: 792)

    private func onPage(_ added: @escaping ([PageItem]) -> Bool = { _ in true }) -> CircledPage {
        CircledPage(canAdd: true, size: page, room: { _ in CGPoint(x: 40, y: 400) }, add: { items, _ in added(items) })
    }

    private func checks(_ statuses: LineCheck.Status...) -> [LineCheck] {
        statuses.map { LineCheck(status: $0, reason: "") }
    }

    private func frame(_ item: PageItem) -> CGRect {
        CGRect(x: item.center.x - item.size.width / 2, y: item.center.y - item.size.height / 2, width: item.size.width, height: item.size.height)
    }

    // MARK: Hints

    private let solution = #"""
    {"answer":{"kind":"solutions","solutions":[{"variable":"x","latex":"2"}],"latex":""},"steps":[],
     "hints":[{"text":"Undo what was done to x.","latex":""},{"text":"Take 3 from both sides.","latex":"2x=4"},{"text":"Halve both sides.","latex":"x = 2"}]}
    """#

    func testHintsComeWithTheAnswerAndCostNothingMore() async throws {
        let openAI = FakeOpenAI(solution)
        let model = SolveModel(ink: [], client: { openAI.client })
        model.problem = "2x+3=7"
        model.solve(hinting: true)
        await waitUntil { model.phase != .solving }
        XCTAssertEqual(model.phase, .solved)
        XCTAssertEqual(model.solved?.hints.map(\.latex), ["", "2x=4"], "a hint that says the answer is dropped")
        XCTAssertEqual(model.hintsShown, 1)
        model.nextHint()
        model.nextHint()
        XCTAssertEqual(model.hintsShown, 2)
        model.editProblem()
        model.goBack()
        XCTAssertEqual(model.hintsShown, 2, "going back doesn't give the answer away")
        model.showAnswer()
        XCTAssertNil(model.hintsShown)
        XCTAssertEqual(openAI.sent.count, 1)
    }

    func testTryingAgainStillHints() async throws {
        let failing = FakeOpenAI(), working = FakeOpenAI(solution)
        let openAI = Box(failing)
        let model = SolveModel(ink: [], client: { openAI.value.client })
        model.problem = "2x+3=7"
        model.solve(hinting: true)
        await waitUntil { model.phase != .solving }
        XCTAssertEqual(model.phase, .failed)
        openAI.value = working
        model.tryAgain()
        await waitUntil { model.phase != .solving }
        XCTAssertEqual(model.hintsShown, 1)
    }

    func testAnAnswerWithoutHintsIsStillAnAnswer() async throws {
        let reply = #"{"answer":{"kind":"expression","solutions":[],"latex":"5"},"steps":[]}"#
        let found = try await FakeOpenAI(reply).client.solve("2+3")
        XCTAssertEqual(found.hints, [])
        XCTAssertEqual(found.answer.latex, "5")
    }

    func testAHintIsTheAnswerOnlyWhenItSaysAllOfIt() {
        let two = SolveAnswer(kind: .solutions, solutions: [.init(variable: "x", latex: "2")], latex: "")
        for (text, latex, isGiven) in [("", "x=2", true), ("", "x = 2 \\text{ or } x = 3", true), ("So x = 2.", "", true), ("x = 2 is what is left", "", true),
                                       ("", "x=20", false), ("", "x=2y", false), ("", "x=2.5", false), ("", "x^2=4", false), ("Halve both sides.", "", false)] {
            XCTAssertEqual(two.isGiven(by: SolveStep(text: text, latex: latex)), isGiven, "\(text)\(latex)")
        }
        let sum = SolveAnswer(kind: .expression, solutions: [], latex: "5x")
        XCTAssertTrue(sum.isGiven(by: SolveStep(text: "", latex: "2x+3x=5x")))
        XCTAssertFalse(sum.isGiven(by: SolveStep(text: "", latex: "(2+3)x")))

        func root(_ latex: String) -> SolveAnswer { SolveAnswer(kind: .solutions, solutions: [.init(variable: "x", latex: latex)], latex: "") }
        func value(_ latex: String) -> SolveAnswer { SolveAnswer(kind: .expression, solutions: [], latex: latex) }
        let none = SolveAnswer(kind: .none, solutions: [], latex: ""), all = SolveAnswer(kind: .allReals, solutions: [], latex: "")
        let rows: [(SolveAnswer, String, Bool)] = [
            (root("\\frac{1}{2}"), "So x = 1/2.", true), (root("\\frac{1}{2}"), "This means x is 1/2", true), (root("\\frac{1}{2}"), "x equals \\dfrac{1}{2}", true),
            (root("\\frac{1}{2}"), "x = 1/20", false), (root("-3"), "x = −3", true), (root("-3"), "x is 3 less than zero", false), (root("2"), "x is 20", false),
            (root("2+\\sqrt{3}"), "x = 2 + \\sqrt{3}", true), (root("2"), "x is what you want", false),
            (value("12"), "The answer is 12.", true), (value("12"), "This gives 12", true), (value("12"), "You get: 12", true), (value("12"), "It is 12.5", false),
            (value("12"), "It is 12x", false), (value("12"), "Multiply by 12.", false), (value("2"), "Divide both sides by 2.", false), (value("2"), "2 is a factor of both.", false),
            (none, "This has no real solutions.", true), (none, "There are No Real Roots", true), (none, "Look at the discriminant.", false),
            (all, "It is true for every real number.", true), (all, "Both sides are the same, so it is always true", true), (all, "Expand both sides.", false),
        ]
        for (answer, text, isGiven) in rows {
            XCTAssertEqual(answer.isGiven(by: SolveStep(text: text, latex: "")), isGiven, text)
        }
        XCTAssertTrue(none.isGiven(by: SolveStep(text: "", latex: "\\text{No real solutions}")))
    }

    // MARK: Units

    func testAValueGoesIntoItsProblemWithoutTouchingUnits() {
        XCTAssertEqual(SolveAnswer.putting("4", for: "m", in: "3m+2\\mathrm{m/s}=v_m"), "3\\left(4\\right)+2\\mathrm{m/s}=v_m")
        XCTAssertEqual(SolveAnswer.putting("4", for: "t", in: "\\frac{t}{2}\\times t^2"), "\\frac{\\left(4\\right)}{2}\\times \\left(4\\right)^2")
        XCTAssertEqual(SolveAnswer.putting("4", for: "\\theta", in: "\\theta+t"), "\\left(4\\right)+t")
        XCTAssertEqual(SolveAnswer.putting("4", for: "v", in: "v_1+v"), "v_1+\\left(4\\right)")
        for odd in ["x\\", "\\mathrm{x", "x_", "\\{x"] { _ = SolveAnswer.putting("4", for: "x", in: odd) }
    }

    func testAnAnswerWithTheWrongUnitsSaysSoOnThePage() {
        var solved = SolvedProblem(problem: "x", answer: SolveAnswer(kind: .expression, solutions: [], latex: "20\\mathrm{m}"), steps: [],
                                   check: SolveCheck(status: .checked, reason: ""))
        XCTAssertEqual(solved.label, solved.check.label)
        XCTAssertFalse(solved.isDisproved)
        solved.units = UnitCheck(status: .wrong, reason: "")
        XCTAssertTrue(solved.isDisproved, "so it can't be pinned as a formula")
        XCTAssertNotEqual(solved.label, solved.check.label)
        let item = PageItem.solution(solved, near: CGRect(x: 40, y: 60, width: 200, height: 40), pageSize: page)
        XCTAssertTrue(item.text?.string.hasSuffix(solved.label) == true)
    }

    // MARK: The checker

    func testTheLineAndUnitChecksRunInTheApp() async {
        func text(_ latex: String) -> WorkText { WorkText(latex: latex, words: "") }
        let checker = SolveChecker.shared
        var checks = await checker.work(["2x+3=7", "2x=4", "x=2"].map(text))
        XCTAssertEqual(checks.map(\.status), [.start, .follows, .follows])
        checks = await checker.work(["2x+3=7", "2x=10"].map(text))
        XCTAssertEqual(checks.map(\.status), [.start, .wrong])
        checks = await checker.work(["2x+3=7", "", "\\int x\\,dx"].map(text))
        XCTAssertEqual(checks.count, 3)
        XCTAssertEqual(checks.last?.status, .unchecked)
        let units = await checker.units("5\\mathrm{m}+3\\mathrm{s}")
        XCTAssertEqual(units?.status, .wrong)
        let none = await checker.units("5+3")
        XCTAssertNil(none)
        let speed = await checker.units("v=\\frac{100\\mathrm{m}}{5\\mathrm{s}}", SolveAnswer(kind: .solutions, solutions: [.init(variable: "v", latex: "20\\mathrm{m}")], latex: ""))
        XCTAssertEqual(speed?.status, .wrong)
        let time = await checker.units("90\\mathrm{min}=1\\mathrm{h}30\\mathrm{min}")
        XCTAssertEqual(time?.status, .ok)
    }

    func testUnitsOnlyEverProveALineWrong() {
        let follows = LineCheck(status: .follows, reason: "")
        XCTAssertEqual(follows.with(nil), follows)
        XCTAssertEqual(follows.with(UnitCheck(status: .ok, reason: "")), follows)
        XCTAssertEqual(follows.with(UnitCheck(status: .wrong, reason: "m and s")), LineCheck(status: .wrong, reason: "m and s"))
        let unchecked = LineCheck(status: .unchecked, reason: "")
        XCTAssertEqual(unchecked.with(UnitCheck(status: .ok, reason: "")), unchecked)
    }

    // MARK: What this device can't check

    private let integral = #"{"answer":{"kind":"expression","solutions":[],"latex":"x^{2}+C"},"steps":[],"hints":[]}"#

    private func solveIntegral(_ replies: String...) async throws -> (model: SolveModel, openAI: FakeOpenAI) {
        let openAI = FakeOpenAI(all: [integral] + replies)
        let model = SolveModel(ink: [], client: { openAI.client })
        model.problem = "\\int 2x\\,dx"
        model.solve()
        await waitUntil { model.phase != .solving }
        XCTAssertEqual(model.phase, .solved, "the answer doesn't wait for its check")
        await waitUntil { !model.isChecking }
        return (model, openAI)
    }

    func testOpenAIChecksAnAnswerThisDeviceCannot() async throws {
        let (right, openAI) = try await solveIntegral(#"{"verdict":"right","reason":"Its derivative is what was integrated."}"#)
        XCTAssertEqual(right.solved?.check, SolveCheck(status: .checked, reason: "Its derivative is what was integrated.", isOpenAI: true))
        XCTAssertNotEqual(right.solved?.label, SolveCheck(status: .checked, reason: "").label, "the page says who checked it")
        XCTAssertEqual(openAI.sent.count, 2)
        XCTAssertTrue(openAI.sent.last?.contains("x^{2}+C") == true)

        let (wrong, _) = try await solveIntegral(#"{"verdict":"wrong","reason":"Its derivative is something else."}"#)
        XCTAssertEqual(wrong.solved?.isDisproved, true)
        XCTAssertNotEqual(wrong.solved?.label, SolveCheck(status: .mismatch, reason: "").label)

        let (unsure, _) = try await solveIntegral(#"{"verdict":"unsure","reason":"It can be read in two ways."}"#)
        XCTAssertEqual(unsure.solved?.check.status, .unchecked)
        XCTAssertEqual(unsure.solved?.check.reason, "It can be read in two ways.")
        XCTAssertFalse(unsure.canCheckAgain, "it was checked")
    }

    func testACheckThatFailedCanBeAskedForAgainByItself() async throws {
        let (model, openAI) = try await solveIntegral("", #"{"verdict":"right","reason":""}"#)
        XCTAssertEqual(model.phase, .solved)
        XCTAssertEqual(model.solved?.check, SolveCheck(status: .unchecked, reason: SolveError.badReply.message))
        XCTAssertTrue(model.canCheckAgain)
        model.checkAgain()
        XCTAssertTrue(model.isChecking)
        await waitUntil { !model.isChecking }
        XCTAssertEqual(model.solved?.check.status, .checked)
        XCTAssertFalse(model.canCheckAgain)
        XCTAssertEqual(openAI.sent.count, 3, "the problem isn't solved again")
    }

    /// OpenAI's reading of some work, one line of mathematics and words after another.
    private func reading(_ lines: [(latex: String, words: String)], status: String = "math") throws -> String {
        let all: [[String: Any]] = lines.enumerated().map { index, line in
            ["latex": line.latex, "words": line.words, "picture": 1, "left": 0, "right": 1000, "top": index * 200, "bottom": index * 200 + 150]
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["status": status, "lines": all]), as: UTF8.self)
    }

    private func written() -> PKDrawing {
        PKDrawing(strokes: [stroke(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 110)), stroke(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 200, y: 210))])
    }

    private let integralLines = [(latex: "\\int 2x\\,dx", words: ""), (latex: "=x^{2}+C", words: "")]

    /// Working on two lines that this device can't read, and what OpenAI says about it.
    private func checkIntegral(_ reply: String) async throws -> (model: WorkModel, openAI: FakeOpenAI) {
        let openAI = FakeOpenAI(try reading(integralLines), reply)
        let model = WorkModel(ink: [written()], client: { openAI.client })
        model.read()
        await waitUntil { model.isExplained }
        return (model, openAI)
    }

    func testOpenAIIsNotAskedWhereThereIsNothingToFindOut() async throws {
        let cases: [[(latex: String, words: String)]] = [
            [("2x+3=7", ""), ("", "unreadable"), ("x=2", "")],
            [("2x+3=7", ""), ("", "divide both sides by 2"), ("x=2", "")],
            [("", "Find the integral"), ("\\int 2x\\,dx", "")],
            [("\\sum_{n=1}^{5}n", "")],
            [("\\begin{cases}x+y=3\\\\x-y=1\\end{cases}", "")],
        ]
        for lines in cases {
            let openAI = FakeOpenAI(try reading(lines))
            let model = WorkModel(ink: [written()], client: { openAI.client })
            model.read()
            await waitUntil { model.isChecked }
            XCTAssertFalse(model.isUnsettled, "\(lines)")
            XCTAssertEqual(model.explaining.phase, .idle)
            XCTAssertEqual(openAI.sent.count, 1, "\(lines)")
        }
        XCTAssertTrue(WorkModel.saysEqual("\\int 2x\\,dx=x^{2}"))
        XCTAssertFalse(WorkModel.saysEqual("\\sum_{n=1}^{5}n"))
    }

    func testALineThatCouldNotBeReadIsNeverCalledFine() async throws {
        let openAI = FakeOpenAI(try reading(integralLines + [(latex: "", words: "unreadable")]), #"{"line":0,"why":"","fixed":""}"#)
        let model = WorkModel(ink: [written()], client: { openAI.client })
        model.read()
        await waitUntil { model.isExplained }
        XCTAssertEqual(model.opinion(of: 1), .fine)
        XCTAssertNil(model.opinion(of: 2))
        XCTAssertFalse(model.isWording(2))
    }

    func testWordsThatOpenAINamesAreShownAsTheMistake() async throws {
        let lines = [integralLines[0], (latex: "", words: "raise the power, no need to divide"), integralLines[1]]
        let openAI = FakeOpenAI(try reading(lines), #"{"line":2,"why":"You do need to divide.","fixed":""}"#)
        let model = WorkModel(ink: [written()], client: { openAI.client })
        model.read()
        await waitUntil { model.isExplained }
        XCTAssertEqual(model.mistake?.line, 1)
        XCTAssertEqual([0, 1, 2].map { model.opinion(of: $0) }, [.fine, .wrong, .afterMistake])
    }

    func testAFailureIsOnlyShownForTheLinesItWasAbout() async throws {
        let openAI = FakeOpenAI(try reading(integralLines))
        let model = WorkModel(ink: [written()], client: { openAI.client })
        model.read()
        await waitUntil { model.askingFailed }
        model.edit(model.lines[1].id, "=x^{2}+D")
        XCTAssertFalse(model.askingFailed)
    }

    func testAQuestionAboutChangedLinesIsReplaced() async throws {
        let openAI = FakeOpenAI(try reading(integralLines), #"{"line":0,"why":"","fixed":""}"#), isOpen = Box(false)
        let plain = openAI.client
        let held = SolveClient(key: plain.key) { request in
            if String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("mistake in their working") {
                while await !isOpen.value { try await Task.sleep(for: .milliseconds(10)) }
                // Called off between two looks, it would be sent all the same.
                try Task.checkCancellation()
            }
            return try await plain.send(request)
        }
        let model = WorkModel(ink: [written()], client: { held })
        model.read()
        await waitUntil { model.isAsking }
        model.edit(model.lines[1].id, "=x^{2}+D")
        XCTAssertFalse(model.isAsking, "it is about what was there before")
        await waitUntil { model.isChecked }
        XCTAssertFalse(model.isAsking)
        model.explain()
        XCTAssertTrue(model.isAsking)
        isOpen.value = true
        await waitUntil { model.isExplained }
        XCTAssertEqual(model.opinion(of: 1), .fine)
        XCTAssertEqual(openAI.sent.count, 2, "the first one was called off before it was sent")
    }

    func testOpenAIIsAskedAboutLinesThisDeviceCannotCheck() async throws {
        let (fine, openAI) = try await checkIntegral(#"{"line":0,"why":"","fixed":""}"#)
        XCTAssertEqual(fine.checks.map(\.status), [.unchecked, .unchecked])
        XCTAssertEqual([0, 1].map { fine.opinion(of: $0) }, [.fine, .fine])
        XCTAssertNil(fine.mistake)
        fine.edit(fine.lines[1].id, "=x^{2}+D")
        XCTAssertNil(fine.opinion(of: 1), "it was about another line")
        await waitUntil { fine.isChecked }
        XCTAssertTrue(fine.isUnsettled)
        XCTAssertEqual(openAI.sent.count, 2, "a correction isn't paid for until it is asked about")

        let (wrong, _) = try await checkIntegral(#"{"line":2,"why":"Its derivative is something else.","fixed":"=x^{2}+C"}"#)
        XCTAssertEqual([0, 1].map { wrong.opinion(of: $0) }, [.fine, .wrong])
        XCTAssertEqual(wrong.mistake?.isCertain, false)

        let (odd, _) = try await checkIntegral(#"{"line":9,"why":"","fixed":""}"#)
        XCTAssertEqual([0, 1].map { odd.opinion(of: $0) }, [nil, nil])
    }

    // MARK: Which line

    func testTheFirstWrongLineIsThisDevicesUnlessAnEarlierOneIsDoubted() {
        let mixed = checks(.start, .unchecked, .follows, .wrong, .unchecked)
        func found(_ model: Int?) -> [Int]? { LineCheck.firstWrong(mixed, model: model).map { [$0.line, $0.isCertain ? 1 : 0] } }
        XCTAssertEqual(found(nil), [3, 1])
        XCTAssertEqual(found(1), [1, 0])
        XCTAssertEqual(found(2), [3, 1], "a line that was proved isn't wrong")
        XCTAssertEqual(found(4), [3, 1])
        XCTAssertEqual(found(-1), [3, 1])
        XCTAssertEqual(found(9), [3, 1])
        XCTAssertNil(LineCheck.firstWrong(checks(.start, .follows), model: 1))
        XCTAssertEqual(LineCheck.firstWrong(checks(.start, .unchecked), model: 1)?.isCertain, false)
    }

    // MARK: Where a line is

    func testStrokesGoToTheLineTheyAreNearest() throws {
        let top = stroke(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 110)), bottom = stroke(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 200, y: 210))
        let ink = PKDrawing(strokes: [top, bottom]), shown = try XCTUnwrap(SolveInk.frame(of: ink))
        func reading(_ top: CGFloat, _ bottom: CGFloat, picture: Int = 0) -> WorkReading {
            let y = (top - shown.minY) / shown.height * 1000, height = (bottom - top) / shown.height * 1000
            return WorkReading(text: WorkText(latex: "x", words: ""), picture: picture, box: CGRect(x: 0, y: y, width: 1000, height: height))
        }
        let split = WorkInk.split([ink], among: [reading(90, 120), reading(215, 245), reading(90, 245, picture: 1)])
        XCTAssertEqual(try XCTUnwrap(split[0]).bounds.midY, 105, accuracy: 4)
        XCTAssertEqual(try XCTUnwrap(split[1]).bounds.midY, 205, accuracy: 4, "a box a little too low still finds its stroke")
        XCTAssertNil(split[2])
        let lost = WorkReading(text: WorkText(latex: "x", words: ""), picture: 0, box: nil)
        XCTAssertNil(WorkInk.split([ink], among: [lost])[0])
    }

    func testAnOddBoxIsNoBox() async throws {
        let reply = #"""
        {"status":"math","lines":[{"latex":"$x=1$","words":"","picture":1,"left":0,"top":0,"right":500,"bottom":400},
         {"latex":"x=2","words":"so","picture":1,"left":900,"top":0,"right":100,"bottom":400},
         {"latex":"","words":"unreadable","picture":1,"left":0,"top":500,"right":1000,"bottom":2000},
         {"latex":"","words":"","picture":1,"left":0,"top":0,"right":1,"bottom":1}]}
        """#
        let lines = try await FakeOpenAI(reply).client.readWork([Data([1])]).lines
        XCTAssertEqual(lines.map(\.text), [WorkText(latex: "x=1", words: ""), WorkText(latex: "x=2", words: "so"), WorkText(latex: "", words: "")])
        XCTAssertEqual(lines.map { $0.box != nil }, [true, false, false])
        XCTAssertEqual(lines.map(\.picture), [0, 0, 0])
    }

    func testANumberDoesNotMakeAnUnreadableLineReadable() async throws {
        let words = ["2. unreadable", "(b) Unreadable.", "Question 2: unreadable", "2. The label is unreadable"]
        let read = try await FakeOpenAI(try reading(words.map { (latex: "", words: $0) }, status: "other")).client.readWork([Data([1])]).lines
        XCTAssertEqual(read.map(\.text.words), ["", "", "", "2. The label is unreadable"])
    }

    // MARK: Other subjects

    func testChemistryIsNotCheckedAsMaths() async throws {
        for status in ["math", "other"] {
            let found = try await FakeOpenAI(try reading([("H-O-H", "")], status: status)).client.readWork([Data([1])])
            XCTAssertFalse(found.isMaths, "a bond isn't a minus sign, whatever the reader made of it")
            XCTAssertEqual(found.lines.map(\.text.latex), ["H-O-H"])
        }
        let maths = try await FakeOpenAI(try reading([("x=1", "")])).client.readWork([Data([1])])
        XCTAssertTrue(maths.isMaths)
        do {
            _ = try await FakeOpenAI(#"{"status":"nothing","lines":[]}"#).client.readWork([Data([1])])
            XCTFail("there was nothing to read")
        } catch { XCTAssertEqual(error as? SolveError, .nothingWritten) }
    }

    private let answers = [(latex: "", words: "1. Plants take in oxygen for photosynthesis"), (latex: "", words: "2. It happens in the chloroplasts"),
                           (latex: "\\mathrm{H_{2}}+\\mathrm{O_{2}}\\rightarrow \\mathrm{H_{2}O}", words: "")]

    /// Work in another subject on lines of which the first two have ink, and what OpenAI says about it.
    private func judge(_ reply: String, _ lines: [(latex: String, words: String)]? = nil, page: Data? = nil) async throws -> (model: WorkModel, openAI: FakeOpenAI) {
        let openAI = FakeOpenAI(try reading(lines ?? answers, status: "other"), reply)
        let model = WorkModel(ink: [written()], page: page, client: { openAI.client })
        model.read()
        await waitUntil { model.isExplained || model.askingFailed }
        return (model, openAI)
    }

    func testAnySubjectIsCheckedByOpenAIFromItsWordsAndPictures() async throws {
        let (model, openAI) = try await judge(#"{"mistakes":[]}"#, page: Data([1, 2, 3]))
        XCTAssertFalse(model.isMaths)
        XCTAssertEqual(model.checks.map(\.status), [.unchecked, .unchecked, .unchecked], "this device says nothing about it")
        XCTAssertEqual([0, 1, 2].map { model.opinion(of: $0) }, [.fine, .fine, .fine], "words can be right or wrong here")
        XCTAssertTrue(model.mistakes.isEmpty)
        XCTAssertFalse(model.isWording(0))
        XCTAssertFalse(model.isQuestion(2))
        XCTAssertEqual(openAI.sent.count, 2, "it is asked by itself, once")
        let sent = try XCTUnwrap(openAI.sent.last)
        XCTAssertTrue(sent.contains("It happens in the chloroplasts"))
        XCTAssertEqual(sent.components(separatedBy: "input_image").count - 1, 2, "the ink, for its drawings, and the page, for the question")
        XCTAssertTrue(sent.contains("AQID"))
        XCTAssertFalse(openAI.sent[0].contains("AQID"), "print isn't the student's to be read")
    }

    func testEveryMistakeInAnotherSubjectIsNamedAndMarked() async throws {
        let (model, _) = try await judge(#"""
        {"mistakes":[{"line":3,"why":"The oxygen isn't balanced.","words":"","fixed":"2\\mathrm{H_{2}}+\\mathrm{O_{2}}\\rightarrow 2\\mathrm{H_{2}O}"},
         {"line":1,"why":"Look at which gas goes in.","words":"Plants take in carbon dioxide","fixed":""},
         {"line":1,"why":"Said twice.","words":"","fixed":""}]}
        """#)
        XCTAssertEqual(model.mistakes.map(\.line), [0, 2], "from the top, each once")
        XCTAssertEqual(model.mistake, model.mistakes.first)
        XCTAssertTrue(model.mistakes.allSatisfy { !$0.isCertain && $0.isExplained })
        XCTAssertEqual(model.mistakes.first?.words, "Plants take in carbon dioxide")
        XCTAssertEqual([0, 1, 2].map { model.opinion(of: $0) }, [.wrong, .fine, .wrong], "one answer has nothing to do with the next")

        let marks = model.marks(circled: CGRect(x: 100, y: 100, width: 100, height: 110), on: onPage())
        XCTAssertEqual(marks.filter { $0.text?.string == "?" }.count, model.lines.indices.filter { [0, 2].contains($0) && model.lines[$0].place != nil }.count)
        XCTAssertFalse(marks.contains { $0.text?.string == "✗" }, "nothing was proved wrong")
        let note = try XCTUnwrap(marks.last?.text?.string)
        XCTAssertTrue(note.contains("which gas goes in") && note.contains("isn't balanced"))
    }

    func testCorrectedWordsAreOnlyCheckedAgainWhenAsked() async throws {
        let (model, openAI) = try await judge(#"{"mistakes":[{"line":1,"why":"Which gas?","words":"","fixed":""}]}"#)
        let line = model.lines[0].id
        model.edit(line, words: "1. Plants take in carbon dioxide")
        XCTAssertEqual(model.words(of: line), "1. Plants take in carbon dioxide")
        XCTAssertTrue(model.mistakes.isEmpty, "it was about other words")
        XCTAssertNil(model.opinion(of: 1))
        await waitUntil { model.isChecked }
        XCTAssertTrue(model.isUnsettled, "so there is a button to ask with")
        XCTAssertEqual(openAI.sent.count, 2)
    }

    func testALineOfAnotherSubjectThatCouldNotBeReadIsNeverCalledFine() async throws {
        let (model, openAI) = try await judge(#"{"mistakes":[]}"#, [answers[0], (latex: "", words: "unreadable")])
        XCTAssertEqual(model.opinion(of: 0), .fine)
        XCTAssertNil(model.opinion(of: 1))
        XCTAssertTrue(openAI.sent.last?.contains("couldn't be read") == true)
    }

    func testAMistakeInALineThatIsNotThereIsNoAnswer() async throws {
        for line in [0, 9] {
            let (model, _) = try await judge(#"{"mistakes":[{"line":\#(line),"why":"Odd.","words":"","fixed":""}]}"#)
            XCTAssertTrue(model.askingFailed)
            XCTAssertEqual(model.explaining.failure, .badReply)
            XCTAssertNil(model.opinion(of: 0))
            XCTAssertTrue(model.mistakes.isEmpty)
        }
    }

    func testPrintIsNotSentWithMaths() async throws {
        let openAI = FakeOpenAI(try reading(integralLines), #"{"line":0,"why":"","fixed":""}"#)
        let model = WorkModel(ink: [written()], page: Data([1, 2, 3]), client: { openAI.client })
        model.read()
        await waitUntil { model.isExplained }
        XCTAssertTrue(model.isMaths)
        XCTAssertFalse(openAI.sent.contains { $0.contains("AQID") })
    }

    // MARK: From ink to marks

    func testWorkingIsReadCheckedExplainedAndMarked() async throws {
        let ink = PKDrawing(strokes: [stroke(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 110)), stroke(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 200, y: 210))])
        let openAI = FakeOpenAI(#"""
        {"status":"math","lines":[{"latex":"2x+3=7","words":"","picture":1,"left":0,"top":0,"right":1000,"bottom":450},
         {"latex":"2x=10","words":"","picture":1,"left":0,"top":550,"right":1000,"bottom":1000}]}
        """#, #"{"line":2,"why":"You added 3 instead of taking it away.","fixed":"2x=4"}"#)
        let model = WorkModel(ink: [ink], client: { openAI.client })
        model.read()
        await waitUntil { model.isChecked }
        XCTAssertEqual(model.checks.map(\.status), [.start, .wrong])
        XCTAssertTrue(model.lines.allSatisfy { $0.picture != nil && $0.place != nil })
        XCTAssertEqual(model.mistake?.line, 1)
        XCTAssertEqual(model.mistake?.isExplained, false)

        model.explain()
        await waitUntil { model.isExplained }
        XCTAssertEqual(model.mistake?.why, "You added 3 instead of taking it away.")
        XCTAssertEqual(model.mistake?.fixed, "2x=4")

        let marks = model.marks(circled: ink.bounds, on: onPage())
        XCTAssertEqual(marks.count, 2)
        XCTAssertEqual(marks.first?.text?.string, "✗")
        XCTAssertEqual(marks.first?.center.y ?? 0, 205, accuracy: 8)
        XCTAssertTrue(marks.last?.text?.string.contains("You added 3") == true)

        model.edit(model.lines[1].id, "2x=4")
        XCTAssertFalse(model.isExplained, "it was about another line")
        await waitUntil { model.isChecked }
        XCTAssertEqual(model.checks.map(\.status), [.start, .follows])
        XCTAssertNil(model.mistake)
        XCTAssertEqual(openAI.sent.count, 2, "checking again is free")
    }

    func testAKeyIsAskedForAndTheQuestionKept() async throws {
        let client = Box<SolveClient?>(nil), got = Box(0)
        let ask = InkAsk(client: { client.value })
        ask.ask { _ in 5 } done: { got.value = $0 }
        XCTAssertEqual(ask.phase, .needsKey)
        client.value = FakeOpenAI().client
        ask.tryAgain()
        await waitUntil { ask.phase == .idle }
        XCTAssertEqual(got.value, 5)
        ask.ask { _ -> Int in throw SolveError.busy } done: { got.value = $0 }
        await waitUntil { ask.phase == .failed }
        XCTAssertEqual(ask.failure, .busy)
        XCTAssertEqual(got.value, 5)
    }

    // MARK: Marks on the page

    func testACrossStandsByItsLineAndOnThePage() {
        for line in [CGRect(x: 100, y: 100, width: 200, height: 30), CGRect(x: 2, y: 2, width: 300, height: 20), CGRect(x: 300, y: 780, width: 311, height: 12),
                     CGRect(x: 0, y: 300, width: 612, height: 60)] {
            let cross = frame(.mark("✗", by: line, pageSize: page))
            XCTAssertTrue(CGRect(origin: .zero, size: page).contains(cross), "\(cross)")
            XCTAssertLessThan(abs(cross.midY - line.midY), 24)
        }
        let cross = frame(.mark("✗", by: CGRect(x: 100, y: 100, width: 200, height: 30), pageSize: page))
        XCTAssertLessThan(cross.maxX, 100)
    }

    func testNewMarksTakeTheOldOnesPlace() throws {
        let circled = CGRect(x: 100, y: 100, width: 200, height: 120)
        func marked(_ rect: CGRect) -> PageItem {
            var item = PageItem.mark("✗", by: rect, pageSize: page)
            item.workMark = rect
            return item
        }
        let own = PageItem(content: .text(TextBox(string: "Mine")), center: CGPoint(x: 150, y: 150), size: CGSize(width: 60, height: 20))
        let old = marked(circled.insetBy(dx: 6, dy: 4)), other = marked(circled.offsetBy(dx: 0, dy: 110)), new = marked(circled)
        var items = [own, old, other]
        items.add([new])
        XCTAssertEqual(items.map(\.id), [own.id, other.id, new.id])
        items.add([own])
        XCTAssertEqual(items.count, 4, "anything else is only added")
        XCTAssertEqual(try XCTUnwrap(PageItem(json: new.json)).workMark, circled)

        var edited = new
        edited.dropCheckAfterEdit()
        XCTAssertNil(edited.workMark, "words put in by hand aren't taken away")
    }
}
