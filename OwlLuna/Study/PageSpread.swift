import CoreGraphics

/// Moves the pieces of a page apart to leave room for answers, over as many pages of the same size as it takes. Every piece keeps its size and its
/// place across the page, and nothing is drawn that wasn't there: a border or a tint that ran through a gap runs on through the wider one.
struct PageSpread: Sendable {
    /// One gap that room can be left at, and what stands above it.
    struct Place: Sendable, Equatable {
        var gap: PageGaps.Gap
        /// The part of it that is moved apart: all of it, unless something pale stands in it.
        var free: PageGaps.Gap
        /// Which part of the page it is in, from the top; columns side by side are parts of their own.
        var strand: Int
        /// Whether the blank below may be taken for the room, as under the last question.
        var gives = false
        /// Where what comes below begins, for the last place of a part.
        var end: CGFloat?
    }

    /// A part of the page that is as wide as it or one of its columns, with its gaps from the top.
    struct Strand: Sendable, Equatable {
        var minX: CGFloat
        var maxX: CGFloat
        var top: CGFloat
        var places: [Int] = []
    }

    let size: CGSize
    private(set) var places: [Place] = []
    private(set) var strands: [Strand] = []
    /// The parts from the top down; the ones in one row stand side by side.
    private(set) var rows: [[Int]] = []
    /// From here down is the page's foot, with its number. It stays where it is, on the last page.
    private(set) var foot: CGFloat = 0
    /// Where what is moved to a page of its own begins.
    private var head: CGFloat = 36

    /// The part of the paper left under the last thing on a page, and above the foot.
    private static let edge: CGFloat = 4

    private let gaps: PageGaps
    private let columns: Bool
    private let hasFoot: Bool

    /// Nil when there is nothing on the page that room can be left at. `columns` is for a page that is read down one column and then the other.
    init?(_ gaps: PageGaps, columns: Bool = false) { self.init(gaps, columns: columns, over: nil) }

    private init?(_ gaps: PageGaps, columns: Bool, over: PageGaps.Gap?) {
        size = gaps.size
        self.gaps = gaps
        self.columns = columns
        hasFoot = over != nil
        guard let print = gaps.print else { return nil }
        // A footer or a scan's dark edge may reach to the end of the paper.
        let free = gaps.across.last { $0.top >= print.upperBound - 1 }
        let below = free ?? PageGaps.Gap(top: min(print.upperBound, size.height), bottom: size.height, isPlain: false)
        let inner = gaps.across.filter { $0.top > print.lowerBound && $0.bottom < print.upperBound }
        var tail = below
        foot = below.middle
        if let over {
            tail = over
            foot = max(over.middle, over.bottom - Self.edge)
        }
        head = min(max(print.lowerBound, 36), 60)
        guard foot > head + 144 else { return nil }
        let body = inner.filter { $0.top < tail.top }
        guard free != nil || !body.isEmpty else { return nil }

        var start = gaps.lane.flatMap { lane in (inner + [tail]).first { $0.bottom >= lane.top && $0.top < tail.top } } ?? body.first
        var opening = start.map { start in body.filter { $0.top <= start.top } } ?? []
        // Without a title across them the columns begin at the top, and their lines needn't leave a band right across anywhere near it.
        if let lane = gaps.lane, lane.top < print.lowerBound, let above = gaps.across.first(where: { $0.bottom <= print.lowerBound + 1 }) {
            start = above
            opening = [above]
        }
        if columns, let lane = gaps.lane, let start, let end = (body + [tail]).last(where: { $0.top <= lane.bottom }), end.top > start.top {
            // Above something pale, or below it, as the parts before and after are cut there too.
            let turn = start.free.middle, close = end.free.middle
            add([(0, size.width, 0, opening)], end: nil)
            func within(_ gaps: [PageGaps.Gap]) -> [PageGaps.Gap] {
                var list = gaps.filter { $0.middle > start.bottom && $0.top < end.top - 1 }
                // The blank below a column reaches to where the columns end, unless what runs through it ends before that, as a rule between them may.
                if let last = list.last, last.bottom > end.top + 0.01 {
                    list[list.count - 1] = PageGaps.Gap(top: last.top, bottom: end.bottom, isPlain: last.isPlain, pale: Self.both(last.pale, end.pale), through: last.through ?? end.through)
                } else {
                    list.append(end)
                }
                return list
            }
            add([(0, lane.x, turn, within(gaps.left)), (lane.x, size.width, turn, within(gaps.right))], end: end.top < tail.top ? close : foot)
            if end.top < tail.top { add([(0, size.width, close, body.filter { $0.top > end.top } + [tail])], end: foot) }
        } else {
            add([(0, size.width, 0, body + [tail])], end: foot)
        }
    }

    private static func both(_ one: ClosedRange<CGFloat>?, _ other: ClosedRange<CGFloat>?) -> ClosedRange<CGFloat>? {
        guard let one, let other else { return one ?? other }
        return min(one.lowerBound, other.lowerBound)...max(one.upperBound, other.upperBound)
    }

    private mutating func add(_ parts: [(CGFloat, CGFloat, CGFloat, [PageGaps.Gap])], end: CGFloat?) {
        var row: [Int] = []
        for (minX, maxX, top, gaps) in parts {
            var strand = Strand(minX: minX, maxX: maxX, top: top)
            for (index, gap) in gaps.enumerated() {
                strand.places.append(places.count)
                let end = index == gaps.count - 1 ? end : nil
                // The room below the last question may be written on, whatever is pale there.
                places.append(Place(gap: gap, free: end == nil ? gap.free : gap, strand: strands.count, gives: end != nil && gap.isBlank, end: end))
            }
            row.append(strands.count)
            strands.append(strand)
        }
        rows.append(row)
    }

    // MARK: Laying out

    private struct Cut {
        let y: CGFloat
        let room: CGFloat
        let gap: PageGaps.Gap
    }

    /// The same with what stands low on the page, below the last room `wanted`, as its foot: its number, with a rule or a border that goes with it.
    /// Nil when there is no such thing, as when the last question is the last thing printed.
    private func footed(_ wanted: [Int: CGFloat]) -> (spread: PageSpread, wanted: [Int: CGFloat])? {
        guard !hasFoot, let print = gaps.print else { return nil }
        let asked = wanted.filter { places.indices.contains($0.key) && $0.value > 0 }
        let last = asked.keys.map { places[$0].gap.top }.max() ?? 0
        let low = gaps.across.filter { $0.top > print.lowerBound && $0.bottom < print.upperBound && $0.bottom > size.height * 0.88 && $0.top >= last - 1.5 }
        // What begins in the bottom margin goes with the number: a rule, a second line, the page's border.
        guard let over = low.filter({ $0.bottom > size.height * 0.92 }).max(by: { $0.height < $1.height }) ?? low.last,
              let spread = PageSpread(gaps, columns: columns, over: over) else { return nil }
        var same: [Int: CGFloat] = [:]
        for (index, room) in asked {
            let gap = places[index].gap, x = strands[places[index].strand].minX
            guard let match = spread.places.indices.first(where: { spread.strands[spread.places[$0].strand].minX == x && abs(spread.places[$0].gap.top - gap.top) <= 1.5 }) else { return nil }
            same[match] = max(same[match] ?? 0, room)
        }
        return (spread, same)
    }

    /// The pages the page becomes with the room `wanted` at its places, each as its pieces. The blank that is there already counts. Nil when nothing would move.
    func pages(_ wanted: [Int: CGFloat]) -> [[PDFSlice]]? {
        if let footed = footed(wanted) { return footed.spread.pages(footed.wanted) }
        var moves = false
        let cuts = strands.map { strand in
            strand.places.compactMap { index -> Cut? in
                let place = places[index], gap = place.free, room = wanted[index] ?? 0
                if place.gives {
                    let from = min(gap.top + Self.edge, gap.middle)
                    return Cut(y: from, room: max(room - (from - gap.top), 0), gap: gap)
                }
                if let end = place.end {
                    // Not quite blank, so none of it is left out.
                    if room > gap.height + 1 { moves = true }
                    return Cut(y: end, room: max(room - gap.height, 0), gap: gap)
                }
                guard room > gap.height + 1 else {
                    // The part above the columns ends at its last gap in any case.
                    return index == strand.places.last && strands.count > 1 ? Cut(y: gap.middle, room: 0, gap: gap) : nil
                }
                moves = true
                return Cut(y: gap.middle, room: room - gap.height, gap: gap)
            }
        }
        // Room below the last question may be there already.
        for (index, room) in wanted where places.indices.contains(index) && places[index].gives && room > places[index].gap.height { moves = true }
        guard moves else { return nil }

        var sheets = Sheets(size: size), page = 0, y: CGFloat = 0
        for (number, row) in rows.enumerated() {
            var ends: [(page: Int, y: CGFloat, cut: Cut?, strand: Strand)] = []
            for index in row {
                let end = lay(strands[index], cuts[index], page: page, y: y, on: &sheets)
                ends.append((end.page, end.y, cuts[index].last, strands[index]))
            }
            let last = ends.map(\.page).max() ?? page
            page = last
            y = ends.filter { $0.page == last }.map(\.y).max() ?? y
            // What runs down through the page runs on beside the longest column, and down to the foot.
            for end in ends {
                guard let cut = end.cut else { continue }
                for sheet in end.page...page {
                    let from = sheet == end.page ? end.y : 0
                    sheets.carry(cut.gap, end.strand, from: from, to: sheet < page ? size.height : number == rows.count - 1 ? foot : y, on: sheet)
                }
            }
        }
        sheets.put(CGRect(x: 0, y: foot, width: size.width, height: size.height - foot), at: foot, on: page)
        return sheets.pages
    }

    private func lay(_ strand: Strand, _ cuts: [Cut], page: Int, y: CGFloat, on sheets: inout Sheets) -> (page: Int, y: CGFloat) {
        var page = page, y = y, from = strand.top, before: Cut?
        func turn(_ sheets: inout Sheets, by cut: Cut?) {
            if let cut { sheets.carry(cut.gap, strand, from: y, to: size.height, on: page) }
            page += 1
            if let cut { sheets.carry(cut.gap, strand, from: 0, to: head, on: page) }
            y = head
        }
        for cut in cuts {
            let height = cut.y - from
            if height > 0 {
                let left = foot - y
                // A question goes to the next page with its room when under half of that would fit below it here.
                if y > head, height > left + 0.01 || (height + cut.room / 2 > left && height + cut.room <= foot - head) { turn(&sheets, by: before) }
                if y + height > foot { y = max(0, min(y, foot - height)) }
                sheets.put(CGRect(x: strand.minX, y: from, width: strand.maxX - strand.minX, height: height), at: y, on: page)
                y += height
            }
            before = cut
            var room = cut.room
            while room > 0 {
                let taken = min(room, max(foot - y, 0))
                sheets.carry(cut.gap, strand, from: y, to: y + taken, on: page)
                y += taken
                room -= taken
                // What is left over isn't worth a page.
                guard room >= 72, room >= cut.room * 0.35 else { break }
                turn(&sheets, by: cut)
            }
            from = max(from, cut.y)
        }
        return (page, y)
    }

    private struct Sheets {
        let size: CGSize
        private var pieces: [[PDFSlice]] = [[]]
        private var strips: [[PDFSlice]] = [[]]

        /// The strips first, so that the pieces lie over their ends.
        var pages: [[PDFSlice]] { zip(strips, pieces).map(+) }

        init(size: CGSize) { self.size = size }

        private mutating func open(_ page: Int) {
            while pieces.count <= page {
                pieces.append([])
                strips.append([])
            }
        }

        mutating func put(_ source: CGRect, at y: CGFloat, on page: Int) {
            open(page)
            guard source.height > 0 else { return }
            pieces[page].append(PDFSlice(source: source, target: CGRect(x: source.minX, y: y, width: source.width, height: source.height)))
        }

        /// The blank of a gap drawn out over a wider one, with what runs through it. As much of it as there is, or the grain of a scan turns into streaks.
        mutating func carry(_ gap: PageGaps.Gap, _ strand: Strand, from: CGFloat, to: CGFloat, on page: Int) {
            open(page)
            let gap = gap.free
            guard !gap.isPlain, gap.height > 0.1, to - from > 0.01 else { return }
            // Under the ends of the pieces, so that no seam shows between them.
            let top = max(from - 0.5, 0), bottom = min(to + 0.5, size.height)
            let height = max(min(gap.height - 4, (bottom - top) / 1.05), min(gap.height / 2, 0.5))
            // Only what runs straight down, where there is something else in it as well: a watermark would be there twice, and drawn out.
            for part in gap.through ?? [strand.minX...strand.maxX] {
                let left = max(part.lowerBound, strand.minX), right = min(part.upperBound, strand.maxX)
                guard right > left else { continue }
                strips[page].append(PDFSlice(source: CGRect(x: left, y: gap.middle - height / 2, width: right - left, height: height),
                                             target: CGRect(x: left, y: top, width: right - left, height: bottom - top)))
            }
        }
    }
}
