import SwiftUI

/// Line Smoothness in Settings: the strip that chooses it, and a slip of paper to try it on.
struct LineSmoothnessSetting: View {
    /// Kept here and not by the page of settings, which would be laid out again at every step of a slide.
    @AppStorage(SettingsKey.lineSmoothness) private var level: LineSmoothness = .standard

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            SlideStrip(title: "Line Smoothness", value: Binding(get: { level.amount }, set: { level = LineSmoothness($0) }), readout: level.displayName,
                       low: "Sharper", high: "Rounder", identifier: "settings.pencil.smoothness")
            SmoothnessTryPad(level: level)
                .padding(.top, Space.x1)
            Text("A pen or fineliner line takes its shape as you lift. The fountain pen only gets sharper, and ink already on the page stays as it is.")
                .font(.footnote)
                .foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Space.x2)
        .settingsRow()
    }
}
