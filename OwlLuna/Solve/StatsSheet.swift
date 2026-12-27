import Charts
import Observation
import PencilKit
import SwiftUI

/// Takes a circled table to numbers that can be put right, and to the statistics of them.
@MainActor
@Observable
final class StatsModel {
    let reading: InkAsk
    var table = StatsTable() {
        didSet { settle() }
    }
    var kind = StatsKind.single {
        didSet { settle() }
    }
    /// The columns that are used, counted from 0. A single variable only uses the first.
    var x = 0 {
        didSet { settle() }
    }
    var y = 1 {
        didSet { settle() }
    }
    /// How many steps wider than what suits the numbers the histogram's bars are.
    var wider = 0

    private(set) var points: [Stats.Point] = []
    private(set) var wrong: Set<StatsTable.Cell> = []
    @ObservationIgnored private let ink: [PKDrawing]

    init(ink: [PKDrawing], client: @escaping @MainActor () -> SolveClient? = { SolveKey.shared.value.map { SolveClient(key: $0) } }) {
        self.ink = ink
        reading = InkAsk(client: client)
    }

    func read() {
        let ink = ink
        reading.ask { client in
            try await client.readTable(await SolveInk.pictures(of: ink))
        } done: { [weak self] table in
            self?.table = table
            self?.kind = table.likelyKind
        }
    }

    /// Empty while any number in use can't be read: a result that leaves some out would pass for the real one.
    var rows: [Stats.Row] { wrong.isEmpty ? Stats.rows(kind, points) : [] }
    var needsColumn: Bool { kind != .single && table.columns.count < 2 }
    var step: Int { Stats.likelyStep(for: points) + wider }
    var canWiden: Bool { Stats.bars(of: points, step: step).count > 2 }
    var canNarrow: Bool { !Stats.bars(of: points, step: step - 1).isEmpty }

    func name(of column: Int) -> String {
        let name = table.columns.indices.contains(column) ? table.columns[column].name : ""
        return name.isEmpty ? String(localized: "Column \(column + 1)") : name
    }

    private func settle() {
        wider = 0
        if needsColumn {
            points = []
            wrong = []
        } else {
            let found = table.numbers(kind, x: x, y: y)
            points = found.points
            wrong = found.wrong
        }
    }
}

/// Reads a circled table, lets the numbers be put right, and shows what this device works out from them.
struct StatsSheet: View {
    let page: CircledPage
    @State private var model: StatsModel
    @State private var isAdding = false
    @State private var pageGone = false
    @Environment(\.dismiss) private var dismiss

    init(circled: CircledInk, page: CircledPage) {
        self.page = page
        _model = State(initialValue: StatsModel(ink: circled.ink))
    }

    var body: some View {
        NavigationStack {
            InkAskStage(ask: model.reading, waiting: "Reading your table…", failed: "Couldn't Read It") {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.x5) {
                            StatsGrid(model: model)
                            StatsResults(model: model)
                        }
                        .padding(Space.x4)
                    }
                    if page.canAdd, page.keep != nil {
                        Button { add() } label: { Label("Add to Page", systemImage: "plus") }
                            .buttonStyle(.owlLuna(.primary))
                            .disabled(model.rows.isEmpty || isAdding)
                            .accessibilityIdentifier("stats.add")
                            .padding(Space.x4)
                    }
                }
            }
            .background(Color.surface)
            .navigationTitle("Table to Stats")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
        .interactiveDismissDisabled(model.reading.phase == .working || model.table.rows > 0)
        .onAppear { if model.table.rows == 0, model.reading.phase == .idle { model.read() } }
        .onDisappear { model.reading.cancel() }
        .notice("Couldn't Add the Stats", message: Binding(get: { pageGone ? String(localized: "The page it belongs to can't be changed any more.") : nil },
                                                           set: { if $0 == nil { pageGone = false } }))
    }

    private func add() {
        guard let keep = page.keep, let picture = StatsChart(model: model).picture(width: min(320, max(page.size.width - 24, 60))) else { return }
        let rows = model.rows
        isAdding = true
        Task {
            defer { isAdding = false }
            guard let file = try? await keep(picture.data), page.add(PageItem.stats(rows, file: file, size: picture.size, on: page), String(localized: "Add Stats"))
            else { return pageGone = true }
            AccessibilityNotification.Announcement(String(localized: "Stats added to the page")).post()
            dismiss()
        }
    }
}

extension PageItem {
    /// The chart with the results under it, wherever the page has room for both together.
    static func stats(_ rows: [Stats.Row], file: String, size: CGSize, on page: CircledPage) -> [PageItem] {
        var box = TextBox(string: rows.map { "\($0.name): \($0.value)" }.joined(separator: "\n"))
        box.fontSize = 14
        let height = box.height(width: size.width), gap: CGFloat = 8
        let origin = page.room(CGSize(width: size.width, height: size.height + gap + height))
        let middle = origin.x + size.width / 2
        return [PageItem(content: .image(file: file), center: CGPoint(x: middle, y: origin.y + size.height / 2), size: size),
                PageItem(content: .text(box), center: CGPoint(x: middle, y: origin.y + size.height + gap + height / 2), size: CGSize(width: size.width, height: height))]
    }
}

/// What the table is about, and its numbers to put right.
private struct StatsGrid: View {
    @Bindable var model: StatsModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            OwlLunaSegmentedPicker("What the table is about", selection: $model.kind, options: StatsKind.allCases, identifier: { "stats.\($0.rawValue)" }) { kind in
                switch kind {
                case .single: Text("One Variable")
                case .frequencies: Text("With Frequencies")
                case .pairs: Text("Pairs")
                }
            }
            if model.table.columns.count > (model.kind == .single ? 1 : 2) { columnMenus }
            if model.needsColumn {
                HStack(spacing: Space.x3) {
                    Text("This needs a second column.").foregroundStyle(Color.textSecondary)
                    Button("Add Column") { model.table.addColumn() }.buttonStyle(.owlLuna(.secondary, compact: true))
                }
            }
            Text("Check the numbers, and fix any that were read wrongly:").font(.footnote).foregroundStyle(Color.textSecondary)
            LazyVStack(spacing: Space.x2) {
                HStack(spacing: Space.x2) {
                    ForEach(model.table.columns.indices, id: \.self) { column in
                        Text(verbatim: model.name(of: column))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear.frame(width: 44, height: 1)
                }
                .accessibilityElement(children: .combine)
                ForEach(0..<model.table.rows, id: \.self) { row in
                    StatsGridRow(model: model, row: row)
                }
            }
            if !model.wrong.isEmpty {
                Text(model.kind == .frequencies ? "The marked cells can't be used. Write one number in each, and frequencies as whole numbers."
                                                : "The marked cells can't be used. Write one number in each, such as -3, 2.5 or 1/2.")
                    .font(.footnote).foregroundStyle(Color.tomato)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { model.table.addRow() } label: { Label("Add Row", systemImage: "plus") }
                .buttonStyle(.owlLuna(.secondary, compact: true))
                .accessibilityIdentifier("stats.row.add")
        }
    }

    /// Which columns are used, when there are more than it takes.
    private var columnMenus: some View {
        HStack(spacing: Space.x3) {
            columnMenu(model.kind == .pairs ? Text(verbatim: "x") : Text("Values"), $model.x)
            if model.kind != .single { columnMenu(model.kind == .pairs ? Text(verbatim: "y") : Text("Frequencies"), $model.y) }
        }
    }

    private func columnMenu(_ title: Text, _ selection: Binding<Int>) -> some View {
        OwlLunaMenu(title) {
            OwlLunaPicker(selection: selection) {
                ForEach(model.table.columns.indices, id: \.self) { Text(verbatim: model.name(of: $0)).tag($0) }
            }
        } label: {
            HStack(spacing: Space.x1) {
                title
                Text(verbatim: model.name(of: selection.wrappedValue)).fontWeight(.semibold)
                Image(systemName: "chevron.down").font(.caption).accessibilityHidden(true)
            }
        }
        .buttonStyle(.owlLuna(.secondary, compact: true))
    }
}

private struct StatsGridRow: View {
    let model: StatsModel
    let row: Int

    var body: some View {
        HStack(spacing: Space.x2) {
            ForEach(model.table.columns.indices, id: \.self) { column in
                let cell = StatsTable.Cell(row: row, column: column)
                StatsCell(name: Text("\(model.name(of: column)), row \(row + 1)"), identifier: "stats.cell.\(row).\(column)",
                          text: Binding(get: { model.table[cell] }, set: { model.table[cell] = $0 }), isWrong: model.wrong.contains(cell))
            }
            Button { model.table.removeRow(row) } label: { Label("Remove Row \(row + 1)", systemImage: "minus.circle") }
                .labelStyle(.iconOnly)
                .buttonStyle(.barIcon)
                .disabled(model.table.rows < 2)
                .frame(width: 44)
        }
    }
}

private struct StatsCell: View {
    let name: Text
    let identifier: String
    @Binding var text: String
    let isWrong: Bool
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Space.x1) {
            TextField("", text: $text)
                .focused($focused)
                .autocorrectionDisabled()
                .keyboardType(.numbersAndPunctuation)
                .monospacedDigit()
                .accessibilityLabel(name)
                .accessibilityIdentifier(identifier)
            if isWrong { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Color.tomato).accessibilityLabel(Text("Can't be used")) }
        }
        .owlLunaField(focused: focused) { focused = true }
        .overlay { if isWrong, !focused { RoundedRectangle.plate.strokeBorder(Color.tomato, lineWidth: 1.5).allowsHitTesting(false) } }
        .frame(maxWidth: .infinity)
    }
}

/// The results in words, with their charts.
private struct StatsResults: View {
    let model: StatsModel

    var body: some View {
        let rows = model.rows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Space.x4) {
                VStack(spacing: Space.x2) {
                    ForEach(rows) { row in
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: row.name).foregroundStyle(Color.textSecondary)
                            Spacer(minLength: Space.x3)
                            Text(verbatim: row.value).fontWeight(.semibold).monospacedDigit().foregroundStyle(Color.ink).textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(Space.x3)
                .plate(in: RoundedRectangle.plate, fill: .board)
                .accessibilityIdentifier("stats.results")
                StatsChart(model: model)
                    .frame(maxWidth: 480)
                    .clipShape(RoundedRectangle.plate)
                    .plate(in: RoundedRectangle.plate)
                if model.kind != .pairs {
                    HStack(spacing: Space.x3) {
                        Button("Wider Bars") { model.wider += 1 }.disabled(!model.canWiden)
                        Button("Narrower Bars") { model.wider -= 1 }.disabled(!model.canNarrow)
                    }
                    .buttonStyle(.owlLuna(.secondary, compact: true))
                    Text("Quartiles are the medians of the lower and upper half, without the middle value when there is an odd number of them. Some spreadsheets and calculators work them out differently.")
                        .font(.footnote).foregroundStyle(Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// The charts, always dark on white like something printed: the same ones go on the page.
struct StatsChart: View {
    let model: StatsModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            if model.kind == .pairs {
                StatsScatter(points: model.points, fit: Stats.fit(model.points), x: model.name(of: model.x), y: model.name(of: model.y))
            } else {
                let bars = Stats.bars(of: model.points, step: model.step)
                if let first = bars.first, let last = bars.last {
                    StatsHistogram(bars: bars, name: model.name(of: model.x), domain: first.low...last.high)
                    if let summary = Stats.summary(of: model.points), let lower = summary.lower, let upper = summary.upper {
                        StatsBoxPlot(summary: summary, lower: lower, upper: upper, domain: first.low...last.high)
                    }
                }
            }
        }
        .padding(Space.x3)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        .dynamicTypeSize(.large)
    }

    /// The charts as a PNG, and the size they have on the page.
    func picture(width: CGFloat) -> (data: Data, size: CGSize)? {
        let renderer = ImageRenderer(content: frame(width: width))
        renderer.scale = 3
        renderer.isOpaque = true
        guard let image = renderer.uiImage, let data = image.pngData() else { return nil }
        return (data, image.size)
    }
}

private struct StatsHistogram: View {
    let bars: [Stats.Bar]
    let name: String
    let domain: ClosedRange<Double>

    var body: some View {
        Chart(bars) { bar in
            RectangleMark(xStart: .value("From", bar.low), xEnd: .value("To", bar.high), yStart: .value("None", 0.0), yEnd: .value("Frequency", bar.count))
                .foregroundStyle(Color.accentColor.opacity(0.7))
            // Bars of a histogram touch, so a line keeps them apart.
            RuleMark(x: .value("From", bar.low), yStart: .value("None", 0.0), yEnd: .value("Frequency", bar.count))
                .foregroundStyle(Color.white)
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartXScale(domain: domain)
        .chartXAxisLabel(name)
        .chartYAxisLabel(String(localized: "Frequency"))
        .frame(height: 180)
        .accessibilityLabel(Text("Histogram"))
    }
}

private struct StatsBoxPlot: View {
    let summary: Stats.Summary
    let lower: Double
    let upper: Double
    let domain: ClosedRange<Double>

    var body: some View {
        Chart {
            RuleMark(xStart: .value("Lowest", summary.least), xEnd: .value("Highest", summary.most), y: .value("Box", 0.0))
                .foregroundStyle(Color.ink)
            RectangleMark(xStart: .value("Lower quartile", lower), xEnd: .value("Upper quartile", upper), yStart: .value("Box", -1.0), yEnd: .value("Box", 1.0))
                .foregroundStyle(Color.mustard)
            RuleMark(x: .value("Median", summary.median), yStart: .value("Box", -1.0), yEnd: .value("Box", 1.0))
                .foregroundStyle(Color.ink)
                .lineStyle(StrokeStyle(lineWidth: 2))
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: -1.5...1.5)
        .chartYAxis(.hidden)
        .frame(height: 70)
        .accessibilityLabel(Text("Box plot"))
    }
}

private struct StatsScatter: View {
    let points: [Stats.Point]
    let fit: Stats.Fit?
    let x: String
    let y: String

    var body: some View {
        Chart {
            ForEach(ends, id: \.x) { end in
                LineMark(x: .value(x, end.x), y: .value(y, end.y)).foregroundStyle(Color.tomato)
            }
            ForEach(Array(points.enumerated()), id: \.offset) { point in
                PointMark(x: .value(x, point.element.x), y: .value(y, point.element.y)).foregroundStyle(Color.accentColor)
            }
        }
        .chartXScale(domain: .automatic(includesZero: false))
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxisLabel(x)
        .chartYAxisLabel(y)
        .frame(height: 240)
        .accessibilityLabel(Text("Scatter plot with its line of best fit"))
    }

    /// The line of best fit from the first point to the last.
    private var ends: [Stats.Point] {
        guard let slope = fit?.slope, let intercept = fit?.intercept, let least = points.map(\.x).min(), let most = points.map(\.x).max() else { return [] }
        return [least, most].map { Stats.Point(x: $0, y: intercept + slope * $0) }
    }
}
