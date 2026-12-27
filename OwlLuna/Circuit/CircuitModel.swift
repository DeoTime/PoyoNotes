import Foundation
import Observation

/// A circuit while it is being built.
@MainActor
@Observable
final class CircuitModel {
    enum Pick: Hashable {
        case part(Int)
        case wire(Int)
    }

    private(set) var circuit: Circuit
    var pick: Pick? {
        didSet { if pick != oldValue { isLabelling = false } }
    }
    /// Whether the last thing asked for had no room, until that has been said.
    var isFull = false
    /// What Undo goes back to, the last at the end.
    private var past: [Circuit] = []
    /// Whether the letters being typed belong to a label that Undo already covers.
    private var isLabelling = false
    @ObservationIgnored private let original: Circuit

    private static let mostSteps = 100

    init(_ circuit: Circuit? = nil) {
        original = circuit ?? Circuit()
        self.circuit = original
    }

    var canSave: Bool { !circuit.isEmpty && Circuit(json: circuit.json) == circuit }

    /// Whether closing now would throw something away.
    var isChanged: Bool { circuit != original }

    var canUndo: Bool { !past.isEmpty }

    var pickedPart: Circuit.Part? {
        guard case .part(let index) = pick, circuit.parts.indices.contains(index) else { return nil }
        return circuit.parts[index]
    }

    var hasZigzags: Bool {
        get { circuit.hasZigzags }
        set {
            guard newValue != circuit.hasZigzags else { return }
            remember()
            circuit.hasZigzags = newValue
        }
    }

    // MARK: Changes

    func undo() {
        guard let last = past.popLast() else { return }
        circuit = last
        pick = nil
        isLabelling = false
    }

    /// Adds a part and picks it. False when there is no room left for one.
    @discardableResult
    func add(_ kind: Circuit.Kind) -> Bool {
        guard circuit.parts.count < Circuit.mostParts, let part = circuit.room(for: kind, after: pickedPart) else {
            isFull = true
            return false
        }
        remember()
        circuit.parts.append(part)
        guard settle() else { return false }
        pick = .part(circuit.parts.count - 1)
        return true
    }

    /// Begins a drag, which is one step to undo however far it goes.
    func beginMove() { remember() }

    /// Ends one. A drag back to where it began isn't a step.
    func endMove() {
        guard settle() else { return }
        if past.last == circuit { past.removeLast() }
    }

    /// Moves a part where it fits, and otherwise leaves it.
    func move(_ index: Int, to place: Circuit.Place) {
        guard circuit.parts.indices.contains(index) else { return }
        var part = circuit.parts[index]
        part.start = place
        if part != circuit.parts[index], circuit.fits(part, at: index) { circuit.parts[index] = part }
    }

    /// Moves the picked part by one square.
    func nudge(_ dx: Int, _ dy: Int) {
        guard case .part(let index) = pick, let part = pickedPart else { return }
        beginMove()
        move(index, to: part.start.moved(dx, dy))
        endMove()
    }

    /// Turns the picked part about its first end, on to the next way it fits.
    func turn() {
        guard case .part(let index) = pick, var part = pickedPart else { return }
        for _ in 0..<3 {
            part.turn = (part.turn + 1) % 4
            guard circuit.fits(part, at: index) else { continue }
            remember()
            circuit.parts[index] = part
            settle()
            return
        }
    }

    func label(_ text: String) {
        guard case .part(let index) = pick, let part = pickedPart else { return }
        let text = String(text.prefix(Circuit.longestLabel))
        guard text != part.label else { return }
        if !isLabelling { remember() }
        isLabelling = true
        circuit.parts[index].label = text
    }

    func connect(_ start: Circuit.Place, _ end: Circuit.Place, levelFirst: Bool) {
        let path = Circuit.path(from: start, to: end, levelFirst: levelFirst)
        guard !path.isEmpty, Circuit.holds(start), Circuit.holds(end) else { return }
        remember()
        for wire in path { circuit.add(wire) }
        pick = nil
        endMove()
    }

    func remove() {
        switch pick {
        case .part(let index) where circuit.parts.indices.contains(index):
            remember()
            circuit.parts.remove(at: index)
        case .wire(let index) where circuit.wires.indices.contains(index):
            remember()
            circuit.wires.remove(at: index)
        default:
            return
        }
        pick = nil
    }

    /// Opens the wires under parts. False when that leaves more pieces of wire than are stored, and the last step is taken back.
    @discardableResult
    private func settle() -> Bool {
        circuit.cut()
        guard circuit.wires.count > Circuit.mostWires, let last = past.popLast() else { return true }
        circuit = last
        isFull = true
        return false
    }

    private func remember() {
        past.append(circuit)
        if past.count > Self.mostSteps { past.removeFirst() }
        isLabelling = false
    }
}
