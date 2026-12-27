import PencilKit
import SwiftUI

/// The Math Pen: what is written with a pen is read by OpenAI once the pen has rested, and set as a formula in its place.
/// The wait and the reading are kept apart. Writing on starts the wait again, but never drops a reading, which is paid for.
@MainActor
final class MathPen {
    /// A formula set from ink, and that ink, so that what is written on the end of it can be read with it.
    private struct Shown {
        var pageID: UUID
        var itemID: UUID
        var string: String
        var ink: PKDrawing
    }

    private struct Piece {
        var pageID: UUID
        /// The strokes still on the page, each known by when it was begun.
        var stamps: Set<Date>
        /// What is read: those strokes, and before them the ink of the formula they carry on.
        var ink: PKDrawing
        var after: Shown?
    }

    private struct Drawing {
        var stamps: Set<Date>
        /// How near more of it may be. What may be a drawing may also be maths, which is written further apart.
        var reach: CGFloat
    }

    /// Reads each drawing as lines of LaTeX, or nil for one that is no writing but a drawing. A test puts its own in.
    var read: @MainActor ([PKDrawing]) async throws -> [[String]?] = { try await MathPen.readWithOpenAI($0) }
    var pause = InkMath.pause

    private let document: NotebookDocument
    private let toolbox: Toolbox
    /// Whether the page is being written on or its ink moved about, so that nothing on it may be replaced now.
    private let isBusy: () -> Bool
    private var unread: [UUID: Set<Date>] = [:]
    /// Strokes whose reading failed after it may have been paid for. They wait for something new to be written.
    private var held: [UUID: Set<Date>] = [:]
    /// What was read as a drawing, such as a Lewis structure, or may be the first of one. It stays ink, and is looked at again as
    /// a whole with what is drawn on it: a bond added alone would look like a minus sign.
    private var drawn: [UUID: [Drawing]] = [:]
    private var rest: Task<Void, Never>?
    private var isReading = false
    /// Readings that came back and wait for the pen to rest.
    private var landed: [(piece: Piece, lines: [String]?)] = []
    /// The formulas set last, the newest at the end.
    private var shown: [Shown] = []
    private var isAway = false

    init(document: NotebookDocument, toolbox: Toolbox, isBusy: @escaping () -> Bool) {
        self.document = document
        self.toolbox = toolbox
        self.isBusy = isBusy
    }

    // MARK: Writing

    /// A stroke landed that is to become part of a formula.
    func note(_ stroke: PKStroke, onPage pageID: UUID) {
        unread.merge(held) { $0.union($1) }
        held = [:]
        unread[pageID, default: []].insert(stroke.path.creationDate)
        toolbox.keepMathOn()
        stir()
    }

    /// The pen went down or came up: what is waiting waits for another whole rest.
    func stir() {
        rest?.cancel()
        rest = nil
        guard !isAway, !unread.isEmpty || !landed.isEmpty else { return }
        let pause = pause
        rest = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled, let self else { return }
            rest = nil
            settle()
        }
    }

    /// Turned off, nothing more is sent: what wasn't read yet stays ink. What was already sent is still set.
    func toolChanged() {
        guard !toolbox.typesMath else { return }
        held = [:]
        guard !unread.isEmpty else { return }
        unread = [:]
        stir()
    }

    /// The pages went off the screen, or came back.
    func setAway(_ away: Bool) {
        isAway = away
        stir()
    }

    private func settle() {
        guard !isAway else { return }
        if isBusy() { return stir() }
        let replies = landed
        landed = []
        for reply in replies { setType(reply.lines, for: reply.piece) }
        send()
    }

    // MARK: Reading

    /// Sends everything that waits in one request, unless one is still out.
    private func send() {
        guard !isReading, toolbox.typesMath, !document.isReadOnly else { return }
        let pieces = waiting()
        guard !pieces.isEmpty else { return }
        for piece in pieces {
            unread[piece.pageID]?.subtract(piece.stamps)
            if unread[piece.pageID]?.isEmpty == true { unread[piece.pageID] = nil }
        }
        isReading = true
        let ink = pieces.map(\.ink), read = read
        UIApplication.shared.withBackgroundTime("Math Pen") { [weak self] in
            do {
                let lines = try await read(ink)
                guard lines.count == pieces.count else { throw SolveError.badReply }
                self?.finish(pieces, lines)
            } catch {
                self?.fail(pieces, error)
            }
        }
    }

    private static func readWithOpenAI(_ ink: [PKDrawing]) async throws -> [[String]?] {
        guard let key = SolveKey.shared.value else { throw SolveError.wrongKey }
        let pictures = await SolveInk.pictures(of: ink)
        guard pictures.count == ink.count else { throw SolveError.badReply }
        return try await SolveClient(key: key).transcribe(pictures)
    }

    /// The unread strokes still on their pages, as separate pieces of maths.
    private func waiting() -> [Piece] {
        var pieces: [Piece] = []
        for (pageID, fresh) in unread {
            guard let page = document.pages.first(where: { $0.id == pageID }) else {
                unread[pageID] = nil
                continue
            }
            // The ink of a page far off may be out of memory. It is read once it is back.
            guard let ink = document.loadedInk(pageID) else { continue }
            let written = ink.strokes.filter { fresh.contains($0.path.creationDate) }
            unread[pageID] = written.isEmpty ? nil : Set(written.map(\.path.creationDate))
            let drawings = drawn[pageID] ?? [], sketched = drawings.reduce(into: Set<Date>()) { $0.formUnion($1.stamps) }
            let split = InkMath.joined(written.filter { !sketched.contains($0.path.creationDate) }, to: drawings.map { drawing in
                (strokes: ink.strokes.filter { drawing.stamps.contains($0.path.creationDate) }, reach: drawing.reach)
            })
            for drawing in split.drawings {
                let stamps = Set(drawing.map(\.path.creationDate))
                guard !stamps.isDisjoint(with: fresh) else { continue }
                pieces.append(Piece(pageID: pageID, stamps: stamps, ink: PKDrawing(strokes: ink.strokes.filter { stamps.contains($0.path.creationDate) })))
            }
            for group in InkMath.groups(split.rest) {
                let stamps = Set(group.map(\.path.creationDate))
                guard let before = formula(carriedOnBy: group, on: page) else {
                    pieces.append(Piece(pageID: pageID, stamps: stamps, ink: PKDrawing(strokes: group)))
                    continue
                }
                if let index = pieces.firstIndex(where: { $0.after?.itemID == before.shown.itemID }) {
                    pieces[index].stamps.formUnion(stamps)
                    pieces[index].ink = PKDrawing(strokes: pieces[index].ink.strokes + group)
                } else {
                    let kept = InkMath.fitted(before.shown.ink, to: InkMath.frame(of: before.item))
                    pieces.append(Piece(pageID: pageID, stamps: stamps, ink: PKDrawing(strokes: kept.strokes + group), after: before.shown))
                }
            }
        }
        return Array(pieces.prefix(InkMath.mostPieces))
    }

    /// The formula set lately that these strokes carry on, if it still says what was read.
    private func formula(carriedOnBy strokes: [PKStroke], on page: NotebookPage) -> (shown: Shown, item: PageItem)? {
        let bounds = PKDrawing(strokes: strokes).bounds
        for shown in self.shown.reversed() where shown.pageID == page.id {
            guard let item = item(of: shown) else { continue }
            let lines = shown.string.split(separator: "\n").count
            if InkMath.continues(bounds, after: InkMath.frame(of: item), lineHeight: item.size.height / CGFloat(max(lines, 1))) { return (shown, item) }
        }
        return nil
    }

    /// Its box, unless that was deleted, turned or changed by hand.
    private func item(of shown: Shown) -> PageItem? {
        document.pages.first { $0.id == shown.pageID }?.items.first { $0.id == shown.itemID && $0.rotation == 0 && $0.text?.string == shown.string }
    }

    // MARK: What comes back

    private func finish(_ pieces: [Piece], _ lines: [[String]?]) {
        isReading = false
        if document.notices.contains(where: { $0.kind == .mathPenTrouble }) { document.dismissNotices(.mathPenTrouble) }
        for (piece, lines) in zip(pieces, lines) { landed.append((piece: piece, lines: lines)) }
        // Otherwise the pen is writing, and its next rest settles it.
        if rest == nil { settle() }
    }

    private func fail(_ pieces: [Piece], _ error: any Error) {
        isReading = false
        if error is CancellationError { return readAgain(pieces) }
        for piece in pieces { stayDrawn(piece) }
        let failure = error as? SolveError ?? .badReply
        switch failure {
        case .offline, .timedOut, .lost, .busy, .server:
            hold(pieces)
            document.noteMathPenTrouble(String(localized: "\(failure.message) What you wrote stays as ink, and is read with what you write next."))
        case .wrongKey, .noCredit, .spendLimit, .noModel, .noAccess, .rejected:
            toolbox.typesMath = false
            document.noteMathPenTrouble(String(localized: "\(failure.message) Math Pen is off."))
        default:
            document.noteMathPenTrouble(String(localized: "Math Pen couldn't read that, so it stays as ink."))
            // What was written meanwhile is another matter.
            if rest == nil { settle() }
        }
    }

    /// Sent with the next thing written, not by itself: it may have been paid for already. What was written on it during
    /// the reading is such a thing, and would make no sense read alone.
    private func hold(_ pieces: [Piece]) {
        guard toolbox.typesMath else { return }
        for piece in pieces {
            let strokes = document.loadedInk(piece.pageID)?.strokes ?? [], written = strokes.filter { piece.stamps.contains($0.path.creationDate) }
            if isWrittenOn(written, among: strokes, onPage: piece.pageID) {
                readAgain([piece])
            } else {
                held[piece.pageID, default: []].formUnion(piece.stamps)
            }
        }
    }

    private func readAgain(_ pieces: [Piece]) {
        guard toolbox.typesMath else { return }
        for piece in pieces { unread[piece.pageID, default: []].formUnion(piece.stamps) }
    }

    /// Takes the ink off the page and sets what it read as where it stood, as one undo step: Undo gives the ink back,
    /// and it then stays ink.
    private func setType(_ lines: [String]?, for piece: Piece) {
        guard let page = document.pages.first(where: { $0.id == piece.pageID }), !document.isReadOnly else { return }
        guard let ink = document.loadedInk(page.id) else { return landed.append((piece: piece, lines: lines)) }
        let written = ink.strokes.filter { piece.stamps.contains($0.path.creationDate) }, left = Set(written.map(\.path.creationDate))
        let before = piece.after.flatMap { item(of: $0) }
        // Erased in part, written on since, or on the end of a formula that isn't what it was: what is there now is read instead.
        var now = piece
        now.stamps = left
        guard left == piece.stamps, piece.after == nil || before != nil else { return left.isEmpty ? () : readAgain([now]) }
        // Read again only once more is drawn on it, and then as a whole. Maths written near it meanwhile is read alone.
        guard let lines, !InkMath.isStructure(lines) else { return keepDrawn(piece, over: before) }
        guard !isWrittenOn(written, among: ink.strokes, onPage: page.id) else { return readAgain([now]) }
        guard !lines.isEmpty, let first = written.first else { return stayDrawn(piece) }
        // What was a formula already is maths, whatever it looks like now.
        if before == nil, InkMath.mayBeginStructure(lines) { return setDrawn(piece.pageID, piece.stamps, reach: InkMath.reach) }
        drawn[page.id]?.removeAll { !$0.stamps.isDisjoint(with: piece.stamps) }
        let bounds = PKDrawing(strokes: written).bounds, place = before.map { InkMath.frame(of: $0).union(bounds) } ?? bounds
        guard var new = InkMath.box(for: lines, replacing: place, tint: InkTyping.tint(for: first.ink.color), like: before?.text, pageSize: page.size) else {
            return document.noteMath(lines, strokes: written, onPage: page.id)
        }
        if let before {
            new.id = before.id
            new.raw = before.raw
        }
        let action = String(localized: "Math Pen"), string = new.text?.string ?? "", set = new
        guard document.updateInk([page.id: PKDrawing(strokes: ink.strokes.filter { !piece.stamps.contains($0.path.creationDate) })], actionName: action) else { return }
        document.updateItems(onPage: page.id, actionName: action) { items in
            if let index = items.firstIndex(where: { $0.id == set.id }) { items[index] = set } else { items.append(set) }
        }
        shown.removeAll { $0.itemID == set.id }
        shown.append(Shown(pageID: page.id, itemID: set.id, string: string, ink: piece.ink))
        if shown.count > InkMath.mostPieces { shown.removeFirst() }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        AccessibilityNotification.Announcement(String(localized: "Set as a formula: \(MathRun.spoken(string))")).post()
    }

    /// Leaves a drawing as ink. What was set as a formula before more was drawn on it was the first of the drawing, so its ink comes back.
    private func keepDrawn(_ piece: Piece, over formula: PageItem?) {
        setDrawn(piece.pageID, piece.stamps, reach: InkMath.drawingReach)
        guard let formula, let ink = document.loadedInk(piece.pageID) else { return }
        let first = piece.ink.strokes.filter { !piece.stamps.contains($0.path.creationDate) }, action = String(localized: "Math Pen")
        guard document.updateInk([piece.pageID: PKDrawing(strokes: ink.strokes + first)], actionName: action) else { return }
        document.updateItems(onPage: piece.pageID, actionName: action) { $0.removeAll { $0.id == formula.id } }
        shown.removeAll { $0.itemID == formula.id }
        setDrawn(piece.pageID, piece.stamps.union(first.map(\.path.creationDate)), reach: InkMath.drawingReach)
    }

    /// Makes one drawing of these strokes and of any drawing they are part of.
    private func setDrawn(_ pageID: UUID, _ stamps: Set<Date>, reach: CGFloat) {
        let parts = (drawn[pageID] ?? []).filter { !$0.stamps.isDisjoint(with: stamps) }
        drawn[pageID, default: []].removeAll { !$0.stamps.isDisjoint(with: stamps) }
        drawn[pageID, default: []].append(Drawing(stamps: parts.reduce(stamps) { $0.union($1.stamps) }, reach: reach))
    }

    /// Strokes on a drawing whose reading came to nothing are part of it all the same.
    private func stayDrawn(_ piece: Piece) {
        guard let part = drawn[piece.pageID]?.first(where: { !$0.stamps.isDisjoint(with: piece.stamps) }) else { return }
        setDrawn(piece.pageID, piece.stamps, reach: part.reach)
    }

    /// Whether strokes that aren't read yet have joined these, as a denominator written during the reading has.
    private func isWrittenOn(_ written: [PKStroke], among strokes: [PKStroke], onPage pageID: UUID) -> Bool {
        guard let unread = unread[pageID] else { return false }
        let stamps = Set(written.map(\.path.creationDate)), more = strokes.filter { unread.contains($0.path.creationDate) }
        return InkMath.groups(written + more).contains { group in
            group.contains { stamps.contains($0.path.creationDate) } && group.contains { unread.contains($0.path.creationDate) }
        }
    }
}

/// Asked for once, before the Math Pen can be turned on.
struct MathPenKeySheet: View {
    let turnOn: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SolveKeyNeeded(why: "Math Pen uses your own OpenAI account. While it is on, everything you write with a pen is sent to OpenAI each time you pause, and each reading costs a little. It turns itself off after 10 minutes without writing.") {
                dismiss()
                turnOn()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surface)
            .navigationTitle("Math Pen")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
    }
}
