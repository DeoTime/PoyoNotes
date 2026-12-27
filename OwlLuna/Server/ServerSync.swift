import Foundation
import PencilKit
import UIKit

/// What the server was last sent, in `server-sync.json` beside the library. It only saves work: a lost or damaged file
/// has everything offered again, and the server says what it already has.
struct ServerState: Codable, Equatable, Sendable {
    /// A page's picture, named by what the page looked like when it was drawn.
    struct Page: Codable, Equatable, Sendable {
        var key: String
        var blob: ServerBlob
        var width: Double
        var height: Double
    }

    struct File: Codable, Equatable, Sendable {
        var blob: ServerBlob
        var modifiedAt: Date

        /// The file as it is now, read again only when its size or date has changed since `known`.
        init(_ url: URL, known: File?) throws {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let date = values.contentModificationDate ?? .distantPast
            if let known, known.blob.size == values.fileSize, known.modifiedAt == date {
                self = known
            } else {
                blob = try ServerBlob(of: url)
                modifiedAt = date
            }
        }
    }

    /// Another device's version, which nothing is sent over until the user says so.
    struct Conflict: Codable, Equatable, Sendable {
        var rev: Int
        var device: String
    }

    /// One half of a notebook: the revision the server gave it, and the hash of what was sent.
    struct Half: Codable, Equatable, Sendable {
        var rev: Int?
        var hash: String?
    }

    /// What a backup holds that matters: when it was written in, and its ink, pictures and cards by their hashes.
    struct Version: Codable, Equatable, Sendable {
        var modifiedAt: String?
        var files: [String: String]

        init(modifiedAt: Date, files: [String: File]) {
            self.modifiedAt = JSONValue.date(modifiedAt).stringValue
            self.files = files.filter { Self.matters($0.key) }.mapValues(\.blob.sha256)
        }

        /// From a backup as it is sent. Nil for one that names no files.
        init?(_ backup: JSONValue) {
            guard let list = backup["files"]?.objectValue else { return nil }
            modifiedAt = backup["modifiedAt"]?.stringValue
            files = list.filter { Self.matters($0.key) }.mapValues { ServerBlob(json: $0)?.sha256 ?? "" }
        }

        /// How it is filed and what was read from it can differ between two devices that have the same pages.
        private static func matters(_ path: String) -> Bool { !path.hasPrefix("manifest") && !path.hasPrefix("text/") && !ServerSync.isSound(path) }
    }

    struct Sent: Codable, Equatable, Sendable {
        var view = Half()
        var backup = Half()
        /// The last backup the server took from here. Another device that has the same changed nothing.
        var last: Version?
        /// The dates of the notebook's files when both halves had arrived.
        var stamp: String?
        var pages: [String: Page] = [:]
        var files: [String: File] = [:]
        var isTrashed = false
        var conflict: Conflict?

        subscript(part: ServerClient.Part) -> Half {
            get { part == .view ? view : backup }
            set { if part == .view { view = newValue } else { backup = newValue } }
        }

        /// The last revision of either half.
        var rev: Int? { [view.rev, backup.rev].compactMap { $0 }.max() }
    }

    var serverID: String?
    /// The highest revision the server has given or told of. One that is behind it was put back from a copy.
    var rev: Int?
    var libraryRev: Int?
    var libraryHash: String?
    var libraryFiles: [String: File] = [:]
    var libraryConflict: Conflict?
    var notebooks: [String: Sent] = [:]

    subscript(id: UUID) -> Sent? {
        get { notebooks[id.uuidString.lowercased()] }
        set { notebooks[id.uuidString.lowercased()] = newValue }
    }

    var ids: Set<UUID> { Set(notebooks.keys.compactMap(UUID.init(uuidString:))) }

    static func file(_ root: StorageRoot) -> URL { root.url.appending(path: "server-sync.json") }

    static func read(_ root: StorageRoot) -> ServerState {
        (try? Data(contentsOf: file(root))).flatMap { try? JSONDecoder().decode(ServerState.self, from: $0) } ?? ServerState()
    }

    func write(_ root: StorageRoot) throws {
        try JSONEncoder().encode(self).write(to: Self.file(root), options: .atomic)
    }
}

/// What a pass did, and what it left for the user or for later.
struct ServerReport: Equatable, Sendable {
    struct Failure: Equatable, Sendable {
        /// Nil for the library's own part: its courses, homework and wrong questions.
        var id: UUID?
        var message: String
    }

    var sent: [UUID] = []
    var deleted: [UUID] = []
    /// Locked since they were sent, so erased from the server.
    var purged: [UUID] = []
    /// Being opened, saved or recorded in, so left for later.
    var waiting: [UUID] = []
    var failed: [Failure] = []
    /// Gone from this device all at once, so not deleted from the server.
    var held: [UUID] = []
    /// Changed on the server by another device, by its name.
    var conflicts: [UUID: String] = [:]
    /// The device that last sent the library's own part, when it wasn't this one.
    var libraryConflict: String?
    /// How many notebooks are locked, and so never sent.
    var locked = 0
}

/// Copies the library to the user's own server: a picture and the words of every page for a computer to show, and the
/// notebooks' files to bring them back from. Nothing comes the other way but a restore. Nothing of a locked notebook is sent.
actor ServerSync {
    struct Options: Sendable {
        var includesRecordings = false
        var evenHighlights = EvenHighlights.isOn
        /// Notebooks gone from here that a pass held back, and whose deletes were meant.
        var lettingGo: Set<UUID> = []
        /// And those the server is to keep.
        var forgetting: Set<UUID> = []
        /// Notebooks whose version here replaces another device's on the server.
        var keeping: Set<UUID> = []
        /// The same for the library's own part.
        var replacingLibrary = false
    }

    /// Asked before every request that carries something of a notebook. Throws once it may not be sent.
    private typealias Gate = @Sendable () async throws -> Void
    private struct Locked: Error {}

    /// Raised when pages are drawn differently, so every picture is made again.
    private static let drawing = 1

    private let root: StorageRoot
    private let client: ServerClient
    private let options: Options
    private let isLocked: @Sendable (UUID) async -> Bool
    private let hold: @Sendable (UUID) async -> NotebookPackage?
    private let release: @Sendable (UUID) async -> Void
    private let progress: @Sendable (SyncProgress) -> Void
    private let device: String
    private var state = ServerState()
    private var report = ServerReport()
    private var chunk = ServerClient.largestChunk

    /// `isLocked` is the library's own word, which is ahead of the file while a lock is being saved. `hold` takes a
    /// notebook in hand while it is copied and gives nil while it is busy.
    init(root: StorageRoot, client: ServerClient, options: Options = Options(), isLocked: @escaping @Sendable (UUID) async -> Bool = { _ in false },
         hold: (@Sendable (UUID) async -> NotebookPackage?)? = nil, release: @escaping @Sendable (UUID) async -> Void = { _ in },
         progress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) {
        self.root = root
        self.client = client
        self.options = options
        self.isLocked = isLocked
        if let hold { self.hold = hold } else { self.hold = { NotebookPackage(root: root, id: $0) } }
        self.release = release
        self.progress = progress
        device = root.deviceID.lowercased()
    }

    /// Sends what has changed since the last pass. What was sent is kept as it goes, so one cut short repeats little.
    func run() async throws -> ServerReport {
        do {
            return try await pass()
        } catch where (error as NSError).isOutOfSpace {
            throw ServerError.noRoom
        }
    }

    private func pass() async throws -> ServerReport {
        let hello = try await client.hello()
        chunk = min(max(hello.chunk ?? ServerClient.largestChunk, 1), ServerClient.largestChunk)
        state = ServerState.read(root)
        report = ServerReport()

        // A library that can't be listed throws, and one whose folder isn't there says nothing about what was deleted.
        let ids = try root.listPackageIDs()
        let hasLibrary = FileManager.default.fileExists(atPath: root.library.path(percentEncoded: false))
        var filed: [UUID: LibraryState] = [:], locked: Set<UUID> = [], unreadable: Set<UUID> = []
        for id in ids {
            let filing = LibrarySync.filing(ofPackage: root.package(id))
            let isShut = await isLocked(id)
            if isShut || filing?.isLocked == true {
                locked.insert(id)
            } else if let filing {
                filed[id] = filing
            } else {
                unreadable.insert(id)
            }
        }
        report.locked = locked.count

        // One that was put back from a copy, or has lost files and says so with a new ID, lacks what is known here as sent.
        if state.serverID != hello.server.id || hello.rev < (state.rev ?? 0) {
            state = ServerState()
            try await findLocked(locked)
            state.serverID = hello.server.id
        }
        if state.rev != hello.rev {
            state.rev = hello.rev
            try save()
        }
        for id in options.forgetting { state[id] = nil }

        for id in Self.sorted(locked) where state[id] != nil { try await purge(id) }
        if hasLibrary {
            try await sendLibrary(filed, hidden: locked.union(unreadable), isEmpty: ids.isEmpty)
            try await sendDeletes(here: Set(ids))
        }
        for id in Self.sorted(unreadable) { note(PackageError.unreadable, about: id) }
        let courses = ServerCourses(root)
        try await sendNotebooks(filed.mapValues { courses.course(of: $0.folderID)?.uuidString ?? "-" })

        for id in state.ids { report.conflicts[id] = state[id]?.conflict?.device }
        report.libraryConflict = state.libraryConflict?.device
        try save()
        return report
    }

    private static func sorted(_ ids: Set<UUID>) -> [UUID] { ids.sorted { $0.uuidString < $1.uuidString } }

    private func save() throws { try state.write(root) }

    /// The server's answer to something it took.
    private func saw(_ rev: Int) { state.rev = max(state.rev ?? 0, rev) }

    /// A server that isn't known, or no longer, may have a notebook from before that has been locked since, or its homework and wrong questions.
    private func findLocked(_ locked: Set<UUID>) async throws {
        guard !locked.isEmpty else { return }
        let changes = try await client.changes()
        for notebook in changes.notebooks where locked.contains(notebook.id) && notebook.rev != nil {
            var sent = ServerState.Sent()
            sent.view.rev = notebook.viewRev
            sent.backup.rev = notebook.backupRev
            state[notebook.id] = sent
        }
        guard changes.libraryRev != nil, let library = try await found({ try await self.client.library() }) else { return }
        for entry in ["homework", "mistakes"].flatMap({ library[$0]?.arrayValue ?? [] }) {
            guard let id = entry["notebookID"]?.uuidValue, locked.contains(id), state[id] == nil else { continue }
            state[id] = ServerState.Sent()
        }
    }

    // MARK: What may be sent

    /// Lets a request through while none of `ids` is locked, by the library's word or by the file.
    private func gate(_ ids: Set<UUID>) -> Gate {
        let root = root, isLocked = isLocked
        return {
            try Task.checkCancellation()
            for id in ids {
                if await isLocked(id) { throw Locked() }
                if LibrarySync.filing(ofPackage: root.package(id))?.isLocked == true { throw Locked() }
            }
        }
    }

    /// Whether an error is about the server or this device, so there is no use going on to the next notebook.
    private static func stops(_ error: any Error) -> Bool {
        switch error {
        case ServerError.rejected, ServerError.damaged, ServerError.badReply, ServerError.missingBlobs, ServerError.notFound, ServerError.offset: false
        case is ServerError, is CancellationError: true
        default: (error as NSError).isOutOfSpace
        }
    }

    private func note(_ error: any Error, about id: UUID?) {
        report.failed.append(ServerReport.Failure(id: id, message: error.localizedDescription))
    }

    private func isThisDevice(_ other: ServerDevice?) -> Bool { other?.id.lowercased() == device }

    // MARK: Taking away

    /// The revision to name when asking the server to take a notebook away. The answer to a first upload can be lost, and then only the server knows.
    private func rev(of id: UUID) async throws -> Int? {
        if let rev = state[id]?.rev { return rev }
        return try await client.changes().notebooks.first { $0.id == id }?.rev
    }

    /// Erases a notebook that has been locked, with every version the server kept of it. One it doesn't list is asked for too:
    /// its wrong questions may have gone with the library, and some of its pages before the lock stopped the rest.
    private func purge(_ id: UUID) async throws {
        guard state[id] != nil else { return }
        var next = try await rev(of: id), isThere = true, tries = 0
        while isThere {
            do {
                try await saw(client.purge(id, over: next))
                isThere = false
            } catch ServerError.notFound {
                isThere = false
            } catch ServerError.conflict(let there, _) {
                tries += 1
                guard tries < 4 else { throw ServerError.badReply }
                next = there
            }
        }
        state[id] = nil
        report.purged.append(id)
        try save()
    }

    /// Deletes what was deleted here for good. Many at once look like a mistake, and wait for a word.
    private func sendDeletes(here: Set<UUID>) async throws {
        let gone = state.ids.subtracting(here)
        // One that is only noted has nothing there to lose, and isn't worth a question.
        let sent = state.ids.filter { state[$0]?.rev != nil }
        let sudden = gone.filter { sent.contains($0) && state[$0]?.isTrashed != true && !options.lettingGo.contains($0) }
        let held = LibrarySync.isTooManyToDelete(sudden.count, of: sent.count) ? sudden : []
        report.held = Self.sorted(held)
        for id in Self.sorted(gone.subtracting(held)) {
            // One that a sync was swapping as the library was listed is there again.
            guard !FileManager.default.fileExists(atPath: root.package(id).path(percentEncoded: false)) else { continue }
            do {
                try await delete(id)
            } catch {
                guard !Self.stops(error) else { throw error }
                note(error, about: id)
            }
        }
    }

    private func delete(_ id: UUID) async throws {
        // Another device's version isn't this one's to delete.
        var next = try await state[id]?.conflict == nil ? rev(of: id) : nil, tries = 0
        let ours = [state[id]?.view.rev, state[id]?.backup.rev]
        while let rev = next {
            do {
                try await saw(client.delete(id, over: rev))
                report.deleted.append(id)
                next = nil
            } catch ServerError.notFound {
                next = nil
            } catch ServerError.conflict(let there, let device) {
                tries += 1
                guard tries < 4 else { throw ServerError.badReply }
                // Written in on another device since: writing wins over a delete.
                next = ours.contains(there) || isThisDevice(device) ? there : nil
            }
        }
        state[id] = nil
        try save()
    }

    // MARK: The library's own part

    private func sendLibrary(_ filed: [UUID: LibraryState], hidden: Set<UUID>, isEmpty: Bool) async throws {
        // A new install has nothing to say yet, and shouldn't say it over what an earlier one sent.
        guard !isEmpty || state.libraryRev != nil, state.libraryConflict == nil || options.replacingLibrary else { return }
        let workspace = root.staging(UUID())
        defer { try? FileManager.default.removeItem(at: workspace) }
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let library = try ServerLibrary(root: root, filed: filed, hidden: hidden, known: state.libraryFiles, workspace: workspace)
            state.libraryFiles = library.known
            try await commit(library)
        } catch is Locked {
            // The lock has the library sent again, without that notebook.
        } catch {
            guard !Self.stops(error) else { throw error }
            note(error, about: nil)
        }
    }

    private func commit(_ library: ServerLibrary) async throws {
        let body = try library.json.serialized(pretty: false), hash = ServerBlob(of: body).sha256
        guard hash != state.libraryHash || state.libraryRev == nil || options.replacingLibrary else { return }
        let allowed = gate(library.sources)
        // On disk before anything goes, so a notebook that is locked before its own turn is still erased from the library there.
        for id in library.sources where state[id] == nil { state[id] = ServerState.Sent() }
        try save()
        for _ in 0..<4 {
            do {
                try await offer(library.files, allowed)
                try await allowed()
                let rev = try await client.commitLibrary(body, over: state.libraryRev)
                saw(rev)
                state.libraryRev = rev
                state.libraryHash = hash
                state.libraryConflict = nil
                return try save()
            } catch ServerError.missingBlobs {
                continue
            } catch ServerError.conflict(let rev, let device) {
                if !isThisDevice(device), !options.replacingLibrary, let theirs = try await found({ try await self.client.library() }), theirs != library.json {
                    state.libraryConflict = ServerState.Conflict(rev: rev, device: device?.name ?? "")
                    state.libraryHash = nil
                    return try save()
                }
                state.libraryRev = rev
            }
        }
        throw ServerError.badReply
    }

    /// What the server has, or nil when it has nothing there.
    private func found(_ fetch: () async throws -> JSONValue) async throws -> JSONValue? {
        do { return try await fetch() } catch ServerError.notFound { return nil }
    }

    // MARK: Notebooks

    /// The ones that changed since they were sent, the last written in first. `courses` has the course of each, or "-".
    private func sendNotebooks(_ courses: [UUID: String]) async throws {
        let due = courses.compactMap { id, course -> (id: UUID, course: String, changedAt: Date)? in
            let package = root.package(id)
            guard state[id]?.conflict == nil || options.keeping.contains(id), state[id]?.stamp != Self.stamp(of: package, in: course, options) else { return nil }
            return (id, course, package.appending(path: NotebookPackage.manifestFile).contentModificationDate ?? .distantPast)
        }.sorted { $0.changedAt > $1.changedAt }
        for (index, notebook) in due.enumerated() {
            progress(SyncProgress(done: index, total: due.count))
            do {
                try await send(notebook.id, in: notebook.course)
            } catch is Locked {
                report.locked += 1
                try await purge(notebook.id)
            } catch {
                guard !Self.stops(error) else { throw error }
                note(error, about: notebook.id)
            }
        }
    }

    /// Changes whenever something in the notebook that is sent does, and when what is sent of it does.
    private static func stamp(of package: URL, in course: String, _ options: Options) -> String {
        func date(_ url: URL) -> String { url.contentModificationDate.map { "\($0.timeIntervalSinceReferenceDate)" } ?? "-" }
        var parts = [date(package.appending(path: NotebookPackage.manifestFile)), date(CardFiles.file(in: package))]
        // Words are read, and pictures arrive from iCloud, without the manifest being written.
        for folder in ["text", "assets", "cards"] {
            let files = (try? FileManager.default.contentsOfDirectory(at: package.appending(path: folder), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            parts.append("\(files.count)@\(files.compactMap(\.contentModificationDate).max()?.timeIntervalSinceReferenceDate ?? 0)")
        }
        // A folder that moves takes its notebooks to another course without writing in any of them.
        parts.append(course)
        parts.append("\(drawing)\(options.evenHighlights ? "e" : "")\(options.includesRecordings ? "r" : "")")
        return parts.joined(separator: "|")
    }

    /// Copies the notebook between two saves, so its ink is what its manifest says, and gives it back at once. Nil while it is busy.
    private func snapshot(_ id: UUID, in course: String, into copy: StorageRoot) async throws -> String? {
        guard let package = await hold(id) else { return nil }
        let options = options, target = copy.package(id), library = copy.library
        do {
            let stamp = try await package.hold {
                let stamp = ServerSync.stamp(of: package.url, in: course, options)
                try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: package.url, to: target)
                return stamp
            }
            await release(id)
            return stamp
        } catch {
            await release(id)
            throw error
        }
    }

    private func send(_ id: UUID, in course: String) async throws {
        let allowed = gate([id])
        try await allowed()
        let staging = StorageRoot(url: root.staging(id))
        defer { try? FileManager.default.removeItem(at: staging.url) }
        guard let stamp = try await snapshot(id, in: course, into: staging) else { return report.waiting.append(id) }
        let package = NotebookPackage(root: staging, id: id)
        var manifest = try ManifestCodec.decode(Data(contentsOf: package.manifestURL), fallbackID: id).manifest
        // The folder's name is what everything else goes by.
        manifest.id = id
        guard !manifest.library.isLocked else { throw Locked() }
        if state[id] == nil {
            // On disk before anything goes, so what a lost answer leaves on the server is still found and erased if this is locked.
            state[id] = ServerState.Sent()
            try save()
        }
        let files = LibrarySync.files(in: package.url).filter { options.includesRecordings || !Self.isSound($0.key) }
        let known = state[id]?.files ?? [:]
        var listed: [String: ServerState.File] = [:]
        for (path, url) in files { listed[path] = try ServerState.File(url, known: known[path]) }
        state[id]?.files = listed

        guard try await sendView(manifest, package, allowed), try await sendBackup(manifest, files, allowed) else { return }
        let pages = Set(manifest.pages.map { $0.id.uuidString.lowercased() })
        // Read before it is written: `state` read again inside a change to it stops the app.
        let drawn = (state[id]?.pages ?? [:]).filter { pages.contains($0.key) }
        state[id]?.pages = drawn
        state[id]?.stamp = stamp
        state[id]?.isTrashed = manifest.library.deletedAt != nil
        state[id]?.conflict = nil
        try save()
        report.sent.append(id)
    }

    /// Recordings and voice notes, and no other file: what was said in one is kept as text.
    static func isSound(_ path: String) -> Bool {
        path.hasPrefix("assets/") && ["m4a", RecordingFile.recordingExtension].contains((path as NSString).pathExtension.lowercased())
    }

    /// Sends the files the server lacks.
    private func offer(_ files: [ServerBlob: URL], _ allowed: Gate) async throws {
        guard !files.isEmpty else { return }
        try await allowed()
        let missing = try await client.missing(Array(files.keys))
        for (blob, file) in files {
            guard let start = missing[blob.sha256] else { continue }
            try await client.put(file, as: blob, from: start, chunk: chunk, allowed: allowed)
        }
    }

    /// Puts one half of a notebook in the place of the revision this device last saw. False when another device's version is there.
    private func commit(_ json: JSONValue, _ part: ServerClient.Part, of manifest: NotebookManifest, _ allowed: Gate) async throws -> Bool {
        let id = manifest.id
        let body = try json.serialized(pretty: false), hash = ServerBlob(of: body).sha256
        guard state[id]?[part].hash != hash else { return true }
        for _ in 0..<4 {
            try await allowed()
            do {
                let rev = try await client.commit(body, part, of: id, over: state[id]?[part].rev)
                state[id]?[part] = ServerState.Half(rev: rev, hash: hash)
                if part == .backup { state[id]?.last = ServerState.Version(json) }
                saw(rev)
                try save()
                return true
            } catch ServerError.conflict(let rev, let device) {
                guard try await mayReplace(manifest, by: device) else {
                    state[id]?.conflict = ServerState.Conflict(rev: rev, device: device?.name ?? "")
                    // Both halves go again once it has been settled.
                    state[id]?.view.hash = nil
                    state[id]?.backup.hash = nil
                    try save()
                    return false
                }
                state[id]?[part].rev = rev
            }
        }
        throw ServerError.badReply
    }

    /// Whether what the server has may be replaced unasked: this device sent it and never heard back, or it holds the same
    /// notebook, as it is here or as it last went from here. A device that was restored from the server sends it all again.
    private func mayReplace(_ manifest: NotebookManifest, by device: ServerDevice?) async throws -> Bool {
        if isThisDevice(device) || options.keeping.contains(manifest.id) { return true }
        let id = manifest.id
        guard let backup = try await found({ try await self.client.document(.backup, of: id) }) else { return true }
        guard let theirs = ServerState.Version(backup) else { return false }
        return theirs == ServerState.Version(modifiedAt: manifest.modifiedAt, files: state[id]?.files ?? [:]) || theirs == state[id]?.last
    }

    // MARK: What a computer reads

    /// Sends the notebook as pictures and words. A page is drawn only when it looks different, or the server has lost its picture.
    private func sendView(_ manifest: NotebookManifest, _ package: NotebookPackage, _ allowed: Gate) async throws -> Bool {
        let id = manifest.id, links = LinkTitles(pages: manifest.pages)
        let picture = package.root.url.appending(path: "page.png")
        let deck = cards(in: package.url, of: id)
        var lost: Set<String> = []
        for _ in 0..<3 {
            for page in manifest.pages {
                let name = page.id.uuidString.lowercased(), key = pageKey(page, package)
                if let known = state[id]?.pages[name], known.key == key, !lost.contains(known.blob.sha256) { continue }
                let size = try Self.draw(page, from: package, links: links, even: options.evenHighlights, to: picture)
                let blob = try ServerBlob(of: picture)
                try await offer([blob: picture], allowed)
                state[id]?.pages[name] = ServerState.Page(key: key, blob: blob, width: size.width, height: size.height)
                try save()
            }
            try await offer(deck.files, allowed)
            do {
                return try await commit(view(of: manifest, package, cards: deck.json), .view, of: manifest, allowed)
            } catch ServerError.missingBlobs(let missing) {
                lost = Set(missing.map { $0.lowercased() })
            }
        }
        throw ServerError.badReply
    }

    private func pageKey(_ page: NotebookPage, _ package: NotebookPackage) -> String {
        "\(PageThumbnailer.firstPageKey(for: page, assets: package.assetsDirectory))|\(page.inkHash ?? "")|\(options.evenHighlights)|\(Self.drawing)"
    }

    /// No side of a picture is longer than this, which only a whiteboard would be.
    private static let longestSide: CGFloat = 4096

    /// One page at a time, and in 8 bits: an inked page is drawn in more, which a computer's screen has no use for.
    private static func draw(_ page: NotebookPage, from package: NotebookPackage, links: LinkTitles, even: Bool, to file: URL) throws -> CGSize {
        try autoreleasepool { () -> CGSize in
            let ink = NotebookExporter.savedInk(page, in: package)
            let whole = Whiteboard.whole(page, ink: ink)
            let scale = Whiteboard.scale(for: whole.size, wanted: 2, limit: longestSide)
            let image = PageRenderer.image(of: whole, ink: ink, assets: package.assetsDirectory, width: whole.size.width, scale: scale,
                                           links: links, evenHighlights: even)
            let format = UIGraphicsImageRendererFormat(scale: scale, opaque: true)
            format.preferredRange = .standard
            let data = UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in image.draw(at: .zero) }
            try data.write(to: file, options: .atomic)
            return whole.size
        }
    }

    private func view(of manifest: NotebookManifest, _ package: NotebookPackage, cards: [JSONValue]) -> JSONValue {
        let sent = state[manifest.id]?.pages ?? [:]
        let pages = manifest.pages.enumerated().map { index, page in Self.json(page, number: index + 1, picture: sent[page.id.uuidString.lowercased()], package) }
        let recordings = manifest.recordings.map { recording -> JSONValue in
            let text = try? String(contentsOf: package.transcriptTextURL(recording.id), encoding: .utf8)
            return .object(["id": .id(recording.id), "title": .string(recording.name), "duration": .number(recording.duration), "text": .string(text ?? "")])
        }
        let course = ServerCourses(root).course(of: manifest.library.folderID)
        var object: [String: JSONValue] = [:]
        object["title"] = .string(manifest.title)
        object["createdAt"] = .date(manifest.createdAt)
        object["modifiedAt"] = .date(manifest.modifiedAt)
        object["deletedAt"] = .date(manifest.library.deletedAt)
        object["courseID"] = course.map(JSONValue.id) ?? .null
        object["tags"] = .array(manifest.library.tags.map(JSONValue.string))
        object["pages"] = .array(pages)
        object["recordings"] = .array(recordings)
        object["cards"] = .array(cards)
        return .object(object)
    }

    private static func json(_ page: NotebookPage, number: Int, picture: ServerState.Page?, _ package: NotebookPackage) -> JSONValue {
        let text = try? String(contentsOf: package.textURL(page.id), encoding: .utf8)
        var object: [String: JSONValue] = [:]
        object["id"] = .id(page.id)
        object["number"] = .number(Double(number))
        object["width"] = .number(picture?.width ?? Double(page.size.width))
        object["height"] = .number(picture?.height ?? Double(page.size.height))
        object["bookmark"] = page.bookmark.map(JSONValue.string) ?? .null
        object["day"] = page.day.map(JSONValue.string) ?? .null
        object["tags"] = .array(page.tags.map(JSONValue.string))
        object["text"] = .string(StudyGuide.body(ofPageText: text ?? ""))
        object["image"] = picture?.blob.picture(named: "page.png") ?? .null
        return .object(object)
    }

    /// The notebook's flashcards and the clippings they show.
    private func cards(in package: URL, of id: UUID) -> (json: [JSONValue], files: [ServerBlob: URL]) {
        guard let data = try? Data(contentsOf: CardFiles.file(in: package)), let deck = CardFiles.deck(from: data) else { return ([], [:]) }
        let listed = state[id]?.files ?? [:]
        var files: [ServerBlob: URL] = [:], json: [JSONValue] = []
        for card in deck.cards {
            var sides: [JSONValue] = []
            for side in [card.front, card.back] {
                var image = JSONValue.null
                // Only a file in the notebook's own folder is listed, whatever the card names.
                if let name = side.image, let blob = listed["cards/\(name)"]?.blob {
                    files[blob] = CardFiles.imageURL(name, in: package)
                    image = blob.picture(named: name)
                }
                sides.append(.object(["text": .string(side.text), "image": image]))
            }
            var object: [String: JSONValue] = ["id": .id(card.id), "front": sides[0], "back": sides[1], "due": .day(card.due)]
            object["pageID"] = card.pageID.map(JSONValue.id) ?? .null
            object["interval"] = .number(Double(card.interval))
            object["ease"] = .number(card.ease)
            object["reviews"] = .number(Double(card.reviews))
            object["lapses"] = .number(Double(card.lapses))
            json.append(.object(object))
        }
        return (json, files)
    }

    // MARK: What it can be brought back from

    private func sendBackup(_ manifest: NotebookManifest, _ files: [String: URL], _ allowed: Gate) async throws -> Bool {
        let listed = state[manifest.id]?.files ?? [:]
        var offered: [ServerBlob: URL] = [:]
        for (path, url) in files { if let blob = listed[path]?.blob { offered[blob] = url } }
        let json = JSONValue.object(["schemaVersion": .number(Double(manifest.schemaVersion)), "modifiedAt": .date(manifest.modifiedAt),
                                     "files": .object(listed.mapValues(\.blob.json))])
        for _ in 0..<3 {
            try await offer(offered, allowed)
            do {
                return try await commit(json, .backup, of: manifest, allowed)
            } catch ServerError.missingBlobs {
                continue
            }
        }
        throw ServerError.badReply
    }
}

extension JSONValue {
    /// An ID as the server writes them.
    static func id(_ id: UUID) -> JSONValue { .string(id.uuidString.lowercased()) }

    /// A day such as 2027-01-08, or null for anything else, over which the server would turn down the whole document.
    static func day(_ text: String?) -> JSONValue {
        guard let text, ActivityFile.date(forKey: text, calendar: .current) != nil else { return .null }
        return .string(text)
    }

    /// A date as the server takes it. The app's own files leave out the Z, and a browser would then read it as local time.
    static func date(_ date: Date?) -> JSONValue {
        guard let date, let text = ManifestCodec.encodeDate(date).stringValue else { return .null }
        return .string(text.hasSuffix("Z") ? text : text + "Z")
    }
}

extension ServerBlob {
    /// A picture the server shows, with the kind its name says it is.
    func picture(named name: String) -> JSONValue {
        let isJPEG = ["jpg", "jpeg"].contains((name as NSString).pathExtension.lowercased())
        return .object(["sha256": .string(sha256), "size": .number(Double(size)), "type": .string(isJPEG ? "image/jpeg" : "image/png")])
    }
}
