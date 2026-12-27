import SwiftUI

/// Builds a circuit or changes one. Nothing on the page changes until it is saved, so a whole visit here is one undo step.
struct CircuitSheet: View {
    let isNew: Bool
    /// Puts the circuit on the page. False when what it belongs to is gone.
    let save: (Circuit) -> Bool
    @State private var model: CircuitModel
    @State private var pageGone = false
    @State private var size = CGSize(width: 700, height: 700)
    @State private var controls: CGFloat = 220
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    init(_ circuit: Circuit? = nil, save: @escaping (Circuit) -> Bool) {
        isNew = circuit == nil
        self.save = save
        _model = State(initialValue: CircuitModel(circuit))
    }

    var body: some View {
        NavigationStack {
            // Beside the grid where there is little height, as on an iPhone on its side.
            let isBeside = size.height < 440 && size.width >= 560
            let layout = isBeside ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                CircuitPad(model: model, onDark: colorScheme == .dark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .plate(in: RoundedRectangle.plate, fill: .board)
                    .padding(Space.x4)
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: model.circuit.spoken))
                    .accessibilityIdentifier("circuit.pad")
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 0) {
                            CircuitTools(model: model).padding(.horizontal, Space.x4)
                            CircuitParts(model: model) { model.add($0) }
                        }
                        .padding(.top, isBeside ? Space.x4 : 0)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controls = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: isBeside ? nil : min(controls, max(size.height * 0.4, 112)))
                    Button { keep() } label: { Label(isNew ? "Add to Page" : "Done", systemImage: isNew ? "plus" : "checkmark") }
                        .buttonStyle(.owlLuna(.primary))
                        .disabled(!model.canSave)
                        .padding(Space.x4)
                        .accessibilityIdentifier("circuit.save")
                }
                .frame(width: isBeside ? min(size.width / 2, 340) : nil)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .background(Color.surface)
            .navigationTitle(isNew ? "New Circuit" : "Edit Circuit")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.large])
        .presentationBackground(Color.surface)
        .interactiveDismissDisabled(model.isChanged)
        .notice("Couldn't Save the Circuit", message: Binding(get: { pageGone ? String(localized: "The page it belongs to can't be changed any more, or the circuit was removed from it.") : nil },
                                                              set: { if $0 == nil { pageGone = false } }))
        .notice("No Room Left", message: Binding(get: { model.isFull ? String(localized: "There is no room for more. Move or delete something first.") : nil },
                                                 set: { if $0 == nil { model.isFull = false } }))
    }

    private func keep() {
        if save(model.circuit) { dismiss() } else { pageGone = true }
    }
}

/// What can be done with the part or wire that is picked, or how to begin.
private struct CircuitTools: View {
    let model: CircuitModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack(spacing: Space.x2) {
                Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(!model.canUndo)
                    .accessibilityIdentifier("circuit.undo")
                Button { model.turn() } label: { Label("Turn", systemImage: "rotate.right") }
                    .disabled(model.pickedPart == nil)
                    .accessibilityIdentifier("circuit.turn")
                Button { model.remove() } label: { Label("Delete", systemImage: "trash") }
                    .disabled(model.pick == nil)
                    .accessibilityIdentifier("circuit.delete")
                // For anyone who doesn't drag.
                OwlLunaMenu {
                    Button { model.nudge(0, -1) } label: { Label("Move Up", systemImage: "arrow.up") }
                    Button { model.nudge(0, 1) } label: { Label("Move Down", systemImage: "arrow.down") }
                    Button { model.nudge(-1, 0) } label: { Label("Move Left", systemImage: "arrow.left") }
                    Button { model.nudge(1, 0) } label: { Label("Move Right", systemImage: "arrow.right") }
                } label: { Label("Move", systemImage: "arrow.up.and.down.and.arrow.left.and.right") }
                    .disabled(model.pickedPart == nil)
                Spacer(minLength: 0)
                OwlLunaMenu(Text("Resistors")) {
                    OwlLunaPicker(selection: Binding(get: { model.hasZigzags }, set: { model.hasZigzags = $0 })) {
                        Text("Boxes").tag(false)
                        Text("Zigzags").tag(true)
                    }
                } label: { Label("Resistors", systemImage: "slider.horizontal.3") }
                    .accessibilityIdentifier("circuit.resistors")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plateIcon)
            if let part = model.pickedPart {
                HStack(spacing: Space.x3) {
                    Text(verbatim: part.kind.title).font(.headline).foregroundStyle(Color.ink)
                    TextField("Label", text: Binding(get: { model.pickedPart?.label ?? "" }, set: { model.label($0) }),
                              prompt: Text(verbatim: "R_1 = 10 Ω").foregroundStyle(Color.textSecondary))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .focused($focused)
                        .owlLunaField(focused: focused) { focused = true }
                        .accessibilityIdentifier("circuit.label")
                }
            } else {
                Text("Tap a part below to add it. Drag from an end to draw a wire, drag a part to move it, and use two fingers to move the grid.")
                    .font(.footnote).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: model.pick) { focused = false }
    }
}

/// The parts there are, each as it is drawn.
private struct CircuitParts: View {
    let model: CircuitModel
    let add: (Circuit.Kind) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let onDark = colorScheme == .dark, zigzags = model.hasZigzags
        ScrollView(.horizontal) {
            HStack(spacing: Space.x2) {
                ForEach(Circuit.Kind.allCases) { kind in
                    Button { add(kind) } label: {
                        VStack(spacing: Space.x1) {
                            Canvas { context, size in
                                context.withCGContext { CircuitArt.drawSample(kind, zigzags: zigzags, in: $0, size: size, onDark: onDark) }
                            }
                            .frame(width: 64, height: 40)
                            Text(verbatim: kind.title).font(.caption).foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .padding(Space.x2)
                        .frame(width: 96)
                        .plate(in: RoundedRectangle.plate, fill: .board)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel(Text(verbatim: kind.title))
                    .accessibilityHint(Text("Adds it to the circuit."))
                    .accessibilityIdentifier("circuit.part.\(kind.rawValue)")
                }
            }
            .padding(.horizontal, Space.x4)
            .padding(.vertical, Space.x3)
        }
        .scrollIndicators(.hidden)
        .fixedSize(horizontal: false, vertical: true)
    }
}
