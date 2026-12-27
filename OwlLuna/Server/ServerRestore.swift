import Foundation

/// What the server can give back.
struct ServerCopies: Equatable, Sendable {
    struct Notebook: Equatable, Identifiable, Sendable {
        let id: UUID
        var title: String
        var modifiedAt: Date?
        var isTrashed = false
        var files: [String: ServerBlob]
    }

    var notebooks: [Notebook] = []
    /// The library's own files: folders, smart shelves, writing history, homework, stickers and papers.
    var library: [String: ServerBlob] = [:]

    var blobs: Set<ServerBlob> { Set(notebooks.flatMap(\.files.values)).union(library.values) }
    var size: Int { blobs.reduce(0) { $0 + $1.size } }
}

/// Brings notebooks back from the server as a backup made here, which the library then restores as it does any other: what
/// is missing is added, and nothing is replaced.
enum ServerRestore {
    /// Every notebook the server has files for, or only `chosen`, and then nothing of the library.
    static func copies(from client: ServerClient, only chosen: UUID? = nil) async throws -> ServerCopies {
        let changes = try await client.changes()
        var result = ServerCopies()
        for notebook in changes.notebooks where notebook.deleted != true && notebook.backupRev != nil && (chosen == nil || notebook.id == chosen) {
            try Task.checkCancellation()
            let backup = try await client.document(.backup, of: notebook.id)
            let files = try blobs(backup["files"]) { _ in true }
            guard files[NotebookPackage.manifestFile] != nil else { throw ServerError.damaged }
            // A name to show; its files are all it is brought back from.
            let view = try await notebook.viewRev == nil ? nil : client.document(.view, of: notebook.id)
            result.notebooks.append(ServerCopies.Notebook(id: notebook.id, title: view?["title"]?.stringValue ?? "", modifiedAt: backup["modifiedAt"]?.dateValue,
                                                          isTrashed: view?["deletedAt"]?.stringValue != nil, files: files))
        }
        result.notebooks.sort { ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast) }
        if chosen == nil, changes.libraryRev != nil {
            let own: Set = ["folders.json", "smart-shelves.json", "activity.json", "homework.json"]
            let library = try await client.library()
            result.library = try blobs(library["files"]) { own.contains($0) || $0.hasPrefix("Stickers/") || $0.hasPrefix("Papers/") }
        }
        return result
    }

    /// A list of files whose paths stay inside the folder they are for. Anything else in one isn't something this app sent.
    private static func blobs(_ json: JSONValue?, _ expected: (String) -> Bool) throws -> [String: ServerBlob] {
        var result: [String: ServerBlob] = [:]
        for (path, entry) in json?.objectValue ?? [:] {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard let blob = ServerBlob(json: entry), !path.contains("\0"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw ServerError.damaged }
            if expected(path) { result[path] = blob }
        }
        return result
    }

    /// Where files are fetched to. What one try got is there for the next, until the app is opened again.
    static func folder(_ root: StorageRoot) -> URL { root.arriving.appending(path: "server-restore", directoryHint: .isDirectory) }

    /// Fetches the files, checks each against its hash, and makes a backup of them. Nothing in the library is touched.
    static func backup(of copies: ServerCopies, from client: ServerClient, root: StorageRoot, chunk: Int = ServerClient.largestChunk,
                       progress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) async throws -> URL {
        let fileManager = FileManager.default
        let store = folder(root).appending(path: "files", directoryHint: .isDirectory)
        do {
            try fileManager.createDirectory(at: store, withIntermediateDirectories: true)
            // The files, the backup made of them, and what the backup is unpacked into.
            let free = try store.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            if let free, free > 0, Int64(copies.size) * 3 > free { throw ServerError.noRoom }

            let blobs = copies.blobs.sorted { $0.sha256 < $1.sha256 }
            for (index, blob) in blobs.enumerated() {
                progress(SyncProgress(done: index, total: blobs.count))
                try await client.fetch(blob, to: store.appending(path: blob.sha256), chunk: chunk)
            }
            progress(SyncProgress(done: blobs.count, total: blobs.count))

            let built = StorageRoot(url: folder(root).appending(path: "library-\(UUID().uuidString)", directoryHint: .isDirectory))
            defer { try? fileManager.removeItem(at: built.url) }
            try fileManager.createDirectory(at: built.library, withIntermediateDirectories: true)
            // All with one date: ink newer than its manifest would be taken for pages written just before a crash.
            func place(_ files: [String: ServerBlob], dated date: Date, in folder: (String) -> URL) throws {
                for (path, blob) in files {
                    try Task.checkCancellation()
                    let target = folder(path).appending(path: path)
                    try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fileManager.copyItem(at: store.appending(path: blob.sha256), to: target)
                    try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: target.path(percentEncoded: false))
                }
            }
            for notebook in copies.notebooks { try place(notebook.files, dated: notebook.modifiedAt ?? .now) { _ in built.package(notebook.id) } }
            try place(copies.library, dated: .now) { $0.contains("/") ? built.url : built.library }
            let archive = try LibraryBackup.create(root: built)
            // Writing it can take minutes, and it is no use to someone who has said no meanwhile.
            guard !Task.isCancelled else {
                await ExportFolder.discard([archive])
                throw CancellationError()
            }
            return archive
        } catch where (error as NSError).isOutOfSpace {
            throw ServerError.noRoom
        }
    }

    /// Clears away what was fetched, once it is in the library.
    static func clear(_ root: StorageRoot) { try? FileManager.default.removeItem(at: folder(root)) }
}
