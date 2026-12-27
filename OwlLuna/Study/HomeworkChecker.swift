import Observation
import PDFKit
import PencilKit
import SwiftUI

/// Goes through the pages of a piece of homework with OpenAI, a few at a time, and keeps what it has found after each few: what was paid for
/// isn't lost when the rest can't be done.
@MainActor
@Observable
final class HomeworkChecker {
    struct Page: Identifiable, Equatable, Sendable {
        let id: UUID
        let size: CGSize
    }

    enum Phase: Equatable { case idle, needsKey, working, failed(SolveError) }

    /// Pages sent together, since a question may run on from one to the next, and how many such lots are out at once.
    static let together = 2, atOnce = 2

    private(set) var phase = Phase.idle {
        // The screen going dark would cut the answer off, though it would still be paid for.
        didSet { IdleTimer.shared.hold(phase == .working, by: self) }
    }
    private(set) var done = 0
    private(set) var total = 0

    @ObservationIgnored private let client: @MainActor () -> SolveClient?
    /// A page as it looks, print and writing together. Nil for one that can't be drawn.
    @ObservationIgnored private let picture: @MainActor (Page) async -> Data?
    @ObservationIgnored private let save: @MainActor (HomeworkCheck) -> Void
    @ObservationIgnored private var task: Task<Void, Never>?

    init(client: @escaping @MainActor () -> SolveClient? = { SolveKey.shared.value.map { SolveClient(key: $0) } },
         picture: @escaping @MainActor (Page) async -> Data?, save: @escaping @MainActor (HomeworkCheck) -> Void) {
        self.client = client
        self.picture = picture
        self.save = save
    }

    /// Checks `pages` and adds what it finds to `check`, or begins a new one.
    func start(_ pages: [Page], addingTo check: HomeworkCheck? = nil, topics: [String] = [], printed: String = "") {
        guard phase != .working, !pages.isEmpty else { return }
        guard let client = client() else { return phase = .needsKey }
        phase = .working
        done = 0
        total = pages.count
        // Time to finish if the app is left for a moment. iPadOS gives about half a minute.
        task = UIApplication.shared.withBackgroundTime("Check Homework") { [weak self] in
            await self?.run(client, pages, check ?? HomeworkCheck(checkedAt: .now), topics, printed)
        }
    }

    func cancel() {
        task?.cancel()
        if phase == .working { phase = .idle }
    }

    private func run(_ client: SolveClient, _ pages: [Page], _ start: HomeworkCheck, _ known: [String], _ printed: String) async {
        var check = start, left = pages[...]
        while !left.isEmpty {
            let round = left.prefix(Self.together * Self.atOnce)
            var drawn: [(page: Page, data: Data)] = []
            for page in round {
                if let data = await picture(page) { drawn.append((page, data)) }
            }
            guard !Task.isCancelled else { return }
            let first = Array(drawn.prefix(Self.together)), second = Array(drawn.dropFirst(Self.together))
            let topics = Self.topics(known, and: check.mistakes)
            async let one = Self.ask(client, first.map { $0.data }, topics, printed)
            async let two = Self.ask(client, second.map { $0.data }, topics, printed)
            let answers = await [one, two]
            guard !Task.isCancelled else { return }
            var failure: SolveError?, missed = Set<UUID>()
            for (lot, answer) in zip([first, second], answers) {
                switch answer {
                case .success(let reading): Self.add(reading, on: lot.map { $0.page }, to: &check)
                case .failure(let error):
                    failure = failure ?? error
                    missed.formUnion(lot.map { $0.page.id })
                }
            }
            done += round.count - missed.count
            if missed.count < drawn.count { save(check) }
            if let failure { return phase = .failed(failure) }
            left = left.dropFirst(round.count)
        }
        phase = .idle
    }

    nonisolated private static func ask(_ client: SolveClient, _ pages: [Data], _ topics: [String], _ printed: String) async -> Result<SolveClient.HomeworkReading, SolveError> {
        guard !pages.isEmpty else { return .success(SolveClient.HomeworkReading(questions: 0, mistakes: [])) }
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

    nonisolated static func add(_ reading: SolveClient.HomeworkReading, on pages: [Page], to check: inout HomeworkCheck) {
        check.checkedAt = .now
        check.pages += pages.map(\.id)
        check.questions += reading.questions
        for found in reading.mistakes where pages.indices.contains(found.page - 1) {
            let page = pages[found.page - 1], sides = [found.left, found.top, found.right, found.bottom]
            let isBox = sides.allSatisfy { (0...1000).contains($0) } && found.left < found.right && found.top < found.bottom
            let region = CGRect(x: CGFloat(found.left) / 1000 * page.size.width, y: CGFloat(found.top) / 1000 * page.size.height,
                                width: CGFloat(found.right - found.left) / 1000 * page.size.width,
                                height: CGFloat(found.bottom - found.top) / 1000 * page.size.height)
            check.mistakes.append(HomeworkMistake(pageID: page.id, question: trimmed(found.question), kind: found.kind, topic: trimmed(found.topic),
                                                  why: SolveAnswer.clean(found.why), words: trimmed(found.words), fixed: SolveAnswer.clean(found.fixed),
                                                  region: isBox ? region : nil))
        }
    }

    nonisolated private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension NotebookDocument {
    /// The pages of a range that have something written or typed on them, less the marks this app has made.
    func answeredPages(_ range: Range<Int>) async -> [HomeworkChecker.Page] {
        var found: [HomeworkChecker.Page] = []
        for page in pages[range.clamped(to: 0..<pages.count)] {
            guard !Task.isCancelled else { break }
            var isWritten = page.items.contains { $0.workMark == nil && !($0.text?.string.isEmpty ?? true) }
            // A page that never had any ink needn't be read from disk.
            if !isWritten, page.inkHash != nil || loadedInk(page.id) != nil { isWritten = await !self.ink(page.id).strokes.isEmpty }
            if isWritten { found.append(HomeworkChecker.Page(id: page.id, size: page.size)) }
        }
        return found
    }

    /// A page as it looks, without the marks of an earlier check, as a JPEG no larger than reading it needs.
    func homeworkPicture(_ page: HomeworkChecker.Page) async -> Data? {
        guard var shown = pages.first(where: { $0.id == page.id }) else { return nil }
        if shown.hasItems { shown.items.removeAll { $0.workMark != nil } }
        let ink = await self.ink(page.id), assets = package.assetsDirectory, drawn = shown
        return await Task.detached(priority: .userInitiated) {
            let size = drawn.size, scale = min(2, 2048 / max(size.width, size.height, 1))
            return PageRenderer.image(of: drawn, ink: ink, assets: assets, width: size.width, scale: scale).jpegData(compressionQuality: 0.85)
        }.value
    }

    /// What is printed on the pages of a range that aren't sent, where the questions may be when the answers are on pages of their own.
    func printedText(_ range: Range<Int>, without sent: Set<UUID>, limit: Int = 12_000) async -> String {
        var places: [(file: URL, index: Int)] = []
        for page in pages[range.clamped(to: 0..<pages.count)] where !sent.contains(page.id) {
            if case .pdf(let file, let index) = page.background { places.append((package.assetsDirectory.appending(path: file), index)) }
        }
        guard !places.isEmpty else { return "" }
        let printed = places
        return await Task.detached(priority: .userInitiated) {
            var text = "", open: (file: URL, document: PDFDocument?)?
            for place in printed where text.count < limit {
                if open?.file != place.file { open = (place.file, PDFDocument(url: place.file)) }
                text += (open?.document?.page(at: place.index)?.string ?? "") + "\n"
            }
            return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
        }.value
    }
}

extension LibraryStore {
    func check(of homework: UUID) -> HomeworkCheck? { self.homework.first { $0.id == homework }?.check }

    func setCheck(_ check: HomeworkCheck, of homework: UUID) {
        guard var item = self.homework.first(where: { $0.id == homework }) else { return }
        item.check = check
        putHomework(item)
    }

    func changeMistake(_ id: UUID, in homework: UUID, _ change: (inout HomeworkMistake) -> Void) {
        guard var check = check(of: homework), let index = check.mistakes.firstIndex(where: { $0.id == id }) else { return }
        change(&check.mistakes[index])
        setCheck(check, of: homework)
    }
}
