import UIKit

/// The icon on the Home Screen. There is only one, but earlier versions had owls to choose from, and the system remembers
/// the choice after an update.
@MainActor
struct HomeIcon {
    /// The same picture under another name, for when the system won't let go of an owl. Without an alternate in the app,
    /// the system doesn't change icons at all.
    static let spare = "AppIcon-Checklist"

    private static var isSettling = false

    var chosen: @MainActor () -> String? = { UIApplication.shared.alternateIconName }
    var choose: @MainActor (String?) async throws -> Void = { try await UIApplication.shared.setAlternateIconName($0) }

    /// Puts the app's own icon in place of an owl. The system says so in an alert of its own, once.
    func settle() async {
        guard !Self.isSettling, let name = chosen(), name != Self.spare else { return }
        Self.isSettling = true
        defer { Self.isSettling = false }
        try? await choose(nil)
        if chosen() != nil { try? await choose(Self.spare) }
    }
}
