import CoreGraphics
import Foundation

/// A circuit diagram: parts and wires that end on the points of a grid, so that what touches is joined.
struct Circuit: Sendable, Hashable {
    enum Kind: String, Sendable, CaseIterable, Identifiable {
        case cell, battery, source, resistor, variable, lamp, open, closed, capacitor, inductor, diode, led, ammeter, voltmeter, motor, fuse, ground

        var id: String { rawValue }
        /// How many squares lie between its two ends. Ground only has one end.
        var length: Int { self == .ground ? 1 : Circuit.span }
    }

    /// A point of the grid, y going down.
    struct Place: Sendable, Hashable {
        var x: Int
        var y: Int

        func moved(_ dx: Int, _ dy: Int) -> Place { Place(x: x + dx, y: y + dy) }
    }

    struct Part: Sendable, Hashable {
        var kind: Kind
        /// Where its first end is.
        var start: Place
        /// Quarter turns clockwise from pointing right.
        var turn = 0
        var label = ""

        var end: Place {
            let way = Circuit.ways[turn & 3]
            return start.moved(way.x * kind.length, way.y * kind.length)
        }

        /// The point it lies over, where nothing else has room: its middle, or the far end of a ground.
        var core: Place { start.moved(Circuit.ways[turn & 3].x, Circuit.ways[turn & 3].y) }

        /// The ends something can be joined to.
        var ends: [Place] { kind == .ground ? [start] : [start, end] }
    }

    /// A straight piece of wire, level or upright.
    struct Wire: Sendable, Hashable {
        var start: Place
        var end: Place

        /// Whether a point lies on it, its ends included.
        func passes(_ place: Place) -> Bool {
            columns.contains(place.x) && rows.contains(place.y)
        }
    }

    static let span = 2, columns = 24, rows = 16, mostParts = 100, mostWires = 200, longestLabel = 60
    static let ways = [Place(x: 1, y: 0), Place(x: 0, y: 1), Place(x: -1, y: 0), Place(x: 0, y: -1)]

    var parts: [Part] = []
    var wires: [Wire] = []
    /// Resistors as zigzags, as in North America, and not as boxes.
    var hasZigzags = Circuit.zigzagsHere

    /// Which of the two a new circuit begins with.
    static var zigzagsHere: Bool { ["US", "CA", "MX", "JP"].contains(Locale.current.region?.identifier ?? "") }

    var isEmpty: Bool { parts.isEmpty && wires.isEmpty }

    static func holds(_ place: Place) -> Bool { (0...columns).contains(place.x) && (0...rows).contains(place.y) }

    /// The points where three or more ways meet, which are marked with a dot.
    var joints: [Place] {
        var ways: [Place: Int] = [:]
        for place in parts.flatMap(\.ends) + wires.flatMap({ [$0.start, $0.end] }) { ways[place, default: 0] += 1 }
        for place in ways.keys {
            // A wire that runs on through a point leaves it two ways.
            ways[place, default: 0] += 2 * wires.filter { $0.passes(place) && place != $0.start && place != $0.end }.count
        }
        return ways.filter { $0.value > 2 }.keys.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    /// The part of the grid that is drawn on, with room round it for the symbols.
    var frame: CGRect {
        let places = parts.flatMap { [$0.start, $0.end] } + wires.flatMap { [$0.start, $0.end] }
        guard let left = places.map(\.x).min(), let right = places.map(\.x).max(), let top = places.map(\.y).min(), let foot = places.map(\.y).max() else {
            return CGRect(x: 0, y: 0, width: 6, height: 4)
        }
        return CGRect(x: left - 1, y: top - 1, width: right - left + 2, height: foot - top + 2)
    }
}

// MARK: Building

extension Circuit {
    /// Whether a part has room where it is: on the grid, and not over another. `index` is its own, if it is in the circuit already.
    func fits(_ part: Part, at index: Int? = nil) -> Bool {
        guard Self.holds(part.start), Self.holds(part.end) else { return false }
        return !parts.enumerated().contains { place, other in
            place != index && ([other.start, other.core, other.end].contains(part.core) || [part.start, part.core, part.end].contains(other.core))
        }
    }

    /// Where a new part goes: on from the end of `last`, or else the first place it fits, near the middle first.
    func room(for kind: Kind, after last: Part?) -> Part? {
        let isGround = kind == .ground
        if let last {
            let next = Part(kind: kind, start: last.kind == .ground ? last.start : last.end, turn: isGround ? 1 : last.turn)
            if fits(next) { return next }
        }
        let middle = Place(x: Self.columns / 2 - 1, y: Self.rows / 2)
        func far(_ place: Place) -> Int { abs(place.y - middle.y) * 2 + abs(place.x - middle.x) }
        let places = (0...Self.rows).flatMap { y in (0...Self.columns).map { x in Place(x: x, y: y) } }.sorted { far($0) < far($1) }
        return places.lazy.map { Part(kind: kind, start: $0, turn: isGround ? 1 : 0) }.first { fits($0) }
    }

    /// A wire from one point to another with at most one corner.
    static func path(from start: Place, to end: Place, levelFirst: Bool) -> [Wire] {
        let corner = levelFirst ? Place(x: end.x, y: start.y) : Place(x: start.x, y: end.y)
        return [Wire(start: start, end: corner), Wire(start: corner, end: end)].filter { $0.start != $0.end }
    }

    /// Adds a wire, joined up with any it runs along.
    mutating func add(_ wire: Wire) {
        var whole = wire
        var changed = true
        while changed {
            changed = false
            for (index, other) in wires.enumerated() where whole.runsAlong(other) {
                wires.remove(at: index)
                let columns = whole.columns.union(other.columns), rows = whole.rows.union(other.rows)
                whole = Wire(start: Place(x: columns.lowerBound, y: rows.lowerBound), end: Place(x: columns.upperBound, y: rows.upperBound))
                changed = true
                break
            }
        }
        wires.append(whole)
        cut()
    }

    /// Takes away the wire that runs along under a part, so that the part isn't bridged.
    mutating func cut() {
        for part in parts where part.kind != .ground {
            let span = Wire(start: part.start, end: part.end)
            wires = wires.flatMap { wire -> [Wire] in
                guard wire.runsAlong(span) else { return [wire] }
                let columns = wire.columns, rows = wire.rows
                let before = Wire(start: Place(x: columns.lowerBound, y: rows.lowerBound), end: Place(x: span.columns.lowerBound, y: span.rows.lowerBound))
                let after = Wire(start: Place(x: span.columns.upperBound, y: span.rows.upperBound), end: Place(x: columns.upperBound, y: rows.upperBound))
                // One that begins or ends under the part has nothing left on that side.
                return [before, after].filter { $0.start.x < $0.end.x || $0.start.y < $0.end.y }
            }
        }
    }
}

extension Circuit.Wire {
    var isLevel: Bool { start.y == end.y }

    /// Whether the two share more than a point.
    fileprivate func runsAlong(_ other: Circuit.Wire) -> Bool {
        guard isLevel == other.isLevel else { return false }
        if isLevel { return rows == other.rows && columns.clamped(to: other.columns).count > 1 }
        return columns == other.columns && rows.clamped(to: other.rows).count > 1
    }

    fileprivate var columns: ClosedRange<Int> { min(start.x, end.x)...max(start.x, end.x) }
    fileprivate var rows: ClosedRange<Int> { min(start.y, end.y)...max(start.y, end.y) }
}

private extension ClosedRange<Int> {
    func union(_ other: ClosedRange<Int>) -> ClosedRange<Int> {
        Swift.min(lowerBound, other.lowerBound)...Swift.max(upperBound, other.upperBound)
    }
}

// MARK: Storage

extension Circuit {
    /// Nil for anything out of shape or made by a newer version, so that the item stays as it was read.
    init?(json: JSONValue) {
        guard let parts = json["parts"]?.arrayValue, let wires = json["wires"]?.arrayValue, parts.count <= Self.mostParts, wires.count <= Self.mostWires else { return nil }
        self.parts = parts.compactMap(Part.init(json:))
        self.wires = wires.compactMap(Wire.init(json:))
        hasZigzags = json["zigzags"]?.boolValue ?? false
        guard self.parts.count == parts.count, self.wires.count == wires.count, !isEmpty else { return nil }
    }

    var json: JSONValue {
        .object(["parts": .array(parts.map(\.json)), "wires": .array(wires.map(\.json)), "zigzags": .bool(hasZigzags)])
    }
}

extension Circuit.Part {
    fileprivate init?(json: JSONValue) {
        guard let kind = json["kind"]?.stringValue.flatMap(Circuit.Kind.init(rawValue:)), let x = json["x"]?.intValue, let y = json["y"]?.intValue,
              let turn = json["turn"]?.intValue, (0...3).contains(turn) else { return nil }
        self.init(kind: kind, start: Circuit.Place(x: x, y: y), turn: turn, label: json["label"]?.stringValue ?? "")
        guard Circuit.holds(start), Circuit.holds(end), label.count <= Circuit.longestLabel else { return nil }
    }

    fileprivate var json: JSONValue {
        .object(["kind": .string(kind.rawValue), "x": .number(Double(start.x)), "y": .number(Double(start.y)), "turn": .number(Double(turn)), "label": .string(label)])
    }
}

extension Circuit.Wire {
    fileprivate init?(json: JSONValue) {
        guard let ends = json.arrayValue?.compactMap(\.intValue), ends.count == 4 else { return nil }
        self.init(start: Circuit.Place(x: ends[0], y: ends[1]), end: Circuit.Place(x: ends[2], y: ends[3]))
        guard Circuit.holds(start), Circuit.holds(end), start != end, start.x == end.x || start.y == end.y else { return nil }
    }

    fileprivate var json: JSONValue { .array([start.x, start.y, end.x, end.y].map { .number(Double($0)) }) }
}
