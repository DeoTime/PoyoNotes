import SwiftUI

/// The chapter of Settings about the user's own server: connecting one, what it was last sent, and what it asks.
struct ServerSettingsSection: View {
    @Environment(AppModel.self) private var app: AppModel?

    var body: some View {
        if let app {
            let server = app.server
            SettingsSection("Server", note: "Connect a server of your own to read your notebooks on a computer and keep a backup of them there. PDFs you send from that computer come in as notebooks. It is sent a picture and the words of every page, what was said in transcribed recordings, your flashcards, courses, homework and wrong questions, and the notebooks' files. Whoever runs the server can read all of it. Locked notebooks are never sent, and locking a notebook erases its copy on the server, its backup there included.") {
                if server.pairing != nil, !server.needsPairing {
                    ServerRows(server: server, syncNow: app.syncNow)
                } else {
                    ServerPairing(server: server)
                }
            }
        }
    }
}

// MARK: Connecting

/// Where the address and the code from the server are typed.
private struct ServerPairing: View {
    let server: ServerCenter
    @State private var address = ""
    @State private var code = ""
    @State private var isConnecting = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            if let failure = failure ?? (server.needsPairing ? server.lastError : nil) {
                Text(failure).font(.footnote).foregroundStyle(Color.tomato).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.server.error")
            }
            ServerField(title: "Server Address", example: "https://notes.example.com", text: $address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("settings.server.address")
            HStack(spacing: Space.x3) {
                ServerField(title: "Pairing Code", example: "ABCD-1234", text: $code)
                    .textInputAutocapitalization(.characters)
                    .onSubmit(connect)
                    .accessibilityIdentifier("settings.server.code")
                Button("Connect", action: connect)
                    .buttonStyle(.owlLuna(.primary))
                    .disabled(address.isEmpty || code.isEmpty || isConnecting)
                    .accessibilityIdentifier("settings.server.connect")
            }
        }
        .padding(.vertical, Space.x2)
        .settingsRow()
        .onAppear { if let known = server.pairing { address = known.address.absoluteString } }
        if server.needsPairing {
            SettingsActionRow(title: "Forget This Server", systemImage: "xmark.circle", role: .destructive) { server.disconnect() }
        }
    }

    private func connect() {
        guard !address.isEmpty, !code.isEmpty, !isConnecting else { return }
        isConnecting = true
        failure = nil
        Task {
            defer { isConnecting = false }
            do { try await server.pair(address, code: code) } catch { failure = error.localizedDescription }
        }
    }
}

private struct ServerField: View {
    let title: LocalizedStringKey
    let example: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(verbatim: example).foregroundStyle(Color.textSecondary))
            .autocorrectionDisabled()
            .focused($focused)
            .foregroundStyle(Color.ink)
            .padding(.horizontal, Space.x3)
            .frame(minHeight: 44)
            .well(in: RoundedRectangle.plate, focused: focused)
    }
}

// MARK: Connected

private struct ServerRows: View {
    let server: ServerCenter
    let syncNow: SyncNow
    /// What came of an answer, told here because the question it was given to has gone by then.
    @State private var message: String?

    var body: some View {
        SettingsValueRow(title: "Connected To", value: server.pairing?.name ?? "")
            .notice("Server", message: $message)
        if !server.isStored {
            Text("The connection couldn't be saved on this device. It will be forgotten when the app closes.").serverRow(color: .tomato)
        }
        SettingsActionRow(title: "Sync Now", systemImage: "arrow.triangle.2.circlepath", isBusy: server.isSending || syncNow.isRunning) {
            Task { await syncNow.run() }
        }
        .disabled(syncNow.isBusy)
        .accessibilityIdentifier("settings.server.now")
        ServerStatus(server: server)
        ServerQuestions(server: server) { message = $0 }
        Toggle("Include Recordings", isOn: Bindable(server).includesRecordings)
            .accessibilityIdentifier("settings.server.recordings")
            .settingsRow()
        ServerRestoreRow(server: server)
        ServerDisconnectRow(server: server)
    }
}

/// How the last pass went, and how far the one under way has got.
private struct ServerStatus: View {
    let server: ServerCenter
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let progress = server.progress, progress.total > 1 {
            SyncTicks(title: Text("Sending \(min(progress.done + 1, progress.total)) of \(progress.total) notebooks"), progress: progress)
                .accessibilityIdentifier("settings.server.progress")
                .settingsRow()
        }
        if let error = server.lastError {
            Text(error).serverRow(color: .tomato).accessibilityIdentifier("settings.server.error")
        } else if let date = server.lastSent {
            let when = SyncCenter.formatted(date)
            (isUpToDate ? Text("Up to date. Last sent \(when).") : Text("Last sent \(when)."))
                .serverRow()
                .accessibilityIdentifier("settings.server.status")
        }
        if let report = server.report {
            if report.locked > 0 {
                Text("\(report.locked) locked notebooks aren't sent").serverRow().accessibilityIdentifier("settings.server.locked")
            }
            if !report.waiting.isEmpty { Text("\(report.waiting.count) notebooks are in use and will be sent later").serverRow() }
            ForEach(Array(report.failed.enumerated()), id: \.offset) { _, failure in
                ServerFailureRow(title: failure.id.map { store.record($0)?.title.orUntitled ?? String(localized: "A notebook") }, message: failure.message)
            }
        }
    }

    private var isUpToDate: Bool {
        guard let report = server.report, !server.hasWaiting, !server.isSending else { return false }
        return report.waiting.isEmpty && report.failed.isEmpty && report.held.isEmpty && report.conflicts.isEmpty && report.libraryConflict == nil
    }
}

private struct ServerFailureRow: View {
    /// The notebook's, or nil for the library's own part.
    let title: String?
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            title.map { Text("\($0) wasn't sent") } ?? Text("Courses, homework and wrong questions weren't sent")
            Text(message).font(.subheadline).foregroundStyle(Color.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .settingsRow()
        .accessibilityElement(children: .combine)
    }
}

/// What a pass left for the user to say.
private struct ServerQuestions: View {
    let server: ServerCenter
    let tell: (String) -> Void
    @Environment(LibraryStore.self) private var store
    @State private var confirmingDelete = false

    var body: some View {
        let report = server.report ?? ServerReport()
        if !report.held.isEmpty { held(report.held.count) }
        ForEach(report.conflicts.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
            conflict(id, by: report.conflicts[id] ?? "").disabled(isBusy)
        }
        if let device = report.libraryConflict {
            ServerQuestion(text: device.isEmpty
                ? Text("The courses, homework and wrong questions on the server were sent by another device. They are left as they are until you choose.")
                : Text("The courses, homework and wrong questions on the server were sent by \(device). They are left as they are until you choose.")) {
                Button("Replace with This Device's") { Task { await server.replaceLibrary() } }
            }
            .disabled(isBusy)
        }
    }

    private var isBusy: Bool { server.isSending || server.restoring != nil }

    private func held(_ count: Int) -> some View {
        ServerQuestion(text: Text("\(count) notebooks went missing from this device all at once, which looks like a mistake, so they weren't deleted from the server.")) {
            Button("Keep on Server") { Task { await server.keepHeld() } }
            Button("Delete from Server") { confirmingDelete = true }
        }
        .disabled(isBusy)
        .notice(Text("Delete \(count) notebooks from the server?"), isPresented: $confirmingDelete,
                message: Text("Their pages and backups there are deleted.")) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { Task { await server.deleteHeld() } }
        }
    }

    private func conflict(_ id: UUID, by device: String) -> some View {
        let title = store.record(id)?.title.orUntitled ?? String(localized: "A notebook")
        return ServerQuestion(text: device.isEmpty ? Text("“\(title)” was changed on the server by another device.") : Text("“\(title)” was changed on the server by \(device).")) {
            Button("Keep This Device's") { Task { await server.keepMine(id) } }
            Button("Bring In the Other as a Copy") {
                Task {
                    do { try await tell(server.bringInOther(id).message) } catch { tell(error.localizedDescription) }
                }
            }
        }
    }
}

/// Something to decide, over the buttons that settle it.
private struct ServerQuestion<Answers: View>: View {
    let text: Text
    @ViewBuilder var answers: Answers

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            text.font(.subheadline).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.x2) { answers }
                VStack(alignment: .leading, spacing: 0) { answers }
            }
            .buttonStyle(.owlLuna(.secondary, compact: true))
        }
        .padding(.vertical, Space.x2)
        .settingsRow()
    }
}

private struct ServerDisconnectRow: View {
    let server: ServerCenter
    @State private var isAsking = false

    var body: some View {
        SettingsActionRow(title: "Disconnect…", systemImage: "xmark.circle", role: .destructive) { isAsking = true }
            .accessibilityIdentifier("settings.server.disconnect")
            .notice("Disconnect from the server?", isPresented: $isAsking,
                    message: Text("This device stops sending to it. What the server already has stays there, and a notebook you lock later keeps its copy there.")) {
                Button("Cancel", role: .cancel) {}
                Button("Disconnect", role: .destructive) { server.disconnect() }
            }
    }
}

// MARK: Bringing back

private struct ServerRestoreRow: View {
    let server: ServerCenter
    @State private var copies: FoundCopies?
    /// Told once the sheet has gone.
    @State private var outcome: String?
    @State private var message: String?

    struct FoundCopies: Identifiable {
        let id = UUID()
        let copies: ServerCopies
    }

    var body: some View {
        SettingsActionRow(title: "Restore from Server…", systemImage: "arrow.counterclockwise", isBusy: server.restoring == .looking, action: look)
            .disabled(server.restoring != nil)
            .accessibilityIdentifier("settings.server.restore")
            .sheet(item: $copies, onDismiss: { message = outcome }) { found in
                ServerRestoreSheet(server: server, copies: found.copies) { said in
                    // It may have been closed while the last of it was added.
                    if copies == nil { message = said } else { outcome = said }
                }
                .presentationCornerRadius(Radius.sheet)
                .appModels()
            }
            .notice("Server", message: $message)
    }

    private func look() {
        outcome = nil
        Task {
            do {
                let found = try await server.look()
                if found.notebooks.isEmpty { message = String(localized: "There are no notebooks on the server to bring back.") } else { copies = FoundCopies(copies: found) }
            } catch is CancellationError {
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

/// The notebooks the server has, looked over before they are fetched.
private struct ServerRestoreSheet: View {
    let server: ServerCenter
    let copies: ServerCopies
    let finished: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Ledger {
                Section {
                    ForEach(copies.notebooks) { row($0) }
                } footer: {
                    Text("Notebooks missing from this device are added. One that differs from yours comes in beside it as a copy, and nothing is replaced. Recordings are only there if they were sent.")
                }
            }
            .background(Color.surface)
            .safeAreaInset(edge: .bottom, spacing: 0) { foot }
            .navigationTitle("Restore from Server")
            .barGround(.surface)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        server.stopRestoring()
                        dismiss()
                    }
                    .buttonStyle(.owlLuna(.secondary, inBar: true))
                    // Adding them to the library can't be stopped half-way.
                    .disabled(server.restoring == .adding)
                }
                .boardBackground()
            }
        }
        .interactiveDismissDisabled(server.restoring != nil)
        .notice("Server", message: $failure)
    }

    private func row(_ notebook: ServerCopies.Notebook) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(notebook.title.orUntitled).font(.headline).foregroundStyle(Color.ink)
            HStack(spacing: Space.x2) {
                if let date = notebook.modifiedAt { Text(SyncCenter.formatted(date)) }
                if notebook.isTrashed { Text("Recently Deleted") }
            }
            .font(.subheadline)
            .foregroundStyle(Color.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var foot: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            switch server.restoring {
            case .fetching(let progress): SyncTicks(title: Text("Fetching file \(min(progress.done + 1, progress.total)) of \(progress.total)"), progress: progress)
            case .adding: Text("Adding the notebooks to your library").font(.subheadline).foregroundStyle(Color.textSecondary)
            case .looking, nil: Text("\(copies.notebooks.count) notebooks, \(Int64(copies.size).formatted(.byteCount(style: .file)))").font(.subheadline).foregroundStyle(Color.textSecondary)
            }
            Button("Restore", action: restore)
                .buttonStyle(.owlLuna(.primary))
                .disabled(server.restoring != nil)
                .accessibilityIdentifier("server.restore.start")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.x4)
        .background(Color.surface)
    }

    private func restore() {
        Task {
            do {
                let summary = try await server.restore(copies)
                finished(summary.message)
                dismiss()
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

private extension Text {
    @MainActor func serverRow(color: Color = .textSecondary) -> some View {
        font(.subheadline).foregroundStyle(color).settingsRow()
    }
}
