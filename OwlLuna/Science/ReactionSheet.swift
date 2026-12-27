import PencilKit
import SwiftUI

/// Whether a reaction balances, worked out on this device as it is typed.
struct ReactionEditor: View {
    @Binding var text: String
    /// Puts lines of LaTeX on the page. Nil where it can't be changed.
    let add: (([String]) -> Void)?
    @State private var reading = ChemReading()
    /// The text `reading` came from.
    @State private var readText: String?
    /// The right numbers wait to be asked for, so that there is a chance to find them first.
    @State private var showsAnswer = false

    private var isBlank: Bool { text.allSatisfy(\.isWhitespace) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x4) {
                    ScienceField(name: "Reaction", prompt: "Fe + O2 -> Fe2O3", text: $text, isWrong: reading.status == .unread && !isBlank, identifier: "reaction.text")
                    if isBlank {
                        Text("Type a reaction with -> for the arrow, and a charge as in SO4^2-. A formula alone gives its molar mass.")
                            .font(.footnote).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                    } else if readText != nil {
                        result
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.x4)
            }
            if let add {
                Button { add(lines) } label: { Label("Add to Page", systemImage: "plus") }
                    .buttonStyle(.owlLuna(.primary))
                    .disabled(lines.isEmpty || readText != text)
                    .padding(Space.x4)
                    .accessibilityIdentifier("reaction.add")
            }
        }
        .task(id: text) { await read() }
    }

    private func read() async {
        // Not for every letter of a word.
        if readText != nil { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled else { return }
        let source = text, found = await SolveChecker.shared.chemistry(SolveAnswer.clean(source))
        guard !Task.isCancelled else { return }
        if found.balanced != reading.balanced { showsAnswer = false }
        reading = found
        readText = source
    }

    /// What goes on the page: the balanced reaction once it has been seen, or else what was typed.
    private var lines: [String] {
        guard !isBlank, reading.status != .unread, !reading.latex.isEmpty else { return [] }
        if reading.status == .formula { return [reading.latex] + reading.substances.compactMap(\.massLine) }
        return [showsAnswer ? reading.balanced ?? reading.latex : reading.latex]
    }

    @ViewBuilder
    private var result: some View {
        if !reading.latex.isEmpty { SolveFormula(latex: reading.latex, size: 22) }
        if reading.status != .formula {
            VerdictRow(symbol: symbol, color: color, title: title, reason: reading.reason).accessibilityIdentifier("reaction.verdict")
        }
        if !reading.counts.isEmpty { ReactionCounts(counts: reading.counts) }
        if let balanced = reading.balanced, balanced != reading.latex {
            if showsAnswer {
                VStack(alignment: .leading, spacing: Space.x2) {
                    Text("Balanced").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                    SolveFormula(latex: balanced, size: 22)
                }
                .accessibilityIdentifier("reaction.balanced")
            } else {
                Button("Show Balanced") { showsAnswer = true }
                    .buttonStyle(.owlLuna(.secondary, compact: true))
                    .accessibilityIdentifier("reaction.show")
            }
        }
        if reading.substances.contains(where: { $0.mass != nil }) { ReactionMasses(substances: reading.substances) }
    }

    private var title: LocalizedStringKey {
        switch reading.status {
        case .balanced, .formula: "It balances"
        case .unbalanced: "It doesn't balance yet"
        case .impossible: "It can't be balanced"
        case .many: "It has no single answer"
        case .unread: "Couldn't read it"
        }
    }

    private var symbol: String {
        switch reading.status {
        case .balanced, .formula: "checkmark.seal.fill"
        case .unbalanced, .impossible: "xmark.octagon.fill"
        case .many, .unread: "questionmark.circle"
        }
    }

    private var color: Color {
        switch reading.status {
        case .balanced, .formula: .accentColor
        case .unbalanced, .impossible: .tomato
        case .many, .unread: .textSecondary
        }
    }
}

extension ChemReading.Substance {
    /// "18.015 g/mol", or nil for an electron.
    var massText: String? { mass.map { (isAbout ? "≈ " : "") + GraphNumber.text($0) + " g/mol" } }

    var massLine: String? { mass.map { "M\(isAbout ? "\\approx " : "=")\(GraphNumber.text($0))\\,\\mathrm{g/mol}" } }

    /// How much of the mass each element is, or nil when there is only one.
    var sharesText: String? { atoms.count > 1 ? atoms.map { "\($0.symbol) \(GraphNumber.text($0.share)) %" }.joined(separator: "   ") : nil }
}

/// How much there is of each element on either side of the arrow.
private struct ReactionCounts: View {
    let counts: [ChemReading.Count]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Space.x5, verticalSpacing: Space.x2) {
            GridRow {
                Text("Atoms")
                Text("Before")
                Text("After")
                Color.clear.frame(width: 1, height: 1)
            }
            .font(.footnote).foregroundStyle(Color.textSecondary)
            ForEach(counts, id: \.symbol) { count in
                GridRow {
                    Group {
                        if count.symbol.isEmpty { Text("Charge") } else { Text(verbatim: count.symbol) }
                    }
                    .fontWeight(.semibold)
                    Text(verbatim: count.left)
                    Text(verbatim: count.right)
                    Image(systemName: count.agrees ? "checkmark" : "xmark")
                        .foregroundStyle(count.agrees ? Color.accentColor : Color.tomato)
                        .accessibilityLabel(count.agrees ? Text("Equal") : Text("Not equal"))
                }
                .monospacedDigit().foregroundStyle(Color.ink)
            }
        }
        .padding(Space.x3)
        .plate(in: RoundedRectangle.plate, fill: .board)
        .accessibilityIdentifier("reaction.counts")
    }
}

private struct ReactionMasses: View {
    let substances: [ChemReading.Substance]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Text("Molar Mass").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            ForEach(Array(substances.enumerated()), id: \.offset) { _, substance in
                if let mass = substance.massText {
                    VStack(alignment: .leading, spacing: Space.x1) {
                        HStack(spacing: Space.x3) {
                            SolveFormula(latex: substance.latex, size: 18).frame(maxWidth: 220)
                            Spacer(minLength: 0)
                            Text(verbatim: mass).monospacedDigit().foregroundStyle(Color.ink).textSelection(.enabled)
                        }
                        if let shares = substance.sharesText {
                            Text(verbatim: shares)
                                .font(.footnote).monospacedDigit().foregroundStyle(Color.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

/// Reads a circled reaction, lets the reading be put right, and checks it on this device.
struct InkReactionSheet: View {
    let circled: CircledInk
    let page: CircledPage
    @State private var asking = InkAsk()
    @State private var text = ""
    @State private var isRead = false
    @State private var pageGone = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            InkAskStage(ask: asking, waiting: "Reading your handwriting…", failed: "Couldn't Read It") {
                ReactionEditor(text: $text, add: page.canAdd ? { add($0) } : nil)
            }
            .background(Color.surface)
            .navigationTitle("Check Reaction")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
        .interactiveDismissDisabled(asking.phase == .working)
        .onAppear { if !isRead, asking.phase == .idle { read() } }
        .onDisappear { asking.cancel() }
        .pageGoneNotice($pageGone)
    }

    private func read() {
        let ink = circled.ink
        asking.ask { client in
            try await client.transcribe(await SolveInk.pictures(of: ink))
        } done: { pieces in
            // One reaction at a time: the first line with an arrow, or else the first there is.
            let lines = pieces.compactMap { $0 }.flatMap { $0 }
            let arrows = ["arrow", "harpoons", "->", "\\to", "→", "⇌"]
            text = lines.first { line in arrows.contains { line.contains($0) } } ?? lines.first ?? ""
            isRead = true
        }
    }

    private func add(_ lines: [String]) {
        guard page.addFormulas(lines, actionName: String(localized: "Add Reaction")) else { return pageGone = true }
        AccessibilityNotification.Announcement(String(localized: "Reaction added to the page")).post()
        dismiss()
    }
}

/// The same for a reaction that is typed.
struct ReactionSheet: View {
    let session: EditorSession
    @State private var text = ""
    @State private var pageGone = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ReactionEditor(text: $text, add: session.document.isReadOnly ? nil : { add($0) })
                .background(Color.surface)
                .navigationTitle("Check Reaction")
                .barGround(.surface)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
        .pageGoneNotice($pageGone)
    }

    private func add(_ lines: [String]) {
        Task {
            guard await session.addWork(lines: lines, actionName: String(localized: "Add Reaction")) else { return pageGone = true }
            AccessibilityNotification.Announcement(String(localized: "Reaction added to the page")).post()
            dismiss()
        }
    }
}
