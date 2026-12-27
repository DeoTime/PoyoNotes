import Charts
import SwiftData
import SwiftUI

/// A course's mistakes on its page: what goes wrong most, and the way into the analysis.
struct CourseMistakes: View {
    let folder: FolderRecord
    let tree: FolderTree
    @Environment(LibraryStore.self) private var store
    @Environment(AppModel.self) private var app: AppModel?
    @Query private var records: [NotebookRecord]
    @State private var isOpen = false

    var body: some View {
        let analysis = MistakeAnalysis.of(folder.id, tree: tree, store: store, records: records)
        VStack(alignment: .leading, spacing: Space.x3) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Mistake Analysis").eyebrowStyle(Color.accentColor)
                if let worst = analysis.kinds.first {
                    Text(worst.value.name).displayFont(21, relativeTo: .title3).foregroundStyle(Color.ink)
                    Text("Your most common kind of mistake").font(.subheadline).foregroundStyle(Color.textSecondary)
                } else if analysis.pieces.isEmpty {
                    Text("Open homework that you have added to a page, tap its title and choose Check Homework. What goes wrong is sorted here.")
                        .font(.subheadline).foregroundStyle(Color.textSecondary)
                } else {
                    Text("No mistakes in the homework you have checked").font(.subheadline).foregroundStyle(Color.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("course.mistakes.summary")
            if !analysis.pieces.isEmpty {
                Button { isOpen = true } label: { Label("Open Analysis", systemImage: "chart.bar.xaxis") }
                    .buttonStyle(.owlLuna)
                    .accessibilityIdentifier("course.mistakes.open")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $isOpen) {
            CourseAnalysis(folder: folder) { notebook, page in
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    app?.pendingAction = .open(notebook, page: page)
                }
            }
            .presentationCornerRadius(Radius.sheet)
            .appModels()
            .presentationBackground(Color.surface)
        }
    }
}

extension MistakeAnalysis {
    /// The homework of a folder and of every folder inside it. A locked notebook's stays out of it.
    @MainActor
    static func of(_ folder: UUID, tree: FolderTree, store: LibraryStore, records: [NotebookRecord]) -> MistakeAnalysis {
        let locked = Set(records.filter(\.isLocked).map(\.id))
        return MistakeAnalysis(store.homework.inside(folder, of: tree)) { !locked.contains($0) }
    }
}

/// What goes wrong in a course: the kinds of mistake, the topics they are in, how that changes from one homework to the next, and every mistake.
struct CourseAnalysis: View {
    let folder: FolderRecord
    let openPage: (UUID, UUID) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Query private var records: [NotebookRecord]
    @Query(sort: \FolderRecord.sortIndex) private var folders: [FolderRecord]
    @State private var kind: HomeworkMistake.Kind?
    /// The chosen topic, as `MistakeAnalysis.key` has it.
    @State private var topic: String?

    var body: some View {
        let analysis = MistakeAnalysis.of(folder.id, tree: FolderTree(folders: folders), store: store, records: records)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x6) {
                    AnalysisHeading(analysis: analysis)
                    kinds(analysis)
                    topics(analysis)
                    if analysis.pieces.count > 1 { AnalysisTimeline(analysis: analysis) }
                    list(analysis)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.x5)
            }
            .background(Color.surface)
            .navigationTitle(Text(folder.name))
            .navigationBarTitleDisplayMode(.inline)
            .barGround(.surface)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.owlLuna(.secondary, inBar: true))
                        .accessibilityIdentifier("analysis.done")
                }
                .boardBackground()
            }
        }
    }

    @ViewBuilder
    private func kinds(_ analysis: MistakeAnalysis) -> some View {
        let counts = analysis.kinds, most = counts.first?.count ?? 1
        if !counts.isEmpty {
            AnalysisPart(title: "Kinds of Mistake") {
                ForEach(counts, id: \.value) { item in
                    AnalysisBar(name: item.value.name, count: item.count, most: most, isChosen: kind == item.value) {
                        kind = kind == item.value ? nil : item.value
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func topics(_ analysis: MistakeAnalysis) -> some View {
        let counts = Array(analysis.topics.prefix(12)), most = counts.first?.count ?? 1
        if !counts.isEmpty {
            AnalysisPart(title: "Topics") {
                ForEach(counts, id: \.value) { item in
                    let key = MistakeAnalysis.key(item.value)
                    AnalysisBar(name: item.value, count: item.count, most: most, isChosen: topic == key) { topic = topic == key ? nil : key }
                }
            }
        }
    }

    private struct Found: Identifiable {
        let piece: MistakeAnalysis.Piece
        let mistake: HomeworkMistake
        var id: UUID { mistake.id }
    }

    /// The mistakes of the chosen kind and topic, the latest homework first.
    private func found(_ analysis: MistakeAnalysis) -> [Found] {
        analysis.pieces.reversed().flatMap { piece in piece.found.map { Found(piece: piece, mistake: $0) } }.filter { item in
            (kind == nil || item.mistake.known == kind) && (topic == nil || MistakeAnalysis.key(item.mistake.topic) == topic)
        }
    }

    @ViewBuilder
    private func list(_ analysis: MistakeAnalysis) -> some View {
        let shown = found(analysis)
        if analysis.pieces.contains(where: { !$0.found.isEmpty }) {
            VStack(alignment: .leading, spacing: Space.x3) {
                Text("Every Mistake").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                if kind != nil || topic != nil {
                    Button("Show All") {
                        kind = nil
                        topic = nil
                    }
                    .buttonStyle(.owlLuna(.secondary, compact: true))
                }
                if shown.isEmpty { Text("None of the mistakes match.").foregroundStyle(Color.textSecondary) }
                LazyVStack(alignment: .leading, spacing: Space.x3) {
                    ForEach(shown) { item in row(item) }
                }
            }
        }
    }

    private func row(_ item: Found) -> some View {
        let canOpen = item.piece.notebook.flatMap { store.record($0) }.map { !$0.isTrashed } ?? false
        return HomeworkMistakeRow(mistake: item.mistake, place: item.piece.title, open: canOpen ? { open(item) } : nil,
                                  change: { store.changeMistake(item.id, in: item.piece.id, $0) })
    }

    private func open(_ item: Found) {
        guard let notebook = item.piece.notebook else { return }
        dismiss()
        openPage(notebook, item.mistake.pageID)
    }
}

/// How much there is, and what to work on first.
private struct AnalysisHeading: View {
    let analysis: MistakeAnalysis

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            FigureRow(figures: [(String(localized: "Homework Checked"), analysis.pieces.count), (String(localized: "Questions"), analysis.questions),
                                (String(localized: "Mistakes"), analysis.mistakes.count)])
            if let worst = analysis.kinds.first {
                VStack(alignment: .leading, spacing: Space.x2) {
                    Text("Work on This First").eyebrowStyle(Color.accentColor)
                    Text(focus(worst.value)).font(.headline).foregroundStyle(Color.ink)
                    Text(worst.value.advice).foregroundStyle(Color.ink)
                    if let trend { Text(trend).font(.subheadline).foregroundStyle(Color.textSecondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.x4)
                .plate(in: RoundedRectangle.plate, fill: .board)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("analysis.focus")
            }
        }
    }

    private func focus(_ kind: HomeworkMistake.Kind) -> String {
        guard let topic = analysis.topics.first else { return kind.name }
        return String(localized: "\(kind.name). Topic with the most mistakes: \(topic.value)")
    }

    private var trend: String? {
        analysis.isImproving.map { $0 ? String(localized: "Your later homework has fewer questions with a mistake than your earlier homework.")
                                      : String(localized: "Your later homework has more questions with a mistake than your earlier homework.") }
    }
}

private struct AnalysisPart<Rows: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Text(title).font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            rows
        }
    }
}

/// A name with a bar as long as its count. A tap shows only its mistakes in the list.
private struct AnalysisBar: View {
    let name: String
    let count: Int
    let most: Int
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: Space.x1) {
                HStack(spacing: Space.x2) {
                    Text(verbatim: name).foregroundStyle(Color.ink)
                    if isChosen { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color.accentColor).accessibilityHidden(true) }
                    Spacer(minLength: Space.x2)
                    Text(verbatim: count.formatted()).monospacedDigit().foregroundStyle(Color.textSecondary)
                }
                Capsule().fill(Color.hairline).frame(height: 8).overlay(alignment: .leading) {
                    GeometryReader { box in
                        Capsule().fill(Color.accentColor).frame(width: max(box.size.width * CGFloat(count) / CGFloat(max(most, 1)), 8))
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(Text(verbatim: count.formatted()))
        .accessibilityHint(Text("Shows only these mistakes in the list"))
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
}

/// The part of the questions that had a mistake, from one homework to the next.
private struct AnalysisTimeline: View {
    let analysis: MistakeAnalysis

    var body: some View {
        // A long course is shown by its latest homework.
        let pieces = Array(analysis.pieces.suffix(12))
        AnalysisPart(title: "From One Homework to the Next") {
            Chart(Array(pieces.enumerated()), id: \.element.id) { item in
                BarMark(x: .value("Homework", String(item.offset + 1)), y: .value("Questions with a mistake", item.element.share))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(Text(verbatim: item.element.title))
                    .accessibilityValue(Text(verbatim: item.element.share.formatted(.percent.precision(.fractionLength(0)))))
            }
            .chartYScale(domain: 0...1)
            .chartYAxis { AxisMarks(format: FloatingPointFormatStyle<Double>.Percent.percent) }
            .frame(height: 180)
            Text("The part of your questions that had a mistake, oldest homework first.")
                .font(.footnote).foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("analysis.timeline")
    }
}
