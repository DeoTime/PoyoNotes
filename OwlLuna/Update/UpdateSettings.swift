import SwiftUI

/// Settings › Updates, there only when the app can update itself.
struct UpdateSettingsSection: View {
    @State private var center = UpdateCenter.shared
    @State private var confirmingReturn = false
    @State private var message: String?

    var body: some View {
        if center.isAvailable {
            SettingsSection("Updates", note: note) {
                SettingsValueRow(title: "This Build", value: center.build.formatted(.number.grouping(.never)))
                    .accessibilityIdentifier("settings.updates.build")
                Toggle("Look for Updates Automatically", isOn: Bindable(center).isAutomatic)
                    .accessibilityIdentifier("settings.updates.automatic")
                    .settingsRow()
                if let how = center.howToFindFolders { line(Text(how), color: .tomato) }
                if let failed = center.failedBuild {
                    HStack(spacing: Space.x3) {
                        Text("Build \(failed.formatted(.number.grouping(.never))) wouldn't start, so this one was put back. It will be skipped.")
                            .font(.subheadline).foregroundStyle(Color.tomato).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("OK") { center.clearFailure() }
                    }
                    .settingsRow()
                }
                status
                SettingsActionRow(title: "Check for Updates", systemImage: "arrow.triangle.2.circlepath", isBusy: isLooking) { center.look() }
                    .disabled(isLooking)
                    .accessibilityIdentifier("settings.updates.check")
                if let previous = center.previousBuild?.formatted(.number.grouping(.never)), !center.isWindowed {
                    SettingsActionRow(title: "Go Back to Build \(previous)…", systemImage: "arrow.uturn.backward", role: .destructive) { confirmingReturn = true }
                        .accessibilityIdentifier("settings.updates.back")
                        .notice("Go back to build \(previous)?", isPresented: $confirmingReturn,
                                message: Text("The app closes, and opens as build \(previous). Your notebooks stay. This build won't be offered again, only newer ones.")) {
                            Button("Cancel", role: .cancel) {}
                            Button("Go Back", role: .destructive) { Task { message = await center.goBack() } }
                        }
                }
            }
            .notice("Updates", message: $message)
        }
    }

    private var note: LocalizedStringKey {
        center.isWindowed
            ? "The app looks for a new build on GitHub a few times a day, over Wi-Fi. When a new one is ready it asks whether to update, and nothing changes until you say so. In a window like this one, LiveContainer downloads and installs it. Your notebooks aren't touched. GitHub sees your IP address, and nothing from your notebooks is sent."
            : "The app looks for a new build on GitHub a few times a day, over Wi-Fi. When a new one is ready it asks whether to update, and nothing changes until you say so. Updating closes the app. The first time after that, open it from LiveContainer's own list, which signs the new build: a shortcut, or an icon tapped while another app is open in LiveContainer, only closes LiveContainer until then. Your notebooks aren't touched. GitHub sees your IP address, and nothing from your notebooks is sent."
    }

    private var isLooking: Bool {
        switch center.status {
        case .checking, .downloading: true
        default: false
        }
    }

    @ViewBuilder
    private var status: some View {
        switch center.status {
        case .idle: EmptyView()
        case .checking: line(Text("Looking for a new build…"))
        case .current: line(Text("This is the newest build."))
        case .downloading(let build): line(Text("Downloading build \(build.formatted(.number.grouping(.never)))…"))
        case .failed(let why): line(Text(why), color: .tomato)
        case .ready(let build):
            if let obstacle = center.obstacle {
                line(Text(verbatim: String(localized: "Build \(build.formatted(.number.grouping(.never))) is ready.") + " " + obstacle))
            } else {
                if center.isWindowed { line(Text(verbatim: center.howInWindow)) }
                offered(build)
            }
        }
    }

    @ViewBuilder
    private func offered(_ build: Int) -> some View {
        if center.isListedTwice { line(Text("Another LiveContainer lists this app too. Close it in the app switcher before you update.")) }
        SettingsActionRow(title: "Close and Update to Build \(build.formatted(.number.grouping(.never)))", systemImage: "arrow.down.app") {
            Task { message = await center.installNow() }
        }
        .accessibilityIdentifier("settings.updates.install")
    }

    private func line(_ text: Text, color: Color = .textSecondary) -> some View {
        text.font(.subheadline).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.updates.status")
            .settingsRow()
    }
}
