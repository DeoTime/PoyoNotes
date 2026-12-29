import Foundation
import Observation
import Security
import UIKit
import os

extension SettingsKey {
    static let serverRecordings = "serverIncludesRecordings"
    static let serverLastSent = "serverLastSent"
}

/// Where the pairing is kept: this device's Keychain, or what a test stands in for it.
struct ServerVault: Sendable {
    var read: @Sendable () -> Data?
    /// False when it was refused.
    var write: @Sendable (Data) -> Bool
    var remove: @Sendable () -> Void

    static let keychain = ServerVault {
        var query = ServerVault.item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess ? found as? Data : nil
    } write: { data in
        SecItemDelete(ServerVault.item as CFDictionary)
        var item = ServerVault.item
        item[kSecValueData as String] = data
        // Readable while the device is locked, so what was written last still goes as the app is left.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    } remove: {
        _ = SecItemDelete(ServerVault.item as CFDictionary)
    }

    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "MathNotes.Server", kSecAttrAccount as String: "pairing"]
    }
}

/// Keeps the user's own server up to date with the library: decides when to send, and holds what the server asks. Nothing
/// is sent until this device has been paired with a server in Settings.
@MainActor
@Observable
final class ServerCenter {
    struct Pairing: Codable, Equatable, Sendable {
        var address: URL
        var token: String
        var serverID: String
        var name: String
    }

    /// How a pass ended. One is stopped by letting the server go, or by bringing notebooks back.
    enum Outcome { case done, failed, stopped }

    /// How far bringing notebooks back has got.
    enum Restoring: Equatable {
        case looking, fetching(SyncProgress), adding
    }

    private(set) var pairing: Pairing?
    /// Off when the Keychain refused the pairing, so that it lasts only until the app is closed.
    private(set) var isStored = true
    /// The server has forgotten this device.
    private(set) var needsPairing = false
    private(set) var isSending = false
    /// How far the pass under way has got through the notebooks it sends.
    private(set) var progress: SyncProgress?
    /// When a pass last finished, kept across launches.
    private(set) var lastSent: Date? {
        didSet { defaults.set(lastSent, forKey: SettingsKey.serverLastSent) }
    }
    private(set) var lastError: String?
    /// What the last pass that finished did, and what it asks.
    private(set) var report: ServerReport?
    private(set) var restoring: Restoring?
    /// Whether the sound of recordings and voice notes goes with a notebook's files.
    var includesRecordings: Bool {
        didSet {
            guard includesRecordings != oldValue else { return }
            defaults.set(includesRecordings, forKey: SettingsKey.serverRecordings)
            schedule()
        }
    }

    @ObservationIgnored private let root: StorageRoot
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let vault: ServerVault
    @ObservationIgnored private let send: SolveClient.Send
    @ObservationIgnored private let log = Logger(category: "server")
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// The passes under way: another one follows when something changes meanwhile.
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var running: Task<ServerReport, any Error>?
    @ObservationIgnored private var fetching: Task<URL, any Error>?
    /// Set by Cancel, which can come before there is anything to fetch or after all of it is here.
    @ObservationIgnored private var isRestoreStopped = false
    @ObservationIgnored private var wantsAnotherPass = false
    /// How the last pass ended, once `sendNow` has returned.
    @ObservationIgnored private(set) var outcome = Outcome.stopped
    /// When the first change not yet sent was made, so that writing without a pause doesn't put sending off for good.
    @ObservationIgnored private var waitingSince: ContinuousClock.Instant?
    /// Nothing goes before this while a notebook is being written in.
    @ObservationIgnored private var quietUntil: ContinuousClock.Instant?
    /// After a failure nothing is tried before this, unless it is asked for.
    @ObservationIgnored private var retryAt: ContinuousClock.Instant?
    @ObservationIgnored private var failures = 0
    /// What the user said about the questions in `report`, for the next pass.
    @ObservationIgnored private var answers = ServerSync.Options()

    /// The library's word on whether a notebook is locked.
    @ObservationIgnored var isLocked: @MainActor (UUID) -> Bool = { _ in false }
    /// Takes a notebook in hand while it is copied, and lets it go. Nil while it is busy.
    @ObservationIgnored var hold: @MainActor (UUID) -> NotebookPackage?
    @ObservationIgnored var release: @MainActor (UUID) -> Void = { _ in }
    /// Adds a backup made from the server's files to the library.
    @ObservationIgnored var takeBackup: (@MainActor (URL) async throws -> LibraryBackup.Summary)?

    /// Another server was connected, or this one let go.
    @ObservationIgnored var onPairingChanged: @MainActor () -> Void = {}
    /// Notebooks are no longer being brought back.
    @ObservationIgnored var onRestoreEnded: @MainActor () -> Void = {}

    init(root: StorageRoot, defaults: UserDefaults = .standard, vault: ServerVault = .keychain, send: @escaping SolveClient.Send = ServerClient.overHTTPS) {
        self.root = root
        self.defaults = defaults
        self.vault = vault
        self.send = send
        hold = { NotebookPackage(root: root, id: $0) }
        includesRecordings = defaults.bool(forKey: SettingsKey.serverRecordings)
        lastSent = defaults.object(forKey: SettingsKey.serverLastSent) as? Date
        // A UI test's library is never sent anywhere.
        if !LaunchOptions.usesTestStorage { pairing = vault.read().flatMap { try? JSONDecoder().decode(Pairing.self, from: $0) } }
    }

    private func client(_ pairing: Pairing) -> ServerClient { ServerClient(base: pairing.address, token: pairing.token, send: send) }

    /// What asks the server for PDFs from a computer. Nil while there is none to ask, or notebooks are being brought back.
    var inboxClient: ServerClient? { canSend ? pairing.map(client) : nil }

    /// The app as the server has it signed, for iPadOS to install. Nil when it has none.
    func signedApp() async throws -> SignedApp? {
        guard let pairing else { throw ServerError.notPaired }
        return try await client(pairing).signedApp()
    }

    // MARK: Pairing

    /// Trades the code the server shows for a token of this device's own.
    func pair(_ typed: String, code: String) async throws {
        guard let address = ServerClient.address(typed) else { throw ServerError.badAddress }
        guard !ServerClient.code(code).isEmpty else { throw ServerError.badCode }
        let paired = try await ServerClient(base: address, token: nil, send: send)
            .pair(code: code, device: ServerDevice(id: root.deviceID.lowercased(), name: UIDevice.current.name))
        halt()
        let made = Pairing(address: address, token: paired.token, serverID: paired.server.id, name: paired.server.name)
        isStored = (try? JSONEncoder().encode(made)).map(vault.write) ?? false
        pairing = made
        needsPairing = false
        report = nil
        schedule(after: .zero)
        onPairingChanged()
    }

    /// Forgets the server. What it was sent stays there.
    func disconnect() {
        halt()
        vault.remove()
        pairing = nil
        isStored = true
        needsPairing = false
        report = nil
        lastSent = nil
        onPairingChanged()
    }

    private func halt() {
        pending?.cancel()
        pending = nil
        running?.cancel()
        wantsAnotherPass = false
        waitingSince = nil
        quietUntil = nil
        retryAt = nil
        failures = 0
        lastError = nil
        answers = ServerSync.Options()
    }

    // MARK: When

    /// A change waits no longer than this, however often others follow it.
    static let longestWait: Duration = .seconds(120)

    private var canSend: Bool { pairing != nil && !needsPairing && restoring == nil }

    /// Whether something changed that hasn't gone yet, or is on its way.
    var hasWaiting: Bool { pending != nil || sending != nil }

    /// Sends a little later, so a burst of changes goes together.
    func schedule(after delay: Duration = .seconds(4)) { plan(for: ContinuousClock.now + delay) }

    /// An open notebook was saved: it goes once the writing has paused.
    func sendSoon() {
        let quiet = ContinuousClock.now + .seconds(20)
        quietUntil = quiet
        plan(for: quiet)
    }

    private func plan(for wanted: ContinuousClock.Instant) {
        guard canSend else { return }
        let since = waitingSince ?? ContinuousClock.now
        waitingSince = since
        let settled = min(max(wanted, quietUntil ?? wanted), since + Self.longestWait)
        let due = max(settled, retryAt ?? settled)
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            await self.sendNow(asked: false)
        }
    }

    /// How long to wait after the `count`th failure in a row: 30 seconds, doubling to 15 minutes, or longer when the server says so.
    nonisolated static func backoff(after count: Int, asked: Int? = nil) -> Duration {
        let own = min(30 << min(max(count - 1, 0), 5), 900)
        return .seconds(max(own, min(asked ?? 0, 3600)))
    }

    /// Sends what has changed. `asked` is the user's own word, which doesn't wait out a failure.
    func sendNow(asked: Bool = true) async {
        guard canSend else {
            outcome = .stopped
            return
        }
        // Before the delay is looked at, so that leaving the app waits for a pass that was asked for during one.
        if let sending {
            wantsAnotherPass = true
            return await sending.value
        }
        if !asked, let retryAt, retryAt > ContinuousClock.now { return plan(for: retryAt) }
        pending?.cancel()
        pending = nil
        isSending = true
        let task = Task {
            repeat {
                wantsAnotherPass = false
                waitingSince = nil
                quietUntil = nil
                await pass()
            } while wantsAnotherPass && canSend && lastError == nil
            // The one asked for since never ran, so what it was for may not have gone.
            if wantsAnotherPass, outcome == .done { outcome = .stopped }
            isSending = false
            progress = nil
            sending = nil
        }
        sending = task
        await task.value
    }

    private func pass() async {
        outcome = .stopped
        guard let pairing else { return }
        var chosen = answers
        chosen.includesRecordings = includesRecordings
        chosen.evenHighlights = EvenHighlights.isOn
        let options = chosen, root = root, client = self.client(pairing), isLocked = isLocked, hold = hold, release = release
        let advance: @Sendable (SyncProgress) -> Void = { [weak self] step in Task { @MainActor in self?.advance(step) } }
        progress = nil
        let task = Task.detached(priority: .utility) {
            try await ServerSync(root: root, client: client, options: options, isLocked: { await isLocked($0) }, hold: { await hold($0) },
                                 release: { await release($0) }, progress: advance).run()
        }
        running = task
        defer { running = nil }
        do {
            let done = try await task.value
            guard self.pairing == pairing else { return }
            outcome = .done
            report = done
            lastSent = .now
            lastError = nil
            failures = 0
            retryAt = nil
            settle(options, done)
            // One that was busy is looked at again before long, with nothing else to say it is free.
            if !done.waiting.isEmpty { schedule(after: .seconds(60)) }
        } catch is CancellationError {
            // Whoever stopped it decides what follows.
        } catch {
            guard self.pairing == pairing else { return }
            log.error("sending to the server failed: \(error.localizedDescription)")
            outcome = .failed
            lastError = error.localizedDescription
            if error as? ServerError == .notPaired {
                needsPairing = true
                return
            }
            failures += 1
            let asked: Int? = switch error as? ServerError {
            case .busy(let seconds)?, .limited(let seconds)?: seconds
            default: nil
            }
            let retry = ContinuousClock.now + Self.backoff(after: failures, asked: asked)
            retryAt = retry
            plan(for: retry)
        }
    }

    /// An answer has been acted on, unless its notebook was busy or couldn't be sent.
    private func settle(_ given: ServerSync.Options, _ report: ServerReport) {
        let left = Set(report.waiting + report.failed.compactMap(\.id))
        answers.lettingGo.subtract(given.lettingGo.subtracting(left))
        answers.forgetting.subtract(given.forgetting)
        answers.keeping.subtract(given.keeping.subtracting(left))
        if given.replacingLibrary { answers.replacingLibrary = false }
    }

    /// Steps can reach the main actor out of order: one behind the last shown is dropped.
    private func advance(_ step: SyncProgress) {
        guard isSending else { return }
        if let progress, progress.total == step.total, progress.done > step.done { return }
        progress = step
    }

    // MARK: Answers

    /// The notebooks that went missing here were deleted, and the server deletes them too.
    func deleteHeld() async {
        answers.lettingGo.formUnion(report?.held ?? [])
        await sendNow()
    }

    /// The server keeps them, and isn't asked about them again.
    func keepHeld() async {
        answers.forgetting.formUnion(report?.held ?? [])
        await sendNow()
    }

    /// This device's version replaces the other on the server, which keeps the older one for a while.
    func keepMine(_ id: UUID) async {
        answers.keeping.insert(id)
        await sendNow()
    }

    /// The other device's version comes into the library as a copy, and then this device's replaces it on the server.
    func bringInOther(_ id: UUID) async throws -> LibraryBackup.Summary {
        let copies = try await look(only: id)
        guard !copies.notebooks.isEmpty else { throw ServerError.notFound }
        let summary = try await restore(copies)
        answers.keeping.insert(id)
        await sendNow()
        return summary
    }

    func replaceLibrary() async {
        answers.replacingLibrary = true
        await sendNow()
    }

    // MARK: Bringing back

    /// What the server has, for the user to look over before anything is fetched.
    func look(only id: UUID? = nil) async throws -> ServerCopies {
        guard let pairing, restoring == nil else { throw ServerError.notPaired }
        restoring = .looking
        defer { finishRestoring() }
        return try await ServerRestore.copies(from: client(pairing), only: id)
    }

    /// Fetches the notebooks and adds them to the library as a backup is: nothing here is replaced.
    func restore(_ copies: ServerCopies) async throws -> LibraryBackup.Summary {
        guard let pairing, let takeBackup, restoring == nil else { throw ServerError.notPaired }
        restoring = .fetching(SyncProgress(done: 0, total: copies.blobs.count))
        isRestoreStopped = false
        defer { finishRestoring() }
        // Nothing is sent of a library that is being filled.
        pending?.cancel()
        pending = nil
        running?.cancel()
        await sending?.value
        guard !isRestoreStopped else { throw CancellationError() }
        let root = root, client = self.client(pairing)
        let advance: @Sendable (SyncProgress) -> Void = { [weak self] step in Task { @MainActor in self?.advanceFetching(step) } }
        let task = Task.detached(priority: .userInitiated) { try await ServerRestore.backup(of: copies, from: client, root: root, progress: advance) }
        fetching = task
        let archive = try await task.value
        fetching = nil
        defer { ExportFolder.discard([archive]) }
        guard !isRestoreStopped else { throw CancellationError() }
        restoring = .adding
        let summary = try await takeBackup(archive)
        await Task.detached(priority: .utility) { ServerRestore.clear(root) }.value
        // The library's own part came back too, so it is this device's to go on with.
        if !copies.library.isEmpty { answers.replacingLibrary = true }
        return summary
    }

    /// Stops at any point before the notebooks are added. What has been fetched is there for the next try.
    func stopRestoring() {
        isRestoreStopped = true
        fetching?.cancel()
    }

    private func finishRestoring() {
        restoring = nil
        fetching = nil
        schedule()
        onRestoreEnded()
    }

    private func advanceFetching(_ step: SyncProgress) {
        guard case .fetching(let shown) = restoring, step.done >= shown.done else { return }
        restoring = .fetching(step)
    }
}
