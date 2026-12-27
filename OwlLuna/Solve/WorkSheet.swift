import PencilKit
import SwiftUI

/// Reads circled work in any subject and checks every line of it: mathematics on this device where it can be, and everything else with OpenAI.
struct WorkSheet: View {
    let circled: CircledInk
    let page: CircledPage
    @State private var model: WorkModel
    @State private var pageGone = false
    @Environment(\.dismiss) private var dismiss

    init(circled: CircledInk, page: CircledPage) {
        self.circled = circled
        self.page = page
        _model = State(initialValue: WorkModel(ink: circled.ink, page: circled.picture))
    }

    var body: some View {
        NavigationStack {
            InkAskStage(ask: model.reading, waiting: "Reading your work…", failed: "Couldn't Read It") {
                VStack(spacing: 0) {
                    ScrollView { WorkLines(model: model).padding(Space.x4) }
                    WorkActions(model: model, canMark: page.canAdd, mark: mark, unmark: page.unmark)
                }
            }
            .background(Color.surface)
            .navigationTitle("Check My Work")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
        .interactiveDismissDisabled(model.holdsWork)
        .onAppear { if model.lines.isEmpty, model.reading.phase == .idle { model.read() } }
        .onDisappear { model.cancel() }
        .notice("Couldn't Mark the Page", message: Binding(get: { pageGone ? String(localized: "The page it belongs to can't be changed any more.") : nil },
                                                           set: { if $0 == nil { pageGone = false } }))
    }

    private func mark() {
        guard page.add(model.marks(circled: circled.bounds, on: page), String(localized: "Mark Work")) else { return pageGone = true }
        AccessibilityNotification.Announcement(String(localized: "Marks added to the page")).post()
        dismiss()
    }
}

/// The verdict on the whole, what went wrong first, and every line.
private struct WorkLines: View {
    let model: WorkModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            if model.lines.isEmpty {
                if model.reading.phase == .idle { Text("There are no lines left to check.").foregroundStyle(Color.textSecondary) }
            } else {
                WorkSummary(model: model)
                if model.isExplained { ForEach(model.mistakes, id: \.line) { WorkMistake(mistake: $0) } }
                ForEach(Array(model.lines.enumerated()), id: \.element.id) { line in
                    WorkRow(model: model, line: line.element, number: line.offset + 1)
                }
                (model.isMaths
                    ? Text("Line 1 is taken as you wrote it, so compare it with the question. If a line was read wrongly, fix it here. OpenAI is only asked again when you tap the button.")
                    : Text("This device can only check maths by itself, so this was left to OpenAI, which can be wrong. If a line was read wrongly, fix it here. OpenAI is only asked again when you tap the button."))
                    .font(.footnote).foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WorkSummary: View {
    let model: WorkModel

    var body: some View {
        let checks = model.checks, unchecked = checks.indices.filter { checks[$0].status == .unchecked }
        let fine = unchecked.filter { model.opinion(of: $0) == .fine }
        Group {
            if model.isChecking {
                VerdictRow(symbol: "hourglass", color: .textSecondary, title: "Checking…")
            } else if !model.isMaths {
                OtherSummary(model: model)
            } else if let wrong = checks.firstIndex(where: { $0.status == .wrong }) {
                VerdictRow(symbol: "xmark.octagon.fill", color: .tomato, title: "Line \(wrong + 1) doesn't follow")
            } else if model.isAsking {
                VerdictRow(symbol: "hourglass", color: .textSecondary, title: "Checking with OpenAI…")
            } else if let doubted = unchecked.first(where: { model.opinion(of: $0) == .wrong }) {
                VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "Line \(doubted + 1) may be wrong")
            } else if !fine.isEmpty, unchecked.allSatisfy({ fine.contains($0) || model.isWording($0) }) {
                VerdictRow(symbol: "checkmark.seal.fill", color: .accentColor, title: "No mistake found",
                           reason: String(localized: "OpenAI checked what this device couldn't."))
            } else if model.isUnsettled || (!unchecked.isEmpty && checks.count > 1) {
                VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "No mistake found",
                           reason: String(localized: "Some lines couldn't be checked, so one of them may still be wrong."))
            } else if checks.count < 2 {
                VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "There's only one line, so nothing to compare it with")
            } else {
                VerdictRow(symbol: "checkmark.seal.fill", color: .accentColor, title: "Every line follows from the one before")
            }
        }
        .accessibilityIdentifier("work.summary")
    }
}

/// The verdict on work that isn't mathematics, which is OpenAI's alone.
private struct OtherSummary: View {
    let model: WorkModel

    var body: some View {
        let mistakes = model.mistakes
        if model.isAsking {
            VerdictRow(symbol: "hourglass", color: .textSecondary, title: "Checking with OpenAI…")
        } else if !model.isExplained {
            VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "Not checked yet",
                       reason: String(localized: "This device can only check maths by itself. Ask OpenAI to look at the rest."))
        } else if let first = mistakes.first {
            if mistakes.count == 1 {
                VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "Line \(first.line + 1) may be wrong")
            } else {
                VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "Some lines may be wrong")
            }
        } else if model.lines.indices.allSatisfy({ model.opinion(of: $0) == .fine }) {
            VerdictRow(symbol: "checkmark.seal.fill", color: .accentColor, title: "No mistake found", reason: String(localized: "Only OpenAI checked it."))
        } else {
            VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "No mistake found",
                       reason: String(localized: "Some lines couldn't be checked, so one of them may still be wrong."))
        }
    }
}

/// What OpenAI says went wrong. The line put right stays folded away, so that it can be tried again first.
private struct WorkMistake: View {
    let mistake: WorkModel.Mistake

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Text(mistake.isCertain ? "What went wrong in line \(mistake.line + 1)" : "OpenAI thinks line \(mistake.line + 1) is wrong")
                .font(.headline).foregroundStyle(Color.ink)
            if mistake.isExplained {
                Text(verbatim: mistake.why).foregroundStyle(Color.ink)
            } else if mistake.isCertain {
                Text("OpenAI couldn't say what went wrong here. The reason this device gives is by the line.").foregroundStyle(Color.textSecondary)
            } else {
                Text("OpenAI didn't say what went wrong here.").foregroundStyle(Color.textSecondary)
            }
            if !mistake.fixed.isEmpty || !mistake.words.isEmpty {
                DisclosureGroup("Show the Line Put Right") {
                    VStack(alignment: .leading, spacing: Space.x2) {
                        if !mistake.words.isEmpty { Text(verbatim: mistake.words).foregroundStyle(Color.ink) }
                        SolveFormula(latex: mistake.fixed, size: 22)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Space.x2)
                }
                .tint(Color.accentColor)
            }
            if mistake.isExplained {
                Text("The explanation is OpenAI's and isn't checked.").font(.footnote).foregroundStyle(Color.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.x4)
        .plate(in: RoundedRectangle.plate, fill: .board)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.mistake")
    }
}

/// One line: the ink it was read from, the reading, and what the check made of it.
private struct WorkRow: View {
    let model: WorkModel
    let line: WorkModel.Line
    let number: Int
    @FocusState private var editing: Bool
    @FocusState private var editingWords: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack {
                Text("Line \(number)").font(.subheadline.weight(.semibold)).foregroundStyle(Color.textSecondary)
                Spacer()
                Button { editing = false; editingWords = false; model.remove(line.id) } label: { Label("Leave Out Line \(number)", systemImage: "trash") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.barIcon)
            }
            if let picture = line.picture {
                // Drawn black on white, like the picture OpenAI was sent.
                Image(uiImage: picture).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 88)
                    .background(Color.white)
                    .clipShape(RoundedRectangle.plate)
                    .accessibilityLabel(Text("What you wrote"))
            }
            if line.text.latex.isEmpty, line.text.words.isEmpty {
                Text("This line couldn't be read. Type it here:").font(.footnote).foregroundStyle(Color.textSecondary)
            }
            if !model.isMaths {
                wordsField
            } else if !line.text.words.isEmpty {
                Text(verbatim: line.text.words).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
            }
            if line.isFormula {
                SolveFormula(latex: SolveAnswer.clean(line.text.latex), size: 22)
                latexField
            }
            if let check = line.check { verdict(check, opinion: model.opinion(of: number - 1)) }
        }
        .padding(Space.x3)
        .plate(in: RoundedRectangle.plate, fill: .board)
        .accessibilityElement(children: .contain)
    }

    private var wordsField: some View {
        TextField("Words", text: Binding(get: { model.words(of: line.id) }, set: { model.edit(line.id, words: $0) }), axis: .vertical)
            // A misspelt word may be the very mistake.
            .autocorrectionDisabled()
            .focused($editingWords)
            .owlLunaField(focused: editingWords) { editingWords = true }
            .accessibilityLabel(Text("Line \(number) in words"))
            .accessibilityIdentifier("work.words.\(number)")
    }

    private var latexField: some View {
        TextField("LaTeX", text: Binding(get: { model.latex(of: line.id) }, set: { model.edit(line.id, $0) }), axis: .vertical)
            .font(.footnote.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.asciiCapable)
            .focused($editing)
            .owlLunaField(focused: editing) { editing = true }
            .accessibilityLabel(Text("Line \(number) in LaTeX"))
            .accessibilityIdentifier("work.line.\(number)")
    }

    private func verdict(_ check: LineCheck, opinion: WorkModel.Opinion?) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            switch check.status {
            case .start: VerdictRow(symbol: "flag", color: .textSecondary, title: "Taken as written")
            case .follows: VerdictRow(symbol: "checkmark.circle.fill", color: .accentColor, title: "Follows", reason: check.reason)
            case .wrong: VerdictRow(symbol: "xmark.octagon.fill", color: .tomato, title: "Doesn't follow", reason: check.reason)
            case .unchecked:
                switch opinion {
                case .fine: VerdictRow(symbol: "checkmark.circle", color: .accentColor, title: "OpenAI found no mistake")
                case .wrong: VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "OpenAI thinks this is wrong")
                case .afterMistake: VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "Not checked", reason: String(localized: "There may be a mistake above it."))
                case nil:
                    if model.isQuestion(number - 1) {
                        VerdictRow(symbol: "flag", color: .textSecondary, title: "Taken as written")
                    } else if model.isAsking, model.canBeWrong(number - 1) {
                        VerdictRow(symbol: "hourglass", color: .textSecondary, title: "Checking with OpenAI…")
                    } else {
                        VerdictRow(symbol: "questionmark.circle", color: .textSecondary, title: "Not checked", reason: check.reason)
                    }
                }
            }
            // The line before is what anyone would expect.
            if let from = check.from, from != number - 2, check.status == .wrong || check.status == .follows {
                Text("Compared with line \(from + 1)").font(.footnote).foregroundStyle(Color.textSecondary)
            }
        }
    }
}

/// What can be done about the verdicts: ask for words about the mistake, or put marks on the page.
private struct WorkActions: View {
    let model: WorkModel
    let canMark: Bool
    let mark: () -> Void
    let unmark: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            switch model.explaining.phase {
            case .working where model.isAsking:
                ProgressView { Text(isWrong ? "Looking for the mistake…" : "Checking with OpenAI…").foregroundStyle(Color.ink) }.accessibilityIdentifier("work.explaining")
            case .failed where model.askingFailed, .needsKey where model.askingFailed:
                Text(model.explaining.failure?.message ?? String(localized: "Add your OpenAI key in Settings first."))
                    .font(.footnote).foregroundStyle(Color.tomato)
                    .fixedSize(horizontal: false, vertical: true)
            default: EmptyView()
            }
            (dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Space.x3)) : AnyLayout(HStackLayout(spacing: Space.x3))) {
                if let unmark {
                    Button("Remove Old Marks", action: unmark)
                        .buttonStyle(.owlLuna)
                        .accessibilityIdentifier("work.unmark")
                }
                if canExplain {
                    Button { model.explain() } label: { Label(isWrong ? "Explain the Mistake" : "Ask OpenAI to Look", systemImage: "text.magnifyingglass") }
                        .buttonStyle(.owlLuna)
                        .accessibilityHint(Text("Uses your OpenAI account and costs a little"))
                        .accessibilityIdentifier("work.explain")
                }
                if canMark, model.isChecked, model.mistake != nil {
                    Button(action: mark) { Label("Mark on Page", systemImage: "xmark") }
                        .buttonStyle(.owlLuna(.primary))
                        .accessibilityIdentifier("work.mark")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.x4)
    }

    private var isWrong: Bool { model.checks.contains { $0.status == .wrong } }

    /// Only when there is something this device couldn't settle, since asking costs money.
    private var canExplain: Bool {
        model.isChecked && !model.isExplained && !model.isAsking && (isWrong || model.isUnsettled)
    }
}
