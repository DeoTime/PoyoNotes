import SwiftUI
import UIKit

/// A graph that is dragged and pinched about.
struct GraphPad: UIViewRepresentable {
    let graph: Graph
    let onDark: Bool
    let move: (Graph.Window) -> Void

    func makeUIView(context: Context) -> GraphPadView { GraphPadView() }

    func updateUIView(_ view: GraphPadView, context: Context) {
        view.move = move
        view.onDark = onDark
        view.graph = graph
    }
}

final class GraphPadView: UIView, UIGestureRecognizerDelegate {
    var move: (Graph.Window) -> Void = { _ in }
    var graph = Graph(functions: []) {
        didSet { if graph != oldValue { setNeedsDisplay() } }
    }
    var onDark = false {
        didSet { if onDark != oldValue { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        // Two fingers on a trackpad too.
        pan.allowedScrollTypesMask = .all
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        for gesture in [pan, pinch] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        GraphArt.draw(graph, in: ctx, rect: bounds, onDark: onDark)
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed, bounds.width > 0, bounds.height > 0 else { return }
        let by = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        show(graph.window.moved(x: -by.x / bounds.width, y: by.y / bounds.height))
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed, bounds.width > 0, bounds.height > 0 else { return }
        let at = gesture.location(in: self), factor = gesture.scale
        gesture.scale = 1
        show(graph.window.zoomed(by: factor, x: at.x / bounds.width, y: 1 - at.y / bounds.height))
    }

    /// Kept here as well, for the next touch may come before SwiftUI has handed it back.
    private func show(_ window: Graph.Window) {
        graph.window = window
        move(window)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other.view === self
    }

    /// The sheet's own drag waits for these, so that moving the graph down doesn't close it.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other.view !== self && other is UIPanGestureRecognizer
    }
}
