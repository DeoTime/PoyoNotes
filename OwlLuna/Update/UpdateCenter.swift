import SwiftUI

/// Keeps the app at the newest build its GitHub project has released, when it runs in LiveContainer. A new build is
/// fetched while the app is open, and takes the app's place when the person says so; it runs from the next opening.
/// Installed by itself, signed by the notes server, it asks that server instead and has iPadOS install the new build.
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

    /// How long a new version runs after the library is up before it is trusted. A notebook is opened again and the search index made meanwhile.
    static let proof = Duration.seconds(15)
    /// How long between looks for a new build that nobody asked for.
    static let pause: TimeInterval = 6 * 3600
    /// The same for the notes server, which is the user's own and is only asked what it has.
    static let signedPause: TimeInterval = 15 * 60
    /// How long Later puts off the question about a build.
    static let putOffFor: TimeInterval = 24 * 3600
    /// Larger than any build, so a wrong address can't fill the iPad.
    static let largest: Int64 = 500_000_000

    private(set) var status = Status.idle
    /// The build that was put back in place of one that wouldn't start.
    private(set) var failedBuild: Int?
    /// The build kept from before the last update made in full screen, to go back to.
    private(set) var previousBuild: Int?
    /// The data folders LiveContainer lost track of, as an update was cut short.
    private(set) var lostFolders: [String] = []

    var isAutomatic: Bool {
        didSet { defaults.set(isAutomatic, forKey: SettingsKey.updatesItself) }
    }

    let build: Int
    /// The versions of the builds there is something to say about.
    private var versions: [Int: String] = [:]
    @ObservationIgnored private let slot: UpdateSlot?
    /// Only outside LiveContainer.
    @ObservationIgnored private let signed: SignedCopy?
    @ObservationIgnored private let feed: URL?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> Data
    @ObservationIgnored private let download: @Sendable (URLRequest) async throws -> URL
    @ObservationIgnored private let open: @MainActor (URL) async -> Bool
    @ObservationIgnored private let host: @MainActor () -> LiveContainerHost
    /// The data folder LiveContainer runs the app with.
    @ObservationIgnored private let home: URL
    @ObservationIgnored private var offering: Task<Void, Never>?
    /// The pen has been down since the app was opened or come back to.
    @ObservationIgnored private var hasWritten = false
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var proving: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// iPadOS is about to be asked to install a new version.
    private(set) var isInstalling = false

    /// Only a build made to be released knows where to look, and only LiveContainer lets the app replace itself. One that the
    /// notes server signed is replaced by iPadOS.
    var isAvailable: Bool { (slot != nil && feed != nil) || signed != nil }

    /// iPadOS installs the new version over this one, from the notes server.
    var isSigned: Bool { signed != nil }
    /// The day it stops opening. A newer version, or the same one signed again, lasts longer.
    var ends: Date? { signed?.ends }
    /// There is no notes server to ask, or it no longer knows this device.
    var needsServer: Bool { signed.map { $0.server() == nil } ?? false }

    /// In a window of its own the app runs beside LiveContainer, which lets it write to nothing beside its folder, and would write
    /// its notes on the old version over the new one's. So LiveContainer is asked to fetch and install the new version itself.
    let isWindowed: Bool
    /// Another LiveContainer that lists this app too, and is open, would do the same.
    private(set) var isListedTwice = false

    init(slot: UpdateSlot? = .current,
         signed: SignedCopy? = .current,
         feed: URL? = (Bundle.main.object(forInfoDictionaryKey: "UpdateFeed") as? String).flatMap(URL.init(string:)),
         isWindowed: Bool = NSClassFromString("LiveProcessHandler") != nil,
         defaults: UserDefaults = .standard,
         home: URL = URL(filePath: getenv("HOME").map { String(cString: $0) } ?? NSHomeDirectory(), directoryHint: .isDirectory),
         fetch: @escaping @Sendable (URLRequest) async throws -> Data = UpdateCenter.fetched,
         download: @escaping @Sendable (URLRequest) async throws -> URL = UpdateCenter.downloaded,
         open: @escaping @MainActor (URL) async -> Bool = UpdateCenter.opened,
         host: @escaping @MainActor () -> LiveContainerHost = { .current }) {
        let signed = slot == nil ? signed : nil
        self.slot = slot
        self.signed = signed
        self.feed = feed?.scheme == "https" ? feed : nil
        self.isWindowed = isWindowed
        self.defaults = defaults
        self.fetch = fetch
        self.download = download
        self.open = open
        self.host = host
        self.home = home
        build = slot.flatMap { UpdateSlot.build(of: $0.live) } ?? signed?.build ?? 0
        isAutomatic = defaults.object(forKey: SettingsKey.updatesItself) as? Bool ?? true
        versions[build] = slot.flatMap { UpdateSlot.version(of: $0.live) } ?? signed?.version
    }

    /// What to call a build: its version, or its number if it is from before there were versions.
    func name(of build: Int) -> String {
        versions[build] ?? String(localized: "build \(build.formatted(.number.grouping(.never)))")
    }

    /// This one in full, for Settings.
    var fullName: String {
        let number = build.formatted(.number.grouping(.never))
        return versions[build].map { "\($0) (\(number))" } ?? number
    }

    // MARK: Launch

    /// Before anything else runs, so a version that stops as it starts is counted.
    static func beginLaunch() {
        guard NSClassFromString("LiveProcessHandler") == nil, let slot = UpdateSlot.current else { return }
        if slot.beginLaunch() { exit(0) }
        guard slot.record.trial != nil else { return }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if !shared.started { slot.leftEarly() } }
        }
    }

    /// The library is up. Every window says so; the first is enough.
    func start() {
        guard isAvailable, !started else { return }
        started = true
        if let slot { start(in: slot) }
        settle()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.proved() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cameBack() }
        }
        if !lostFolders.isEmpty { sayLost() }
        askOrLook()
    }

    private func start(in slot: UpdateSlot) {
        failedBuild = slot.record.failed
        if let failedBuild { versions[failedBuild] = slot.record.failedVersion }
        previousBuild = slot.canGoBack ? UpdateSlot.build(of: slot.previous) : nil
        if let previousBuild { versions[previousBuild] = UpdateSlot.version(of: slot.previous) }
        isListedTwice = Self.isListedTwice(slot.live)
        findLostFolders()
        proving = Task { [weak self] in
            try? await Task.sleep(for: Self.proof)
            if !Task.isCancelled { self?.proved() }
        }
        Task.detached(priority: .utility) { slot.sweep() }
    }

    // MARK: An update cut short

    // LiveContainer writes down which data folders are the app's last of all, so stopped while it replaces the app it opens the new
    // version with a new one. The notebooks are still in the old one, which it takes for unused. Which one that is stays in the
    // settings LiveContainer shares with every app it runs, as a window can't see any data folder but its own.

    private var handOverKey: String { "OwlLunaHandOver." + (slot?.live.lastPathComponent ?? "") }

    private func noteHandOver() {
        let folders = (slot?.dataFolders ?? []).union([home.lastPathComponent])
        host().shared?.set(["folders": folders.sorted(), "build": build, "date": Date.now] as [String: Any], forKey: handOverKey)
    }

    func clearHandOver() {
        host().shared?.removeObject(forKey: handOverKey)
        lostFolders = []
    }

    /// Which of the data folders the app had at the last update are no longer listed as its own.
    func findLostFolders(now: Date = .now) {
        // With the same build as before, LiveContainer is still fetching the new one or was told not to.
        guard let slot, let note = host().shared?.dictionary(forKey: handOverKey), let folders = note["folders"] as? [String],
              let date = note["date"] as? Date, note["build"] as? Int != build else { return }
        let listed = slot.dataFolders
        guard !listed.isEmpty else { return }
        let lost = folders.filter { $0 != home.lastPathComponent && !listed.contains($0) }
        if lost.isEmpty || now.timeIntervalSince(date) >= 30 * 24 * 3600 { clearHandOver() } else { lostFolders = lost }
    }

    var howToFindFolders: String? {
        guard !lostFolders.isEmpty else { return nil }
        let names = lostFolders.joined(separator: ", ")
        return String(localized: "The last update was cut short, and LiveContainer no longer lists every data folder of this app. Your notebooks are still there, in \(names). Close the app. In LiveContainer, open this app's settings, tap Select Unused Containers, choose \(names) and tap Done. Then tap the one you use in the list and set it as the default container. Don't clean unused data folders until they are all back.")
    }

    private func sayLost() {
        Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, let words = self.howToFindFolders else { return }
                guard UIApplication.shared.applicationState == .active, let place = self.placeToAsk(overNotebook: true) else { continue }
                let alert = UIAlertController(title: String(localized: "Your Notebooks Are in Another Folder"), message: words, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localized: "Don't Show Again"), style: .default) { [weak self] _ in self?.clearHandOver() })
                alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
                place.present(alert, animated: true)
                return
            }
        }
    }

    /// This version works: it has run for a while, or it was left in the ordinary way.
    private func proved() {
        proving?.cancel()
        proving = nil
        slot?.launchWorked()
    }

    /// Whether the app is kept where every LiveContainer on the iPad lists it, and there is more than one.
    private static func isListedTwice(_ live: URL) -> Bool {
        isShared(live) && ["livecontainer", "livecontainer2", "livecontainer3"].compactMap { URL(string: "\($0)://") }
            .filter { UIApplication.shared.canOpenURL($0) }.count > 1
    }

    fileprivate static func isShared(_ live: URL) -> Bool {
        guard let home = getenv("LC_HOME_PATH").map({ String(cString: $0) }) else { return false }
        let own = URL(filePath: home).appending(path: "Documents/Applications").resolvingSymlinksInPath().path
        return live.deletingLastPathComponent().resolvingSymlinksInPath().path != own
    }

    /// What was fetched before is still good, if it is newer than this.
    func settle() {
        let waiting: Int, version: String?
        if let slot, !isWindowed {
            waiting = UpdateSlot.build(of: slot.incoming) ?? 0
            version = UpdateSlot.version(of: slot.incoming)
        } else {
            // Whoever installs it fetches it too, so it was only kept in mind.
            waiting = defaults.integer(forKey: SettingsKey.updatesFound)
            version = defaults.string(forKey: SettingsKey.updatesFoundVersion)
        }
        guard waiting > newest else { return }
        versions[waiting] = version
        status = .ready(waiting)
    }

    /// The build a new one has to be newer than.
    private var newest: Int { max(build, slot?.skipped ?? 0) }

    // MARK: Looking

    func lookIfDue(now: Date = .now) {
        guard isAvailable, isAutomatic else { return }
        let last = defaults.object(forKey: SettingsKey.updatesLastLook) as? Date ?? .distantPast
        // A clock set back doesn't put the next look off.
        guard last > now || now.timeIntervalSince(last) >= (isSigned ? Self.signedPause : Self.pause) else { return }
        look(asked: false)
    }

    /// Unasked, GitHub is only reached over Wi-Fi, and what goes wrong is left for the next look.
    func look(asked: Bool = true) {
        guard isAvailable, looking == nil else { return }
        let before = status
        looking = Task {
            defer { looking = nil }
            if asked || before == .idle { status = .checking }
            do {
                try await bringIn(asked: asked)
                defaults.set(Date.now, forKey: SettingsKey.updatesLastLook)
                if !asked { offerSoon() }
            } catch {
                status = asked ? .failed(Self.words(for: error)) : .idle
                // What the server had before can't be installed without it, so then what went wrong is more use.
                if !asked || !isSigned { settle() }
            }
        }
    }

    func finishLooking() async { await looking?.value }

    private static func words(for error: any Error) -> String {
        error is UpdateError || error is ServerError || error is SignedCopyError ? error.localizedDescription : UpdateError.unreachable.localizedDescription
    }

    /// Keeps in mind what the notes server has. iPadOS fetches it once the person says so.
    @discardableResult
    private func askServer(_ signed: SignedCopy) async throws -> SignedApp {
        do {
            let app = try await signed.offer()
            versions[app.build] = app.version
            defaults.set(app.build, forKey: SettingsKey.updatesFound)
            defaults.set(app.version, forKey: SettingsKey.updatesFoundVersion)
            status = app.build > build ? .ready(app.build) : .current
            return app
        } catch SignedCopyError.nothingSigned {
            // Such as when the certificate has ended. What was found before is gone too.
            defaults.removeObject(forKey: SettingsKey.updatesFound)
            if case .ready = status { status = .idle }
            throw SignedCopyError.nothingSigned
        }
    }

    private func bringIn(asked: Bool) async throws {
        if let signed {
            try await askServer(signed)
            return
        }
        guard let feed, let slot else { return }
        let release: UpdateRelease
        do {
            release = try JSONDecoder().decode(UpdateRelease.self, from: await fetch(request(feed, asked: asked)))
        } catch is DecodingError {
            throw UpdateError.notGitHub
        }
        if release.build > build { versions[release.build] = release.version }
        if isWindowed {
            // LiveContainer fetches it once the person says so. Until then it is only kept in mind.
            defaults.set(release.build, forKey: SettingsKey.updatesFound)
            defaults.set(release.version, forKey: SettingsKey.updatesFoundVersion)
            status = release.build > newest ? .ready(release.build) : .current
            return
        }
        // One that has been withdrawn since it was fetched is not put in place.
        if let waiting = UpdateSlot.build(of: slot.incoming), waiting > release.build { try? slot.discard(slot.incoming) }
        guard release.build > newest else {
            status = .current
            return settle()
        }
        if UpdateSlot.build(of: slot.incoming) == release.build {
            status = .ready(release.build)
            return
        }
        guard release.archive.scheme == "https", release.archive.host() == feed.host(), release.size <= Self.largest else { throw UpdateError.notThisApp }
        // Found out before the download, which would only be thrown away.
        if let refusal = slot.refusal() {
            // It would be again, so GitHub isn't asked every time the app is opened.
            defaults.set(Date.now, forKey: SettingsKey.updatesLastLook)
            throw refusal
        }
        status = .downloading(release.build)
        let file = try await download(request(release.archive, asked: asked))
        let installed = build
        do {
            try await Task.detached(priority: .utility) {
                defer { try? FileManager.default.removeItem(at: file) }
                try slot.prepare(file, as: release, over: installed)
            }.value
        } catch {
            // It came whole and was refused, and would be again: it isn't fetched every time the app is opened.
            defaults.set(Date.now, forKey: SettingsKey.updatesLastLook)
            throw error
        }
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

    private func cameBack() {
        hasWritten = false
        askOrLook()
    }

    /// A build that waits is asked about before another is looked for, or it would never be its turn where they come often.
    private func askOrLook() {
        if toOffer() == nil { lookIfDue() }
        offerSoon(overNotebook: true)
    }

    func noteWriting() { hasWritten = true }

    /// Anything that closing now would cut short.
    private var isBusy: Bool {
        let app = AppModel.shared
        return AudioSessionOwner.shared.use != .idle || app.server.isSending || app.server.restoring != nil || app.sync.isSyncing
            || WorkUnderWay.isAny || !DocumentRegistry.shared.openDocuments.allSatisfy(\.canBeSetAside)
    }

    // MARK: Asking

    /// The build to ask about now: one that is ready and wasn't put off within the last day.
    func toOffer(now: Date = .now) -> Int? {
        guard isAvailable, isAutomatic, lostFolders.isEmpty, obstacle == nil, !needsServer, case .ready(let build) = status else { return nil }
        guard defaults.integer(forKey: SettingsKey.updatesPutOff) == build,
              let since = defaults.object(forKey: SettingsKey.updatesPutOffAt) as? Date, since <= now else { return build }
        return now.timeIntervalSince(since) >= Self.putOffFor ? build : nil
    }

    func putOff(_ build: Int, now: Date = .now) {
        defaults.set(build, forKey: SettingsKey.updatesPutOff)
        defaults.set(now, forKey: SettingsKey.updatesPutOffAt)
    }

    /// Asks once the screen has settled and nothing is in the way. An open notebook is only asked over as the app is opened
    /// or come back to, until the pen is first down.
    func offerSoon(overNotebook: Bool = false) {
        guard started, offering == nil || overNotebook else { return }
        offering?.cancel()
        offering = Task { [weak self] in
            var asked = false
            for _ in 0..<10 where !asked {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, !Task.isCancelled else { return }
                asked = offer(overNotebook: overNotebook && !hasWritten)
                if toOffer() == nil, looking == nil { break }
            }
            guard let self else { return }
            offering = nil
            // Not while it asks, as nothing is put in place during a look.
            if !asked { lookIfDue() }
        }
    }

    private func offer(overNotebook: Bool) -> Bool {
        guard let build = toOffer(), looking == nil, !isBusy, UIApplication.shared.applicationState == .active, !isTyping,
              let place = placeToAsk(overNotebook: overNotebook) else { return false }
        let name = self.name(of: build)
        var words = String(localized: "PoyoNotes \(name) is ready. The app closes to update. Then open it from LiveContainer's own list. Your notebooks stay as they are.")
        if isWindowed { words = String(localized: "PoyoNotes \(name) is ready.") + " " + howInWindow }
        if isSigned { words = String(localized: "PoyoNotes \(name) is ready.") + " " + howSigned }
        if isListedTwice { words += "\n\n" + String(localized: "Another LiveContainer lists this app too. Close it in the app switcher before you update.") }
        let alert = UIAlertController(title: String(localized: "Update Available"), message: words, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Later"), style: .cancel) { [weak self] _ in
            self?.putOff(build)
            self?.lookIfDue()
        })
        let update = UIAlertAction(title: isSigned ? String(localized: "Install") : String(localized: "Close and Update"), style: .default) { [weak self] _ in
            Task {
                guard let problem = await self?.installNow() else { return }
                let notice = UIAlertController(title: String(localized: "Updates"), message: problem, preferredStyle: .alert)
                notice.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
                self?.placeToAsk(overNotebook: true)?.present(notice, animated: true)
            }
        }
        alert.addAction(update)
        alert.preferredAction = update
        place.present(alert, animated: true)
        return true
    }

    /// Something is being typed, on a page or in a field.
    private var isTyping: Bool {
        func holdsTyping(_ view: UIView) -> Bool { view.isFirstResponder && view is UITextInput || view.subviews.contains(where: holdsTyping) }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).contains(where: holdsTyping)
    }

    /// The library or the open notebook of the window in front. Nil while something stands over one in any window, as closing
    /// would throw that away: an answer not yet put on the page, a scan, a file waiting to be shared.
    private func placeToAsk(overNotebook: Bool) -> UIViewController? {
        let hasNotebook = !DocumentRegistry.shared.openDocuments.isEmpty
        guard overNotebook || !hasNotebook else { return nil }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        // A notebook itself stands over the library; with Reduce Motion it is drawn in the library's place.
        let covered = hasNotebook && !UIAccessibility.isReduceMotionEnabled
        for window in windows {
            guard let first = window.rootViewController?.presentedViewController else { continue }
            guard covered, [.fullScreen, .overFullScreen].contains(first.modalPresentationStyle), first.presentedViewController == nil,
                  !first.isBeingPresented, !first.isBeingDismissed else { return nil }
        }
        guard let root = windows.first(where: { $0.isKeyWindow && $0.windowScene?.activationState == .foregroundActive })?.rootViewController else { return nil }
        return root.presentedViewController ?? root
    }

    private func saveEverything() async {
        let app = AppModel.shared
        for document in DocumentRegistry.shared.openDocuments { await document.flush() }
        await app.flashcards.flush()
        await app.library.finishWritingShelves()
        await app.library.finishWritingNotebooks()
        await app.activity.flush().value
    }

    /// Asked for in Settings: everything is saved first, and then the app closes. Nil if it did.
    func installNow() async -> String? {
        if let signed { return await installSigned(signed) }
        guard isWindowed else { return await closeAsked { try $0.install() } }
        // Another update would only note the folders there are now.
        if let refusal = obstacle ?? howToFindFolders { return refusal }
        return await closeAsked { [self] _ in
            try await handOver()
            // The pen could go on while LiveContainer was asked, and something else begin. It downloads first, so there is time.
            for _ in 0..<10 where isBusy { try? await Task.sleep(for: .milliseconds(300)) }
            await saveEverything()
        }
    }

    private func installSigned(_ signed: SignedCopy) async -> String? {
        guard !isInstalling else { return nil }
        isInstalling = true
        defer { isInstalling = false }
        do {
            try await makeReadyToClose()
            // The server can take a while to answer, and the pen or a recording could start meanwhile.
            try await openInstaller(signed) { [self] in try await makeReadyToClose() }
        } catch {
            return Self.words(for: error)
        }
        return nil
    }

    private func makeReadyToClose() async throws {
        if AudioSessionOwner.shared.use == .recording { throw SignedCopyError.inTheWay(String(localized: "Stop the recording first.")) }
        await saveEverything()
        guard looking == nil, !isBusy else {
            throw SignedCopyError.inTheWay(String(localized: "Something is still being saved or sent. Try again in a moment."))
        }
    }

    /// Has iPadOS ask whether to install what the server has now, whose address may have changed since it was found.
    /// `prepare` runs last, when it is known that there is something to install.
    func openInstaller(_ signed: SignedCopy, prepare: @MainActor () async throws -> Void = {}) async throws {
        let app = try await askServer(signed)
        guard app.build > build else { throw SignedCopyError.nothingNewer }
        guard let server = signed.server(), let address = app.installer(on: server) else { throw SignedCopyError.notOpened }
        try await prepare()
        guard await open(address) else { throw SignedCopyError.notOpened }
        // It isn't asked about again while iPadOS downloads it.
        putOff(app.build)
    }

    /// What happens after Install, when iPadOS does it.
    var howSigned: String {
        String(localized: "iPadOS asks once more, downloads it and puts it in this one's place, which closes the app. Wait for that before you write on. Your notebooks stay as they are.")
    }

    func goBack() async -> String? {
        guard !isWindowed else { return nil }
        return await closeAsked { try $0.goBack() }
    }

    /// What happens after Close and Update in a window. LiveContainer lists each copy of an app by the name of its folder.
    var howInWindow: String {
        let name = slot?.live.lastPathComponent ?? ""
        return String(localized: "The app closes, and LiveContainer downloads the new build. When it asks, tap “\(name)”, not “Install as new”. Keep LiveContainer open until it is done, then open the app again. If it doesn't ask, open its main window and update again. Your notebooks stay as they are.")
    }

    /// Why LiveContainer can't be asked from this window, nil when it can.
    var obstacle: String? {
        guard isWindowed else { return nil }
        let host = self.host()
        // Only the first one installs apps, and it may not know of the data folders another one has made. Nor does it let a data
        // folder that a shared app lost be chosen again.
        if host.isShared || !host.isFirst {
            return String(localized: "An app that is shared between LiveContainers, or in another one than the first, can't be updated in a window. Open it full screen from LiveContainer's list and update it there.")
        }
        // It would open the old version again while that is being replaced.
        if host.restartsApps {
            return String(localized: "LiveContainer is set to restart apps that close, so this one can't be updated in a window. Turn off “Restart app automatically after termination” in LiveContainer's settings, or open the app full screen and update it there.")
        }
        return nil
    }

    /// Has LiveContainer fetch the newest release and put it in this app's place, as it does with an .ipa opened by hand: it asks
    /// which app to replace, and takes the data folders and settings of that one over. The app has to close before that.
    func handOver() async throws {
        guard let feed, let address = Self.installer(beside: feed) else { throw UpdateError.notOpened }
        noteHandOver()
        guard await open(address) else {
            clearHandOver()
            throw UpdateError.notOpened
        }
    }

    /// The .ipa is beside update.json in every release. Only the first LiveContainer installs apps, whichever this one runs in.
    static func installer(beside feed: URL) -> URL? {
        var address = URLComponents()
        address.scheme = "livecontainer"
        address.host = "install"
        address.queryItems = [URLQueryItem(name: "url", value: feed.deletingLastPathComponent().appending(path: "MathNotes.ipa").absoluteString)]
        return address.url
    }

    /// Whether another app took the address. No answer is taken for a yes, as LiveContainer may be about to replace this app.
    static func opened(_ address: URL) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let answer = FirstAnswer(continuation)
            UIApplication.shared.open(address, options: [:]) { isOpen in answer.give(isOpen) }
            Task {
                try? await Task.sleep(for: .seconds(5))
                answer.give(true)
            }
        }
    }

    private func closeAsked(_ change: @MainActor (UpdateSlot) async throws -> Void) async -> String? {
        if AudioSessionOwner.shared.use == .recording { return String(localized: "Stop the recording first.") }
        proved()
        await saveEverything()
        guard looking == nil, !isBusy else { return String(localized: "Something is still being saved or sent. Try again in a moment.") }
        guard let slot else { return nil }
        do { try await change(slot) } catch { return error.localizedDescription }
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

/// What LiveContainer says of itself, through methods it adds to UserDefaults in every app it runs.
struct LiveContainerHost {
    /// The first LiveContainer on the iPad, which is the one that installs apps.
    var isFirst = true
    /// The app is kept where every LiveContainer lists it.
    var isShared = false
    /// An app that closes in a window is opened again at once.
    var restartsApps = false
    /// The settings every LiveContainer and the apps in its windows can read.
    var shared: UserDefaults?

    @MainActor static var current: LiveContainerHost {
        let scheme = ask("lcAppUrlScheme") as? String, shared = ask("lcSharedDefaults") as? UserDefaults
        return LiveContainerHost(isFirst: !["livecontainer2", "livecontainer3"].contains(scheme),
                                 isShared: UpdateCenter.isShared(Bundle.main.bundleURL),
                                 // Not in windows of the system's own, which are mode 1.
                                 restartsApps: shared?.integer(forKey: "LCMultitaskMode") != 1
                                     && ["LCSkipTerminatedScreen", "LCRestartTerminatedApp"].allSatisfy { shared?.bool(forKey: $0) == true },
                                 shared: shared)
    }

    private static func ask(_ name: String) -> AnyObject? {
        typealias Getter = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let selector = NSSelectorFromString(name)
        guard let method = class_getClassMethod(UserDefaults.self, selector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)(UserDefaults.self, selector)?.takeUnretainedValue()
    }
}

/// Lets only the first of two answers through.
@MainActor
private final class FirstAnswer {
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }

    func give(_ answer: Bool) {
        continuation?.resume(returning: answer)
        continuation = nil
    }
}
