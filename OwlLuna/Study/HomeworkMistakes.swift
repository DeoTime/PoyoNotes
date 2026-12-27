import SwiftUI

extension HomeworkMistake.Kind {
    var name: String {
        switch self {
        case .concept: String(localized: "Didn't understand the idea")
        case .method: String(localized: "Wrong method")
        case .calculation: String(localized: "Calculation")
        case .careless: String(localized: "Careless slip")
        case .misread: String(localized: "Misread the question")
        case .units: String(localized: "Units or notation")
        case .fact: String(localized: "Wrong fact")
        case .language: String(localized: "Spelling or grammar")
        case .unfinished: String(localized: "Left out")
        case .other: String(localized: "Something else")
        }
    }

    /// What to do about it, for the course's analysis.
    var advice: String {
        switch self {
        case .concept: String(localized: "Go back to the lesson or your notes before you do more questions on it.")
        case .method: String(localized: "Before you start, say which method fits the question and why.")
        case .calculation: String(localized: "Write out every step, and put your answer back into the question.")
        case .careless: String(localized: "Leave a minute to read each line again, signs first.")
        case .misread: String(localized: "Underline what the question asks for, and check it again at the end.")
        case .units: String(localized: "Write the unit on every line, not only on the last one.")
        case .fact: String(localized: "Make flashcards of these and go over them.")
        case .language: String(localized: "Read your answer once for its spelling and grammar alone.")
        case .unfinished: String(localized: "Tick off each part of the question as you answer it.")
        case .other: String(localized: "Look through these for what they have in common.")
        }
    }

    /// The nearest of the reasons the book of wrong questions has.
    var reason: WrongQuestion.Reason {
        switch self {
        case .concept, .fact, .other: .concept
        case .method: .method
        case .calculation, .careless, .units, .language: .careless
        case .misread: .misread
        case .unfinished: .unfinished
        }
    }
}

extension HomeworkMistake {
    /// The answer put right as the text of a card, its LaTeX between dollar signs.
    var answer: String { [words, fixed.isEmpty ? "" : "$$\(fixed) $$"].filter { !$0.isEmpty }.joined(separator: "\n") }
}

/// One mistake: where it is, what kind it is, what went wrong, and what can be done with it.
struct HomeworkMistakeRow: View {
    let mistake: HomeworkMistake
    /// The homework it is in, where a list holds several.
    var place: String?
    /// Nil when its page is gone.
    let open: (() -> Void)?
    let change: ((inout HomeworkMistake) -> Void) -> Void
    /// Puts it in the book of wrong questions. Nil where that can't be done.
    var keep: (() -> Void)?
    var isKept = false

    private var isDismissed: Bool { mistake.isDismissed == true }

    private var heading: String {
        let question = mistake.question.isEmpty ? nil : String(localized: "Question \(mistake.question)")
        return [question, mistake.topic.isEmpty ? nil : mistake.topic].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            if !heading.isEmpty { Text(verbatim: heading).font(.headline).foregroundStyle(isDismissed ? Color.textSecondary : Color.ink).strikethrough(isDismissed) }
            if let place { Text(verbatim: place).font(.footnote).foregroundStyle(Color.textSecondary) }
            if isDismissed {
                Text("Not counted as a mistake").font(.footnote).foregroundStyle(Color.textSecondary)
            } else {
                Text(verbatim: mistake.why).foregroundStyle(Color.ink)
                if !mistake.words.isEmpty || !mistake.fixed.isEmpty { putRight }
            }
            buttons
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.x3)
        .plate(in: RoundedRectangle.plate, fill: .board)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mistake.row")
    }

    /// Folded away, so that it can be tried again first.
    private var putRight: some View {
        DisclosureGroup("Show the Right Answer") {
            VStack(alignment: .leading, spacing: Space.x2) {
                if !mistake.words.isEmpty { Text(verbatim: mistake.words).foregroundStyle(Color.ink) }
                SolveFormula(latex: mistake.fixed, size: 20)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Space.x2)
        }
        .tint(Color.accentColor)
    }

    private var buttons: some View {
        FlowLayout(spacing: Space.x2) {
            if !isDismissed { kindMenu }
            if let open { Button("Open Its Page", action: open) }
            if !isDismissed, let keep {
                Button { keep() } label: {
                    if isKept { Label("In Wrong Questions", systemImage: "checkmark") } else { Text("Add to Wrong Questions") }
                }
                .disabled(isKept)
            }
            Button(isDismissed ? "Count It Again" : "Not a Mistake") { change { $0.isDismissed = isDismissed ? nil : true } }
        }
        .buttonStyle(.owlLuna(.secondary, compact: true))
    }

    private var kindMenu: some View {
        let kind = Binding(get: { mistake.known }, set: { new in change { $0.kind = new.rawValue } })
        return OwlLunaMenu(Text("Kind of Mistake")) {
            OwlLunaPicker(selection: kind) {
                ForEach(HomeworkMistake.Kind.allCases) { Text($0.name).tag($0) }
            }
        } label: {
            HStack(spacing: Space.x1) {
                Text(mistake.known.name)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).accessibilityHidden(true)
            }
        }
        .accessibilityLabel(Text("Kind of mistake: \(mistake.known.name)"))
    }
}
