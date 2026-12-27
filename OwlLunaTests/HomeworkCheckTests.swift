import PencilKit
import XCTest
@testable import OwlLuna

/// Answers each request by the pictures in it, since two are out at a time and either may come first.
private final class FakeMarker: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String] = []
    private let answer: @Sendable (String) -> String?

    init(_ answer: @escaping @Sendable (String) -> String?) { self.answer = answer }

    var sent: [String] { lock.withLock { bodies } }

    var client: SolveClient {
        SolveClient(key: "sk-test-0000000000000000") { [self] request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            lock.withLock { bodies.append(body) }
            guard let text = answer(body) else {
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 502, httpVersion: nil, headerFields: nil)!)
            }
            let message: [String: Any] = ["type": "message", "content": [["type": "output_text", "text": text]]]
            let reply: [String: Any] = ["status": "completed", "output": [message]]
            return (try JSONSerialization.data(withJSONObject: reply), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
}

@MainActor
private final class Kept {
    var check: HomeworkCheck?
    var saves = 0
}

/// Checking whole homework, what is kept of it, and what a course's mistakes add up to.
@MainActor
final class HomeworkCheckTests: XCTestCase {
    private func pages(_ count: Int) -> [HomeworkChecker.Page] {
        (0..<count).map { _ in HomeworkChecker.Page(id: UUID(), size: CGSize(width: 600, height: 800)) }
    }

    private func mistake(_ kind: HomeworkMistake.Kind, _ topic: String, question: String = "1", on page: UUID = UUID()) -> HomeworkMistake {
        HomeworkMistake(pageID: page, question: question, kind: kind.rawValue, topic: topic, why: "Why", words: "", fixed: "")
    }

    private func homework(_ title: String, day: Double, questions: Int, _ mistakes: [HomeworkMistake], notebook: UUID? = nil) -> Homework {
        var item = Homework(title: title, notebookID: notebook)
        var check = HomeworkCheck(checkedAt: Date(timeIntervalSince1970: 1_800_000_000 + day * 86_400))
        check.questions = questions
        check.mistakes = mistakes
        item.check = check
        return item
    }

    /// A reply with one mistake on the second page of what was sent, or none.
    nonisolated private static func reply(questions: Int, page: Int?) -> String {
        guard let page else { return #"{"questions":\#(questions),"mistakes":[]}"# }
        return #"""
        {"questions":\#(questions),"mistakes":[{"page":\#(page),"question":"3b","kind":"calculation","topic":" Fractions ","why":"You added the bottoms.",
         "words":"","fixed":"$\\frac{5}{6}$","left":100,"top":500,"right":600,"bottom":750}]}
        """#
    }

    /// `page` as the bytes that stand for its picture, which are the same length for each so that their base64 can be told apart.
    private func picture(_ index: Int) -> Data { Data([UInt8(index), 7, 7]) }

    private func checker(_ marker: FakeMarker, _ pages: [HomeworkChecker.Page], _ kept: Kept) -> HomeworkChecker {
        HomeworkChecker(client: { marker.client }, picture: { [self] page in pages.firstIndex(of: page).map { picture($0) } }, save: { check in
            kept.check = check
            kept.saves += 1
        })
    }

    // MARK: Going through the pages

    func testEveryPageIsLookedAtAndItsMistakesAreKept() async throws {
        let pages = pages(5), kept = Kept(), last = picture(3).base64EncodedString()
        let marker = FakeMarker { Self.reply(questions: 2, page: $0.contains(last) ? 2 : nil) }
        let checker = checker(marker, pages, kept)
        checker.start(pages, topics: ["Algebra"], printed: "Question 9 is here")
        await waitUntil { checker.phase != .working }
        XCTAssertEqual(checker.phase, .idle)
        XCTAssertEqual(marker.sent.count, 3, "two pages at a time")
        XCTAssertTrue(marker.sent.allSatisfy { $0.contains("Algebra") && $0.contains("Question 9 is here") })
        XCTAssertEqual(kept.saves, 2, "after each round, so that little is lost")
        let check = try XCTUnwrap(kept.check)
        XCTAssertEqual(check.pages, pages.map(\.id))
        XCTAssertEqual(check.questions, 6)
        XCTAssertEqual(check.mistakes.count, 1)
        let found = try XCTUnwrap(check.mistakes.first)
        XCTAssertEqual(found.pageID, pages[3].id)
        XCTAssertEqual(found.known, .calculation)
        XCTAssertEqual(found.topic, "Fractions")
        XCTAssertEqual(found.fixed, "\\frac{5}{6}")
        XCTAssertEqual(found.region, CGRect(x: 60, y: 400, width: 300, height: 200))
        XCTAssertTrue(marker.sent.last?.contains("Fractions") == true, "the next pages are told of the topic")
    }

    func testWhatFailedCanBeCheckedLaterWithoutPayingForTheRestAgain() async throws {
        let pages = pages(4), kept = Kept(), third = picture(2).base64EncodedString()
        let failing = FakeMarker { $0.contains(third) ? nil : Self.reply(questions: 3, page: 1) }
        let checker = checker(failing, pages, kept)
        checker.start(pages)
        await waitUntil { checker.phase != .working }
        XCTAssertEqual(checker.phase, .failed(.server(502)))
        XCTAssertEqual(kept.check?.pages, Array(pages.map(\.id).prefix(2)))
        XCTAssertEqual(kept.check?.mistakes.count, 1)

        let working = FakeMarker { _ in Self.reply(questions: 1, page: nil) }
        let again = self.checker(working, pages, kept)
        again.start(Array(pages.suffix(2)), addingTo: kept.check)
        await waitUntil { again.phase != .working }
        XCTAssertEqual(again.phase, .idle)
        XCTAssertEqual(working.sent.count, 1)
        XCTAssertEqual(kept.check?.pages, pages.map(\.id))
        XCTAssertEqual(kept.check?.questions, 4)
        XCTAssertEqual(kept.check?.mistakes.count, 1)
    }

    func testAnAnswerAboutAPageThatIsNotThereIsNotKept() async {
        let pages = pages(1), kept = Kept()
        let checker = checker(FakeMarker { _ in Self.reply(questions: 1, page: 4) }, pages, kept)
        checker.start(pages)
        await waitUntil { checker.phase != .working }
        XCTAssertEqual(checker.phase, .failed(.badReply))
        XCTAssertNil(kept.check)
    }

    func testNothingIsSentWithoutAKeyOrOnceItIsStopped() async {
        let pages = pages(2), kept = Kept(), marker = FakeMarker { _ in Self.reply(questions: 1, page: nil) }
        let keyless = HomeworkChecker(client: { nil }, picture: { _ in Data([1]) }, save: { kept.check = $0 })
        keyless.start(pages)
        XCTAssertEqual(keyless.phase, .needsKey)
        let stopped = checker(marker, pages, kept)
        stopped.start(pages)
        stopped.cancel()
        XCTAssertEqual(stopped.phase, .idle)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(kept.check)
        XCTAssertTrue(marker.sent.isEmpty)
    }

    // MARK: What is kept

    func testACheckIsKeptWithItsHomework() throws {
        var item = homework("Worksheet", day: 0, questions: 4, [mistake(.units, "Speed")])
        item.check?.mistakes[0].region = CGRect(x: 1, y: 2, width: 30, height: 40)
        item.check?.mistakes[0].isDismissed = true
        let read = try XCTUnwrap(HomeworkFile(HomeworkFile(homework: [item, Homework(title: "Not checked")]).encoded()))
        XCTAssertEqual(read.homework[0].check, item.check)
        XCTAssertNil(read.homework[1].check)
        XCTAssertEqual(read.homework[0].check?.counted.count, 0)
        XCTAssertFalse(String(decoding: try HomeworkFile(homework: [Homework(title: "Not checked")]).encoded(), as: UTF8.self).contains("\"check\""))
    }

    func testACheckFromANewerBuildIsLeftAsItIs() throws {
        let json = #"{"homework":[{"id":"\#(UUID().uuidString)","title":"Later","createdAt":"2026-10-01T09:00:00.000Z","check":{"form":2}}]}"#
        let file = try XCTUnwrap(HomeworkFile(Data(json.utf8)))
        XCTAssertNil(file.homework[0].check)
        XCTAssertTrue(String(decoding: try file.encoded(), as: UTF8.self).contains("\"form\""))
        XCTAssertEqual(HomeworkMistake(pageID: UUID(), question: "", kind: "new", topic: "", why: "", words: "", fixed: "").known, .other)
    }

    // MARK: Which pages

    func testHomeworkGoesOnToTheNextOneInItsNotebook() {
        let notebook = UUID(), pages = (0..<6).map { _ in UUID() }
        let only = Homework(title: "Only", notebookID: notebook, pageID: pages[3])
        XCTAssertEqual(HomeworkPages.range(of: only, among: [only], pages: pages), 0..<6, "a worksheet is all of its notebook")
        let first = Homework(title: "First", notebookID: notebook, pageID: pages[1]), second = Homework(title: "Second", notebookID: notebook, pageID: pages[4])
        let all = [second, first, Homework(title: "Elsewhere", notebookID: UUID(), pageID: pages[2])]
        XCTAssertEqual(HomeworkPages.range(of: first, among: all, pages: pages), 1..<4)
        XCTAssertEqual(HomeworkPages.range(of: second, among: all, pages: pages), 4..<6)
        XCTAssertEqual(HomeworkPages.item(on: pages[2], of: notebook, in: all, pages: pages)?.title, "First")
        XCTAssertEqual(HomeworkPages.item(on: pages[5], of: notebook, in: all, pages: pages)?.title, "Second")
        XCTAssertNil(HomeworkPages.item(on: pages[0], of: UUID(), in: all, pages: pages))
    }

    // MARK: The analysis

    func testMistakesAreCountedByKindAndTopic() {
        var dismissed = mistake(.fact, "Cells")
        dismissed.isDismissed = true
        let locked = UUID()
        let analysis = MistakeAnalysis([
            homework("Second", day: 2, questions: 10, [mistake(.careless, "fractions "), mistake(.concept, "Decimals", question: "2")]),
            homework("First", day: 1, questions: 4, [mistake(.careless, "Fractions"), mistake(.careless, "Fractions"), dismissed]),
            homework("Hidden", day: 3, questions: 4, [mistake(.units, "Speed")], notebook: locked),
            Homework(title: "Not checked"),
        ]) { $0 != locked }
        XCTAssertEqual(analysis.pieces.map(\.title), ["First", "Second"])
        XCTAssertEqual(analysis.questions, 14)
        XCTAssertEqual(analysis.kinds.map(\.value), [.careless, .concept])
        XCTAssertEqual(analysis.kinds.map(\.count), [3, 1])
        XCTAssertEqual(analysis.topics.map(\.count), [3, 1])
        XCTAssertEqual(analysis.topics.first?.value, "Fractions")
        XCTAssertEqual(analysis.pieces[0].share, 0.25, "two mistakes in one question are one question")
        XCTAssertEqual(analysis.pieces[1].share, 0.2)
        XCTAssertNil(analysis.isImproving, "two are too few to say")
    }

    func testItSaysWhetherLaterHomeworkWentBetter() {
        func course(_ wrong: [Int]) -> MistakeAnalysis {
            MistakeAnalysis(wrong.enumerated().map { day, count in
                homework("\(day)", day: Double(day), questions: 10, (0..<count).map { mistake(.method, "Topic", question: "\($0)") })
            })
        }
        XCTAssertEqual(course([6, 5, 2, 1]).isImproving, true)
        XCTAssertEqual(course([1, 2, 5, 6]).isImproving, false)
        XCTAssertNil(course([3, 3, 3, 3]).isImproving)
    }

    func testTopicsAreGivenOnceHoweverTheyAreWritten() {
        XCTAssertEqual(HomeworkChecker.topics(["Algebra", ""], and: [mistake(.fact, "algebra"), mistake(.fact, "Cells")]), ["Algebra", "Cells"])
    }
}
