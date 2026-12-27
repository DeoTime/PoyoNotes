import PencilKit
import SwiftUI

/// The sheets for science that open from the Add menu.
enum ScienceTool: String, Identifiable, CaseIterable {
    case elements, reaction, triangle

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .elements: "Periodic Table…"
        case .reaction: "Reaction…"
        case .triangle: "Triangle or Vectors…"
        }
    }

    var symbol: String {
        switch self {
        case .elements: "atom"
        case .reaction: "testtube.2"
        case .triangle: "triangle"
        }
    }
}

/// A drawing to go on a page, and the size it has there.
struct PagePicture: Sendable {
    var data: Data
    var size: CGSize

    /// Dark on white, like something printed.
    @MainActor
    init?(size: CGSize, draw: (CGContext, CGRect) -> Void) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let rect = CGRect(origin: .zero, size: size)
        data = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(rect)
            draw(context.cgContext, rect)
        }
        self.size = size
        if data.isEmpty { return nil }
    }
}

extension PageItem {
    /// A box holding lines of LaTeX, no wider than `limit`, with its corner at the origin.
    static func formulas(_ lines: [String], limit: CGFloat) -> PageItem {
        var box = TextBox(string: TextBox.formulas(lines))
        box.fontSize = 20
        let room = max(limit, 60), width = min(max(box.naturalWidth(limit: room), minimumWidth), room), height = box.height(width: width)
        return PageItem(content: .text(box), center: CGPoint(x: width / 2, y: height / 2), size: CGSize(width: width, height: height))
    }
}

extension CircledPage {
    /// Puts lines of LaTeX beside the ink they came from. False when the page is gone.
    @MainActor
    func addFormulas(_ lines: [String], actionName: String) -> Bool {
        var item = PageItem.formulas(lines, limit: size.width * 0.8)
        let corner = room(item.size)
        item.center = CGPoint(x: corner.x + item.size.width / 2, y: corner.y + item.size.height / 2)
        return add([item], actionName)
    }
}

extension EditorSession {
    /// Puts a drawing, and under it lines of LaTeX, on the page being looked at, as one undo step. False when it can't be changed.
    func addWork(_ picture: PagePicture? = nil, lines: [String], actionName: String) async -> Bool {
        guard !document.isReadOnly, let id = shownPage?.id else { return false }
        var file: String?
        if let picture {
            guard let kept = try? await document.package.writeAsset(picture.data, ext: "png") else { return false }
            file = kept
        }
        // The page may have gone while the picture was being kept.
        guard !document.isReadOnly, let index = document.index(of: id) else { return false }
        let page = document.pages[index], gap: CGFloat = 8
        var items: [PageItem] = []
        if let file, let picture { items.append(PageItem(content: .image(file: file), center: .zero, size: picture.size)) }
        if !lines.isEmpty { items.append(.formulas(lines, limit: page.sheetSize.width * 0.8)) }
        guard !items.isEmpty else { return false }

        let height = items.map(\.size.height).reduce(0, +) + gap * CGFloat(items.count - 1), width = items.map(\.size.width).max() ?? 0
        let middle = spot(onPage: index)
        let x = min(max(middle.x, width / 2 + 12), max(page.size.width - width / 2 - 12, page.size.width / 2))
        var y = max(min(middle.y - height / 2, page.size.height - height - 12), 12)
        for place in items.indices {
            items[place].center = CGPoint(x: x, y: y + items[place].size.height / 2)
            y += items[place].size.height + gap
        }
        document.updateItems(onPage: id, actionName: actionName) { $0.add(items) }
        if let last = items.last { canvas?.select(ItemSelection(pageID: id, itemID: last.id)) }
        return true
    }
}

extension View {
    /// Said when what a sheet made can't go on its page any more.
    func pageGoneNotice(_ isShown: Binding<Bool>) -> some View {
        notice("Couldn't Add It", message: Binding(get: { isShown.wrappedValue ? String(localized: "The page it belongs to can't be changed any more.") : nil },
                                                  set: { if $0 == nil { isShown.wrappedValue = false } }))
    }
}

/// A line of typed maths or chemistry, in the type that LaTeX is typed in elsewhere.
struct ScienceField: View {
    let name: LocalizedStringKey
    let prompt: String
    @Binding var text: String
    var isWrong = false
    var identifier: String
    var keyboard = UIKeyboardType.asciiCapable
    @FocusState private var focused: Bool

    var body: some View {
        TextField(name, text: $text, prompt: Text(verbatim: prompt).foregroundStyle(Color.textSecondary))
            .font(.body.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(keyboard)
            .submitLabel(.done)
            .focused($focused)
            .owlLunaField(focused: focused) { focused = true }
            .overlay { if isWrong, !focused { RoundedRectangle.plate.strokeBorder(Color.tomato, lineWidth: 1.5).allowsHitTesting(false) } }
            .accessibilityLabel(Text(name))
            .accessibilityIdentifier(identifier)
    }
}
