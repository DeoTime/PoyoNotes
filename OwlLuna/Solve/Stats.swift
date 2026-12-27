import Foundation

/// What a table of numbers is about.
enum StatsKind: String, CaseIterable, Identifiable, Sendable {
    case single, frequencies, pairs
    var id: String { rawValue }
}

/// A table as it was read, and then as it was put right: columns of one length, their cells as typed.
struct StatsTable: Equatable, Sendable {
    struct Column: Codable, Equatable, Sendable {
        var name: String
        var cells: [String]
    }

    struct Cell: Hashable, Sendable {
        var row: Int
        var column: Int
    }

    /// More than a page of handwriting holds, and few enough to edit.
    static let mostRows = 300, mostColumns = 8

    private(set) var columns: [Column]

    init(_ columns: [Column] = []) {
        let kept = columns.filter { !$0.cells.isEmpty }.prefix(Self.mostColumns)
        let rows = min(kept.map(\.cells.count).max() ?? 0, Self.mostRows)
        self.columns = kept.map { column in
            let cells = column.cells.prefix(rows).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            return Column(name: SolveAnswer.clean(column.name), cells: cells + Array(repeating: "", count: rows - cells.count))
        }
    }

    var rows: Int { columns.first?.cells.count ?? 0 }

    /// Out of range is an empty cell, as a field may ask about a row that has just been removed.
    subscript(cell: Cell) -> String {
        get { columns.indices.contains(cell.column) && (0..<rows).contains(cell.row) ? columns[cell.column].cells[cell.row] : "" }
        set { if columns.indices.contains(cell.column), (0..<rows).contains(cell.row) { columns[cell.column].cells[cell.row] = newValue } }
    }

    mutating func addRow() {
        guard rows < Self.mostRows else { return }
        for index in columns.indices { columns[index].cells.append("") }
    }

    mutating func removeRow(_ row: Int) {
        guard (0..<rows).contains(row), rows > 1 else { return }
        for index in columns.indices { columns[index].cells.remove(at: row) }
    }

    mutating func addColumn() {
        guard columns.count < Self.mostColumns else { return }
        columns.append(Column(name: "", cells: Array(repeating: "", count: rows)))
    }

    /// What the table is most likely about, by its headings and numbers.
    var likelyKind: StatsKind {
        guard columns.count > 1 else { return .single }
        let name = columns[1].name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .()"))
        if ["f", "freq", "frequency", "frequencies", "tally", "count"].contains(name) { return .frequencies }
        return numbers(.pairs, x: 0, y: 1).wrong.isEmpty ? .pairs : .single
    }

    /// The numbers in the columns that are used, row by row, and the cells that can't be used as they are. Rows left empty are passed over.
    /// Where only one column is used, each value counts once.
    func numbers(_ kind: StatsKind, x: Int, y: Int) -> (points: [Stats.Point], wrong: Set<Cell>) {
        var points: [Stats.Point] = [], wrong: Set<Cell> = []
        for row in 0..<rows {
            let first = Cell(row: row, column: x), second = Cell(row: row, column: y)
            guard !self[first].isEmpty || kind != .single && !self[second].isEmpty else { continue }
            let value = Stats.number(self[first])
            if value == nil { wrong.insert(first) }
            var other: Double? = 1
            if kind != .single {
                other = Stats.number(self[second])
                // A value can't occur half a time, or fewer times than none.
                if kind == .frequencies, let times = other, times < 0 || times > 1_000_000 || times != times.rounded() { other = nil }
                if other == nil { wrong.insert(second) }
            }
            if let value, let other { points.append(Stats.Point(x: value, y: other)) }
        }
        return (points, wrong)
    }
}

/// The numbers of one-variable statistics and of a line of best fit, worked out on this device.
enum Stats {
    /// A value and how many times it occurs, or a pair.
    struct Point: Equatable, Sendable {
        var x: Double
        var y: Double
    }

    struct Summary: Equatable, Sendable {
        var count: Int
        var mean: Double
        var median: Double
        var least: Double
        var most: Double
        /// The medians of the lower and upper half, leaving out the middle value of an odd number of them.
        var lower: Double?
        var upper: Double?
        /// Empty when every value is equally common.
        var modes: [Double]
        var populationDeviation: Double
        var sampleDeviation: Double?
    }

    /// The line y = intercept + slope · x, and how well it fits.
    struct Fit: Equatable, Sendable {
        var count: Int
        /// Nil when every x is the same.
        var slope: Double?
        var intercept: Double?
        /// Nil when every x or every y is the same.
        var r: Double?
    }

    /// A bar of a histogram: the values from `low` up to but not including `high`.
    struct Bar: Equatable, Identifiable, Sendable {
        var low: Double
        var high: Double
        var count: Double
        var id: Double { low }
    }

    /// A cell as a number: 3, −2.5, 1,200 or 1/2. Nil for ranges, percentages and anything else that isn't just one.
    static func number(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{2212}", with: "-")
        if let slash = text.firstIndex(of: "/") {
            guard let top = plain(String(text[..<slash])), let bottom = plain(String(text[text.index(after: slash)...])), bottom > 0 else { return nil }
            return top / bottom
        }
        return plain(text)
    }

    private static func plain(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard text.range(of: "^[+-]?([0-9]{1,3}(,[0-9]{3})+(\\.[0-9]+)?|[0-9]+(\\.[0-9]*)?|\\.[0-9]+)$", options: .regularExpression) != nil,
              let value = Double(text.replacingOccurrences(of: ",", with: "")), abs(value) < 1e15 else { return nil }
        return value
    }

    // MARK: One variable

    /// `y` is how many times each `x` occurs.
    static func summary(of data: [Point]) -> Summary? {
        let sorted = data.filter { $0.y > 0 }.sorted { $0.x < $1.x }
        guard let least = sorted.first?.x, let most = sorted.last?.x else { return nil }
        let total = sorted.reduce(0) { $0 + $1.y }, count = Int(total)
        func value(at place: Int) -> Double {
            var passed = 0.0
            for point in sorted {
                passed += point.y
                if Double(place) < passed { return point.x }
            }
            return most
        }
        func median(_ places: Range<Int>) -> Double {
            let ends = places.lowerBound + places.upperBound - 1
            return (value(at: ends / 2) + value(at: (ends + 1) / 2)) / 2
        }
        // Counted from the least value, so that large numbers close together lose nothing.
        let mean = least + sorted.reduce(0) { $0 + ($1.x - least) * $1.y } / total
        let squares = sorted.reduce(0) { $0 + ($1.x - mean) * ($1.x - mean) * $1.y }
        var times: [Point] = []
        for point in sorted {
            if times.last?.x == point.x { times[times.count - 1].y += point.y } else { times.append(point) }
        }
        let often = times.map(\.y).max() ?? 0, modes = times.filter { $0.y == often }.map(\.x)
        let hasMode = count > 1 && (times.count == 1 || modes.count < times.count)
        return Summary(count: count, mean: mean, median: median(0..<count), least: least, most: most,
                       lower: count > 1 ? median(0..<count / 2) : nil, upper: count > 1 ? median((count + 1) / 2..<count) : nil,
                       modes: hasMode ? modes : [], populationDeviation: (squares / total).squareRoot(),
                       sampleDeviation: count > 1 ? (squares / (total - 1)).squareRoot() : nil)
    }

    // MARK: Pairs

    static func fit(_ points: [Point]) -> Fit? {
        guard let first = points.first, points.count > 1 else { return nil }
        let n = Double(points.count)
        let meanX = first.x + points.reduce(0) { $0 + ($1.x - first.x) } / n, meanY = first.y + points.reduce(0) { $0 + ($1.y - first.y) } / n
        // Told by the numbers themselves: a sum of squares that should be nought may not come out as nought.
        guard points.contains(where: { $0.x != first.x }) else { return Fit(count: points.count) }
        var xx = 0.0, yy = 0.0, xy = 0.0
        for point in points {
            let x = point.x - meanX, y = point.y - meanY
            xx += x * x
            yy += y * y
            xy += x * y
        }
        guard points.contains(where: { $0.y != first.y }) else { return Fit(count: points.count, slope: 0, intercept: first.y) }
        let slope = xy / xx
        return Fit(count: points.count, slope: slope, intercept: meanY - slope * meanX, r: min(max(xy / (xx * yy).squareRoot(), -1), 1))
    }

    // MARK: Histogram

    /// The widths a bar may have, counted up in size: 1, 2, 2.5 and 5 times each power of ten.
    static func width(_ step: Int) -> Double {
        let tens = Int((Double(step) / 4).rounded(.down))
        return [1, 2, 2.5, 5][step - tens * 4] * pow(10, Double(tens))
    }

    /// The step of `width` that shows this many values best.
    static func likelyStep(for data: [Point]) -> Int {
        let used = data.filter { $0.y > 0 }
        guard let least = used.map(\.x).min(), let most = used.map(\.x).max() else { return 0 }
        let bars = log2(used.reduce(0) { $0 + $1.y }).rounded(.up) + 1
        let size = max(abs(least), abs(most))
        // Never so narrow that the numbers can't tell one bar from the next.
        let wanted = max(least == most ? max(size / 10, 1) : (most - least) / bars, size * 1e-12)
        var step = Int(log10(wanted).rounded(.down)) * 4
        while width(step) < wanted { step += 1 }
        return step
    }

    /// The bars from the least value to the most, empty ones included. None when there would be too many to draw.
    static func bars(of data: [Point], step: Int) -> [Bar] {
        let used = data.filter { $0.y > 0 }, wide = width(step)
        guard let least = used.map(\.x).min(), let most = used.map(\.x).max() else { return [] }
        /// The bar a value is in. One on an edge goes right, also when dividing leaves it a hair to the left.
        func place(_ value: Double) -> Double {
            let exact = value / wide, near = exact.rounded()
            return abs(exact - near) <= 4 * near.ulp ? near : exact.rounded(.down)
        }
        let first = place(least), count = place(most) - first + 1
        guard count <= 60 else { return [] }
        var bars = (0..<Int(count)).map { Bar(low: (first + Double($0)) * wide, high: (first + Double($0) + 1) * wide, count: 0) }
        for point in used { bars[Int(place(point.x) - first)].count += point.y }
        return bars
    }

    // MARK: In words

    /// At most four decimals, or four figures of something smaller than that. With a full stop, as numbers are typed in the table.
    static func text(_ value: Double) -> String {
        let style = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US_POSIX")).grouping(.never)
        if abs(value) < 1e-12 { return "0" }
        return abs(value) < 0.001 ? value.formatted(style.precision(.significantDigits(1...4))) : value.formatted(style.precision(.fractionLength(0...4)))
    }

    struct Row: Equatable, Identifiable, Sendable {
        var name: String
        var value: String
        var id: String { name }
    }

    static func rows(_ kind: StatsKind, _ points: [Point]) -> [Row] {
        if kind == .pairs { return fit(points).map(fitRows) ?? [] }
        return summary(of: points).map(summaryRows) ?? []
    }

    private static func summaryRows(_ summary: Summary) -> [Row] {
        var rows = [Row(name: String(localized: "Number of values"), value: String(summary.count)),
                    Row(name: String(localized: "Mean"), value: text(summary.mean)),
                    Row(name: String(localized: "Median"), value: text(summary.median)),
                    Row(name: String(localized: "Mode"), value: summary.modes.isEmpty ? String(localized: "None") : summary.modes.map(text).joined(separator: ", ")),
                    Row(name: String(localized: "Lowest"), value: text(summary.least))]
        if let lower = summary.lower { rows.append(Row(name: String(localized: "Lower quartile (Q1)"), value: text(lower))) }
        if let upper = summary.upper { rows.append(Row(name: String(localized: "Upper quartile (Q3)"), value: text(upper))) }
        rows.append(Row(name: String(localized: "Highest"), value: text(summary.most)))
        if let lower = summary.lower, let upper = summary.upper { rows.append(Row(name: String(localized: "Interquartile range"), value: text(upper - lower))) }
        rows.append(Row(name: String(localized: "Standard deviation, population (σ)"), value: text(summary.populationDeviation)))
        if let sample = summary.sampleDeviation { rows.append(Row(name: String(localized: "Standard deviation, sample (s)"), value: text(sample))) }
        return rows
    }

    private static func fitRows(_ fit: Fit) -> [Row] {
        var rows = [Row(name: String(localized: "Number of pairs"), value: String(fit.count))]
        if let slope = fit.slope, let intercept = fit.intercept {
            let size = text(abs(intercept))
            rows.append(Row(name: String(localized: "Line of best fit"), value: "y = \(text(slope))x" + (size == "0" ? "" : (intercept < 0 ? " − " : " + ") + size)))
        }
        if let r = fit.r {
            rows.append(Row(name: String(localized: "Correlation (r)"), value: text(r)))
            rows.append(Row(name: String(localized: "r²"), value: text(r * r)))
        }
        return rows
    }
}
