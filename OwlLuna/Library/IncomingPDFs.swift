import Foundation
import UniformTypeIdentifiers

/// PDFs that arrive from outside the app: shared from Files or another app, dropped on the shelf, or dropped on the
/// app's icon. Each is a copy the system or the drop made for the app, so it is thrown away once the import has ended.
enum IncomingPDFs {
    /// Whether a URL the app was opened with is a PDF to import, rather than a link to follow.
    static func isPDF(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .pdf) { return true }
        return (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .pdf)) == true
    }

    /// Where the system copies a file it opens the app with: Documents/Inbox, or on recent iOS a folder in tmp named
    /// after the app. The copy is the app's to remove.
    static let inboxes = [URL.documentsDirectory.appending(path: "Inbox", directoryHint: .isDirectory),
                          URL.temporaryDirectory.appending(path: "\(Bundle.main.bundleIdentifier ?? "OwlLuna")-Inbox", directoryHint: .isDirectory)]

    /// Where dropped files are kept until they are in.
    static let holding = URL.temporaryDirectory.appending(path: "Incoming", directoryHint: .isDirectory)

    /// Whether `url` is a copy made for the app, in an inbox or in `holding`.
    static func isCopy(_ url: URL, inboxes: [URL] = inboxes, holding: URL = holding) -> Bool {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return (inboxes + [holding]).contains { path.hasPrefix($0.standardizedFileURL.path(percentEncoded: false)) }
    }

    /// Removes the copy once it is in or has been missed, with the folder it was dropped in; a file anywhere else is left alone.
    static func discard(_ url: URL, inboxes: [URL] = inboxes, holding: URL = holding) {
        ExportFolder.discardChosen(url)
        guard isCopy(url, inboxes: inboxes, holding: holding) else { return }
        try? FileManager.default.removeItem(at: url)
        let parent = url.deletingLastPathComponent()
        if parent.standardizedFileURL.path(percentEncoded: false).hasPrefix(holding.standardizedFileURL.path(percentEncoded: false)),
           parent.standardizedFileURL != holding.standardizedFileURL,
           (try? FileManager.default.contentsOfDirectory(atPath: parent.path(percentEncoded: false)))?.isEmpty == true {
            try? FileManager.default.removeItem(at: parent)
        }
    }

    /// Moves a file the app was opened with, which the system left in the app's own folder, to one where it stays until it is in.
    /// To be called as soon as the system hands it over: it can be gone from there by the time a notebook has been chosen. Nil
    /// when it isn't there, or is somewhere else, where reading it can take a while.
    static func take(_ url: URL, home: URL = URL.homeDirectory) -> URL? {
        guard Missing.folder(of: url, in: home) != nil else { return nil }
        return try? hold(url, moving: isInbox(url.deletingLastPathComponent(), in: home), in: home)
    }

    /// For a file that `take` didn't get: asks whoever keeps it, waits a moment for it, and looks in the other inboxes, as the
    /// system can name one after the ID in the app's signature. It says where it looked when there is nothing.
    static func waitFor(_ url: URL, tries: Int = 15, home: URL = URL.homeDirectory) async throws -> URL {
        var reason = CocoaError(.fileReadNoSuchFile) as any Error
        for turn in 0..<max(tries, 1) {
            if turn > 0 { try await Task.sleep(for: .milliseconds(200)) }
            do { return try await coordinated(url, home: home) } catch { reason = error }
            if let other = justArrived(url.lastPathComponent, in: home), let taken = try? hold(other, moving: true, in: home) { return taken }
            // A full disk, say, isn't helped by waiting, and has words of its own.
            guard Missing.isOne(reason) else { throw reason }
        }
        throw Missing(url, home: home, reason: reason)
    }

    /// In a folder that `discard` removes, or else a launch a day later.
    private static func hold(_ file: URL, moving: Bool, in home: URL) throws -> URL {
        let folder = try ExportFolder.make(.chosen, in: tmp(home)), held = folder.appending(path: file.lastPathComponent)
        do {
            if moving { try FileManager.default.moveItem(at: file, to: held) } else { try FileManager.default.copyItem(at: file, to: held) }
            return held
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static func tmp(_ home: URL) -> URL { home.appending(path: "tmp", directoryHint: .isDirectory) }

    /// Whether the system leaves files for the app in `folder`: Documents/Inbox, or one in tmp named after an ID.
    private static func isInbox(_ folder: URL, in home: URL) -> Bool {
        guard let path = Missing.folder(of: folder.appending(path: "file"), in: home) else { return false }
        return path == "Documents/Inbox" || (path.hasPrefix("tmp/") && path.hasSuffix("-Inbox") && path.split(separator: "/").count == 2)
    }

    /// Off the main thread, as whoever keeps the file may have to download it or finish writing it first.
    @concurrent
    private static func coordinated(_ url: URL, home: URL) async throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var refused: NSError?
        var result: Result<URL, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &refused) { granted in
            result = Result { try hold(granted, moving: isInbox(granted.deletingLastPathComponent(), in: home), in: home) }
        }
        if let refused { throw refused }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    /// A file of that name that came into any of the app's inboxes within the last minute. An older one is another file.
    static func justArrived(_ name: String, in home: URL, now: Date = .now) -> URL? {
        let folders = (try? FileManager.default.contentsOfDirectory(at: tmp(home), includingPropertiesForKeys: nil))?.filter { $0.lastPathComponent.hasSuffix("-Inbox") } ?? []
        return ([home.appending(path: "Documents/Inbox", directoryHint: .isDirectory)] + folders).lazy.map { $0.appending(path: name) }.first {
            guard let came = try? $0.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate else { return false }
            return abs(now.timeIntervalSince(came)) < 60
        }
    }

    /// A file that another app sent and that wasn't there.
    struct Missing: LocalizedError, Equatable {
        /// The folder it should have been in, from the app's own; nil for one outside it.
        let folder: String?
        let code: Int
        let isNotebook: Bool

        init(_ url: URL, home: URL, reason: any Error) {
            folder = Self.folder(of: url, in: home)
            code = (reason as NSError).code
            isNotebook = NotebookFile.isOne(url)
        }

        /// Whether `error` says that there is no such file, or that the app may not see it.
        static func isOne(_ error: any Error) -> Bool {
            let error = error as NSError
            return switch error.domain {
            case NSCocoaErrorDomain: [CocoaError.fileNoSuchFile, .fileReadNoSuchFile, .fileReadNoPermission, .fileWriteNoPermission].contains { $0.rawValue == error.code }
            case NSPOSIXErrorDomain: [ENOENT, EPERM, EACCES].contains(Int32(error.code))
            default: false
            }
        }

        /// The folder `url` is in, from the app's own. Nil when it is outside that.
        static func folder(of url: URL, in home: URL) -> String? {
            // Both name the same place, /private/var and /var.
            let parts = Self.parts(url.deletingLastPathComponent()), own = Self.parts(home)
            return parts.starts(with: own) ? parts.dropFirst(own.count).joined(separator: "/") : nil
        }

        var place: String { "\(folder ?? String(localized: "outside the app")), \(code)" }

        private static func parts(_ url: URL) -> [String] {
            let parts = url.standardizedFileURL.pathComponents
            return parts.starts(with: ["/", "private"]) ? ["/"] + parts.dropFirst(2) : parts
        }

        var errorDescription: String? {
            isNotebook ? String(localized: "The file didn't arrive. Save it to Files from the other app, then bring it in here with Import Notebooks. (\(place))")
                       : String(localized: "The file didn't arrive. Save it to Files from the other app, then bring it in here with Import PDF. (\(place))")
        }
    }

    /// Copies each dropped PDF into `holding` under its own name, so the import can read it after the drop is over.
    /// Anything that isn't a PDF, or can't be read, is left out.
    @MainActor
    static func receive(_ providers: [NSItemProvider], holding: URL = holding) async -> [URL] {
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
            if let url = await copy(provider, into: holding) { urls.append(url) }
        }
        return urls
    }

    @MainActor
    private static func copy(_ provider: NSItemProvider, into holding: URL) async -> URL? {
        let name = provider.suggestedName
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { source, _ in
                guard let source else { return continuation.resume(returning: nil) }
                let file = name.flatMap { $0.isEmpty ? nil : $0 } ?? source.deletingPathExtension().lastPathComponent
                let folder = holding.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                let destination = folder.appending(path: (file as NSString).pathExtension.lowercased() == "pdf" ? file : "\(file).pdf")
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: source, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
