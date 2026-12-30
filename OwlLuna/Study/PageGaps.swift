import CoreGraphics

/// Where a page can be cut across without touching anything printed on it: the blank bands between its lines, and the lane between two columns.
/// It is worked out from the pixels, so it holds for any PDF, scans included. All in the page's points, down from its top.
struct PageGaps: Sendable, Equatable {
    /// A band with nothing in it but what runs straight down through it, such as a border or a tint.
    struct Gap: Sendable, Equatable {
        var top: CGFloat
        var bottom: CGFloat
        /// White right across, so there is nothing to carry on through a wider gap.
        var isPlain = true
        /// Where in it something stands that is too pale to count as print, such as a grey hint or a watermark.
        var pale: ClosedRange<CGFloat>?
        /// Where across the page something runs straight down through one with something pale in it. Nil for all of it.
        var through: [ClosedRange<CGFloat>]?

        var height: CGFloat { bottom - top }
        var middle: CGFloat { (top + bottom) / 2 }
        var isBlank: Bool { pale == nil }

        /// The wider part of it above or below what is pale, which can be cut and drawn out without touching that.
        var free: Gap {
            guard let pale else { return self }
            var free = self
            if pale.lowerBound - top >= bottom - pale.upperBound { free.bottom = pale.lowerBound } else { free.top = pale.upperBound }
            free.pale = nil
            return free
        }
    }

    /// The lane between two columns, and how far it reaches.
    struct Lane: Sendable, Equatable {
        var x: CGFloat
        var top: CGFloat
        var bottom: CGFloat
    }

    var size: CGSize
    /// From the first thing printed to the last. Nil for an empty page.
    var print: ClosedRange<CGFloat>?
    /// The bands right across the page, from the top one to the one below everything.
    var across: [Gap] = []
    var lane: Lane?
    /// The bands of each column.
    var left: [Gap] = []
    var right: [Gap] = []

    /// Bands thinner than this lie inside a line of text, as over a row of i's.
    static let least: CGFloat = 1.5
    /// What runs down at least this far is a border, a rule or a tint and may be cut; a shorter stroke may be a letter.
    static let long: CGFloat = 40
    /// How far a colour is from the paper's before it counts as printed.
    private static let step = 40

    /// `pixels` are RGBA, four bytes each, `scale` of them to a point.
    init(pixels: UnsafeBufferPointer<UInt8>, width: Int, height: Int, scale: CGFloat) {
        size = CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        guard width > 0, height > 0, pixels.count >= width * height * 4 else { return }
        let short = Self.shortMarks(pixels, width, height, long: Int((Self.long * scale).rounded()))
        var first: Int?, last = 0
        for y in 0..<height where (0..<width).contains(where: { short[y * width + $0] }) {
            if first == nil { first = y }
            last = y
        }
        guard let first else { return }
        print = CGFloat(first) / scale...CGFloat(last + 1) / scale

        let isWhitePaper = Self.paper(pixels, width * height).allSatisfy { $0 >= 250 }
        func bands(_ columns: Range<Int>, least: CGFloat) -> [Gap] {
            Self.bands(pixels, short, width, height, columns, least: Int((least * scale).rounded(.up)), along: Int((12 * scale).rounded())).map {
                let pale = Self.pale(pixels, width, columns, $0, side: max(Int(4 * scale), 2))
                return Gap(top: CGFloat($0.lowerBound) / scale, bottom: CGFloat($0.upperBound) / scale, isPlain: Self.isWhite(pixels, width, columns, row: ($0.lowerBound + $0.upperBound) / 2),
                           pale: pale.map { CGFloat($0.lowerBound) / scale...CGFloat($0.upperBound) / scale }, through: pale == nil || !isWhitePaper ? nil : Self.through(pixels, width, columns, $0).map { CGFloat($0.lowerBound) / scale...CGFloat($0.upperBound) / scale })
            }
        }
        across = bands(0..<width, least: Self.least)
        // Pale print below the last dark line counts too, or it would be taken for blank. A line low on the page is its number, and what is below that stays with it.
        if let last = across.last, let dark = print, dark.upperBound <= size.height * 0.88, last.top > dark.upperBound {
            print = dark.lowerBound...(last.top + 1 / scale)
        }
        if let found = Self.lane(short, width, height, least: Int(8 * scale)) {
            let x = (found.x.lowerBound + found.x.upperBound) / 2
            lane = Lane(x: CGFloat(x) / scale, top: CGFloat(found.y.lowerBound) / scale, bottom: CGFloat(found.y.upperBound) / scale)
            left = bands(0..<x, least: Self.least)
            right = bands(x..<width, least: Self.least)
        }
    }

    init(size: CGSize) { self.size = size }

    // MARK: Pixels

    /// What is printed, less all that runs straight down for `long` pixels or more.
    private static func shortMarks(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int, long: Int) -> [Bool] {
        let paper = paper(pixels, width * height)
        var ink = [Bool](repeating: false, count: width * height)
        for index in 0..<width * height {
            let at = index * 4
            ink[index] = (0..<3).contains { abs(Int(pixels[at + $0]) - paper[$0]) > step }
        }
        // Where a shadow on a scan grows darker than `step`, its grain is no print: it is hardly darker than what is right above and below it, and than what is a little further off.
        func isShade(_ x: Int, _ rows: Range<Int>) -> Bool {
            func isNear(_ other: Int) -> Bool {
                let to = (min(max(other, 0), height - 1) * width + x) * 4
                return rows.allSatisfy { y in (0..<3).allSatisfy { abs(Int(pixels[(y * width + x) * 4 + $0]) - Int(pixels[to + $0])) <= 16 } }
            }
            return isNear(rows.lowerBound - 1) && isNear(rows.upperBound) && (isNear(rows.lowerBound - 4) || isNear(rows.upperBound + 3))
        }
        for x in 0..<width {
            var y = 0
            while y < height {
                guard ink[y * width + x] else { y += 1; continue }
                let start = y
                while y < height, ink[y * width + x] { y += 1 }
                if y - start >= long || isShade(x, start..<y) { for row in start..<y { ink[row * width + x] = false } }
            }
        }
        return ink
    }

    /// The colour in the middle of each channel, which is the paper's on all but the darkest pages.
    private static func paper(_ pixels: UnsafeBufferPointer<UInt8>, _ count: Int) -> [Int] {
        (0..<3).map { channel in
            var tally = [Int](repeating: 0, count: 256)
            for index in 0..<count { tally[Int(pixels[index * 4 + channel])] += 1 }
            var seen = 0
            return tally.firstIndex { seen += $0; return seen * 2 >= count } ?? 255
        }
    }

    /// The bands of rows without a short mark that each look like the row above them.
    private static func bands(_ pixels: UnsafeBufferPointer<UInt8>, _ short: [Bool], _ width: Int, _ height: Int, _ columns: Range<Int>, least: Int, along: Int) -> [Range<Int>] {
        var found: [Range<Int>] = [], start: Int?
        func isFree(_ y: Int) -> Bool { !columns.contains { short[y * width + $0] } }
        func isSame(_ y: Int) -> Bool {
            var run = 0, way = 0
            for x in columns {
                let at = (y * width + x) * 4, above = at - width * 4
                var change = 0
                for channel in 0..<3 {
                    let by = Int(pixels[at + channel]) - Int(pixels[above + channel])
                    if abs(by) > step { return false }
                    if abs(by) > abs(change) { change = by }
                }
                // A pale rule, or the edge of a light tint, changes all along; the grain of a scan doesn't.
                let turn = abs(change) > 4 ? change.signum() : 0
                run = turn == 0 ? 0 : turn == way ? run + 1 : 1
                way = turn
                if run >= along { return false }
            }
            return true
        }
        for y in 0...height {
            let free = y < height && isFree(y)
            if let from = start, !free || !isSame(y) {
                if y - from >= least { found.append(from..<y) }
                start = nil
            }
            if free, start == nil { start = y }
        }
        return found
    }

    private static func isWhite(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ columns: Range<Int>, row: Int) -> Bool {
        !columns.contains { x in (0..<3).contains { pixels[(row * width + x) * 4 + $0] < 250 } }
    }

    /// The columns that aren't white and look the same all the way down `rows`.
    private static func through(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ columns: Range<Int>, _ rows: Range<Int>) -> [Range<Int>] {
        var found: [Range<Int>] = []
        for x in columns {
            let first = (rows.lowerBound * width + x) * 4
            guard (0..<3).contains(where: { pixels[first + $0] < 250 }),
                  rows.allSatisfy({ y in (0..<3).allSatisfy { abs(Int(pixels[(y * width + x) * 4 + $0]) - Int(pixels[first + $0])) <= 4 } }) else { continue }
            if let last = found.last, last.upperBound == x { found[found.count - 1] = last.lowerBound..<x + 1 } else { found.append(x..<x + 1) }
        }
        return found
    }

    /// From the first to the last row at which squares of `side` pixels aren't each as light as the one above. The grain of a scan evens out in them, and
    /// a pale letter doesn't.
    private static func pale(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ columns: Range<Int>, _ rows: Range<Int>, side: Int) -> ClosedRange<Int>? {
        let across = columns.count / side
        var above: [Int]?, found: ClosedRange<Int>?
        guard rows.count >= side else { return nil }
        // The last of them ends where the rows do.
        for top in Array(stride(from: rows.lowerBound, to: rows.upperBound - side, by: side)) + [rows.upperBound - side] {
            var sums = [Int](repeating: 0, count: across)
            for y in top..<top + side {
                for x in 0..<across * side {
                    let at = (y * width + columns.lowerBound + x) * 4
                    sums[x / side] += Int(pixels[at]) + Int(pixels[at + 1]) + Int(pixels[at + 2])
                }
            }
            if let above, zip(above, sums).contains(where: { abs($0 - $1) > 9 * side * side }) { found = (found?.lowerBound ?? top)...top }
            above = sums
        }
        return found
    }

    /// The widest lane in the middle of the page that is free for over a third of its height, with print on both sides.
    private static func lane(_ short: [Bool], _ width: Int, _ height: Int, least: Int) -> (x: Range<Int>, y: Range<Int>)? {
        // Counted in rows with print in them: the blank half of a page would be a lane at every x.
        var printed = [0]
        for y in 0..<height { printed.append(printed[y] + ((0..<width).contains { short[y * width + $0] } ? 1 : 0)) }
        func lines(_ rows: Range<Int>) -> Int { printed[rows.upperBound] - printed[rows.lowerBound] }
        let tall = max(printed[height] * 35 / 100, 1)
        func free(_ x: Int) -> Range<Int>? {
            var best = 0..<0, start = 0
            for y in 0...height where y == height || short[y * width + x] {
                if lines(start..<y) > lines(best) { best = start..<y }
                start = y + 1
            }
            return lines(best) >= tall ? best : nil
        }
        func isPrinted(_ rows: Range<Int>, _ columns: Range<Int>) -> Bool {
            rows.count { y in columns.contains { short[y * width + $0] } } * 100 >= lines(rows) * 20
        }
        var best: (x: Range<Int>, y: Range<Int>)?
        var x = width * 3 / 10
        let end = width * 7 / 10
        while x < end {
            guard var rows = free(x) else { x += 1; continue }
            let start = x
            x += 1
            while x < end, let next = free(x), rows.overlaps(next), lines(rows.clamped(to: next)) >= tall {
                rows = rows.clamped(to: next)
                x += 1
            }
            guard x - start >= least, x - start > best?.x.count ?? 0, isPrinted(rows, 0..<start), isPrinted(rows, x..<width) else { continue }
            // The middle of it may reach further than its edges, which the longest lines come up to. As wide as the least lane, or the space between two words of a line below the columns would let it through.
            let from = start + (x - start - least) / 2
            let reach = (from..<from + least).compactMap(free).reduce(0..<height) { $0.clamped(to: $1) }
            best = (start..<x, reach)
        }
        return best
    }
}
