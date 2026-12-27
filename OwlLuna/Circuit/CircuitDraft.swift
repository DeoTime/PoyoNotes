import CoreGraphics
import Foundation

/// What the circuit sheet is open for: a circuit that is on a page, or with no `place` a new one.
struct CircuitDraft: Identifiable {
    let id = UUID()
    var circuit: Circuit?
    var place: ItemSelection?
}

extension EditorSession {
    func newCircuit() {
        guard !document.isReadOnly else { return }
        circuitDraft = CircuitDraft()
    }

    /// Opens the circuit that is selected.
    func editCircuit() {
        guard !document.isReadOnly, let selection, let circuit = selectedItem?.circuit else { return }
        circuitDraft = CircuitDraft(circuit: circuit, place: selection)
    }

    /// Puts the circuit where it was opened from, or adds a new one, as one undo step. False when it can't be put there any more.
    func saveCircuit(_ circuit: Circuit, from draft: CircuitDraft) -> Bool {
        guard !document.isReadOnly else { return false }
        guard let place = draft.place else {
            guard let page = shownPage else { return false }
            addItem(.circuit(circuit), size: CircuitArt.size(of: circuit, room: CircuitArt.room(on: page.sheetSize)), actionName: String(localized: "Add Circuit"))
            return true
        }
        guard let page = document.pages.first(where: { $0.id == place.pageID }),
              let before = page.items.first(where: { $0.id == place.itemID })?.circuit else { return false }
        guard circuit != before else { return true }
        document.updateItems(onPage: place.pageID, actionName: String(localized: "Edit Circuit")) { items in
            guard let index = items.firstIndex(where: { $0.id == place.itemID }), let old = items[index].circuit else { return }
            // Its squares stay as large as they were, however much was added.
            let size = items[index].size, frame = CircuitArt.frame(of: old), unit = min(size.width / frame.width, size.height / frame.height)
            let usual = CircuitArt.room(on: page.sheetSize), room = CGSize(width: max(usual.width, size.width), height: max(usual.height, size.height))
            let grown = CircuitArt.size(of: circuit, unit: max(unit, 1), room: room), center = items[index].center
            items[index].content = .circuit(circuit)
            items[index].size = grown
            items[index].center = CGPoint(x: Self.kept(center.x, was: size.width, now: grown.width, within: page.size.width),
                                          y: Self.kept(center.y, was: size.height, now: grown.height, within: page.size.height))
        }
        return true
    }

    /// The middle of something that changed length, moved so that it doesn't grow off the page. What hung over the edge before is left there.
    private static func kept(_ middle: CGFloat, was: CGFloat, now: CGFloat, within limit: CGFloat) -> CGFloat {
        guard middle - was / 2 >= 0, middle + was / 2 <= limit, now <= limit else { return middle }
        return min(max(middle, now / 2), limit - now / 2)
    }
}

extension CircuitArt {
    /// The most of a page a circuit takes up when it is put there.
    static func room(on sheet: CGSize) -> CGSize { CGSize(width: max(sheet.width * 0.9, 60), height: max(sheet.height * 0.9, 60)) }
}
