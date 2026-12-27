import XCTest
import PDFKit
import PencilKit
import SwiftData
@testable import OwlLuna

/// The book of wrong questions: what is kept of one, how they are found again, and the sheet they are printed on.
@MainActor
final class WrongQuestionTests: XCTestCase {
    private let paper = PageDefaults(template: .blank, paperColor: .white, pageSize: .letter)

    private func makeNotebook(_ root: StorageRoot) async throws -> NotebookManifest {
        let manifest = NotebookManifest(title: "Quadratics", defaults: paper, pages: [paper.newPage()])
        try await NotebookPackage(root: root, id: manifest.id).create(manifest)
        return manifest
    }

    private func wrongCard(_ reason: WrongQuestion.Reason? = nil, answer: String = "") -> Flashcard {
        var card = Flashcard(front: CardSide(text: "Solve it"), back: CardSide(text: answer))
        card.wrong = WrongQuestion(reason: reason?.rawValue, latex: "x^2=4", region: CGRect(x: 10, y: 20, width: 200, height: 80))
        return card
    }

    private func picture(_ size: CGSize, _ color: UIColor = .red) -> UIImage {
        UIGraphicsImageRenderer(size: size, format: UIGraphicsImageRendererFormat(scale: 2, opaque: true)).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func solved(_ status: SolveCheck.Status, units: UnitCheck.Status? = nil) -> SolvedProblem {
        SolvedProblem(problem: "x^2=4", answer: SolveAnswer(kind: .solutions, solutions: [.init(variable: "x", latex: "2")], latex: ""), steps: [],
                      check: SolveCheck(status: status, reason: ""), units: units.map { UnitCheck(status: $0, reason: "") })
    }

    // MARK: What is kept

    func testAWrongQuestionIsReadBackAndADamagedOneIsStillACard() async throws {
        let root = temporaryRoot(self), folder = root.package(try await makeNotebook(root).id)
        var card = wrongCard(.method), newer = wrongCard()
        newer.wrong?.reason = "ran_out_of_time"
        card.wrong?.latex = nil
        let plain = Flashcard(front: CardSide(text: "Q"), back: CardSide(text: "A"))
        try CardFiles.write(CardFiles.Deck(cards: [card, newer, plain]), to: folder)
        let read = CardFiles.read(folder).cards
        XCTAssertEqual(read.map(\.wrong), [card.wrong, newer.wrong, nil], "a reason only a newer build knows is kept too")

        let file = CardFiles.file(in: folder)
        let text = try String(contentsOf: file, encoding: .utf8)
        try Data(text.replacingOccurrences(of: "\"wrong\"", with: "\"wrongs\"").utf8).write(to: file)
        XCTAssertEqual(CardFiles.read(folder).cards.map(\.wrong), [nil, nil, nil], "cards from before the book have none")

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        var cards = try XCTUnwrap(object["cards"] as? [[String: Any]])
        cards[0]["wrong"] = "nonsense"
        object["cards"] = cards
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let damaged = CardFiles.read(folder).cards
        XCTAssertEqual(damaged.map(\.id), [card.id, newer.id, plain.id], "a damaged one costs only what was wrong, never the card")
        XCTAssertNil(damaged.first?.wrong)
    }

    func testAQuestionIsKeptWithItsPictureAndFoundAfterALaunch() async throws {
        let root = temporaryRoot(self)
        let manifest = try await makeNotebook(root), page = manifest.pages[0].id
        let library = FlashcardLibrary(root: root)
        await library.load()
        var draft = WrongDraft(notebook: manifest.id, pageID: page, region: CGRect(x: 10, y: 20, width: 100, height: 50), clip: picture(CGSize(width: 100, height: 50)))
        draft.reason = WrongQuestion.Reason.careless.rawValue
        let card = try await library.keepWrong(draft, imageText: "x squared is four")
        XCTAssertTrue(card.back.text.isEmpty && card.back.image == nil, "the answer can come later")
        XCTAssertEqual(card.answerSide.text, "No answer kept yet")
        await library.flush()

        let again = FlashcardLibrary(root: root)
        await again.load()
        let kept = try XCTUnwrap(again.cards(in: manifest.id).first)
        XCTAssertEqual(kept.wrong, WrongQuestion(reason: "careless", latex: nil, region: draft.region))
        XCTAssertEqual(kept.pageID, page)
        XCTAssertEqual(kept.front.imageText, "x squared is four")
        let image = await again.image(kept.front.image, in: manifest.id)
        XCTAssertNotNil(image)

        var edit = WrongDraft(editing: kept, in: manifest.id)
        XCTAssertEqual(edit.reason, "careless")
        edit.answer = " $x = 2$ \n"
        edit.reason = nil
        try await again.keepWrong(edit)
        XCTAssertEqual(again.cards(in: manifest.id).count, 1, "a change is not a second card")
        let changed = try XCTUnwrap(again.cards(in: manifest.id).first)
        XCTAssertEqual(changed.back.text, "$x = 2$")
        XCTAssertNil(changed.wrong?.reason)
        XCTAssertEqual(changed.wrong?.region, draft.region)
        XCTAssertEqual(changed.front, kept.front)
        await again.flush()
    }

    func testAnAnswerFromSolveIsOnlyFilledInWhereItHolds() {
        func draft(_ status: SolveCheck.Status, units: UnitCheck.Status? = nil) -> WrongDraft {
            var draft = WrongDraft(notebook: UUID(), pageID: UUID(), region: .zero, clip: UIImage())
            draft.take(solved(status, units: units))
            return draft
        }
        let checked = draft(.checked)
        XCTAssertEqual(checked.latex, "x^2=4")
        XCTAssertTrue(TextBox(string: checked.answer).hasFormulas)
        XCTAssertFalse(checked.answer.contains(solved(.unchecked).check.label))
        XCTAssertFalse(checked.leftOutAnswer)
        XCTAssertTrue(draft(.unchecked).answer.hasSuffix(solved(.unchecked).check.label), "one that couldn't be checked says so")
        let wrong = draft(.mismatch)
        XCTAssertEqual(wrong.answer, "", "one that failed its check is never kept")
        XCTAssertTrue(wrong.leftOutAnswer)
        XCTAssertEqual(wrong.latex, "x^2=4")
        for status in [SolveCheck.Status.checked, .unchecked] {
            let badUnits = draft(status, units: .wrong)
            XCTAssertEqual(badUnits.answer, "", "nor is one whose units don't match")
            XCTAssertTrue(badUnits.leftOutAnswer)
        }
        XCTAssertFalse(draft(.checked, units: .unread).leftOutAnswer)
    }

    func testAnsweringAndSyncingKeepWhatWasWrong() {
        let card = wrongCard(.concept), minute = Date.now.addingTimeInterval(60)
        XCTAssertEqual(CardSchedule.graded(card, .good, now: minute).wrong, card.wrong)

        var theirs = card
        theirs.wrong?.reason = "method"
        theirs.changedAt = minute
        let mine = CardFiles.Deck(cards: [card])
        XCTAssertEqual(mine.merged(with: CardFiles.Deck(cards: [theirs])).cards.first?.wrong?.reason, "method", "the later reason stands")
        XCTAssertTrue(mine.merged(with: CardFiles.Deck(removed: [card.id: minute])).cards.isEmpty)
    }

    // MARK: What is cut from the page

    func testWhatIsCutIsTheCircledPartAndItsInk() throws {
        let page = paper.newPage()
        XCTAssertNil(CardClipping.region(circled: nil, ink: nil, on: page))
        XCTAssertNil(CardClipping.region(circled: nil, ink: .null, on: page))
        XCTAssertEqual(CardClipping.region(circled: CGRect(x: 100, y: 100, width: 80, height: 40), ink: CGRect(x: 90, y: 130, width: 40, height: 70), on: page),
                       CGRect(x: 78, y: 88, width: 114, height: 124), "both, with a little room")
        let corner = try XCTUnwrap(CardClipping.region(circled: CGRect(x: 0, y: 0, width: 60, height: 40), ink: nil, on: page))
        XCTAssertEqual(corner, CGRect(x: 0, y: 0, width: 72, height: 52), "and no more than the page has")
    }

    func testPrintIsInTheClipping() throws {
        let assets = temporaryRoot(self).url
        try XCTUnwrap(picture(CGSize(width: 60, height: 80)).pngData()).write(to: assets.appending(path: "red.png"))
        let photo = NotebookPage(background: .image(file: "red.png"), paperColor: .white, size: CGSize(width: 600, height: 800))
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 800)).writePDF(to: assets.appending(path: "red.pdf")) { context in
            context.beginPage()
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
        }
        let pdf = NotebookPage(background: .pdf(file: "red.pdf", index: 0), paperColor: .white, size: CGSize(width: 600, height: 800))
        for page in [photo, pdf] {
            let cut = CardClipping.question(on: page, ink: PKDrawing(), assets: assets, region: CGRect(x: 100, y: 100, width: 120, height: 60))
            XCTAssertEqual(cut.size, CGSize(width: 120, height: 60))
            XCTAssertEqual(cut.scale, CardClipping.scale)
            var pixel = [UInt8](repeating: 0, count: 4)
            let ctx = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(try XCTUnwrap(cut.cgImage), in: CGRect(x: 0, y: 0, width: 1, height: 1))
            XCTAssertGreaterThan(pixel[0], 200)
            XCTAssertLessThan(pixel[1], 90, "the page's own print, not blank paper")
        }
    }

    func testAPrintedQuestionIsSentToSolveAsThePicture() async throws {
        let part = ["type": "output_text", "text": #"{"status":"math","latex":"x^2=4"}"#]
        let message: [String: Any] = ["type": "message", "content": [part]]
        let answer: [String: Any] = ["status": "completed", "output": [message]]
        let data = try JSONSerialization.data(withJSONObject: answer)
        let sent = expectation(description: "sent"), picture = Data([1, 2, 3, 4, 5, 6])
        let client = SolveClient(key: "sk-test-0000000000000000") { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertTrue(body.contains(picture.base64EncodedString()))
            sent.fulfill()
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let model = SolveModel(ink: [], picture: picture, client: { client })
        model.read()
        await fulfillment(of: [sent], timeout: 5)
        for _ in 0..<200 where model.phase == .reading { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.phase, .confirming)
        XCTAssertEqual(model.problem, "x^2=4")
    }

    // MARK: Finding them

    func testTheBookIsSortedByCourseAndReason() {
        let maths = FolderTree.Node(id: UUID(), parent: nil, name: "Maths", sortIndex: 0)
        let unit = FolderTree.Node(id: UUID(), parent: maths.id, name: "Trigonometry", sortIndex: 0)
        let physics = FolderTree.Node(id: UUID(), parent: nil, name: "Physics", sortIndex: 1)
        let tree = FolderTree([maths, unit, physics])
        let nested = UUID(), other = UUID(), loose = UUID()
        let folders = [nested: unit.id, other: physics.id]
        let a = DeckCard(notebook: nested, card: wrongCard(.method)), b = DeckCard(notebook: other, card: wrongCard(.careless))
        let c = DeckCard(notebook: loose, card: wrongCard()), plain = DeckCard(notebook: nested, card: Flashcard(front: CardSide(text: "Q"), back: CardSide(text: "A")))
        func found(_ course: WrongCourse, _ reason: WrongQuestion.Reason? = nil) -> [UUID] {
            WrongFilter.cards([a, b, c, plain], course: course, reason: reason) { tree.course(of: folders[$0]) }.map(\.id)
        }
        XCTAssertEqual(found(.all), [a.id, b.id, c.id], "ordinary flashcards stay out of it")
        XCTAssertEqual(found(.course(maths.id)), [a.id], "a question in a unit is its course's")
        XCTAssertEqual(found(.course(unit.id)), [])
        XCTAssertEqual(found(.unfiled), [c.id])
        XCTAssertEqual(found(.all, .careless), [b.id])
        XCTAssertEqual(found(.course(maths.id), .careless), [])
    }

    func testALockedOrDeletedNotebookKeepsItsQuestionsOutOfTheBook() async throws {
        let root = temporaryRoot(self)
        let library = FlashcardLibrary(root: root)
        await library.load()
        let container = try ModelContainer(for: LibraryIndex.schema, configurations: ModelConfiguration(schema: LibraryIndex.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        defer { withExtendedLifetime(container) {} }
        var records: [NotebookRecord] = []
        for title in ["Shown", "Locked", "Deleted"] {
            let record = NotebookRecord(id: try await makeNotebook(root).id)
            record.title = title
            container.mainContext.insert(record)
            library.add([wrongCard()], to: record.id)
            records.append(record)
        }
        records[1].isLocked = true
        records[2].deletedAt = .now
        XCTAssertEqual(WrongFilter.questions(in: library, records: records).map(\.notebook), [records[0].id])
        XCTAssertEqual(Set(WrongFilter.questions(in: library, records: records, open: records[1].id).map(\.notebook)), [records[0].id, records[1].id],
                       "one that is open now has been unlocked")
        XCTAssertEqual(WrongFilter.questions(in: library, records: records, open: records[0].id).count, 1, "and none is counted twice")
        await library.flush()
    }

    // MARK: On paper

    func testAPracticeSheetNumbersItsQuestionsAndPutsTheAnswersLast() throws {
        let folder = temporaryRoot(self).url
        let questions = [PracticeSheet.Question(image: picture(CGSize(width: 700, height: 1500)), answer: "First answer"),
                         PracticeSheet.Question(words: "Prove it", answer: ""),
                         PracticeSheet.Question(image: picture(CGSize(width: 300, height: 60)), latex: "x^2=4", answer: "$x = 2$")]
        func sheet(answers: Bool, typeset: Bool = false) throws -> PDFDocument {
            let url = folder.appending(path: "\(UUID().uuidString).pdf")
            try PracticeSheet.write(questions, title: "Maths Practice", answers: answers, typeset: typeset, to: url)
            return try XCTUnwrap(PDFDocument(url: url))
        }
        let plain = try sheet(answers: false)
        XCTAssertEqual(plain.pageCount, 2, "a tall question is made to fit the first page and the rest follow it")
        let first = try XCTUnwrap(plain.page(at: 0)?.string), second = try XCTUnwrap(plain.page(at: 1)?.string)
        XCTAssertTrue(first.contains("Maths Practice"))
        XCTAssertTrue(first.contains("1."))
        XCTAssertTrue(second.contains("2.") && second.contains("Prove it") && second.contains("3."))
        XCTAssertFalse((plain.string ?? "").contains("First answer"), "nothing gives an answer away")

        let answered = try sheet(answers: true, typeset: true)
        XCTAssertEqual(answered.pageCount, 3)
        let last = try XCTUnwrap(answered.page(at: 2)?.string)
        XCTAssertTrue(last.contains("Answers") && last.contains("First answer") && last.contains("No answer kept yet"))
    }

    func testOnlyWhatTheAppCanTypesetIsTypeset() {
        XCTAssertTrue(PracticeSheet.isSettable("\\frac{1}{2}x^2=4"))
        XCTAssertFalse(PracticeSheet.isSettable("\\nosuchcommand{x}"))
    }
}
