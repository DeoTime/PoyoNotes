import SwiftUI

/// Sync Now: saves what is open, sends it to the user's server and brings in the PDFs that wait there, both at once and without
/// the pauses they have by themselves.
@MainActor
@Observable
final class SyncNow {
    /// What came of it, for the slip.
    struct News: Equatable {
        let id = UUID()
        var message: String
        /// The PDF that came in meanwhile, for the slip to open.
        var notebook: UUID?
        /// It didn't all go, so it stays until it is closed.
        var isTrouble = false
    }

    private enum Fetched: Equatable { case done, stopped, failed(String) }

    private(set) var isRunning = false
    /// Nil while nothing was said. PDFs that came in have a slip of their own.
    private(set) var news: News?

    @ObservationIgnored private let server: ServerCenter
    @ObservationIgnored private let inbox: ServerInbox
    /// Saves what is open, and says whether all of it was.
    @ObservationIgnored private let save: @MainActor () async -> Bool

    init(server: ServerCenter, inbox: ServerInbox, save: @escaping @MainActor () async -> Bool) {
        self.server = server
        self.inbox = inbox
        self.save = save
        inbox.onAsked = { [weak self] in
            guard let self else { return .failed }
            return await self.answer()
        }
    }

    /// Whether there is a server to sync with.
    var isOffered: Bool { server.pairing != nil && !server.needsPairing }
    var isBusy: Bool { isRunning || server.restoring != nil }

    func run() async {
        guard isOffered, !isBusy else { return }
        isRunning = true
        defer { isRunning = false }
        let last = inbox.arrival
        let fetching = Task { await fetch() }
        let isSaved = await save()
        await server.sendNow()
        let outcome = server.outcome
        var fetched = await fetching.value
        // Sending can take minutes, and the server may have been out of reach for a moment only.
        // Not once the app was left, which has the inbox start afresh on coming back.
        if case .failed = fetched, outcome == .done, inbox.isAsking { fetched = await fetch() }
        // PDFs that came in have said so by now. What follows takes their slip's place, so it says it too.
        let arrival = inbox.arrival == last ? nil : inbox.arrival
        if let trouble = problem(isSaved: isSaved, outcome: outcome, fetched: fetched) {
            say(News(message: [arrival?.message, trouble].compactMap { $0 }.joined(separator: ". "), notebook: arrival?.notebook, isTrouble: true))
        } else if arrival == nil, outcome == .done, fetched == .done {
            say(News(message: String(localized: "Everything is up to date")))
        }
        // One that was stopped has nothing to say.
    }

    private func fetch() async -> Fetched {
        do {
            try await inbox.checkNow()
            return .done
        } catch is CancellationError {
            return .stopped
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Asked for on a computer, which is told what came of it. Nothing is said here, and its PDFs come by themselves.
    private func answer() async -> ServerClient.SyncProblem? {
        let isSaved = await save()
        await server.sendNow()
        if !isSaved { return .unsaved }
        guard server.outcome == .done, let report = server.report else { return .failed }
        return report.needsLook ? .look : report.waiting.isEmpty ? nil : .busy
    }

    /// What didn't go, the worst of it. Nil when all of it did, or when it was stopped.
    private func problem(isSaved: Bool, outcome: ServerCenter.Outcome, fetched: Fetched) -> String? {
        if !isSaved { return String(localized: "Your latest changes couldn't be saved, so they weren't sent. Try again in a moment.") }
        if outcome == .stopped { return nil }
        if outcome == .failed, let error = server.lastError { return error }
        if case .failed(let error) = fetched { return error }
        guard outcome == .done, let report = server.report else { return nil }
        if report.needsLook { return String(localized: "Some of it didn't sync. Settings › Server says what.") }
        let count = report.waiting.count
        return count > 0 ? String(localized: "\(count) notebooks are in use and will be sent later") : nil
    }

    private func say(_ new: News) {
        AccessibilityNotification.Announcement(new.message).post()
        news = new
    }
}

private extension ServerReport {
    /// Whether something failed, or waits for an answer in Settings.
    var needsLook: Bool { !failed.isEmpty || !held.isEmpty || !conflicts.isEmpty || libraryConflict != nil }
}

/// In the library's bar and the editor's More.
struct SyncNowButton: View {
    let sync: SyncNow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { Task { await sync.run() } } label: {
            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                .symbolEffect(.rotate, isActive: sync.isRunning && !reduceMotion)
        }
        .disabled(sync.isBusy)
        .accessibilityIdentifier("sync.now")
    }
}
