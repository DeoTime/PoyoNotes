import Foundation

/// How sharp or round a pen's line comes out once it is lifted, as Settings chose it: anywhere from -1, as sharp as it goes,
/// through 0, PencilKit's own line, to 1, as round as it goes.
struct LineSmoothness: RawRepresentable, Hashable, Sendable {
    /// In whole hundredths, as Settings reads it out.
    let amount: Double

    static let sharper = LineSmoothness(-1)
    static let standard = LineSmoothness(0)
    static let rounder = LineSmoothness(0.5)
    static let roundest = LineSmoothness(1)

    init(_ amount: Double) {
        self.amount = amount.isFinite ? min(max((amount * 100).rounded() / 100, -1), 1) : 0
    }

    /// The four stops there used to be are still read and saved by name.
    init?(rawValue: String) {
        switch rawValue {
        case "sharper": self = .sharper
        case "standard": self = .standard
        case "rounder": self = .rounder
        case "roundest": self = .roundest
        default:
            guard let amount = Double(rawValue), amount.isFinite else { return nil }
            self.init(amount)
        }
    }

    var rawValue: String {
        switch amount {
        case -1: "sharper"
        case 0: "standard"
        case 0.5: "rounder"
        case 1: "roundest"
        default: String(amount)
        }
    }

    /// What Settings chose, read afresh at every stroke.
    static var current: LineSmoothness {
        UserDefaults.standard.string(forKey: SettingsKey.lineSmoothness).flatMap(Self.init(rawValue:)) ?? .standard
    }

    /// "Standard", or which way it goes and how far.
    var displayName: String {
        guard amount != 0 else { return String(localized: "Standard") }
        let way = amount < 0 ? String(localized: "Sharper") : String(localized: "Rounder")
        return "\(way) \(abs(amount).formatted(.percent.precision(.fractionLength(0))))"
    }
}
