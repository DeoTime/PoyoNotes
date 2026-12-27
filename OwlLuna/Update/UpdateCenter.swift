import SwiftUI

/// Keeps the app at the newest build its GitHub project has released, when it runs in LiveContainer. A new build is
/// fetched while the app is open and takes the app's place once the app has been left alone; it runs from the next opening.
@MainActor
@Observable
final class UpdateCenter {
    static let shared = UpdateCenter()

    enum Status: Equatable {
        case idle, checking, current
        case downloading(Int)
        case ready(Int)
        case failed(String)
    }

    /// How long the app is out of sight before it closes to take an update. iPadOS gives it about 30 seconds.
    static let leftAlone = Duration.seconds(15)
    /// How long between looks for a new build that nobody asked for.
    static let pause: TimeInterval = 6 * 3600
    /// Larger than any build, so a wrong address can't fill the iPad.
    static let largest: Int64 = 500_000_000

    private(set) var status = Status.idle
    /// The build that was put back in place of one that wouldn't start.
    private(set) var failedBuild: Int?
    private(set) var canGoBack = false

    var isAutomatic: Bool {
        didSet { defaults.set(isAutomatic, forKey: SettingsKey.updatesItself) }
    }

    let build: Int
    @ObservationIgnored private let slot: UpdateSlot?
    @ObservationIgnored private let feed: URL?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> Data
    @ObservationIgnored private let download: @Sendable (URLRequest) async throws -> URL
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var started = false

    /// Only a build made to be released knows where to look, and only LiveContainer lets the app replace itself.
    var isAvailable: Bool { slot != nil && feed != nil }

    /// In a window of its own the app runs beside LiveContainer, which would write its notes on the old version over the new one's.
    let isWindowed: Bool

    init(slot: UpdateSlot? = .current,
         feed: URL? = (Bundle.main.object(forInfoDictionaryKey: "UpdateFeed") as? String).flatMap(URL.init(string:)),
         isWindowed: Bool = NSClassFromString("LiveProcessHandler") != nil,
         defaults: UserDefaults = .standard,
         fetch: @escaping @Sendable (URLRequest) async throws -> Data = UpdateCenter.fetched,
         download: @escaping @Sendable (URLRequest) async throws -> URL = UpdateCenter.downloaded) {
        self.slot = slot
        self.feed = feed?.scheme == "https" ? feed : nil
        self.isWindowed = isWindowed
        self.defaults = defaults
        self.fetch = fetch
        self.download = download
        build = slot.flatMap { UpdateSlot.build(of: $0.live) } ?? 0
        isAutomatic = defaults.object(forKey: SettingsKey.updatesItself) as? Bool ?? true
    }

    // MARK: Launch

    /// Before anything else runs, so a version that stops as it starts is counted.
    static func beginLaunch() {
        guard NSClassFromString("LiveProcessHandler") == nil, let slot = UpdateSlot.current, slot.beginLaunch() else { return }
        exit(0)
    }

    /// The library is up: this version works. Every window says so; the first is enough.
    func start() {
        guard isAvailable, !started, let slot else { return }
        started = true
        slot.launchWorked()
        failedBuild = slot.record.failed
        canGoBack = UpdateSlot.build(of: slot.previous) != nil
        settle()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wentAway() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cameBack() }
        }
        lookIfDue()
    }

    /// What was fetched before is still good, if it is newer than this.
    private func settle() {
        guard let slot, let waiting = UpdateSlot.build(of: slot.incoming), waiting > newest else { return }
        status = .ready(waiting)
    }

    /// The build a new one has to be newer than.
    private var newest: Int { max(build, slot?.record.skipped ?? 0) }

    // MARK: Looking

    func lookIfDue(now: Date = .now) {
        guard isAvailable, isAutomatic else { return }
        let last = defaults.object(forKey: SettingsKey.updatesLastLook) as? Date ?? .distantPast
        // A clock set back doesn't put the next look off.
        guard last > now || now.timeIntervalSince(last) >= Self.pause else { return }
        look(asked: false)
    }

    /// Unasked, only over Wi-Fi, and what goes wrong is left for the next look.
    func look(asked: Bool = true) {
        guard isAvailable, looking == nil else { return }
        let before = status
        looking = Task {
            defer { looking = nil }
            if asked || before == .idle { status = .checking }
            do {
                try await bringIn(asked: asked)
                defaults.set(Date.now, forKey: SettingsKey.updatesLastLook)
            } catch {
                status = asked ? .failed((error as? UpdateError ?? .unreachable).localizedDescription) : .idle
                settle()
            }
        }
    }

    func finishLooking() async { await looking?.value }

    private func bringIn(asked: Bool) async throws {
        guard let feed, let slot else { return }
        let release: UpdateRelease
        do {
            release = try JSONDecoder().decode(UpdateRelease.self, from: await fetch(request(feed, asked: asked)))
        } catch is DecodingError {
            throw UpdateError.damaged
        }
        guard release.build > newest else {
            status = .current
            return settle()
        }
        if UpdateSlot.build(of: slot.incoming) == release.build {
            status = .ready(release.build)
            return
        }
        guard release.archive.scheme == "https", release.archive.host() == feed.host(), release.size <= Self.largest else { throw UpdateError.notThisApp }
        status = .downloading(release.build)
        let file = try await download(request(release.archive, asked: asked))
        let installed = build
        try await Task.detached(priority: .utility) {
            defer { try? FileManager.default.removeItem(at: file) }
            try slot.prepare(file, as: release, over: installed)
        }.value
        status = .ready(release.build)
    }

    private func request(_ url: URL, asked: Bool) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.allowsExpensiveNetworkAccess = asked
        request.allowsConstrainedNetworkAccess = asked
        return request
    }

    nonisolated static func fetched(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.unreachable }
        return data
    }

    nonisolated static func downloaded(_ request: URLRequest) async throws -> URL {
        let (file, response) = try await URLSession.shared.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw UpdateError.unreachable
        }
        return file
    }

    // MARK: Taking the app's place

    private func wentAway() {
        guard isAutomatic, !isWindowed, case .ready = status, leaving == nil else { return }
        leaving = UIApplication.shared.withBackgroundTime("Update") { [weak self] in
            try? await Task.sleep(for: Self.leftAlone)
            guard let self, !Task.isCancelled, UIApplication.shared.applicationState == .background, !isBusy else { return }
            try? close { try $0.install() }
        }
    }

    private func cameBack() {
        leaving?.cancel()
        leaving = nil
        lookIfDue()
    }

    /// Anything that closing now would cut short.
    private var isBusy: Bool {
        let app = AppModel.shared
        return AudioSessionOwner.shared.use != .idle || app.server.isSending || app.server.restoring != nil || app.sync.isSyncing
            || !DocumentRegistry.shared.openDocuments.allSatisfy(\.canBeSetAside)
    }

    /// Asked for in Settings: everything is saved first, and then the app closes. Nil if it did.
    func installNow() async -> String? { await closeAsked { try $0.install() } }
    func goBack() async -> String? { await closeAsked { try $0.goBack() } }

    private func closeAsked(_ change: (UpdateSlot) throws -> Void) async -> String? {
        guard !isWindowed else { return nil }
        if AudioSessionOwner.shared.use == .recording { return String(localized: "Stop the recording first.") }
        for document in DocumentRegistry.shared.openDocuments { await document.flush() }
        AppModel.shared.activity.flush()
        guard !isBusy else { return String(localized: "Something is still being saved or sent. Try again in a moment.") }
        do { try close(change) } catch { return error.localizedDescription }
        return nil
    }

    private func close(_ change: (UpdateSlot) throws -> Void) throws {
        guard let slot else { return }
        try change(slot)
        exit(0)
    }

    /// That a version was given up has been said.
    func clearFailure() {
        guard let slot else { return }
        var record = slot.record
        record.failed = nil
        try? slot.save(record)
        failedBuild = nil
    }
}
