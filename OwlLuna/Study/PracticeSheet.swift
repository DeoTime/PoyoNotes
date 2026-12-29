import SwiftUI

/// Wrong questions set out on paper to be worked through again: numbered, each with room under it.
enum PracticeSheet {
    struct Question: Sendable {
        var image: UIImage?
        var words = ""
        var latex: String?
        var answer = ""
    }

    static let page = CGRect(origin: .zero, size: PageSize.letter.points)
    static let margin: CGFloat = 48
    /// The numbers stand in a column of their own.
    static let gutter: CGFloat = 30
    /// Room to work in under each question.
    static let room: CGFloat = 150

    private static var width: CGFloat { page.width - margin * 2 - gutter }

    /// Writes the questions as a PDF. No question is split between two pages, and the answers, if they are wanted, come
    /// on a page of their own at the end. With `typeset`, a question whose LaTeX is known is set from it instead of its
    /// clipping, which leaves out any working that was circled with it.
    static func write(_ questions: [Question], title: String, answers: Bool, typeset: Bool, to url: URL) throws {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "PoyoNotes"]
        try UIGraphicsPDFRenderer(bounds: page, format: format).writePDF(to: url) { context in
            var y = start(title, on: context)
            // What fits under the title, so that it never stands on a page alone.
            let tallest = page.maxY - margin - y - room
            var isFresh = true
            for (index, question) in questions.enumerated() {
                autoreleasepool {
                    let parts = parts(of: question, typeset: typeset, tallest: tallest)
                    let height = parts.reduce(0) { $0 + $1.size.height } + CGFloat(max(parts.count - 1, 0)) * 8
                    if !isFresh, y + height + room > page.maxY - margin {
                        context.beginPage()
                        y = margin
                    }
                    number(index + 1, at: y)
                    for part in parts {
                        part.draw(context.cgContext, CGRect(origin: CGPoint(x: margin + gutter, y: y), size: part.size))
                        y += part.size.height + 8
                    }
                    y += room
                    isFresh = false
                }
            }
            if answers { write(answersTo: questions, on: context) }
        }
    }

    private static func write(answersTo questions: [Question], on context: UIGraphicsPDFRendererContext) {
        var y = start(String(localized: "Answers"), on: context)
        for (index, question) in questions.enumerated() {
            let box = text(question.answer.isEmpty ? String(localized: "No answer kept yet") : question.answer, size: 14)
            let height = box.height(width: width)
            if y + height > page.maxY - margin, y > margin {
                context.beginPage()
                y = margin
            }
            number(index + 1, at: y)
            box.draw(in: context.cgContext, rect: CGRect(x: margin + gutter, y: y, width: width, height: height), onDark: false)
            y += height + 14
        }
    }

    /// Begins a page under a heading and says where what follows it starts.
    private static func start(_ heading: String, on context: UIGraphicsPDFRendererContext) -> CGFloat {
        context.beginPage()
        var box = text(heading, size: 20)
        box.isBold = true
        let room = page.width - margin * 2, height = box.height(width: room)
        box.draw(in: context.cgContext, rect: CGRect(x: margin, y: margin, width: room, height: height), onDark: false)
        return margin + height + 20
    }

    private static func number(_ number: Int, at y: CGFloat) {
        NSAttributedString(string: "\(number).", attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)])
            .draw(at: CGPoint(x: margin, y: y))
    }

    private static func text(_ string: String, size: CGFloat) -> TextBox {
        var box = TextBox(string: string)
        box.fontSize = size
        return box
    }

    private struct Part {
        let size: CGSize
        let draw: (CGContext, CGRect) -> Void
    }

    /// What is printed of a question, none of it larger than the page has room for.
    private static func parts(of question: Question, typeset: Bool, tallest: CGFloat) -> [Part] {
        if typeset, let latex = question.latex, isSettable(latex) { return [part(text("$$\(latex) $$", size: 18), tallest: tallest)] }
        var parts: [Part] = []
        if let image = question.image { parts.append(part(image, tallest: question.words.isEmpty ? tallest : tallest * 0.7)) }
        if !question.words.isEmpty { parts.append(part(text(question.words, size: 14), tallest: question.image == nil ? tallest : tallest * 0.3 - 8)) }
        if parts.isEmpty, let latex = question.latex { parts.append(part(text("$$\(latex) $$", size: 18), tallest: tallest)) }
        return parts
    }

    private static func part(_ box: TextBox, tallest: CGFloat) -> Part {
        let full = CGSize(width: width, height: box.height(width: width)), fit = min(1, tallest / full.height)
        return Part(size: CGSize(width: full.width * fit, height: full.height * fit)) { ctx, rect in
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.minY)
            ctx.scaleBy(x: fit, y: fit)
            box.draw(in: ctx, rect: CGRect(origin: .zero, size: full), onDark: false)
            ctx.restoreGState()
        }
    }

    /// A clipping at the size it had on its page, made smaller only where it wouldn't fit.
    private static func part(_ image: UIImage, tallest: CGFloat) -> Part {
        let natural = CGSize(width: image.size.width * image.scale / CardClipping.scale, height: image.size.height * image.scale / CardClipping.scale)
        let fit = min(1, width / max(natural.width, 1), tallest / max(natural.height, 1))
        return Part(size: CGSize(width: natural.width * fit, height: natural.height * fit)) { _, rect in image.draw(in: rect) }
    }

    /// Whether the app's own typesetter knows everything in it.
    static func isSettable(_ latex: String) -> Bool {
        MathFormula(latex, size: 18, display: true, textFont: UIFont.systemFont(ofSize: 18)) != nil
    }
}

/// The questions a practice sheet is made from.
struct PracticeRequest: Identifiable {
    let id = UUID()
    let questions: [DeckCard]
    let title: String
}

/// Choosing how a practice sheet is made, then sharing or printing it.
struct PracticeSheetView: View {
    let request: PracticeRequest
    @Environment(FlashcardLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var typeset = false
    @State private var answers = false
    @State private var isMaking = false
    @State private var made: Made?
    @State private var failure: String?

    private struct Made: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x4) {
                    Text("\(request.questions.count) questions, each with room to work it out again.")
                        .foregroundStyle(Color.ink)
                        .accessibilityIdentifier("practice.count")
                    if request.questions.contains(where: { $0.card.wrong?.latex != nil }) { typesetToggle }
                    Toggle("Answers on a Page at the End", isOn: $answers)
                        .toggleStyle(.owlLuna)
                        .accessibilityIdentifier("practice.answers")
                    Button(action: make) {
                        Label(isMaking ? "Making the Sheet…" : "Make the Sheet", systemImage: "doc.richtext").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.owlLuna(.primary))
                    .disabled(isMaking)
                    .accessibilityIdentifier("practice.make")
                }
                .padding(Space.x4)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color.surface)
            .navigationTitle("Practice Sheet")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CancelToolbarItem { dismiss() } }
        }
        .sheet(item: $made) { made in
            ShareSheet(items: [made.url])
                .presentationCornerRadius(Radius.sheet)
                .appModels()
                .onDisappear { ExportFolder.discard([made.url]) }
        }
        .notice("The sheet couldn't be made", message: $failure)
    }

    private var typesetToggle: some View {
        Toggle(isOn: $typeset) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Typeset Where Possible").foregroundStyle(Color.ink)
                Text("Questions that Solve has read are printed from its reading, without any working you circled with them.")
                    .font(.footnote)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.owlLuna)
        .accessibilityIdentifier("practice.typeset")
    }

    private func make() {
        guard !isMaking else { return }
        isMaking = true
        let title = request.title, typeset = typeset, answers = answers
        Task {
            defer { isMaking = false }
            var questions: [PracticeSheet.Question] = []
            for item in request.questions {
                questions.append(PracticeSheet.Question(image: await library.image(item.card.front.image, in: item.notebook), words: item.card.front.text,
                                                        latex: item.card.wrong?.latex, answer: item.card.back.text))
            }
            do {
                let asked = questions
                let url = try await Task.detached(priority: .userInitiated) {
                    try ExportFolder.make(.export) { folder in
                        let url = folder.appending(path: NotebookExporter.fileName(title, extension: "pdf"))
                        try PracticeSheet.write(asked, title: title, answers: answers, typeset: typeset, to: url)
                        return url
                    }
                }.value
                made = Made(url: url)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
