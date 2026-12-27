import Foundation

/// An element as `math/` lists it.
struct ChemElement: Decodable, Sendable, Hashable, Identifiable {
    enum Kind: String, Decodable, Sendable, CaseIterable {
        case alkali, alkaline, transition, post, metalloid, nonmetal, halogen, noble, lanthanide, actinide, unknown
    }

    var number: Int
    var symbol: String
    /// In English, as in the table it came from.
    var name: String
    var weight: Double
    /// Whether `weight` only counts the particles of its longest-lived isotope.
    var isMassNumber: Bool
    var kind: Kind
    var period: Int
    /// Nil for the two rows under the table.
    var group: Int?
    var electronegativity: Double?
    var configuration: String

    var id: Int { number }

    /// Where it stands, counted from 0. The two rows under the table leave a gap above them.
    var place: (column: Int, row: Int) {
        if let group { return (group - 1, period - 1) }
        return (number - (period == 6 ? 57 : 89) + 2, period + 2)
    }
}

/// What `chemMath` makes of a formula or a reaction.
struct ChemReading: Decodable, Sendable, Equatable {
    enum Status: String, Decodable, Sendable { case formula, balanced, unbalanced, impossible, many, unread }

    struct Substance: Decodable, Sendable, Equatable {
        struct Atom: Decodable, Sendable, Equatable {
            var symbol: String
            var count: Int
            /// Of the mass, in hundredths.
            var share: Double
        }

        var latex: String
        /// 0 before the arrow and 1 after it.
        var side: Int
        /// In g/mol. Nil for an electron.
        var mass: Double?
        var isAbout: Bool
        var atoms: [Atom]
    }

    /// What there is of an element on each side, or of charge, which has no symbol.
    struct Count: Decodable, Sendable, Equatable {
        var symbol: String
        var left: String
        var right: String
        var agrees: Bool
    }

    var status = Status.unread
    var reason = ""
    var latex = ""
    /// The reaction in the smallest whole numbers, if there is only one way to balance it.
    var balanced: String?
    var substances: [Substance] = []
    var counts: [Count] = []
}

/// What `triangleMath` finds: every triangle that fits what was typed, and how the first was worked out.
struct TriangleReading: Decodable, Sendable, Equatable {
    enum Status: String, Decodable, Sendable { case solved, more, impossible, unread }

    var status = Status.more
    var reason = ""
    /// The part that is wrong, when it is only one.
    var field: String?
    var triangles: [Triangle] = []
    var steps: [String] = []
}

struct Triangle: Decodable, Sendable, Hashable {
    var a, b, c: Double
    var angleA, angleB, angleC: Double
    var area: Double
    var perimeter: Double

    private enum CodingKeys: String, CodingKey { case a, b, c, angleA = "A", angleB = "B", angleC = "C", area, perimeter }
}

/// A vector as it is typed: its two parts, or its length and angle.
struct VectorEntry: Encodable, Sendable, Hashable {
    var isPolar = false
    var first = ""
    var second = ""
}

/// What `vectorMath` finds.
struct VectorReading: Decodable, Sendable, Equatable {
    enum Status: String, Decodable, Sendable { case solved, more, unread }

    struct Vector: Decodable, Sendable, Hashable {
        var x, y, size: Double
        /// From the x axis, anticlockwise. Nil when it has no length.
        var angle: Double?
        /// Which of those typed it is, counted from 0. Nil for the sum.
        var at: Int?
    }

    var status = Status.more
    var reason = ""
    /// Which vector is wrong, counted from 0.
    var at: Int?
    var vectors: [Vector] = []
    var sum: Vector?
    var steps: [String] = []
}
