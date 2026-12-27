import SwiftUI
import PencilKit

extension WrongQuestion.Reason {
    var name: String {
        switch self {
        case .concept: String(localized: "Didn't know the idea")
        case .method: String(localized: "Wrong method")
        case .careless: String(localized: "Careless slip")
        case .misread: String(localized: "Misread it")
        case .unfinished: String(localized: "Didn't finish")
        }
    }
}

/// A wrong question being kept or changed.
struct WrongDraft: Identifiable {
    let id = UUID()
    let notebook: UUID
    /// The page it was circled on, and the part of it that was cut out.
    var pageID: UUID?
    var region: CGRect?
    /// The question as it was cut. Nil when a kept card is changed, which has its own.
    var clip: UIImage?
    var latex: String?
    var answer = ""
    /// A `WrongQuestion.Reason`, or one that only a newer build knows.
    var reason: String?
    /// Solve's answer failed its check, so it was left out.
    var leftOutAnswer = false
    /// The card being changed; nil for a new one.
    var card: Flashcard?

    init(notebook: UUID, pageID: UUID, region: CGRect, clip: UIImage) {
        self.notebook = notebook
        self.pageID = pageID
        self.region = region
        self.clip = clip
    }

    init(editing card: Flashcard, in notebook: UUID) {
        self.notebook = notebook
        self.card = card
        pageID = card.pageID
        region = card.wrong?.region
        latex = card.wrong?.latex
        reason = card.wrong?.reason
        answer = card.back.text
    }

    /// Fills in what Solve found. An answer that was found to be wrong is never kept, and one that wasn't checked says so.
    mutating func take(_ solved: SolvedProblem) {
        latex = solved.problem
        leftOutAnswer = solved.isDisproved
        guard !leftOutAnswer else { return }
        answer = solved.answer.formulas.map { "$$\($0) $$" }.joined(separator: "\n")
        if solved.check.status == .unchecked { answer += "\n" + solved.check.label }
    }
}

extension FlashcardLibrary {
    /// Keeps a draft as a card of its notebook. Only the clipping is needed: the answer and the reason can come later.
    @discardableResult
    func keepWrong(_ draft: WrongDraft, imageText: String? = nil) async throws -> Flashcard {
        guard canChange(draft.notebook) else { throw PackageError.readOnly }
        let answer = draft.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let wrong = WrongQuestion(reason: draft.reason, latex: draft.latex?.isEmpty == false ? draft.latex : nil, region: draft.region)
        if var card = draft.card {
            card.back.text = answer
            card.wrong = wrong
            update(card, in: draft.notebook)
            return card
        }
        guard let clip = draft.clip else { throw ImportError.unreadable }
        let name = try await saveClipping(clip, in: draft.notebook)
        var card = Flashcard(front: CardSide(image: name, imageText: imageText), back: CardSide(text: answer), pageID: draft.pageID)
        card.wrong = wrong
        guard add([card], to: draft.notebook) else { throw PackageError.readOnly }
        return card
    }
}

extension EditorSession {
    /// The part of the page that is circled, print and ink and all, ready to be kept as a wrong question.
    func wrongDraft() async -> WrongDraft? {
        let area = caughtArea, picked = canvas?.selectedInkByPage() ?? []
        guard let pageID = area?.pageID ?? picked.first?.pageID else { return nil }
        return await wrongDraft(on: pageID, area: area?.rect, ink: picked.first { $0.pageID == pageID }?.ink.bounds)
    }

    func wrongDraft(on pageID: UUID, area: CGRect?, ink: CGRect?) async -> WrongDraft? {
        guard let page = document.pages.first(where: { $0.id == pageID }),
              let region = CardClipping.region(circled: area, ink: ink, on: page) else { return nil }
        let clip = await questionImage(of: region, on: page)
        return WrongDraft(notebook: document.id, pageID: pageID, region: region, clip: clip)
    }

    /// What is circled on a page as a picture for Solve, since print has no ink to send. `changed` is the page as it should look instead.
    func circledPicture(_ area: CaughtArea, of changed: NotebookPage? = nil) async -> Data? {
        guard let page = changed ?? document.pages.first(where: { $0.id == area.pageID }),
              let region = CardClipping.region(circled: area.rect, ink: nil, on: page) else { return nil }
        let image = await questionImage(of: region, on: page)
        return await Task.detached(priority: .userInitiated) { image.pngData() }.value
    }

    private func questionImage(of region: CGRect, on page: NotebookPage) async -> UIImage {
        let ink = await document.ink(page.id), assets = document.package.assetsDirectory
        return await Task.detached(priority: .userInitiated) { CardClipping.question(on: page, ink: ink, assets: assets, region: region) }.value
    }
}

/// Keeping a wrong question: the question as it was cut from the page, why it was wrong, and the right answer.
struct WrongQuestionSheet: View {
    /// Called with the card once it is kept.
    var onSave: ((Flashcard) -> Void)?
    @Environment(FlashcardLibrary.self) private var library
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WrongDraft
    @State private var kept: UIImage?
    @State private var course: String?
    @State private var isSaving = false
    @State private var failure: String?
    @FocusState private var answering: Bool

    init(draft: WrongDraft, onSave: ((Flashcard) -> Void)? = nil) {
        self.onSave = onSave
        _draft = State(initialValue: draft)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x5) {
                    question
                    reasons
                    answer
                }
                .padding(Space.x4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.surface)
            .navigationTitle("Wrong Question")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                CancelToolbarItem { dismiss() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .buttonStyle(.owlLuna(.primary, inBar: true))
                        .disabled(isSaving)
                        .accessibilityIdentifier("wrong.save")
                }
                .boardBackground()
            }
        }
        .interactiveDismissDisabled(isSaving)
        .task {
            let tree = store.folderTree()
            course = tree.course(of: store.record(draft.notebook)?.folder?.id).map(tree.name(of:))
            if let card = draft.card { kept = await library.image(card.front.image, in: draft.notebook) }
        }
        .notice("The question couldn't be saved", message: $failure)
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            if let clip = draft.clip ?? kept {
                CardClippingView(image: clip, showsTape: false)
                    .frame(maxHeight: 260)
                    .accessibilityIdentifier("wrong.clip")
            }
            if let words = draft.card?.front.text, !words.isEmpty {
                Text(words).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
            }
            // The course is where the notebook is, so moving the notebook moves its questions with it.
            Label(course ?? String(localized: "No Course"), systemImage: "books.vertical")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.textSecondary)
                .accessibilityLabel(Text("Course: \(course ?? String(localized: "No Course"))"))
                .accessibilityIdentifier("wrong.course")
        }
    }

    private var reasons: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Text("Why was it wrong?").eyebrowStyle(Color.textSecondary).accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: Space.x2) {
                ForEach(WrongQuestion.Reason.allCases) { reason in
                    let isChosen = draft.reason == reason.rawValue
                    TagChipButton(name: reason.name, isChosen: isChosen) { draft.reason = isChosen ? nil : reason.rawValue }
                        .accessibilityIdentifier("wrong.reason.\(reason.rawValue)")
                }
            }
        }
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Text("Right answer").eyebrowStyle(Color.textSecondary).accessibilityAddTraits(.isHeader)
            TextField("Right answer", text: $draft.answer, prompt: Text("Add it now or later").foregroundStyle(Color.textSecondary), axis: .vertical)
                .lineLimit(1...6)
                .padding(.vertical, Space.x2)
                .focused($answering)
                .accessibilityIdentifier("wrong.answer")
                .owlLunaField(focused: answering) { answering = true }
            if draft.leftOutAnswer {
                Text("Solve's answer didn't check out, so it was left out.")
                    .font(.footnote)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if TextBox(string: draft.answer).hasFormulas {
                FormulaText(string: draft.answer)
                    .padding(Space.x4)
                    .frame(maxWidth: .infinity)
                    .background(Color.labelCream, in: RoundedRectangle.plate)
                    .accessibilityIdentifier("wrong.preview")
            } else {
                Text("Put maths between dollar signs, like $x^2$, to have it typeset.")
                    .font(.footnote)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        let draft = draft
        Task {
            defer { isSaving = false }
            do {
                var words: String?
                // Read for VoiceOver, as any clipping is.
                if draft.card == nil, let clip = draft.clip {
                    let read = PageWords.words(in: await NotebookFind.readInBackground(clip) ?? [], size: clip.size).map(\.text).joined(separator: " ")
                    words = read.isEmpty ? nil : read
                }
                let card = try await library.keepWrong(draft, imageText: words)
                onSave?(card)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
