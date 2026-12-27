import SwiftUI

/// Finds the missing parts of a triangle, or adds vectors up. What it finds goes on the page as a drawing with its working.
struct TriangleSheet: View {
    enum Kind: String, CaseIterable { case triangle, vectors }

    let session: EditorSession
    @State private var kind = Kind.triangle
    @State private var isRadians = false
    @State private var parts: [String: String] = [:]
    @State private var triangle = TriangleReading()
    /// Which of two triangles that fit is shown.
    @State private var choice = 0
    @State private var entries = [VectorEntry(), VectorEntry()]
    @State private var vectors = VectorReading()
    @State private var isAdding = false
    @State private var pageGone = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    /// The most the maths takes.
    private static let mostVectors = 6

    private var found: Triangle? { triangle.triangles.indices.contains(choice) ? triangle.triangles[choice] : triangle.triangles.first }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.x4) {
                        choices
                        figure
                        if kind == .triangle { triangleParts } else { vectorParts }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.x4)
                }
                if !session.document.isReadOnly {
                    Button(action: add) { Label("Add to Page", systemImage: "plus") }
                        .buttonStyle(.owlLuna(.primary))
                        .disabled(!isSolved || isAdding)
                        .padding(Space.x4)
                        .accessibilityIdentifier("triangle.add")
                }
            }
            .background(Color.surface)
            .navigationTitle(kind == .triangle ? "Triangle" : "Vectors")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.large])
        .presentationBackground(Color.surface)
        .task(id: TriangleInput(parts: parts, isRadians: isRadians)) {
            let reading = await SolveChecker.shared.triangle(parts, radians: isRadians)
            guard !Task.isCancelled else { return }
            if reading.triangles.count != triangle.triangles.count { choice = 0 }
            triangle = reading
        }
        .task(id: VectorInput(entries: entries, isRadians: isRadians)) {
            let reading = await SolveChecker.shared.vectors(entries, radians: isRadians)
            if !Task.isCancelled { vectors = reading }
        }
        .pageGoneNotice($pageGone)
    }

    private struct TriangleInput: Hashable {
        var parts: [String: String]
        var isRadians: Bool
    }

    private struct VectorInput: Hashable {
        var entries: [VectorEntry]
        var isRadians: Bool
    }

    private var isSolved: Bool { kind == .triangle ? triangle.status == .solved : vectors.status == .solved }

    private var choices: some View {
        VStack(spacing: Space.x3) {
            OwlLunaSegmentedPicker("What to work out", selection: $kind, options: Kind.allCases, identifier: { "triangle.\($0.rawValue)" }) { kind in
                switch kind {
                case .triangle: Text("Triangle")
                case .vectors: Text("Vectors")
                }
            }
            OwlLunaSegmentedPicker("Angles", selection: $isRadians, options: [false, true], identifier: { $0 ? "triangle.radians" : "triangle.degrees" }) { isRadians in
                if isRadians { Text("Radians") } else { Text("Degrees") }
            }
        }
    }

    private var figure: some View {
        let onDark = colorScheme == .dark, found = found, vectors = vectors, isRadians = isRadians, isTriangle = kind == .triangle
        return Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.withCGContext { ctx in
                if isTriangle {
                    TriangleArt.draw(found, radians: isRadians, in: ctx, rect: rect, onDark: onDark)
                } else {
                    TriangleArt.draw(vectors, in: ctx, rect: rect, onDark: onDark)
                }
            }
        }
        .frame(height: 220)
        .frame(maxWidth: 480)
        .plate(in: RoundedRectangle.plate, fill: .board)
        .frame(maxWidth: .infinity)
        // The numbers in it are read from the rows below.
        .accessibilityHidden(true)
    }

    // MARK: Triangle

    private var triangleParts: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Grid(horizontalSpacing: Space.x4, verticalSpacing: Space.x2) {
                GridRow {
                    Text("Sides").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Angles").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote).foregroundStyle(Color.textSecondary)
                ForEach(["a", "b", "c"], id: \.self) { side in
                    GridRow {
                        field(side, name: "Side \(side)")
                        field(side.uppercased(), name: "Angle \(side.uppercased())")
                    }
                }
            }
            if triangle.status == .solved { triangleResult } else { hint(triangle.reason, isWrong: triangle.status != .more) }
        }
    }

    private func field(_ part: String, name: LocalizedStringKey) -> some View {
        HStack(spacing: Space.x2) {
            Text(verbatim: part).font(.body.italic()).foregroundStyle(Color.ink).frame(width: 20).accessibilityHidden(true)
            ScienceField(name: name, prompt: "?", text: Binding(get: { parts[part] ?? "" }, set: { parts[part] = $0 }), isWrong: triangle.field == part,
                         identifier: "triangle.part.\(part)", keyboard: .numbersAndPunctuation)
        }
    }

    @ViewBuilder
    private var triangleResult: some View {
        if triangle.triangles.count > 1 {
            OwlLunaSegmentedPicker("Which triangle", selection: $choice, options: Array(triangle.triangles.indices), identifier: { "triangle.choice.\($0)" }) { index in
                Text("Triangle \(index + 1)")
            }
            Text("Two triangles have these parts.").font(.footnote).foregroundStyle(Color.textSecondary)
        }
        if let found {
            let unit = isRadians ? "" : "°"
            ScienceValues(values: [("a", TriangleArt.short(found.a)), ("b", TriangleArt.short(found.b)), ("c", TriangleArt.short(found.c)),
                                   ("A", TriangleArt.short(found.angleA) + unit), ("B", TriangleArt.short(found.angleB) + unit),
                                   ("C", TriangleArt.short(found.angleC) + unit),
                                   (String(localized: "Area"), TriangleArt.short(found.area)), (String(localized: "Perimeter"), TriangleArt.short(found.perimeter))])
        }
        ScienceWorking(steps: triangleSteps)
    }

    /// The working is for the first triangle.
    private var triangleSteps: [String] { choice == 0 ? triangle.steps : [] }

    // MARK: Vectors

    private var vectorParts: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            ForEach(entries.indices, id: \.self) { index in
                VectorRow(index: index, isRadians: isRadians, entry: Binding(get: { entries.indices.contains(index) ? entries[index] : VectorEntry() },
                                                       set: { if entries.indices.contains(index) { entries[index] = $0 } }),
                          isWrong: vectors.at == index && vectors.status == .unread, remove: entries.count > 1 ? { entries.remove(at: index) } : nil)
            }
            Button { entries.append(VectorEntry(isPolar: entries.last?.isPolar ?? false)) } label: { Label("Add Vector", systemImage: "plus") }
                .buttonStyle(.owlLuna(.secondary, compact: true))
                .disabled(entries.count >= Self.mostVectors)
                .accessibilityIdentifier("triangle.vector.add")
            if vectors.status == .solved { ScienceWorking(steps: vectors.steps) } else { hint(vectors.reason, isWrong: vectors.status == .unread) }
        }
    }

    @ViewBuilder
    private func hint(_ reason: String, isWrong: Bool) -> some View {
        if !reason.isEmpty {
            Text(verbatim: reason).font(.footnote).foregroundStyle(isWrong ? Color.tomato : Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("triangle.hint")
        }
    }

    // MARK: Adding

    private func add() {
        let size = CGSize(width: 300, height: 200), found = found, vectors = vectors, isRadians = isRadians, isTriangle = kind == .triangle
        let picture = PagePicture(size: size) { ctx, rect in
            if isTriangle { TriangleArt.draw(found, radians: isRadians, in: ctx, rect: rect) } else { TriangleArt.draw(vectors, in: ctx, rect: rect) }
        }
        guard let picture else { return pageGone = true }
        isAdding = true
        Task {
            defer { isAdding = false }
            let action = isTriangle ? String(localized: "Add Triangle") : String(localized: "Add Vectors")
            guard await session.addWork(picture, lines: isTriangle ? triangleSteps : vectors.steps, actionName: action) else { return pageGone = true }
            AccessibilityNotification.Announcement(String(localized: "Added to the page")).post()
            dismiss()
        }
    }
}

private struct VectorRow: View {
    let index: Int
    let isRadians: Bool
    @Binding var entry: VectorEntry
    let isWrong: Bool
    let remove: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack(spacing: Space.x3) {
                Text("Vector \(TriangleArt.name(index))").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                OwlLunaMenu(Text("Given As")) {
                    OwlLunaPicker(selection: $entry.isPolar) {
                        Text("x and y").tag(false)
                        Text("Length and Angle").tag(true)
                    }
                } label: {
                    HStack(spacing: Space.x1) {
                        entry.isPolar ? Text("Length and Angle") : Text("x and y")
                        Image(systemName: "chevron.down").font(.caption).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.owlLuna(.secondary, compact: true))
                .fixedSize()
                if let remove {
                    Button(action: remove) { Label("Remove Vector", systemImage: "minus.circle") }.buttonStyle(.plateIcon)
                }
            }
            HStack(spacing: Space.x3) {
                ScienceField(name: entry.isPolar ? "Length" : "x part", prompt: entry.isPolar ? "10" : "x", text: $entry.first, isWrong: isWrong,
                             identifier: "triangle.vector.\(index).first", keyboard: .numbersAndPunctuation)
                ScienceField(name: entry.isPolar ? "Angle from the x axis" : "y part", prompt: entry.isPolar ? (isRadians ? "π/6" : "30°") : "y", text: $entry.second, isWrong: isWrong,
                             identifier: "triangle.vector.\(index).second", keyboard: .numbersAndPunctuation)
            }
        }
    }
}

/// Names beside their values.
private struct ScienceValues: View {
    let values: [(name: String, value: String)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: Space.x2) {
            ForEach(values, id: \.name) { row in
                HStack(spacing: Space.x2) {
                    Text(verbatim: row.name).foregroundStyle(Color.textSecondary)
                    Text(verbatim: row.value).fontWeight(.semibold).monospacedDigit().foregroundStyle(Color.ink).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(Space.x3)
        .plate(in: RoundedRectangle.plate, fill: .board)
        .accessibilityIdentifier("triangle.values")
    }
}

private struct ScienceWorking: View {
    let steps: [String]

    var body: some View {
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: Space.x3) {
                Text("Working").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                ForEach(Array(steps.enumerated()), id: \.offset) { SolveFormula(latex: $0.element, size: 19) }
            }
            .accessibilityIdentifier("triangle.working")
        }
    }
}
