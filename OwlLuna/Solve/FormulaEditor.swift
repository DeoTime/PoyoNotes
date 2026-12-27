import PencilKit
import SwiftUI

extension TextBox {
    /// Lines of LaTeX as a box holds them, each set as a formula of its own.
    static func formulas(_ lines: [String]) -> String { lines.map { "$$\($0) $$" }.joined(separator: "\n") }

    /// The LaTeX of every formula in it.
    var formulas: [String] {
        MathRun.find(in: string as NSString).filter { !$0.isEscape }.map { SolveAnswer.clean($0.source) }.filter { !$0.isEmpty }
    }

    /// The same when there is nothing else in the box, so that it can be edited as formulas.
    var onlyFormulas: [String]? {
        let runs = MathRun.find(in: string as NSString), rest = NSMutableString(string: string)
        guard !runs.isEmpty, runs.allSatisfy({ $0.display && !$0.isEscape }) else { return nil }
        for run in runs.reversed() { rest.deleteCharacters(in: run.range) }
        return (rest as String).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? formulas : nil
    }
}

extension PageItem {
    /// The box holding these formulas instead, as wide as they need, from the same corner.
    func holding(_ lines: [String], pageWidth: CGFloat) -> PageItem {
        guard var box = text else { return self }
        box.string = TextBox.formulas(lines)
        let room = max(pageWidth - 24, 60), width = min(max(box.naturalWidth(limit: room), Self.minimumWidth), room)
        var changed = self
        changed.content = .text(box)
        return changed.resized(to: CGSize(width: width, height: box.height(width: width)))
    }
}

/// Formulas as they will look over their LaTeX to put right, one to a line.
struct FormulaEditor: View {
    @Binding var text: String
    @FocusState private var editing: Bool

    nonisolated static func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map(SolveAnswer.clean).filter { !$0.isEmpty }
    }

    nonisolated static func canSet(_ line: String) -> Bool {
        MathFormula(line, size: 20, display: true, textFont: UIFont.systemFont(ofSize: 20)) != nil
    }

    /// Whether there is something to put on the page, and all of it can be set.
    nonisolated static func isReady(_ text: String) -> Bool {
        let lines = Self.lines(text)
        return !lines.isEmpty && lines.allSatisfy(canSet)
    }

    var body: some View {
        let lines = Self.lines(text)
        VStack(alignment: .leading, spacing: Space.x3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { SolveFormula(latex: $0.element, size: 24) }
            Text("LaTeX, one formula to a line:").font(.footnote).foregroundStyle(Color.textSecondary)
            TextEditor(text: $text)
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
                .accessibilityLabel(Text("Formula in LaTeX"))
                .accessibilityIdentifier("formula.latex")
            if !lines.allSatisfy(Self.canSet) {
                Text("A line shown as typed uses something the page can't set.").font(.footnote).foregroundStyle(Color.tomato)
            }
        }
        .padding(Space.x4)
    }
}

/// What a sheet that needs OpenAI shows until there is a key.
struct SolveKeyNeeded: View {
    let why: LocalizedStringKey
    let saved: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.x4) {
                Text("Add your OpenAI key").displayFont(22, relativeTo: .title2).foregroundStyle(Color.ink)
                Text(why).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                SolveKeyField(saved: saved)
            }
            .padding(Space.x5)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// Reads circled ink as formulas, lets the reading be put right, and sets them on the page in the ink's place.
struct InkFormulaSheet: View {
    let ink: [PKDrawing]
    let canReplace: Bool
    /// False when the ink isn't there any more.
    let replace: ([String]) -> Bool
    @State private var text = ""
    @State private var phase = Phase.reading
    @State private var attempt = 0
    @State private var copied = false
    @State private var inkGone = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Phase: Equatable { case needsKey, reading, ready, nothing, failed(SolveError) }

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .needsKey:
                    SolveKeyNeeded(why: "Reading maths uses your own OpenAI account, and each reading costs a little. The ink you circled is sent to OpenAI.") { attempt += 1 }
                case .reading:
                    ProgressView { Text("Reading your handwriting…").foregroundStyle(Color.ink) }
                case .ready: ready
                case .nothing:
                    problem("No Maths Found", Text("Nothing in the ink you circled could be read as maths. Circle whole formulas and try again."))
                case .failed(let failure):
                    problem("Couldn't Read the Ink", Text(failure.message), offersKey: failure == .wrongKey)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surface)
            .navigationTitle("Turn into Formula")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
        .interactiveDismissDisabled(phase == .ready)
        .task(id: attempt) { await read() }
        .notice("Couldn't Replace the Ink", message: Binding(get: { inkGone ? String(localized: "The ink has changed since you circled it. You can still copy the formula.") : nil },
                                                           set: { if $0 == nil { inkGone = false } }))
    }

    private var ready: some View {
        VStack(spacing: 0) {
            ScrollView { FormulaEditor(text: $text) }
            (dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Space.x3)) : AnyLayout(HStackLayout(spacing: Space.x3))) {
                Button {
                    UIPasteboard.general.string = text
                    copied = true
                    AccessibilityNotification.Announcement(String(localized: "Copied")).post()
                } label: {
                    Label(copied ? "Copied" : "Copy LaTeX", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.owlLuna)
                .accessibilityIdentifier("formula.copy")
                if canReplace {
                    Button { if replace(FormulaEditor.lines(text)) { dismiss() } else { inkGone = true } } label: { Label("Replace Ink", systemImage: "function") }
                        .buttonStyle(.owlLuna(.primary))
                        .disabled(!FormulaEditor.isReady(text))
                        .accessibilityIdentifier("formula.replace")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(Space.x4)
        }
        .onChange(of: text) { copied = false }
    }

    private func problem(_ title: LocalizedStringKey, _ message: Text, offersKey: Bool = false) -> some View {
        ScrollView {
            VStack(spacing: Space.x4) {
                EmptyPlate(title, systemImage: "function", message: message)
                if offersKey { SolveKeyField { attempt += 1 } }
                Button("Try Again") { attempt += 1 }
                    .buttonStyle(.owlLuna(.primary))
                    .accessibilityIdentifier("formula.again")
            }
            .padding(Space.x4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func read() async {
        guard let key = SolveKey.shared.value else { return phase = .needsKey }
        phase = .reading
        do {
            let pictures = await SolveInk.pictures(of: ink)
            let lines = try await SolveClient(key: key).transcribe(pictures).flatMap { lines -> [String] in
                // The formulas take the place of all that was circled, so a drawing among it would be lost.
                guard let lines else { throw SolveError.drawing }
                return lines
            }
            text = lines.joined(separator: "\n")
            phase = lines.isEmpty ? .nothing : .ready
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            phase = .failed(error as? SolveError ?? .badReply)
        }
    }
}

/// A box of formulas on the page, to be put right with the result in sight.
struct FormulaEditSheet: View {
    let save: ([String]) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(lines: [String], save: @escaping ([String]) -> Void) {
        self.save = save
        _text = State(initialValue: lines.joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView { FormulaEditor(text: $text) }
                Button("Save") {
                    save(FormulaEditor.lines(text))
                    dismiss()
                }
                .buttonStyle(.owlLuna(.primary))
                .disabled(FormulaEditor.lines(text).isEmpty)
                .accessibilityIdentifier("formula.save")
                .padding(Space.x4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surface)
            .navigationTitle("Edit Formula")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.surface)
    }
}
