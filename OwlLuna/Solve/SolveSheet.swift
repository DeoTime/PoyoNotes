import PencilKit
import SwiftUI

/// Reads circled maths, lets the reading be put right, solves it with OpenAI, and says what this device's own check made of it, or OpenAI's
/// where this device can't check it.
struct SolveSheet: View {
    /// The part of the page is sent as a picture, because it is printed and has no ink to send.
    private let isPicture: Bool
    let canAdd: Bool
    /// Keeps the problem in the book of wrong questions, once this has closed.
    let keep: ((SolvedProblem) -> Void)?
    /// Puts the answer on the page. False when the page is gone.
    let add: (SolvedProblem) -> Bool
    /// Where a graph of the problem would go.
    private var graphPage: CircledPage?
    /// Told the problem once it has been looked over, each time it is solved.
    var confirmed: ((String) -> Void)?
    /// Keeps formulas on the course's formula sheet.
    var pin: (([String]) -> Void)?
    @State private var model: SolveModel
    @State private var copied = false
    @State private var pinned = false
    @State private var pageGone = false
    @FocusState private var editing: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(ink: [PKDrawing], picture: Data? = nil, canAdd: Bool, keep: ((SolvedProblem) -> Void)? = nil, add: @escaping (SolvedProblem) -> Bool) {
        isPicture = picture != nil
        self.canAdd = canAdd
        self.keep = keep
        self.add = add
        _model = State(initialValue: SolveModel(ink: ink, picture: picture))
    }

    /// With a button that graphs the problem and puts the graph on `page`.
    func graphing(on page: CircledPage) -> SolveSheet {
        var copy = self
        copy.graphPage = page
        return copy
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .needsKey: keyNeeded
                case .reading: waiting(isPicture ? "Reading the question…" : "Reading your handwriting…")
                case .confirming: confirming
                case .solving: waiting("Solving and checking…")
                case .solved:
                    if let solved = model.solved {
                        if let shown = model.hintsShown { AnyView(SolveHints(model: model, solved: solved, shown: shown)) } else { answer(solved) }
                    }
                case .failed: failed
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surface)
            .navigationTitle("Solve")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
        .interactiveDismissDisabled(model.holdsWork)
        .onAppear { if model.phase == .needsKey { model.read() } }
        .onDisappear { model.cancel() }
        .onChange(of: model.phase) { _, phase in if phase == .solving { confirmed?(SolveAnswer.clean(model.problem)) } }
        // It may be added in Settings in another window.
        .onChange(of: SolveKey.shared.value) { _, key in if key != nil, model.phase == .needsKey { model.tryAgain() } }
        .notice("Couldn't Add the Answer", message: Binding(get: { pageGone ? String(localized: "The page it belongs to can't be changed any more. You can still copy the answer.") : nil },
                                                           set: { if $0 == nil { pageGone = false } }))
    }

    private func waiting(_ words: LocalizedStringKey) -> some View {
        ProgressView { Text(words).foregroundStyle(Color.ink) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("solve.waiting")
    }

    private var keyNeeded: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.x4) {
                Text("Add your OpenAI key").displayFont(22, relativeTo: .title2).foregroundStyle(Color.ink)
                Text(isPicture ? "Solving uses your own OpenAI account, and each problem costs a little. When you tap Solve, a picture of the part of the page you circled is sent to OpenAI."
                               : "Solving uses your own OpenAI account, and each problem costs a little. When you tap Solve, the ink you circled is sent to OpenAI.")
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                SolveKeyField { model.tryAgain() }
            }
            .padding(Space.x5)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var confirming: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x3) {
                    Text(isPicture ? "Is this the question?" : "Is this what you wrote?").font(.headline).foregroundStyle(Color.ink)
                    SolveFormula(latex: SolveAnswer.clean(model.problem), size: 24)
                    Text("Fix anything that's wrong:").font(.footnote).foregroundStyle(Color.textSecondary)
                    TextEditor(text: $model.problem)
                        .font(.body.monospaced())
                        .foregroundStyle(Color.ink)
                        .tint(Color.accentColor)
                        .scrollContentBackground(.hidden)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .focused($editing)
                        .frame(minHeight: 88)
                        .padding(Space.x2)
                        .well(in: RoundedRectangle.plate, focused: editing)
                        .accessibilityLabel(Text("Problem in LaTeX"))
                        .accessibilityIdentifier("solve.problem")
                }
                .padding(Space.x4)
            }
            HStack(spacing: Space.x3) {
                if model.canGoBack {
                    Button(model.hintsShown == nil ? "Back to Answer" : "Back to Hints") { editing = false; model.goBack() }
                        .buttonStyle(.owlLuna)
                        .accessibilityIdentifier("solve.back")
                } else {
                    Button { editing = false; model.solve(hinting: true) } label: { Label("Hint First", systemImage: "lightbulb") }
                        .buttonStyle(.owlLuna)
                        .disabled(!model.canSolve)
                        .accessibilityIdentifier("solve.hint")
                }
                GraphButton(latex: model.problem, page: graphPage) { dismiss() }
                Button { editing = false; model.solve() } label: { Label(model.canGoBack ? "Solve Again" : "Solve", systemImage: "x.squareroot") }
                    .buttonStyle(.owlLuna(.primary))
                    .disabled(!model.canSolve)
                    .accessibilityIdentifier("solve.solve")
            }
            .padding(Space.x4)
        }
    }

    private func answer(_ solved: SolvedProblem) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x4) {
                    SolveFormula(latex: solved.problem, size: 18)
                    ForEach(Array(solved.answer.formulas.enumerated()), id: \.offset) { SolveFormula(latex: $0.element, size: 28) }
                    SolveVerdict(check: solved.check, isChecking: model.isChecking)
                    if model.canCheckAgain {
                        Button { model.checkAgain() } label: { Label("Check with OpenAI", systemImage: "checkmark.seal") }
                            .buttonStyle(.owlLuna(.secondary, compact: true))
                            .accessibilityHint(Text("Uses your OpenAI account and costs a little"))
                            .accessibilityIdentifier("solve.check")
                    }
                    if let units = solved.units { UnitVerdict(check: units) }
                    if let keep {
                        Button { keep(solved); dismiss() } label: { Label("Wrong Question", systemImage: "book.closed") }
                            .buttonStyle(.owlLuna(.secondary, compact: true))
                            .accessibilityIdentifier("solve.wrong")
                    }
                    if !solved.steps.isEmpty {
                        DisclosureGroup("Working") {
                            VStack(alignment: .leading, spacing: Space.x3) {
                                ForEach(Array(solved.steps.enumerated()), id: \.offset) { step in
                                    VStack(alignment: .leading, spacing: Space.x1) {
                                        Text(verbatim: "\(step.offset + 1). \(step.element.text)").foregroundStyle(Color.ink)
                                            .fixedSize(horizontal: false, vertical: true)
                                        SolveFormula(latex: SolveAnswer.clean(step.element.latex), size: 18)
                                    }
                                }
                                Text("The working is OpenAI's and isn't checked, only the answer is.")
                                    .font(.footnote).foregroundStyle(Color.textSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, Space.x3)
                        }
                        .tint(Color.accentColor)
                    }
                }
                .padding(Space.x4)
            }
            (dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Space.x3)) : AnyLayout(HStackLayout(spacing: Space.x3))) {
                Button("Edit Problem") { model.editProblem() }
                    .buttonStyle(.owlLuna)
                    .accessibilityIdentifier("solve.edit")
                Button {
                    UIPasteboard.general.string = solved.answer.formulas.joined(separator: "\n")
                    copied = true
                    AccessibilityNotification.Announcement(String(localized: "Copied")).post()
                } label: {
                    Label(copied ? "Copied" : "Copy LaTeX", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.owlLuna)
                .accessibilityIdentifier("solve.copy")
                if let pin {
                    Button {
                        // Worked out, an expression means nothing without what it came from.
                        pin(solved.answer.kind == .expression ? ["\(solved.problem) = \(SolveAnswer.clean(solved.answer.latex))"] : solved.answer.formulas)
                        pinned = true
                        AccessibilityNotification.Announcement(String(localized: "Pinned to the formula sheet")).post()
                    } label: {
                        Label(pinned ? "Pinned" : "Pin", systemImage: pinned ? "pin.fill" : "pin")
                    }
                    .buttonStyle(.owlLuna)
                    // The formula sheet has nowhere to say that a formula didn't check out.
                    .disabled(pinned || solved.isDisproved || model.isChecking)
                    .accessibilityIdentifier("solve.pin")
                }
                if canAdd {
                    Button { if add(solved) { dismiss() } else { pageGone = true } } label: { Label("Add to Page", systemImage: "plus") }
                        .buttonStyle(.owlLuna(.primary))
                        .accessibilityIdentifier("solve.add")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(Space.x4)
        }
        .onAppear { copied = false; pinned = false }
    }

    private var failed: some View {
        ScrollView {
            VStack(spacing: Space.x4) {
                EmptyPlate("Couldn't Solve It", systemImage: "exclamationmark.triangle", message: Text(model.failure?.message ?? ""))
                if model.failure == .wrongKey { SolveKeyField { model.tryAgain() } }
                Button("Try Again") { model.tryAgain() }
                    .buttonStyle(.owlLuna(.primary))
                    .accessibilityIdentifier("solve.again")
                if model.canSolve { Button("Edit Problem") { model.editProblem() }.buttonStyle(.owlLuna) }
            }
            .padding(Space.x4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// The hints that come with an answer, one at a time, with the answer kept back until it is asked for. None of it asks OpenAI again.
private struct SolveHints: View {
    let model: SolveModel
    let solved: SolvedProblem
    let shown: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x4) {
                    SolveFormula(latex: solved.problem, size: 24)
                    if solved.hints.isEmpty {
                        Text("Every hint for this one would give the answer away.").foregroundStyle(Color.textSecondary)
                    }
                    ForEach(Array(solved.hints.prefix(shown).enumerated()), id: \.offset) { hint in
                        VStack(alignment: .leading, spacing: Space.x1) {
                            Text("Hint \(hint.offset + 1)").font(.headline).foregroundStyle(Color.ink)
                            Text(verbatim: hint.element.text).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                            SolveFormula(latex: SolveAnswer.clean(hint.element.latex), size: 20)
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("solve.hint.\(hint.offset + 1)")
                    }
                    if solved.isDisproved {
                        VerdictRow(symbol: "xmark.octagon.fill", color: .tomato, title: "These hints may be wrong",
                                   reason: String(localized: "The answer they lead to didn't check out."))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.x4)
            }
            (dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Space.x3)) : AnyLayout(HStackLayout(spacing: Space.x3))) {
                Button("Edit Problem") { model.editProblem() }
                    .buttonStyle(.owlLuna)
                    .accessibilityIdentifier("solve.edit")
                Button("Show Answer") { model.showAnswer() }
                    .buttonStyle(.owlLuna)
                    .accessibilityIdentifier("solve.show")
                if shown < solved.hints.count {
                    Button { model.nextHint() } label: { Label("Next Hint", systemImage: "lightbulb") }
                        .buttonStyle(.owlLuna(.primary))
                        .accessibilityIdentifier("solve.hint.next")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(Space.x4)
        }
    }
}

/// A verdict from this device: a mark, a few words, and why.
struct VerdictRow: View {
    let symbol: String
    let color: Color
    let title: LocalizedStringKey
    var reason = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(title).font(.headline).foregroundStyle(Color.ink)
                if !reason.isEmpty { Text(verbatim: reason).font(.subheadline).foregroundStyle(Color.textSecondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What the check made of an answer.
struct SolveVerdict: View {
    let check: SolveCheck
    /// OpenAI is still looking at it.
    var isChecking = false

    var body: some View {
        Group {
            if isChecking {
                VerdictRow(symbol: "hourglass", color: .textSecondary, title: "Checking with OpenAI…")
            } else {
                VerdictRow(symbol: symbol, color: color, title: title, reason: check.reason)
            }
        }
        .accessibilityIdentifier("solve.verdict")
    }

    private var color: Color {
        switch check.status {
        case .checked: .accentColor
        case .unchecked: .textSecondary
        // Tomato is for what is proved.
        case .mismatch: check.isOpenAI ? .textSecondary : .tomato
        }
    }

    private var symbol: String {
        switch check.status {
        case .checked: "checkmark.seal.fill"
        case .unchecked: "questionmark.circle"
        case .mismatch: check.isOpenAI ? "exclamationmark.triangle" : "xmark.octagon.fill"
        }
    }

    private var title: LocalizedStringKey {
        switch check.status {
        case .checked: check.isOpenAI ? "Checked by OpenAI" : "Checked on this device"
        case .unchecked: "Couldn't check this one"
        case .mismatch: check.isOpenAI ? "OpenAI checked again and thinks this is wrong" : "This answer is probably wrong"
        }
    }
}

/// Whether an answer's units fit its problem.
struct UnitVerdict: View {
    let check: UnitCheck

    var body: some View {
        Group {
            switch check.status {
            case .ok: VerdictRow(symbol: "ruler", color: .accentColor, title: "The units match", reason: check.reason)
            case .wrong: VerdictRow(symbol: "ruler.fill", color: .tomato, title: "The units don't match", reason: check.reason)
            case .missing, .unread: VerdictRow(symbol: "ruler", color: .textSecondary, title: "Couldn't check the units", reason: check.reason)
            }
        }
        .accessibilityIdentifier("solve.units")
    }
}

/// A formula set as it will look on the page, or as typed when it can't be.
struct SolveFormula: View {
    let latex: String
    let size: CGFloat
    @Environment(\.self) private var environment

    var body: some View {
        if let formula = MathFormula(latex, size: size, display: true, textFont: UIFont.systemFont(ofSize: size)) {
            let ink = Color.ink.resolve(in: environment).cgColor
            ScrollView(.horizontal) {
                Canvas { context, _ in
                    context.withCGContext { formula.draw(in: $0, at: CGPoint(x: 2, y: formula.ascent + 2), color: ink) }
                }
                .frame(width: formula.width + 4, height: formula.ascent + formula.descent + 4)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: latex))
        } else if !latex.isEmpty {
            Text(verbatim: latex).font(.body.monospaced()).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Where the key is typed or pasted. It is never shown again.
struct SolveKeyField: View {
    var saved: () -> Void = {}
    @State private var typed = ""
    @State private var isWrong = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack(spacing: Space.x3) {
                SecureField("OpenAI Key", text: $typed, prompt: Text(verbatim: "sk-…").foregroundStyle(Color.textSecondary))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, Space.x3)
                    .frame(minHeight: 44)
                    .well(in: RoundedRectangle.plate, focused: focused)
                    .onSubmit(save)
                    .accessibilityIdentifier("solve.key")
                Button("Save", action: save)
                    .buttonStyle(.owlLuna(.primary))
                    .disabled(typed.isEmpty)
                    .accessibilityIdentifier("solve.key.save")
            }
            if isWrong { Text("That doesn't look like an OpenAI key. It starts with “sk-”.").font(.footnote).foregroundStyle(Color.tomato) }
        }
        .onChange(of: typed) { isWrong = false }
    }

    private func save() {
        guard SolveKey.shared.save(typed) else { return isWrong = true }
        typed = ""
        focused = false
        saved()
    }
}

struct SolveSettingsSection: View {
    @State private var key = SolveKey.shared
    @State private var isReplacing = false

    var body: some View {
        SettingsSection("Solve", note: "Circle maths with the lasso to solve it, graph it, turn it into a formula or read a table, or circle work in any subject to check it. The ink you circled, or a picture of that part of the page where something is printed there, is sent to OpenAI with your own key. While Math Pen is on, everything you write with a pen is sent too, each time you pause. An answer or work that this device can't check itself is sent once more, to be checked. Check Homework sends every page of the homework that you have written on, the printed text of its other pages, and the topics of your mistakes in that course. Space to Answer sends the PDF pages you ask it to make room on, and some of the printed text of the pages next to them. Each of these costs a little, and nothing is sent otherwise. The key stays in this device's Keychain. Use a separate key with a monthly spending limit, set on OpenAI's website.") {
            if key.value != nil, !isReplacing {
                HStack(spacing: Space.x3) {
                    VStack(alignment: .leading, spacing: Space.x1) {
                        Text("OpenAI Key")
                        Text(key.isStored ? "Saved" : "Couldn't be saved. It will be forgotten when the app closes.")
                            .font(.footnote).foregroundStyle(key.isStored ? Color.textSecondary : Color.tomato)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Replace") { isReplacing = true }.buttonStyle(.owlLuna(.secondary, compact: true))
                    Button("Remove", role: .destructive) { key.remove() }.buttonStyle(.owlLuna(.secondary, compact: true))
                        .accessibilityIdentifier("settings.solve.remove")
                }
                .settingsRow()
            } else {
                SolveKeyField { isReplacing = false }.settingsRow()
            }
        }
    }
}
