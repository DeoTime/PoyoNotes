import PencilKit
import SwiftUI

/// What can be done with circled maths, besides moving it about.
enum InkTool: String, CaseIterable, Identifiable {
    case solve, work, reaction, graph, table, formula

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .solve: "Solve"
        case .work: "Check My Work"
        case .reaction: "Check Reaction"
        case .graph: "Graph"
        case .table: "Table to Stats"
        case .formula: "Turn into Formula"
        }
    }

    var symbol: String {
        switch self {
        case .solve: "x.squareroot"
        case .work: "checklist"
        case .reaction: "testtube.2"
        case .graph: "chart.xyaxis.line"
        case .table: "tablecells"
        case .formula: "textformat.superscript"
        }
    }
}

/// Ink that was circled for one of the `InkTool`s. What comes of it goes by the last of the ink, wherever the selection has gone by then.
struct CircledInk: Identifiable {
    let id = UUID()
    let tool: InkTool
    /// One drawing for each page the ink is on.
    let ink: [PKDrawing]
    let notebookID: UUID
    /// The page of the last of the ink, and where the ink is on it.
    let pageID: UUID
    let bounds: CGRect
    /// That part of the page as a picture. For Solve it is print, with no ink to read. For work to check it is what the ink was written about.
    var picture: Data?
}

/// The page that circled ink came from, for the sheets that put something back on it.
struct CircledPage {
    let canAdd: Bool
    let size: CGSize
    /// Room for something of this size by the ink: its top left corner.
    let room: (CGSize) -> CGPoint
    /// Adds items as one undo step and selects the last. False when the page is gone.
    let add: ([PageItem], String) -> Bool
    /// Keeps a PNG in the notebook, for an item of `add` to show, and gives its file's name.
    var keep: (@MainActor (Data) async throws -> String)?
    /// Takes away the marks an earlier check left on this ink. Nil when there are none.
    var unmark: (() -> Void)?
}
