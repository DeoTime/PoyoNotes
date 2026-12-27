import PencilKit
import SwiftUI

/// Reads circled maths, lets the reading be put right, solves it with OpenAI, and says what this device's own check made of it.
struct SolveSheet: View {
    let canAdd: Bool
    /// Puts the answer on the page. False when the page is gone.
    let add: (SolvedProblem) -> Bool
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

    init(ink: [PKDrawing], canAdd: Bool, add: @escaping (SolvedProblem) -> Bool) {
        self.canAdd = canAdd
        self.add = add
        _model = State(initialValue: SolveModel(ink: ink))
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .needsKey: keyNeeded
                case .reading: waiting("Reading your handwriting…")
                case .confirming: confirming
                case .solving: waiting("Solving and checking…")
                case .solved: if let solved = model.solved { answer(solved) }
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
                Text("Solving uses your own OpenAI account, and each problem costs a little. When you tap Solve, the ink you circled is sent to OpenAI.")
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
                    Text("Is this what you wrote?").font(.headline).foregroundStyle(Color.ink)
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
                    Button("Back to Answer") { editing = false; model.goBack() }
                        .buttonStyle(.owlLuna)
                        .accessibilityIdentifier("solve.back")
                }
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
                    SolveVerdict(check: solved.check)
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
                    .disabled(pinned)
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

/// What the check made of an answer: a mark, a few words, and why.
struct SolveVerdict: View {
    let check: SolveCheck

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
            Image(systemName: symbol).foregroundStyle(check.status == .mismatch ? Color.tomato : check.status == .checked ? Color.accentColor : Color.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(title).font(.headline).foregroundStyle(Color.ink)
                if !check.reason.isEmpty {
                    Text(verbatim: check.reason).font(.subheadline).foregroundStyle(Color.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("solve.verdict")
    }

    private var symbol: String {
        switch check.status {
        case .checked: "checkmark.seal.fill"
        case .unchecked: "questionmark.circle"
        case .mismatch: "xmark.octagon.fill"
        }
    }

    private var title: LocalizedStringKey {
        switch check.status {
        case .checked: "Checked on this device"
        case .unchecked: "Couldn't check this one"
        case .mismatch: "This answer is probably wrong"
        }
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
        SettingsSection("Solve", note: "Circle maths with the lasso to solve it, check your work, graph it, turn it into a formula or read a table. The ink you circled is sent to OpenAI with your own key. While Math Pen is on, everything you write with a pen is sent too, each time you pause. Each of these costs a little, and nothing is sent otherwise. The key stays in this device's Keychain. Use a separate key with a monthly spending limit, set on OpenAI's website.") {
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
