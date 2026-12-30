import Observation
import PDFKit
import PencilKit
import SwiftUI

/// Goes through the pages of a piece of homework with OpenAI, a few at a time, and hands over what it has found after each few: what was paid for
/// isn't lost when the rest can't be done.
@MainActor
@Observable
final class HomeworkChecker {
    struct Page: Identifiable, Equatable, Sendable {
        let id: UUID
        let size: CGSize
        /// Its place in the notebook.
        var number = 0
    }

    /// A page as it looks, print and writing together, and the part of it that the picture shows, in page points.
    struct Picture: Sendable {
        let data: Data
        let area: CGRect
    }

    /// What is printed on one page.
    struct Print: Sendable {
        let pageID: UUID
        let number: Int
        let text: String
    }

    enum Phase: Equatable { case idle, needsKey, working, failed(SolveError) }

    /// Pages sent together, since a question may run on from one to the next. Two such lots are out at once.
    static let together = 2

    private(set) var phase = Phase.idle {
        // The screen going dark would cut the answer off, though it would still be paid for.
        didSet { IdleTimer.shared.hold(phase == .working, by: self) }
    }
    private(set) var done = 0
    private(set) var total = 0
    /// The pages of the latest run that there is no answer for: those it didn't get to, and those OpenAI made nothing of.
    private(set) var pending: [Page] = []
    /// Those OpenAI made nothing of.
    private(set) var missed: Set<UUID> = []

    @ObservationIgnored private let client: @MainActor () -> SolveClient?
    /// Nil for a page that can't be drawn, as it has been deleted.
    @ObservationIgnored private let picture: @MainActor (Page) async -> Picture?
    /// Takes what was found on a few pages.
    @ObservationIgnored private let save: @MainActor (HomeworkCheck) -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The number of the latest run. One that was stopped still counts what it had an answer for, unless another has begun.
    @ObservationIgnored private var latest = 0

    init(client: @escaping @MainActor () -> SolveClient? = { SolveKey.shared.value.map { SolveClient(key: $0) } },
         picture: @escaping @MainActor (Page) async -> Picture?, save: @escaping @MainActor (HomeworkCheck) -> Void) {
        self.client = client
        self.picture = picture
        self.save = save
    }

    func start(_ pages: [Page], topics: [String] = [], printed: @escaping @MainActor () async -> [Print] = { [] }) {
        guard phase != .working, !pages.isEmpty else { return }
        pending = pages
        guard let client = client() else { return phase = .needsKey }
        phase = .working
        missed = []
        done = 0
        total = pages.count
        latest += 1
        let turn = latest
        // Time to finish if the app is left for a moment. iPadOS gives about half a minute.
        task = UIApplication.shared.withBackgroundTime("Check Homework") { [weak self] in
            await self?.run(turn, client, pages, topics, printed)
        }
    }

    func cancel() {
        task?.cancel()
        if phase == .working { phase = .idle }
    }

    private func run(_ turn: Int, _ client: SolveClient, _ pages: [Page], _ known: [String], _ printed: @MainActor () async -> [Print]) async {
        let prints = await printed()
        var topics = known, left = pages[...]
        while !left.isEmpty {
            let round = Array(left.prefix(Self.together * 2))
            left = left.dropFirst(round.count)
            var drawn: [(page: Page, picture: Picture)] = []
            for page in round {
                if let picture = await picture(page) { drawn.append((page, picture)) }
            }
            guard !Task.isCancelled else { return }
            let first = Array(drawn.prefix(Self.together)), second = Array(drawn.dropFirst(Self.together))
            let firstText = Self.text(prints, for: first.map { $0.page }), secondText = Self.text(prints, for: second.map { $0.page })
            let sent = Self.topics(topics, and: [])
            async let one = Self.ask(client, first.map { $0.picture.data }, sent, firstText)
            async let two = Self.ask(client, second.map { $0.picture.data }, sent, secondText)

            var failures: [SolveError] = [], answers = 0, late: [UUID] = []
            // Each is handed over as it is read, and also when the run has been stopped meanwhile: it is paid for.
            for number in 0...1 {
                let lot = number == 0 ? first : second
                guard !lot.isEmpty else { continue }
                let answer: Result<SolveClient.HomeworkReading, SolveError>
                if number == 0 { answer = await one } else { answer = await two }
                switch answer {
                case .success(let reading):
                    let part = Self.part(reading, on: lot.map { $0.page }, areas: lot.map { $0.picture.area })
                    save(part)
                    topics += part.mistakes.map(\.topic)
                    answers += 1
                    if turn == latest { settle(lot.map { $0.page.id }) }
                case .failure(let error):
                    failures.append(error)
                    if error == .timedOut { late += lot.map { $0.page.id } }
                    if !Task.isCancelled, Self.isAboutPages(error) { missed.formUnion(lot.map { $0.page.id }) }
                }
            }
            guard !Task.isCancelled else { return }
            // With the others answered, it was these pages that took too long.
            if answers > 0, !late.isEmpty {
                missed.formUnion(late)
                failures.removeAll { $0 == .timedOut }
            }
            // Those that were deleted meanwhile are done with.
            settle(round.map(\.id).filter { id in !drawn.contains { $0.page.id == id } })
            // The next pages would fail as well, unless it was about what is on these.
            if let failure = failures.first(where: { !Self.isAboutPages($0) }) ?? (answers == 0 ? failures.first : nil) {
                return phase = .failed(failure)
            }
        }
        phase = .idle
    }

    private func settle(_ pages: [UUID]) {
        pending.removeAll { pages.contains($0.id) }
        done += pages.count
    }

    nonisolated private static func isAboutPages(_ error: SolveError) -> Bool { error == .refused || error == .tooLong || error == .badReply }

    nonisolated private static func ask(_ client: SolveClient, _ pages: [Data], _ topics: [String], _ printed: String) async -> Result<SolveClient.HomeworkReading, SolveError> {
        guard !pages.isEmpty else { return .success(SolveClient.HomeworkReading(questions: [], mistakes: [])) }
        do {
            return .success(try await client.checkHomework(pages, topics: topics, printed: printed))
        } catch {
            return .failure(error as? SolveError ?? .badReply)
        }
    }

    /// The topics there are so far, each once.
    nonisolated static func topics(_ known: [String], and mistakes: [HomeworkMistake]) -> [String] {
        var seen = Set<String>()
        return (known + mistakes.map(\.topic)).filter { !$0.isEmpty && seen.insert(MistakeAnalysis.key($0)).inserted }
    }

    /// What is printed on the pages that a lot doesn't show, where its questions may be: the nearest ones, up to `limit`, in their order.
    nonisolated static func text(_ prints: [Print], for lot: [Page], limit: Int = 12_000) -> String {
        guard let first = lot.map(\.number).min(), let last = lot.map(\.number).max() else { return "" }
        let shown = Set(lot.map(\.id))
        func distance(_ number: Int) -> Int { max(first - number, number - last, 0) }
        let others = prints.filter { !shown.contains($0.pageID) }.sorted { distance($0.number) < distance($1.number) }
        var taken: [Print] = [], left = limit
        for page in others where left > 0 {
            taken.append(Print(pageID: page.pageID, number: page.number, text: String(page.text.prefix(left))))
            left -= page.text.count
        }
        return taken.sorted { $0.number < $1.number }.map(\.text).joined(separator: "\n")
    }

    /// An answer about a few pages as what is kept of it. `areas` are the parts of the pages that their pictures showed.
    nonisolated static func part(_ reading: SolveClient.HomeworkReading, on pages: [Page], areas: [CGRect]) -> HomeworkCheck {
        var check = HomeworkCheck(checkedAt: .now)
        check.pages = zip(pages, reading.questions).map { HomeworkCheck.Page(id: $0.id, questions: $1) }
        for found in reading.mistakes where pages.indices.contains(found.page - 1) {
            let area = areas[found.page - 1]
            check.mistakes.append(HomeworkMistake(pageID: pages[found.page - 1].id, question: trimmed(found.question), kind: found.kind, topic: trimmed(found.topic),
                                                  why: SolveAnswer.clean(found.why), words: trimmed(found.words), fixed: SolveAnswer.clean(found.fixed),
                                                  region: region(found, in: area)))
        }
        return check
    }

    /// Where a mistake is, in page points. All that was shown when the box makes no sense.
    nonisolated private static func region(_ found: SolveClient.HomeworkReading.Mistake, in area: CGRect) -> CGRect {
        let sides = [found.left, found.top, found.right, found.bottom]
        guard sides.allSatisfy({ (0...1000).contains($0) }), found.left < found.right, found.top < found.bottom else { return area }
        let across = area.width / 1000, down = area.height / 1000
        return CGRect(x: area.minX + CGFloat(found.left) * across, y: area.minY + CGFloat(found.top) * down,
                      width: CGFloat(found.right - found.left) * across, height: CGFloat(found.bottom - found.top) * down)
    }

    nonisolated private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension NotebookDocument {
    /// The pages of a range that have something written or typed on them, less the marks this app has made.
    func answeredPages(_ range: Range<Int>) async -> [HomeworkChecker.Page] {
        var found: [HomeworkChecker.Page] = []
        let within = range.clamped(to: 0..<pages.count)
        for (number, page) in zip(within, Array(pages[within])) {
            guard !Task.isCancelled else { break }
            var isWritten = page.items.contains { $0.workMark == nil && !($0.text?.string.isEmpty ?? true) }
            // A page that never had any ink needn't be read from disk.
            if !isWritten, page.inkHash != nil || loadedInk(page.id) != nil { isWritten = await !self.ink(page.id).strokes.isEmpty }
            if isWritten { found.append(HomeworkChecker.Page(id: page.id, size: page.size, number: number)) }
        }
        return found
    }

    /// A page as it looks, without the marks of an earlier check, as a JPEG no larger than reading it needs.
    func homeworkPicture(_ page: HomeworkChecker.Page) async -> HomeworkChecker.Picture? {
        guard var shown = pages.first(where: { $0.id == page.id }) else { return nil }
        if shown.hasItems { shown.items.removeAll { $0.workMark != nil } }
        let ink = await self.ink(page.id), assets = package.assetsDirectory, drawn = shown
        return await Task.detached(priority: .userInitiated) { () -> HomeworkChecker.Picture? in
            // Only the part of a whiteboard with something on it is drawn.
            let isBoard = drawn.isBoard && drawn.cut == nil
            let area = isBoard ? Whiteboard.frame(of: drawn, ink: ink) : CGRect(origin: .zero, size: drawn.size)
            let scale = min(2, 2048 / max(area.width, area.height, 1))
            let image = PageRenderer.image(of: drawn, ink: ink, assets: assets, width: area.width, scale: scale)
            return image.jpegData(compressionQuality: 0.85).map { HomeworkChecker.Picture(data: $0, area: area) }
        }.value
    }

    /// What is printed on the PDF pages of a range, page by page. Of a long one only what is nearest to the pages with these numbers is read.
    func printedText(_ range: Range<Int>, near numbers: [Int], limit: Int = 200_000) async -> [HomeworkChecker.Print] {
        var places: [(page: UUID, number: Int, file: URL, index: Int, size: CGSize, slices: [PDFSlice])] = []
        let within = range.clamped(to: 0..<pages.count)
        for (number, page) in zip(within, pages[within]) {
            if case .pdf(let file, let index) = page.background {
                places.append((page.id, number, package.assetsDirectory.appending(path: file), index, page.size, page.pdfSlices))
            }
        }
        guard !places.isEmpty else { return [] }
        func distance(_ number: Int) -> Int { numbers.map { abs($0 - number) }.min() ?? 0 }
        let printed = places.map { (place: $0, distance: distance($0.number)) }.sorted { $0.distance < $1.distance }.map { $0.place }
        return await Task.detached(priority: .userInitiated) { () -> [HomeworkChecker.Print] in
            var result: [HomeworkChecker.Print] = [], length = 0, open: (file: URL, document: PDFDocument?)?
            for place in printed where length < limit {
                if open?.file != place.file { open = (place.file, PDFDocument(url: place.file)) }
                let text = (open?.document?.page(at: place.index).flatMap { PDFText.string(on: $0, pageSize: place.size, slices: place.slices) } ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                result.append(HomeworkChecker.Print(pageID: place.page, number: place.number, text: text))
                length += text.count
            }
            return result.sorted { $0.number < $1.number }
        }.value
    }
}

extension LibraryStore {
    func check(of homework: UUID) -> HomeworkCheck? { self.homework.first { $0.id == homework }?.check }

    /// Adds what was found on some pages of a notebook. What was found in another notebook, which the homework was moved from, goes.
    func addChecked(_ part: HomeworkCheck, of notebook: UUID, to homework: UUID) {
        guard var item = self.homework.first(where: { $0.id == homework }) else { return }
        var check = HomeworkCheck(checkedAt: part.checkedAt, notebook: notebook)
        if let known = item.check, known.notebook == notebook { check = known }
        check.take(part)
        item.check = check
        putHomework(item)
    }

    func changeMistake(_ id: UUID, in homework: UUID, _ change: (inout HomeworkMistake) -> Void) {
        guard var item = self.homework.first(where: { $0.id == homework }), var check = item.check,
              let index = check.mistakes.firstIndex(where: { $0.id == id }) else { return }
        change(&check.mistakes[index])
        item.check = check
        putHomework(item)
    }
}
