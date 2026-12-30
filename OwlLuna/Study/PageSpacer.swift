import Observation
import PDFKit
import SwiftUI

/// Makes room for answers on the pages of a PDF: finds where each can be cut, has OpenAI say how much room each question needs, and gives back the
/// pages it becomes. Nothing goes on the pages but that room.
@MainActor
@Observable
final class PageSpacer {
    struct Found: Sendable {
        /// The pages that one becomes, by its ID, which the first of them keeps. A page that needs no more room isn't among them.
        var pieces: [UUID: [NotebookPage]] = [:]
        /// What stopped it before it was through. What it had by then is kept, as it was paid for.
        var error: SolveError?
        /// The pages OpenAI made nothing of.
        var missed: Set<UUID> = []
        /// The pages with nowhere to cut them, which OpenAI wasn't asked about.
        var uncut: Set<UUID> = []
        /// It was stopped, so nothing is known of the pages that aren't in any of these.
        var isStopped = false

        /// `pages` with those that were spread out in their places.
        func pages(for pages: [NotebookPage]) -> [NotebookPage] { pages.flatMap { pieces[$0.id] ?? [$0] } }
    }

    /// Pages that are asked about at once.
    nonisolated static let together = 3

    private(set) var isWorking = false {
        // The screen going dark would cut the answers off, though they would still be paid for.
        didSet { IdleTimer.shared.hold(isWorking, by: self) }
    }
    private(set) var done = 0
    private(set) var total = 0
    @ObservationIgnored private var found = Found()
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Goes through `pages`, which stand on PDFs in `assets`.
    func run(_ pages: [NotebookPage], assets: URL, client: SolveClient, progress: PDFImport.Progress? = nil) async -> Found {
        guard !isWorking, !pages.isEmpty else { return Found() }
        isWorking = true
        found = Found()
        done = 0
        total = pages.count
        // Time to finish if the app is left for a moment. iPadOS gives about half a minute.
        let task = UIApplication.shared.withBackgroundTime("Space to Answer") { await self.go(pages, assets, client, progress) }
        self.task = task
        await task.value
        found.isStopped = task.isCancelled
        self.task = nil
        isWorking = false
        return found
    }

    /// Asks about no more pages. `run` still gives back what it has.
    func cancel() { task?.cancel() }

    private func go(_ pages: [NotebookPage], _ assets: URL, _ client: SolveClient, _ progress: PDFImport.Progress?) async {
        let around = await Self.textAround(pages, assets: assets)
        await withTaskGroup(of: Answer.self) { group in
            var next = 0
            while next < min(Self.together, pages.count), !Task.isCancelled {
                let page = pages[next]
                group.addTask { await Self.spread(page, assets: assets, around: around[page.id], client: client) }
                next += 1
            }
            while let answer = await group.next() {
                switch answer.result {
                case .success(let sheets):
                    if let sheets, let page = pages.first(where: { $0.id == answer.page }) { found.pieces[page.id] = page.spread(over: sheets) }
                case .failure(.unreadable):
                    found.uncut.insert(answer.page)
                case .failure(let error) where error == .refused || error == .tooLong || error == .badReply:
                    found.missed.insert(answer.page)
                case .failure(let error):
                    // The next pages would fail as well. Being stopped isn't a failure.
                    if !Task.isCancelled, found.error == nil { found.error = error }
                }
                done += 1
                progress?(Double(done) / Double(pages.count))
                if next < pages.count, found.error == nil, !Task.isCancelled {
                    let page = pages[next]
                    group.addTask { await Self.spread(page, assets: assets, around: around[page.id], client: client) }
                    next += 1
                }
            }
        }
    }

    // MARK: One page

    private struct Answer: Sendable {
        let page: UUID
        /// The slices of each page it becomes; nil when it stays as it is. `unreadable` when there is nowhere to cut it.
        let result: Result<[[PDFSlice]]?, SolveError>
    }

    /// The end of what is printed on the page before, and the beginning of the page after.
    struct Around: Sendable {
        var before = ""
        var after = ""
    }

    /// One row of handwriting, on paper as wide as a letter.
    nonisolated static let row: CGFloat = 26

    /// How large things are on a page beside one of ordinary paper, as pages are shown at the same width.
    nonisolated static func unit(_ size: CGSize) -> CGFloat { min(max(min(size.width, size.height) / 612, 0.4), 4) }

    nonisolated private static func spread(_ page: NotebookPage, assets: URL, around: Around?, client: SolveClient) async -> Answer {
        do {
            return Answer(page: page.id, result: .success(try await sheets(page, assets: assets, around: around ?? Around(), client: client)))
        } catch {
            return Answer(page: page.id, result: .failure(error as? SolveError ?? .lost))
        }
    }

    nonisolated private static func sheets(_ page: NotebookPage, assets: URL, around: Around, client: SolveClient) async throws -> [[PDFSlice]]? {
        guard let gaps = gaps(on: page, assets: assets) else { throw SolveError.unreadable }
        guard gaps.print != nil else { return nil }
        // Two columns are only a guess: the choices of a question stand side by side as well.
        for columns in gaps.lane == nil ? [false] : [true, false] {
            guard let spread = PageSpread(gaps, columns: columns), let picture = picture(of: page, spread, assets: assets) else { continue }
            try Task.checkCancellation()
            let room = try await client.answerRoom(picture, columns: columns, before: around.before, after: around.after)
            if columns, !room.columns { continue }
            guard let wanted = wanted(room, on: spread) else { throw SolveError.badReply }
            return spread.pages(wanted)
        }
        throw SolveError.unreadable
    }

    /// The room for each place as points, or nil when the answer names a line that isn't there.
    nonisolated static func wanted(_ room: SolveClient.AnswerRoom, on spread: PageSpread) -> [Int: CGFloat]? {
        var wanted: [Int: CGFloat] = [:]
        for place in room.places {
            guard spread.places.indices.contains(place.line - 1) else { return nil }
            let height = CGFloat(min(max(place.rows, 0), 30)) * row * unit(spread.size)
            wanted[place.line - 1] = max(wanted[place.line - 1] ?? 0, height)
        }
        return wanted
    }

    /// Where the page can be cut. Nil when it can't be drawn, or isn't shown at its PDF page's own size, which the slices go by.
    nonisolated static func gaps(on page: NotebookPage, assets: URL) -> PageGaps? {
        guard case .pdf(let file, let index) = page.background, page.pdfSlices.isEmpty, page.size.width >= 72, page.size.height >= 72,
              let document = CGPDFDocument(assets.appending(path: file) as CFURL), let sheet = document.page(at: index + 1) else { return nil }
        let shown = PageRenderer.displaySize(of: sheet)
        guard abs(shown.width - page.size.width) < 0.5, abs(shown.height - page.size.height) < 0.5 else { return nil }
        let scale = min(2, 1600 / max(shown.width, shown.height))
        let width = Int((shown.width * scale).rounded(.up)), height = Int((shown.height * scale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        PageRenderer.drawPaper(page, assets: assets, in: ctx, size: shown, night: false)
        guard let data = ctx.data else { return nil }
        let count = width * height * 4
        var gaps = PageGaps(pixels: UnsafeBufferPointer(start: data.bindMemory(to: UInt8.self, capacity: count), count: count), width: width, height: height, scale: scale)
        gaps.size = page.size
        return gaps
    }

    /// The page with a thin numbered line at every place it can be cut, for OpenAI alone to see. The numbers stand beside the page, not on it.
    nonisolated static func picture(of page: NotebookPage, _ spread: PageSpread, assets: URL) -> Data? {
        let unit = unit(page.size), margin = 44 * unit
        let size = CGSize(width: page.size.width + margin * 2, height: page.size.height)
        let format = UIGraphicsImageRendererFormat(scale: min(2.5, 2048 / max(size.width, size.height)), opaque: true)
        let words: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10 * unit, weight: .semibold), .foregroundColor: UIColor.red]
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ctx.saveGState()
            ctx.translateBy(x: margin, y: 0)
            PageRenderer.drawPaper(page, assets: assets, in: ctx, size: page.size, night: false)
            ctx.restoreGState()
            UIColor.red.setStroke()
            ctx.setLineWidth(0.6 * unit)
            for (index, place) in spread.places.enumerated() {
                let strand = spread.strands[place.strand], isRight = strand.minX > 0
                // Close under what it belongs to, also above a wide blank.
                let y = min(place.free.top + 6 * unit, place.free.middle)
                let number = NSAttributedString(string: String(index + 1), attributes: words), box = number.size()
                // Every other one further out, as lines of small print are closer together than the numbers are tall.
                let out = index.isMultiple(of: 2) ? 2 * unit : 22 * unit
                let left = isRight ? size.width - out - box.width : out
                number.draw(at: CGPoint(x: left, y: min(max(y - box.height / 2, 0), size.height - box.height)))
                ctx.move(to: CGPoint(x: isRight ? margin + strand.minX + 2 * unit : left + box.width + 2 * unit, y: y))
                ctx.addLine(to: CGPoint(x: isRight ? left - 2 * unit : margin + strand.maxX - 2 * unit, y: y))
                ctx.strokePath()
            }
        }.jpegData(compressionQuality: 0.85)
    }

    /// What is printed next to each page in its PDF, which tells whether a question goes on over the page.
    nonisolated private static func textAround(_ pages: [NotebookPage], assets: URL) async -> [UUID: Around] {
        await Task.detached(priority: .userInitiated) {
            var found: [UUID: Around] = [:], open: (file: String, document: PDFDocument?)?, read: [Int: String] = [:]
            for page in pages {
                guard case .pdf(let file, let index) = page.background else { continue }
                if open?.file != file {
                    open = (file, PDFDocument(url: assets.appending(path: file)))
                    read = [:]
                }
                func text(_ index: Int) -> String {
                    if let text = read[index] { return text }
                    guard let document = open?.document, (0..<document.pageCount).contains(index) else { return "" }
                    let text = (document.page(at: index)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    read[index] = text
                    return text
                }
                found[page.id] = Around(before: String(text(index - 1).suffix(800)), after: String(text(index + 1).prefix(800)))
            }
            return found
        }.value
    }
}

extension NotebookDocument {
    /// The PDF pages of a range with nothing on them but the links they came with, and not spread out already.
    func untouchedPDFPages(_ range: Range<Int>) async -> [NotebookPage] {
        var found: [NotebookPage] = []
        for page in Array(pages[range.clamped(to: 0..<pages.count)]) {
            guard !Task.isCancelled else { break }
            if await isUntouchedPDFPage(page.id) { found.append(page) }
        }
        return found
    }

    func isUntouchedPDFPage(_ id: UUID) async -> Bool {
        guard let page = pages.first(where: { $0.id == id }), page.hasPDFText, page.pdfSlices.isEmpty, !damagedPages.contains(id),
              // What a newer version of the app put there counts too.
              (page.extra["items"]?.arrayValue ?? []).allSatisfy({ $0["pdf"]?.boolValue == true }) else { return false }
        guard page.inkHash != nil || loadedInk(id) != nil else { return true }
        return await ink(id).strokes.isEmpty && !damagedPages.contains(id)
    }
}
