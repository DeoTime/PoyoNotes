import Foundation

/// What a search looks for: every word, and each quoted part as one phrase, all of them needed for a match.
struct SearchQuery: Sendable, Hashable {
    let terms: [String]
    /// The whole query, quotes taken out, which a snippet shows first when the text has it.
    let phrase: String
    /// Whether a term may also be found a letter or two off, the way handwriting is often misread. Searches go nearly
    /// only when they would show nothing otherwise.
    private(set) var isNear = false
    /// An equation as it was typed, then as print often has it. Only formulas are kept for search as `terms` has it; other
    /// text is as it was written, so it is looked for each way. Empty for any other search.
    private var typed: [SearchQuery] = []

    private static let quotes: Set<Character> = ["\"", "“", "”", "„", "«", "»"]

    init(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines), typed = SearchQuery(asTyped: trimmed)
        guard let maths = Self.maths(in: trimmed), !maths.isEmpty else {
            self = typed
            return
        }
        let others = [maths == typed.terms ? nil : typed, Self.printed(trimmed)].compactMap { $0 }.filter { !$0.isEmpty }
        self = others.isEmpty ? typed : SearchQuery(terms: maths, phrase: maths.joined(separator: " "), typed: others)
    }

    /// The text of a PDF mostly has a raised 2 as an ordinary one: "r2" for r². nil for a query with no such power.
    private static func printed(_ trimmed: String) -> SearchQuery? {
        let digits = Dictionary(uniqueKeysWithValues: zip("⁰¹²³⁴⁵⁶⁷⁸⁹ⁿ", "0123456789n"))
        let flat = String(trimmed.map { digits[$0] ?? $0 })
            .replacingOccurrences(of: "\\^(?:\\{([0-9]+|n)\\}|([0-9]+|n))", with: "$1$2", options: .regularExpression)
        return flat == trimmed ? nil : SearchQuery(asTyped: flat)
    }

    private init(terms: [String], phrase: String, typed: [SearchQuery] = []) {
        self.terms = terms
        self.phrase = phrase
        self.typed = typed
    }

    private init(asTyped trimmed: String) {
        phrase = Self.collapsed(trimmed.filter { !Self.quotes.contains($0) })
        // Typed the way a tag is written, the query is one tag name, spaces and all.
        guard !trimmed.hasPrefix("#") else {
            terms = [trimmed]
            return
        }
        let parsed = trimmed.split(omittingEmptySubsequences: false, whereSeparator: Self.quotes.contains).enumerated().flatMap { index, part in
            index.isMultiple(of: 2)
                ? part.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }
                : [Self.collapsed(part)]
        }
        var seen = Set<String>()
        terms = parsed.filter { !$0.isEmpty && seen.insert($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)).inserted }
    }

    /// An equation is looked for the way formulas are kept for search, whichever way it is typed: `x²`, `x^{2}` or
    /// "x squared". All of it is one term, unless there are words beside it. nil for a query that has none, or is quoted.
    private static func maths(in query: String) -> [String]? {
        guard !query.hasPrefix("#"), !query.contains(where: { quotes.contains($0) }) else { return nil }
        let words = query.replacingOccurrences(of: "\\b(\\p{L}) squared\\b", with: "$1^2", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "\\b(\\p{L}) cubed\\b", with: "$1^3", options: [.regularExpression, .caseInsensitive])
        if isMaths(words), !hasWords(words), let key = MathRun.key(words) { return [key] }
        guard isMaths(query) else { return nil }
        var seen = Set<String>()
        let terms = query.split(whereSeparator: \.isWhitespace).map { part -> String in
            let part = String(part)
            return (isMaths(part) ? MathRun.key(part) : nil) ?? part.trimmingCharacters(in: .punctuationCharacters)
        }
        return terms.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// A power, a root, a comparison or a LaTeX command. "km²" and "10²³" are left as they are written in ordinary text.
    private static func isMaths(_ text: String) -> Bool {
        text.range(of: "[\\^\\\\√≤≥]|<=|>=|(?:(?<!\\p{L})\\p{L}|\\))[⁰¹²³⁴⁵⁶⁷⁸⁹ⁿ]", options: .regularExpression) != nil
    }

    /// Three letters or more together that aren't a function or a LaTeX command.
    private static func hasWords(_ text: String) -> Bool {
        text.range(of: "(?<![\\p{L}\\\\])(?!(?:arcsin|arccos|arctan|sinh|cosh|tanh|sin|cos|tan|sec|csc|cot|log|lim|exp|max|min)(?!\\p{L}))\\p{L}{3,}",
                   options: .regularExpression) != nil
    }

    var isEmpty: Bool { terms.isEmpty }

    /// Each way to look for it, any one of which is enough: an equation as formulas are kept, then as it was typed and as
    /// it is printed. The terms of two ways are never mixed. Any other search has only itself.
    var ways: [SearchQuery] {
        guard !typed.isEmpty else { return [self] }
        var maths = self
        maths.typed = []
        return [maths] + typed
    }

    /// The query exactly as one phrase. Where an equation is found one way, the other is marked only where it stands
    /// whole, as its letters and signs apart are all over a page of maths.
    var whole: SearchQuery { SearchQuery(terms: [phrase], phrase: phrase) }

    /// The same search, letting a term of five letters or more be one letter off and of eight or more two.
    var nearly: SearchQuery {
        var search = self
        search.isNear = true
        search.typed = typed.map(\.nearly)
        return search
    }

    /// A term too short to be any letters off is found nearly only where it is exactly.
    var canBeNear: Bool { ways.contains { $0.terms.contains { NearText.allowance(for: $0) > 0 } } }

    /// Runs of white space and line breaks as one space.
    static func collapsed(_ text: some StringProtocol) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A page's or a transcript's text on one line, without the "#ink:" stamp: what a query is matched against.
    static func searchable(_ text: String) -> String {
        collapsed(text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#ink:") }.joined(separator: " "))
    }

    func matches(_ text: String) -> Bool {
        isMet { contains($0, in: text) }
    }

    /// Whether every term of one of its ways is held, for what has more than one text to look in.
    func isMet(by holds: (String) -> Bool) -> Bool {
        ways.contains { !$0.terms.isEmpty && $0.terms.allSatisfy(holds) }
    }

    /// Searched nearly, a term found exactly is also found nearly, so the text is read once.
    func contains(_ term: String, in text: String) -> Bool {
        guard isNear, NearText.canLook(for: term) else { return text.localizedStandardContains(term) }
        return NearText.contains(term, in: text)
    }

    /// The whole query where the text has it, or else the first place its longest term is.
    func focus(in text: String) -> Range<String.Index>? {
        if !typed.isEmpty, let way = ways.first(where: { $0.matches(text) }) { return way.focus(in: text) }
        if !phrase.isEmpty, let range = text.localizedStandardRange(of: phrase) { return range }
        guard let longest = terms.max(by: { $0.count < $1.count }) else { return nil }
        if let range = text.localizedStandardRange(of: longest) { return range }
        return isNear ? NearText.ranges(of: longest, in: text, limit: 1).first : nil
    }

    /// The whole query wherever it is, and each term where it begins a word, in reading order. Searched nearly, a term
    /// the text doesn't have exactly is marked where it nearly is.
    func highlights(in text: String) -> [Range<String.Index>] {
        guard typed.isEmpty else {
            let held = ways.filter { $0.matches(text) }
            // A snippet may be cut short of some of the words, so with no way whole in it any of them is marked.
            let marked = held.isEmpty ? ways : Array(held.prefix(1)) + held.dropFirst().map(\.whole)
            return marked.flatMap { $0.highlights(in: text) }.sorted { $0.lowerBound < $1.lowerBound }
        }
        var starts = Set<String.Index>()
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, word, _, _ in
            starts.insert(word.lowerBound)
        }
        let exact = ([phrase] + terms).filter { !$0.isEmpty }.flatMap { Self.ranges(of: $0, in: text) }
            .filter { starts.contains($0.lowerBound) || !text[$0.lowerBound].isLetter && !text[$0.lowerBound].isNumber }
        let near = isNear ? terms.filter { !text.localizedStandardContains($0) }.flatMap { NearText.ranges(of: $0, in: text) } : []
        return (exact + near).sorted { $0.lowerBound < $1.lowerBound }
    }

    static func ranges(of term: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        while start < text.endIndex, let match = text[start...].localizedStandardRange(of: term), !match.isEmpty {
            found.append(match)
            start = match.upperBound
        }
        return found
    }
}

/// Finding a term a letter or two off: a letter missed, added or read as another, case and accents set aside. Found nearly,
/// a term is a whole word or words, so "zebra" isn't found in "algebra"; found exactly, it counts anywhere, as the plain
/// search finds it. Each line of the text is searched on its own, so a phrase isn't found across two pages of a notebook's text.
enum NearText {
    /// Letters a term may be off by: one for five letters or more, two for eight or more, counted once folded, so a mark
    /// on a letter isn't one.
    static func allowance(for term: String) -> Int {
        Pattern(term)?.allowed ?? 0
    }

    /// Longer than 64 letters, a term is found only exactly.
    static func canLook(for term: String) -> Bool {
        Pattern(term) != nil
    }

    static func contains(_ term: String, in text: String) -> Bool {
        guard let pattern = Pattern(term) else { return false }
        var text = text
        return text.withUTF8 { bytes in withUnsafeTemporaryAllocation(of: UInt32.self, capacity: Recent.capacity) { recent in
            var reader = Units(bytes), scan = Scan(pattern), line = Recent(recent), waiting = false
            while let unit = reader.next() {
                // A near stretch ending at the last unit counts only if a word ends there too, which this unit shows.
                if waiting, !joins(line[line.count - 1], unit), ends(pattern, line) { return true }
                waiting = false
                if unit == Folder.lineBreak {
                    scan = Scan(pattern)
                    line.clear()
                    continue
                }
                line.append(unit)
                let score = scan.step(pattern.mask(unit))
                if score == 0 { return true }
                waiting = score <= pattern.allowed
            }
            return waiting && ends(pattern, line)
        } }
    }

    /// Whether the line ends in the term nearly, as a whole word.
    private static func ends(_ pattern: Pattern, _ line: Recent) -> Bool {
        closest(pattern, endingAt: line.count - 1, from: 0, lineStart: 0, endsWord: true) { line[$0] } != nil
    }

    /// Each place a term nearly is, the closest of any run of overlapping places, in order, up to `limit` of them.
    static func ranges(of term: String, in text: String, limit: Int = .max) -> [Range<String.Index>] {
        guard let pattern = Pattern(term), limit > 0 else { return [] }
        let length = pattern.units.count
        var copy = text
        let spans = copy.withUTF8 { bytes in
            var reader = Units(bytes), scan = Scan(pattern), units: [UInt32] = [], starts: [Int] = [], ends: [Int] = []
            var found: [Range<Int>] = [], lineStart = 0, taken = 0, run: [Int] = []
            func close() {
                let from = max(lineStart, taken)
                let places = run.compactMap { end in
                    closest(pattern, endingAt: end, from: from, lineStart: lineStart, endsWord: end + 1 == units.count || !joins(units[end], units[end + 1])) {
                        units[$0]
                    }.map { (start: $0.start, end: end, edits: $0.edits) }
                }
                run = []
                guard let span = places.min(by: { ($0.edits, abs($0.end + 1 - $0.start - length)) < ($1.edits, abs($1.end + 1 - $1.start - length)) }) else { return }
                found.append(starts[span.start]..<ends[span.end])
                taken = span.end + 1
            }
            while found.count < limit, let unit = reader.next() {
                let index = units.count
                units.append(unit)
                starts.append(reader.start)
                ends.append(reader.end)
                if unit == Folder.lineBreak {
                    close()
                    scan = Scan(pattern)
                    lineStart = index + 1
                } else if scan.step(pattern.mask(unit)) <= pattern.allowed {
                    run.append(index)
                } else {
                    close()
                }
            }
            close()
            return found.prefix(limit)
        }
        let utf8 = text.utf8
        var index = utf8.startIndex, at = 0
        func position(_ offset: Int) -> String.Index {
            index = utf8.index(index, offsetBy: offset - at)
            at = offset
            return index
        }
        return spans.map { position($0.lowerBound)..<position($0.upperBound) }
    }

    /// The closest stretch ending at `end` and beginning no earlier than `first` that is the term exactly, or is within
    /// the allowance and cuts no word at either end. Fewest edits first, then the length nearest the term's.
    private static func closest(_ pattern: Pattern, endingAt end: Int, from first: Int, lineStart: Int, endsWord: Bool,
                                unit: (Int) -> UInt32) -> (start: Int, edits: Int)? {
        let units = pattern.units, length = units.count
        // Edits between the term's last units and the text from `start` to `end`, going back a unit at a time.
        var column = Array(0...length), best: (start: Int, edits: Int, off: Int)?
        for start in stride(from: end, through: max(first, end + 1 - length - pattern.allowed), by: -1) {
            let letter = unit(start)
            var diagonal = column[0]
            column[0] = end + 1 - start
            for index in 1...length {
                let above = column[index]
                column[index] = min(above + 1, column[index - 1] + 1, diagonal + (units[length - index] == letter ? 0 : 1))
                diagonal = above
            }
            let edits = column[length], off = abs(end + 1 - start - length)
            let fits = edits == 0 || edits <= pattern.allowed && endsWord && (start == lineStart || !joins(unit(start - 1), letter))
            if fits, best.map({ (edits, off) < ($0.edits, $0.off) }) ?? true { best = (start, edits, off) }
            if column.allSatisfy({ $0 > pattern.allowed }) { break }
        }
        return best.map { ($0.start, $0.edits) }
    }

    /// A letter or digit, which a term's allowance counts.
    static func isLetter(_ unit: UInt32) -> Bool {
        if unit < 128 { return 97...122 ~= unit || 48...57 ~= unit }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    /// Whether two units run on in one word, so a near match can't begin or end between them. Scripts written without
    /// spaces have an edge at every letter.
    private static func joins(_ left: UInt32, _ right: UInt32) -> Bool {
        func spaced(_ unit: UInt32) -> Bool {
            guard isLetter(unit) else { return false }
            guard unit >= 128 else { return true }
            let unspaced = 0x0E00...0x0EFF ~= unit || 0x1000...0x109F ~= unit || 0x1780...0x17FF ~= unit || 0x3040...0x30FF ~= unit
            return !unspaced && Unicode.Scalar(unit)?.properties.isIdeographic == false
        }
        return spaced(left) && spaced(right)
    }

    /// The last units of a line, enough to look back over a term and the letter before it.
    private struct Recent {
        static let capacity = 128
        private let units: UnsafeMutableBufferPointer<UInt32>
        private(set) var count = 0

        init(_ units: UnsafeMutableBufferPointer<UInt32>) {
            self.units = units
        }

        mutating func append(_ unit: UInt32) {
            units[count & (Self.capacity - 1)] = unit
            count += 1
        }

        subscript(index: Int) -> UInt32 { units[index & (Self.capacity - 1)] }

        mutating func clear() {
            count = 0
        }
    }

    /// A text's folded units one at a time, read straight from its UTF-8, with the bytes of the letter each comes from.
    struct Units {
        private let bytes: UnsafeBufferPointer<UInt8>
        private var index = 0
        private var queued: UInt64 = 0
        private var folder = Folder()
        private(set) var start = 0
        var end: Int { index }

        init(_ bytes: UnsafeBufferPointer<UInt8>) {
            self.bytes = bytes
        }

        mutating func next() -> UInt32? {
            if queued != 0 { return Folder.take(&queued) }
            while index < bytes.count {
                start = index
                let byte = UInt32(bytes[index])
                if byte < 128 {
                    index += 1
                    if byte >= 65 && byte <= 90 { return byte + 32 }
                    if byte == 10 || byte == 13 { return Folder.lineBreak }
                    return byte == 9 || byte == 11 || byte == 12 ? Folder.space : byte
                }
                let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : 2
                var value = byte & (byte >= 0xF0 ? 0x07 : byte >= 0xE0 ? 0x0F : 0x1F)
                for following in index + 1..<min(index + length, bytes.count) { value = value << 6 | UInt32(bytes[following]) & 0x3F }
                index += length
                guard let scalar = Unicode.Scalar(value) else { continue }
                queued = folder.fold(scalar)
                if queued != 0 { return Folder.take(&queued) }
            }
            return nil
        }
    }

    /// Case and accents folded away, white space as one kind of space; a line break kept apart, and marks that sit on a
    /// letter dropped. A letter can fold to more than one, as "ß" to "ss", so a fold is up to three units of 21 bits
    /// packed together, nothing for a mark.
    struct Folder {
        static let space: UInt32 = 32, lineBreak: UInt32 = 10
        private var known: [UInt32: UInt64] = [:]

        mutating func fold(_ scalar: Unicode.Scalar) -> UInt64 {
            let value = scalar.value
            if value < 128 {
                switch value {
                case 65...90: return UInt64(value + 32)
                case 10, 13: return UInt64(Self.lineBreak)
                case 9, 11, 12: return UInt64(Self.space)
                default: return UInt64(value)
                }
            }
            if let folded = known[value] { return folded }
            let properties = scalar.properties
            let folded: UInt64
            if properties.generalCategory == .nonspacingMark || properties.generalCategory == .enclosingMark {
                folded = 0
            } else if properties.isWhitespace {
                folded = UInt64(value == 0x85 || value == 0x2028 || value == 0x2029 ? Self.lineBreak : Self.space)
            } else {
                let units = String(scalar).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).unicodeScalars
                folded = units.prefix(3).reversed().reduce(0) { $0 << 21 | UInt64($1.value) }
            }
            known[value] = folded
            return folded
        }

        /// The first unit of a fold, leaving the rest.
        static func take(_ folded: inout UInt64) -> UInt32 {
            defer { folded >>= 21 }
            return UInt32(folded & 0x1F_FFFF)
        }
    }

    /// A term as folded units, with where each unit is in it for the search. Longer than 64 units, it is found only exactly.
    struct Pattern {
        let units: [UInt32]
        let allowed: Int
        let last: UInt64
        private var ascii = [UInt64](repeating: 0, count: 128)
        private var other: [UInt32: UInt64] = [:]

        init?(_ term: String) {
            var folder = Folder(), units: [UInt32] = []
            for scalar in term.unicodeScalars {
                var folded = folder.fold(scalar)
                while folded != 0 {
                    let unit = Folder.take(&folded)
                    units.append(unit == Folder.lineBreak ? Folder.space : unit)
                }
            }
            guard !units.isEmpty, units.count <= 64 else { return nil }
            self.units = units
            let letters = units.count(where: NearText.isLetter)
            allowed = letters >= 8 ? 2 : letters >= 5 ? 1 : 0
            last = 1 << UInt64(units.count - 1)
            for (index, unit) in units.enumerated() {
                if unit < 128 { ascii[Int(unit)] |= 1 << UInt64(index) } else { other[unit, default: 0] |= 1 << UInt64(index) }
            }
        }

        func mask(_ unit: UInt32) -> UInt64 {
            unit < 128 ? ascii[Int(unit)] : other[unit] ?? 0
        }
    }

    /// Myers' bit-parallel search: after each unit of the text, the fewest edits that make some stretch ending there the term.
    struct Scan {
        private var positive: UInt64 = ~0, negative: UInt64 = 0, score: Int
        private let last: UInt64

        init(_ pattern: Pattern) {
            score = pattern.units.count
            last = pattern.last
        }

        mutating func step(_ equal: UInt64) -> Int {
            let vertical = equal | negative
            let horizontal = (((equal & positive) &+ positive) ^ positive) | equal
            var up = negative | ~(horizontal | positive), down = positive & horizontal
            if up & last != 0 { score += 1 } else if down & last != 0 { score -= 1 }
            up <<= 1
            down <<= 1
            positive = down | ~(vertical | up)
            negative = up & vertical
            return score
        }
    }
}
