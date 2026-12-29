import SwiftUI

/// Settings › Updates, there only when the app can update itself.
struct UpdateSettingsSection: View {
    @State private var center = UpdateCenter.shared
    @State private var confirmingReturn = false
    @State private var message: String?

    var body: some View {
        if center.isAvailable {
            SettingsSection("Updates", note: note) {
                SettingsValueRow(title: "Version", value: center.fullName)
                    .accessibilityIdentifier("settings.updates.build")
                if let ends = center.ends {
                    SettingsValueRow(title: "Opens Until", value: ends.formatted(date: .long, time: .omitted))
                        .accessibilityIdentifier("settings.updates.ends")
                }
                Toggle("Look for Updates Automatically", isOn: Bindable(center).isAutomatic)
                    .accessibilityIdentifier("settings.updates.automatic")
                    .settingsRow()
                if let how = center.howToFindFolders { line(Text(how), color: .tomato) }
                if let failed = center.failedBuild {
                    HStack(spacing: Space.x3) {
                        Text("PoyoNotes \(center.name(of: failed)) wouldn't start, so this one was put back. It will be skipped.")
                            .font(.subheadline).foregroundStyle(Color.tomato).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("OK") { center.clearFailure() }
                    }
                    .settingsRow()
                }
                if center.needsServer { line(Text("Connect your notes server under Server to hear of new versions.")) } else { status }
                SettingsActionRow(title: "Check for Updates", systemImage: "arrow.triangle.2.circlepath", isBusy: isLooking) { center.look() }
                    .disabled(isLooking)
                    .accessibilityIdentifier("settings.updates.check")
                if let previous = center.previousBuild.map({ center.name(of: $0) }), !center.isWindowed {
                    SettingsActionRow(title: "Go Back to \(previous)…", systemImage: "arrow.uturn.backward", role: .destructive) { confirmingReturn = true }
                        .accessibilityIdentifier("settings.updates.back")
                        .notice("Go back to \(previous)?", isPresented: $confirmingReturn,
                                message: Text("The app closes, and opens as \(previous). Your notebooks stay. This version won't be offered again, only newer ones.")) {
                            Button("Cancel", role: .cancel) {}
                            Button("Go Back", role: .destructive) { Task { message = await center.goBack() } }
                        }
                }
            }
            .notice("Updates", message: $message)
        }
    }

    private var note: LocalizedStringKey {
        if center.isSigned {
            return "The app asks your notes server for a new build when you open it. When there is one it asks whether to install it, and nothing changes until you say so. iPadOS then installs it over this one, and your notebooks stay. Don't delete the app to update it: that deletes its notebooks. It opens until its certificate ends; a newer version signed with a renewed one lasts longer."
        }
        return center.isWindowed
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
        case .checking: line(Text("Looking for a new version…"))
        case .current: line(Text("This is the newest version."))
        case .downloading(let build): line(Text("Downloading PoyoNotes \(center.name(of: build))…"))
        case .failed(let why): line(Text(why), color: .tomato)
        case .ready(let build):
            if let obstacle = center.obstacle {
                line(Text(verbatim: String(localized: "PoyoNotes \(center.name(of: build)) is ready.") + " " + obstacle))
            } else {
                if center.isWindowed { line(Text(verbatim: center.howInWindow)) }
                if center.isSigned { line(Text(verbatim: center.howSigned)) }
                offered(build)
            }
        }
    }

    @ViewBuilder
    private func offered(_ build: Int) -> some View {
        if center.isListedTwice { line(Text("Another LiveContainer lists this app too. Close it in the app switcher before you update.")) }
        SettingsActionRow(title: center.isSigned ? "Install \(center.name(of: build))…" : "Close and Update to \(center.name(of: build))", systemImage: "arrow.down.app", isBusy: center.isInstalling) {
            Task { message = await center.installNow() }
        }
        .disabled(center.isInstalling)
        .accessibilityIdentifier("settings.updates.install")
    }

    private func line(_ text: Text, color: Color = .textSecondary) -> some View {
        text.font(.subheadline).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.updates.status")
            .settingsRow()
    }
}
