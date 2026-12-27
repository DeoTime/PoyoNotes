import SwiftUI

/// Makes a graph or changes one. Nothing on the page changes until it is saved, so a whole visit here is one undo step.
struct GraphSheet: View {
    let isNew: Bool
    let canSave: Bool
    /// Puts the graph on the page. False when what it belongs to is gone.
    let save: (Graph) -> Bool
    @State private var model: GraphModel
    @State private var pageGone = false
    @Environment(\.dismiss) private var dismiss

    init(_ graph: Graph? = nil, latex: String = "", ratio: Double = 4.0 / 3, canSave: Bool = true, save: @escaping (Graph) -> Bool) {
        isNew = graph == nil
        self.canSave = canSave
        self.save = save
        _model = State(initialValue: GraphModel(graph, latex: latex, ratio: ratio))
    }

    var body: some View {
        NavigationStack {
            GraphEditor(model: model, isNew: isNew, save: canSave ? { keep() } : nil)
                .navigationTitle(isNew ? "New Graph" : "Edit Graph")
                .barGround(.surface)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.large])
        .presentationBackground(Color.surface)
        .interactiveDismissDisabled(model.isChanged)
        .graphNotice($pageGone)
    }

    private func keep() {
        if save(model.graph) { dismiss() } else { pageGone = true }
    }
}

extension View {
    /// Said when a graph can't be saved because its page or the graph itself went away.
    func graphNotice(_ isShown: Binding<Bool>) -> some View {
        notice("Couldn't Save the Graph", message: Binding(get: { isShown.wrappedValue ? String(localized: "The page it belongs to can't be changed any more, or the graph was removed from it.") : nil },
                                                           set: { if $0 == nil { isShown.wrappedValue = false } }))
    }
}

/// The graph above what it is made of. The graph stays put while the rest scrolls, so that dragging it can't scroll the page.
struct GraphEditor: View {
    let model: GraphModel
    let isNew: Bool
    /// Nil where the page can't be changed.
    let save: (@MainActor () -> Void)?
    @State private var height: CGFloat = 700
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            pad
            GraphLooks(model: model).padding(.horizontal, Space.x4).padding(.bottom, Space.x2)
            Divider().overlay(Color.hairline)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x5) {
                    GraphRows(model: model)
                    GraphSliders(model: model)
                    GraphPointsToggle(model: model)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.x4)
            }
            if let save {
                Button(action: save) { Label(isNew ? "Add to Page" : "Done", systemImage: isNew ? "plus" : "checkmark") }
                    .buttonStyle(.owlLuna(.primary))
                    .disabled(!model.canSave)
                    .padding(Space.x4)
                    .accessibilityIdentifier("graph.save")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.surface)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }

    private var pad: some View {
        let graph = model.graph
        return GraphPad(graph: graph, onDark: colorScheme == .dark) { model.show($0) }
            .aspectRatio(CGFloat(model.ratio), contentMode: .fit)
            .frame(maxWidth: .infinity)
            .frame(maxHeight: min(340, max(height * 0.45, 120)))
            .padding(Space.x4)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: graph.spoken))
            .accessibilityValue(Text(verbatim: graph.spokenPoints))
            .accessibilityIdentifier("graph.pad")
    }
}

/// What dragging and pinching do, for anyone who does neither.
private struct GraphLooks: View {
    let model: GraphModel

    var body: some View {
        HStack(spacing: Space.x2) {
            Button("Fit") { model.fit() }
                .buttonStyle(.owlLuna(.secondary, compact: true))
                .disabled(model.graph.functions.isEmpty)
                .accessibilityIdentifier("graph.fit")
            Button("Reset View") { model.reset() }
                .buttonStyle(.owlLuna(.secondary, compact: true))
                .accessibilityIdentifier("graph.reset")
            Spacer(minLength: 0)
            Button { model.show(model.window.zoomed(by: 0.5)) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass").labelStyle(.iconOnly) }
                .buttonStyle(.plateIcon)
                .accessibilityIdentifier("graph.zoom.out")
            Button { model.show(model.window.zoomed(by: 2)) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass").labelStyle(.iconOnly) }
                .buttonStyle(.plateIcon)
                .accessibilityIdentifier("graph.zoom.in")
        }
    }
}

/// What is typed for each function, set as it will look, and why it can't be drawn if it can't.
struct GraphRows: View {
    let model: GraphModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            ForEach(model.rows) { row in
                GraphRow(model: model, row: row)
            }
            Button { model.add() } label: { Label("Add Function", systemImage: "plus") }
                .buttonStyle(.owlLuna(.secondary, compact: true))
                .disabled(!model.canAdd)
                .accessibilityIdentifier("graph.add")
            if model.hasTooManyLetters {
                Text("That needs more sliders than a graph has room for. Use fewer letters.").font(.footnote).foregroundStyle(Color.tomato)
            }
        }
    }
}

private struct GraphRow: View {
    let model: GraphModel
    let row: GraphModel.Row
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack(spacing: Space.x2) {
                GraphTintMenu(tint: Binding(get: { row.tint }, set: { model.paint($0, row.id) }))
                field
                Button { model.remove(row.id) } label: { Label("Remove Function", systemImage: "trash").labelStyle(.iconOnly) }
                    .buttonStyle(.plateIcon)
                    .disabled(model.rows.count == 1 && row.isBlank)
                    .accessibilityIdentifier("graph.remove")
            }
            if let reason = row.reason {
                Text(verbatim: reason).font(.footnote).foregroundStyle(Color.tomato).fixedSize(horizontal: false, vertical: true)
            } else if let function = row.function {
                SolveFormula(latex: function.latex, size: 18)
                if function.isDifference {
                    Text("This is drawn as its left side minus its right side, so it is zero where the two are equal.")
                        .font(.footnote).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: row.text) { await model.read(row.id) }
    }

    private var field: some View {
        TextField("Function", text: Binding(get: { row.text }, set: { model.write($0, in: row.id) }),
                  prompt: Text(verbatim: "y = ax^2 + bx + c").foregroundStyle(Color.textSecondary))
            .font(.body.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.asciiCapable)
            .submitLabel(.done)
            .focused($focused)
            .owlLunaField(focused: focused) { focused = true }
            .accessibilityIdentifier("graph.function")
    }
}

private struct GraphTintMenu: View {
    @Binding var tint: TextBox.Tint

    var body: some View {
        OwlLunaMenu {
            OwlLunaPicker(selection: $tint) {
                ForEach(TextBox.Tint.allCases) { tint in
                    Label { Text(tint.displayName) } icon: { GraphSwatch(tint: tint) }.tag(tint)
                }
            }
        } label: {
            Label { Text("Curve Colour") } icon: { GraphSwatch(tint: tint) }.labelStyle(.iconOnly)
        }
        .buttonStyle(.plateIcon)
        .accessibilityLabel(Text("Curve Colour"))
        .accessibilityValue(Text(tint.displayName))
        .accessibilityIdentifier("graph.tint")
    }
}

private struct GraphSwatch: View {
    let tint: TextBox.Tint
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle.thumb
            .fill(Color(uiColor: tint.color(onDark: colorScheme == .dark)))
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }
}

private struct GraphSliders: View {
    let model: GraphModel

    var body: some View {
        if !model.sliders.isEmpty {
            VStack(alignment: .leading, spacing: Space.x3) {
                Text("Sliders").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                ForEach(model.sliders, id: \.name) { letter in
                    GraphSlider(model: model, letter: letter)
                }
            }
        }
    }
}

/// A letter's slider, and a field to type its value in, which may be past the ends.
private struct GraphSlider: View {
    let model: GraphModel
    let letter: Graph.Letter
    @State private var typed = ""
    @FocusState private var focused: Bool

    private var spoken: String { MathFormula.spoken(letter.name) ?? letter.name }

    var body: some View {
        HStack(spacing: Space.x3) {
            SolveFormula(latex: letter.name, size: 20)
                .frame(width: 36)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { letter.value }, set: { model.slide(letter.name, to: $0) }), in: letter.low...letter.high) {
                Text(verbatim: spoken)
            }
            .tint(Color.accentColor)
            .accessibilityValue(Text(verbatim: GraphNumber.text(letter.value)))
            .accessibilityIdentifier("graph.slider.\(letter.name)")
            TextField("Value", text: $typed)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .keyboardType(.numbersAndPunctuation)
                .submitLabel(.done)
                .focused($focused)
                .owlLunaField(focused: focused) { focused = true }
                .frame(width: 104)
                .accessibilityLabel(Text("Value of \(spoken)"))
                .accessibilityIdentifier("graph.value.\(letter.name)")
        }
        .onAppear { typed = GraphNumber.text(letter.value) }
        .onChange(of: letter.value) { if !focused { typed = GraphNumber.text(letter.value) } }
        // The graph follows as it is typed. What isn't a number goes back to the last that was.
        .onChange(of: typed) { if focused, let value = GraphNumber.read(typed) { model.set(letter.name, to: value) } }
        .onChange(of: focused) { if !focused { typed = GraphNumber.text(letter.value) } }
    }
}

private struct GraphPointsToggle: View {
    let model: GraphModel

    var body: some View {
        Toggle(isOn: Binding(get: { model.showsPoints }, set: { model.showsPoints = $0 })) {
            VStack(alignment: .leading, spacing: Space.x1) {
                Text("Show Points").foregroundStyle(Color.ink)
                Text(model.isCrowded ? "There are too many to mark here. Zoom in to see them." : "Zeros, turning points and where it crosses the vertical axis. They are measured from the curve, not proved.")
                    .font(.footnote).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.owlLuna)
        .accessibilityIdentifier("graph.points")
    }
}
