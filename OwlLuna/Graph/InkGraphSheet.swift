import SwiftUI

/// Reads circled maths, lets the reading be put right, and graphs it on this device.
struct InkGraphSheet: View {
    let circled: CircledInk
    let page: CircledPage
    @State private var reader: SolveModel
    /// What was read, once it has been.
    @State private var model: GraphModel?
    @State private var isConfirmed = false
    @State private var pageGone = false
    @Environment(\.dismiss) private var dismiss

    init(circled: CircledInk, page: CircledPage) {
        self.circled = circled
        self.page = page
        _reader = State(initialValue: SolveModel(ink: circled.ink))
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.surface)
                .navigationTitle("Graph")
                .barGround(.surface)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.large])
        .presentationBackground(Color.surface)
        .interactiveDismissDisabled(model != nil)
        .onAppear { if reader.phase == .needsKey { reader.read() } }
        .onDisappear { reader.cancel() }
        .onChange(of: reader.phase) { _, phase in if phase == .confirming, model == nil { model = GraphModel(latex: reader.problem) } }
        // It may be added in Settings in another window.
        .onChange(of: SolveKey.shared.value) { _, key in if key != nil, reader.phase == .needsKey { reader.tryAgain() } }
        .graphNotice($pageGone)
    }

    @ViewBuilder
    private var content: some View {
        if let model {
            if isConfirmed {
                GraphEditor(model: model, isNew: true, save: page.canAdd ? { keep(model) } : nil)
            } else {
                confirming(model)
            }
        } else if reader.phase == .needsKey {
            keyNeeded
        } else if reader.phase == .failed {
            failed
        } else {
            ProgressView { Text("Reading your handwriting…").foregroundStyle(Color.ink) }
                .accessibilityIdentifier("graph.waiting")
        }
    }

    private func keep(_ model: GraphModel) {
        if page.addGraph(model.graph) { dismiss() } else { pageGone = true }
    }

    private var keyNeeded: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.x4) {
                Text("Add your OpenAI key").displayFont(22, relativeTo: .title2).foregroundStyle(Color.ink)
                Text("Reading handwriting uses your own OpenAI account, and each reading costs a little. When you tap Graph, the ink you circled is sent to OpenAI. The graph itself is made on this device.")
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                SolveKeyField { reader.tryAgain() }
            }
            .padding(Space.x5)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func confirming(_ model: GraphModel) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x3) {
                    Text("Is this what you wrote?").font(.headline).foregroundStyle(Color.ink)
                    Text("Fix anything that's wrong:").font(.footnote).foregroundStyle(Color.textSecondary)
                    GraphRows(model: model)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.x4)
            }
            Button { isConfirmed = true } label: { Label("Graph", systemImage: InkTool.graph.symbol) }
                .buttonStyle(.owlLuna(.primary))
                .disabled(!model.canSave)
                .padding(Space.x4)
                .accessibilityIdentifier("graph.confirm")
        }
    }

    private var failed: some View {
        ScrollView {
            VStack(spacing: Space.x4) {
                EmptyPlate("Couldn't Read It", systemImage: "exclamationmark.triangle", message: Text(reader.failure?.message ?? ""))
                if reader.failure == .wrongKey { SolveKeyField { reader.tryAgain() } }
                Button("Try Again") { reader.tryAgain() }
                    .buttonStyle(.owlLuna(.primary))
                    .accessibilityIdentifier("graph.again")
            }
            .padding(Space.x4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// Graphs a formula that was read for something else, over the sheet it is in. Once the graph is on the page both close.
struct GraphButton: View {
    let latex: String
    let page: CircledPage?
    let close: () -> Void
    @State private var isOpen = false
    @State private var isAdded = false

    var body: some View {
        if let page {
            Button { isOpen = true } label: { Label("Graph", systemImage: InkTool.graph.symbol) }
                .buttonStyle(.owlLuna)
                .disabled(SolveAnswer.clean(latex).isEmpty)
                .accessibilityIdentifier("solve.graph")
                .sheet(isPresented: $isOpen, onDismiss: { if isAdded { close() } }) {
                    AnyView(GraphSheet(latex: latex, canSave: page.canAdd) { graph in
                        isAdded = page.addGraph(graph)
                        return isAdded
                    })
                    .presentationCornerRadius(Radius.sheet)
                    .appModels()
                }
        }
    }
}

extension CircledPage {
    /// Puts a graph beside the ink it came from. False when the page is gone.
    @MainActor
    func addGraph(_ graph: Graph) -> Bool {
        let needed = GraphArt.size(on: size), corner = room(needed)
        let item = PageItem(content: .graph(graph), center: CGPoint(x: corner.x + needed.width / 2, y: corner.y + needed.height / 2), size: needed)
        guard add([item], String(localized: "Add Graph")) else { return false }
        AccessibilityNotification.Announcement(String(localized: "Graph added to the page")).post()
        return true
    }
}
