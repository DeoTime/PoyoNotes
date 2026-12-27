import SwiftUI

/// A formula that is tapped together from elements.
enum ChemFormula {
    /// The formula with one more atom at its end: H and then H again is H2.
    static func adding(_ symbol: String, to formula: String) -> String {
        guard let last = formula.range(of: #"[A-Z][a-z]?[0-9]*$"#, options: .regularExpression) else { return formula + symbol }
        let name = formula[last].prefix { $0.isLetter }, count = formula[last].dropFirst(name.count)
        guard name == symbol, count.isEmpty || Int(count).map({ $0 < 9999 }) == true else { return formula + symbol }
        return "\(formula[..<last.lowerBound])\(symbol)\((Int(count) ?? 1) + 1)"
    }

    /// One atom fewer at the end, or whatever stands there.
    static func removingLast(from formula: String) -> String {
        guard let last = formula.range(of: #"[A-Z][a-z]?[0-9]*$"#, options: .regularExpression) else { return String(formula.dropLast()) }
        let name = formula[last].prefix { $0.isLetter }
        guard let count = Int(formula[last].dropFirst(name.count)), count > 1 else { return String(formula[..<last.lowerBound]) }
        return "\(formula[..<last.lowerBound])\(name)\(count > 2 ? String(count - 1) : "")"
    }
}

/// The periodic table. A tap shows an element and adds it to a formula, whose molar mass is worked out as it grows.
struct PeriodicTableSheet: View {
    let session: EditorSession
    @State private var elements: [ChemElement] = []
    @State private var shown: ChemElement?
    @State private var formula = ""
    @State private var reading = ChemReading()
    /// The formula `reading` came from.
    @State private var readFormula = ""
    @State private var pageGone = false
    @Environment(\.dismiss) private var dismiss

    /// Nil for several formulas joined by a plus, which have no one mass.
    private var substance: ChemReading.Substance? {
        reading.status == .formula && readFormula == formula && reading.substances.count == 1 ? reading.substances.first : nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.x4) {
                        builder
                        ScrollView(.horizontal) { ElementGrid(elements: elements, shown: shown, pick: pick).padding(.bottom, Space.x2) }
                            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        if let shown { ElementDetails(element: shown) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.x4)
                }
                if !session.document.isReadOnly {
                    Button(action: add) { Label("Add to Page", systemImage: "plus") }
                        .buttonStyle(.owlLuna(.primary))
                        .disabled(substance == nil)
                        .padding(Space.x4)
                        .accessibilityIdentifier("elements.add")
                }
            }
            .background(Color.surface)
            .navigationTitle("Periodic Table")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .presentationDetents([.large])
        .presentationBackground(Color.surface)
        .task { if elements.isEmpty { elements = await SolveChecker.shared.elements() } }
        .task(id: formula) {
            let source = formula, found = await SolveChecker.shared.chemistry(source)
            guard !Task.isCancelled else { return }
            reading = found
            readFormula = source
        }
        .pageGoneNotice($pageGone)
    }

    private var builder: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack(spacing: Space.x2) {
                ScienceField(name: "Formula", prompt: "C6H12O6", text: $formula, isWrong: isWrong, identifier: "elements.formula")
                Button { formula = ChemFormula.removingLast(from: formula) } label: { Label("Remove Last Atom", systemImage: "delete.left") }
                    .buttonStyle(.plateIcon)
                    .disabled(formula.isEmpty)
                    .accessibilityIdentifier("elements.back")
            }
            if let substance {
                HStack(spacing: Space.x4) {
                    SolveFormula(latex: reading.latex, size: 20).frame(maxWidth: 260)
                    if let mass = substance.massText {
                        Text(verbatim: mass).font(.headline).monospacedDigit().foregroundStyle(Color.ink).textSelection(.enabled)
                            .accessibilityIdentifier("elements.mass")
                    }
                }
                if let shares = substance.sharesText {
                    Text(verbatim: shares).font(.footnote).monospacedDigit().foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("elements.shares")
                }
            } else if isWrong {
                Text(verbatim: reading.reason.isEmpty ? String(localized: "Type one formula at a time.") : reading.reason)
                    .font(.footnote).foregroundStyle(Color.tomato).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Tap elements to build a formula, or type one. Its molar mass shows here.")
                    .font(.footnote).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var isWrong: Bool { !formula.isEmpty && readFormula == formula && substance == nil }

    private func pick(_ element: ChemElement) {
        shown = element
        formula = ChemFormula.adding(element.symbol, to: formula)
    }

    private func add() {
        guard let substance else { return }
        let lines = [reading.latex] + [substance.massLine].compactMap { $0 }
        Task {
            guard await session.addWork(lines: lines, actionName: String(localized: "Add Formula")) else { return pageGone = true }
            AccessibilityNotification.Announcement(String(localized: "Formula added to the page")).post()
            dismiss()
        }
    }
}

private struct ElementGrid: View {
    let elements: [ChemElement]
    let shown: ChemElement?
    let pick: (ChemElement) -> Void

    /// As small as a fingertip can be sure of.
    private static let side: CGFloat = 44

    var body: some View {
        let places = Dictionary(elements.map { (Place(column: $0.place.column, row: $0.place.row), $0) }, uniquingKeysWith: { first, _ in first })
        Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            ForEach(0..<10, id: \.self) { row in
                GridRow {
                    ForEach(0..<18, id: \.self) { column in
                        if let element = places[Place(column: column, row: row)] {
                            ElementCell(element: element, isShown: element == shown, side: Self.side) { pick(element) }
                        } else {
                            Color.clear.frame(width: Self.side, height: row == 7 ? Space.x3 : Self.side)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Periodic Table"))
    }

    private struct Place: Hashable {
        var column: Int
        var row: Int
    }
}

private struct ElementCell: View {
    let element: ChemElement
    let isShown: Bool
    let side: CGFloat
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 0) {
                Text(verbatim: String(element.number)).font(.system(size: 9)).foregroundStyle(Color.textSecondary)
                Text(verbatim: element.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink)
            }
            .frame(width: side, height: side)
            .background { RoundedRectangle.thumb.fill(element.kind.color.opacity(0.28)) }
            .overlay { RoundedRectangle.thumb.strokeBorder(isShown ? Color.accentColor : Color.hairline, lineWidth: isShown ? 2 : 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text(verbatim: "\(element.name), \(element.number)"))
        .accessibilityHint(Text("Adds it to the formula."))
        .accessibilityAddTraits(isShown ? .isSelected : [])
        .accessibilityIdentifier("elements.\(element.symbol)")
    }
}

private struct ElementDetails: View {
    let element: ChemElement

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                Text(verbatim: element.name).displayFont(22, relativeTo: .title2).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                Text(element.kind.title).font(.subheadline).foregroundStyle(Color.textSecondary)
            }
            Grid(alignment: .leading, horizontalSpacing: Space.x5, verticalSpacing: Space.x2) {
                row("Atomic number", String(element.number))
                row(element.isMassNumber ? "Mass number" : "Atomic weight", GraphNumber.text(element.weight))
                row("Period", String(element.period))
                if let group = element.group { row("Group", String(group)) }
                if let value = element.electronegativity { row("Electronegativity", GraphNumber.text(value)) }
                row("Electrons", element.shells)
            }
        }
        .padding(Space.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plate(in: RoundedRectangle.plate, fill: .board)
        .accessibilityIdentifier("elements.details")
    }

    private func row(_ name: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(Color.textSecondary)
            Text(verbatim: value).monospacedDigit().foregroundStyle(Color.ink).textSelection(.enabled)
        }
    }
}

extension ChemElement {
    /// Its electrons with how many are in each shell raised: [He] 2s² 2p².
    var shells: String {
        let raised: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹"]
        return configuration.split(separator: " ").map { word -> String in
            guard !word.hasPrefix("["), word.count > 2 else { return String(word) }
            return String(word.prefix(2)) + String(word.dropFirst(2).map { raised[$0] ?? $0 })
        }.joined(separator: " ")
    }
}

extension ChemElement.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .alkali: "Alkali metal"
        case .alkaline: "Alkaline earth metal"
        case .transition: "Transition metal"
        case .post: "Post-transition metal"
        case .metalloid: "Metalloid"
        case .nonmetal: "Nonmetal"
        case .halogen: "Halogen"
        case .noble: "Noble gas"
        case .lanthanide: "Lanthanide"
        case .actinide: "Actinide"
        case .unknown: "Too little is known to say"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .alkali: Color(hex: 0xD9503A)
        case .alkaline: Color(hex: 0xE08A2E)
        case .transition: Color(hex: 0xD9B13B)
        case .post: Color(hex: 0x7E9A5B)
        case .metalloid: Color(hex: 0x3F9C8B)
        case .nonmetal: Color(hex: 0x3B82C4)
        case .halogen: Color(hex: 0x5667C9)
        case .noble: Color(hex: 0x8A5BB5)
        case .lanthanide: Color(hex: 0xC26A97)
        case .actinide: Color(hex: 0xA0616A)
        case .unknown: Color(hex: 0x8C8C8C)
        }
    }
}
