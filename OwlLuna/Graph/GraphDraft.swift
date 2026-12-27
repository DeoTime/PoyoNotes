import CoreGraphics
import Foundation

/// What the graph sheet is open for: a graph that is on a page, or with no `place` a new one.
struct GraphDraft: Identifiable {
    let id = UUID()
    var graph: Graph?
    var place: ItemSelection?
    /// Width over height of the graph on the page.
    var ratio: Double = 4.0 / 3
}

extension EditorSession {
    func newGraph() {
        guard !document.isReadOnly else { return }
        graphDraft = GraphDraft()
    }

    /// Opens the graph that is selected.
    func editGraph() {
        guard !document.isReadOnly, let selection, let item = selectedItem, let graph = item.graph else { return }
        graphDraft = GraphDraft(graph: graph, place: selection, ratio: item.size.width / max(item.size.height, 1))
    }

    /// Puts the graph where it was opened from, or adds a new one, as one undo step. False when it can't be put there any more.
    func saveGraph(_ graph: Graph, from draft: GraphDraft) -> Bool {
        guard !document.isReadOnly else { return false }
        guard let place = draft.place else {
            guard let page = shownPage else { return false }
            addItem(.graph(graph), size: GraphArt.size(on: page.sheetSize), actionName: String(localized: "Add Graph"))
            return true
        }
        guard let page = document.pages.first(where: { $0.id == place.pageID }),
              page.items.contains(where: { $0.id == place.itemID && $0.graph != nil }) else { return false }
        document.updateItems(onPage: place.pageID, actionName: String(localized: "Edit Graph")) { items in
            guard let index = items.firstIndex(where: { $0.id == place.itemID }) else { return }
            items[index].content = .graph(graph)
        }
        return true
    }
}
