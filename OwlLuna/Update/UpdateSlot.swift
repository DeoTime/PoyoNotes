import AppleArchive
import CryptoKit
import Foundation
import System
import os

/// What a release says of itself: `update.json`, beside the archive it names.
struct UpdateRelease: Codable, Equatable, Sendable {
    let build: Int
    let archive: URL
    let sha256: String
    let size: Int64
}

enum UpdateError: LocalizedError, Equatable {
    case unreachable, damaged, notThisApp, needsNewerSystem, noRoom, couldNotReplace, nothingToGoBackTo

    var errorDescription: String? {
        switch self {
        case .unreachable: String(localized: "GitHub couldn't be reached. Check the connection and try again.")
        case .damaged: String(localized: "The update didn't arrive whole, so it wasn't used. Try again.")
        case .notThisApp: String(localized: "The update isn't a newer build of this app, so it wasn't used.")
        case .needsNewerSystem: String(localized: "The update needs a newer version of iPadOS.")
        case .noRoom: String(localized: "There isn't enough free space for the update.")
        case .couldNotReplace: String(localized: "The app couldn't be replaced. This version is still here and nothing was changed.")
        case .nothingToGoBackTo: String(localized: "There is no earlier version to go back to.")
        }
    }
}

/// The app's own place in LiveContainer, and beside its data the versions waiting to go there or taken from there.
///
/// LiveContainer keeps an app as a folder this app may write to, with its own notes on it in LCAppInfo.plist. A new
/// version is put there without the note of what was patched, so LiveContainer patches and signs it when it is next
/// opened, as it does an app just installed. The version it replaces stays patched and signed, and is kept out of
/// LiveContainer's list: deleting it there could delete the notebooks with it.
struct UpdateSlot: Sendable {
    static let notes = "LCAppInfo.plist"

    /// Launches of a new version that never got as far as showing the library before the old one is put back.
    static let triesAllowed = 2

    /// Kept beside the versions, where both of them can read it.
    struct Record: Codable, Equatable, Sendable {
        /// The build being tried out, until it has shown the library once.
        var trial: Int?
        /// How many times it has been opened without getting there.
        var tries = 0
        /// The newest build that was given up. Only a newer one is offered.
        var skipped = 0
        /// The build given up without being asked, until that has been said.
        var failed: Int?
    }

    /// The app where LiveContainer opens it.
    let live: URL
    let folder: URL

    var incoming: URL { folder.appending(path: "incoming", directoryHint: .isDirectory) }
    var previous: URL { folder.appending(path: "previous", directoryHint: .isDirectory) }
    private var unpacking: URL { folder.appending(path: "unpacking", directoryHint: .isDirectory) }
    private var recordFile: URL { folder.appending(path: "record.json") }

    /// Nil anywhere but in LiveContainer, where the app can't write to itself.
    init?(live: URL, folder: URL) {
        guard live.pathExtension == "app", live.deletingLastPathComponent().lastPathComponent == "Applications",
              Self.plist(live.appending(path: Self.notes)) != nil else { return nil }
        self.live = live
        self.folder = folder
    }

    static let current = UpdateSlot(live: Bundle.main.bundleURL, folder: URL.libraryDirectory.appending(path: "Updates", directoryHint: .isDirectory))

    // MARK: What is where

    static func build(of bundle: URL) -> Int? {
        (plist(bundle.appending(path: "Info.plist"))?["CFBundleVersion"] as? String).flatMap(Int.init)
    }

    var record: Record {
        (try? Data(contentsOf: recordFile)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) } ?? Record()
    }

    func save(_ record: Record) throws {
        try makeFolder()
        try JSONEncoder().encode(record).write(to: recordFile, options: .atomic)
    }

    private func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    // MARK: Getting a version ready

    /// Unpacks a downloaded archive and checks it is this app, newer than `installed`. Only one that passes becomes `incoming`.
    func prepare(_ archive: URL, as release: UpdateRelease, over installed: Int,
                 system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) throws {
        guard try Self.digest(of: archive) == release.sha256.lowercased() else { throw UpdateError.damaged }
        let files = FileManager.default
        do {
            try makeFolder()
            try Self.remove(unpacking)
            try files.createDirectory(at: unpacking, withIntermediateDirectories: true)
            defer { try? Self.remove(unpacking) }
            try Self.unpack(archive, to: unpacking)
            try check(unpacking, is: release.build, over: installed, system: system)
            try Self.remove(incoming)
            try files.moveItem(at: unpacking, to: incoming)
        } catch let error as UpdateError {
            throw error
        } catch {
            throw (error as NSError).isOutOfSpace ? UpdateError.noRoom : UpdateError.damaged
        }
    }

    private func check(_ bundle: URL, is build: Int, over installed: Int, system: OperatingSystemVersion) throws {
        guard let info = Self.plist(bundle.appending(path: "Info.plist")), let program = info["CFBundleExecutable"] as? String,
              !program.isEmpty, !program.contains("/") else { throw UpdateError.damaged }
        let file = bundle.appending(path: program).path(percentEncoded: false)
        guard let size = try FileManager.default.attributesOfItem(atPath: file)[.size] as? Int, size > 0 else { throw UpdateError.damaged }
        guard let identifier, info["CFBundleIdentifier"] as? String == identifier, Self.build(of: bundle) == build, build > installed else {
            throw UpdateError.notThisApp
        }
        if let least = info["MinimumOSVersion"] as? String {
            let needed = least.split(separator: ".").map { Int($0) ?? 0 }, has = [system.majorVersion, system.minorVersion, system.patchVersion]
            if has.lexicographicallyPrecedes(needed) { throw UpdateError.needsNewerSystem }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
    }

    /// The app's own bundle ID, which LiveContainer keeps in its notes when it lends the app its own.
    private var identifier: String? {
        Self.plist(live.appending(path: Self.notes))?["LCOrignalBundleIdentifier"] as? String
            ?? Self.plist(live.appending(path: "Info.plist"))?["CFBundleIdentifier"] as? String
    }

    // MARK: Changing places

    /// Puts the version that is ready where LiveContainer opens it, in one step that either happens or doesn't, and keeps
    /// the one it replaces. The app has to close straight after, as what it still reads from its folder is the new version's.
    func install() throws {
        guard let build = Self.build(of: incoming) else { throw UpdateError.couldNotReplace }
        let before = record
        do {
            try carryNotes()
            try Self.remove(previous)
            var record = before
            record.trial = build
            record.tries = 0
            record.failed = nil
            try save(record)
            try Self.swap(live, incoming)
        } catch {
            try? save(before)
            throw UpdateError.couldNotReplace
        }
        try? FileManager.default.moveItem(at: incoming, to: previous)
    }

    /// Puts the version before this one back. The one given up isn't offered again.
    func goBack(unasked: Bool = false) throws {
        guard let given = Self.build(of: live), Self.build(of: previous) != nil else { throw UpdateError.nothingToGoBackTo }
        let before = record
        do {
            var record = before
            record.trial = nil
            record.tries = 0
            record.skipped = max(given, record.skipped)
            record.failed = unasked ? given : nil
            try save(record)
            try Self.swap(live, previous)
        } catch {
            try? save(before)
            throw UpdateError.couldNotReplace
        }
        // What is there now is the version given up.
        try? Self.remove(previous)
        try? Self.remove(incoming)
    }

    /// Called first thing at every launch. True when a new version has failed to get going too often and the one before
    /// it was put back, so the app should close.
    func beginLaunch() -> Bool {
        // The app was stopped between changing places and putting the old version away.
        if let build = Self.build(of: live), let left = Self.build(of: incoming), left < build, Self.build(of: previous) == nil {
            try? FileManager.default.moveItem(at: incoming, to: previous)
        }
        var record = record
        guard let trial = record.trial else { return false }
        guard trial == Self.build(of: live) else {
            record.trial = nil
            record.tries = 0
            try? save(record)
            return false
        }
        if record.tries >= Self.triesAllowed, (try? goBack(unasked: true)) != nil { return true }
        record.tries += 1
        try? save(record)
        return false
    }

    /// The new version showed the library, so it stays.
    func launchWorked() {
        var record = record
        guard record.trial != nil else { return }
        record.trial = nil
        record.tries = 0
        try? save(record)
    }

    /// LiveContainer's notes go along, with the app's data and settings in them, less those on what was patched and signed.
    private func carryNotes() throws {
        guard var notes = Self.plist(live.appending(path: Self.notes)) else { throw UpdateError.couldNotReplace }
        for key in ["LCPatchRevision", "LCExpirationDate", "LCJITLessSignID"] { notes[key] = nil }
        try Self.write(notes, to: incoming.appending(path: Self.notes))
        if notes["doUseLCBundleId"] as? Bool == true, let lent = Self.plist(live.appending(path: "Info.plist"))?["CFBundleIdentifier"] {
            guard var info = Self.plist(incoming.appending(path: "Info.plist")) else { throw UpdateError.couldNotReplace }
            info["CFBundleIdentifier"] = lent
            try Self.write(info, to: incoming.appending(path: "Info.plist"))
        }
    }

    // MARK: Files

    private static func swap(_ one: URL, _ other: URL) throws {
        guard renamex_np(one.path(percentEncoded: false), other.path(percentEncoded: false), UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func remove(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
    }

    private static func plist(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
    }

    private static func write(_ plist: [String: Any], to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: url, options: .atomic)
    }

    static func digest(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func unpack(_ archive: URL, to directory: URL) throws {
        guard let file = ArchiveByteStream.fileStream(path: FilePath(archive.path(percentEncoded: false)), mode: .readOnly, options: [],
                                                      permissions: FilePermissions(rawValue: 0o644)) else { throw UpdateError.damaged }
        defer { try? file.close() }
        guard let decompress = ArchiveByteStream.decompressionStream(readingFrom: file) else { throw UpdateError.damaged }
        defer { try? decompress.close() }
        guard let decode = ArchiveStream.decodeStream(readingFrom: decompress) else { throw UpdateError.damaged }
        defer { try? decode.close() }
        // A file that can't be written is only reported here, from another thread.
        let failed = OSAllocatedUnfairLock<Int32?>(initialState: nil)
        let inside: ArchiveHeader.EntryFilter = { message, path, _ in
            if message == .extractFail {
                let code = errno
                failed.withLock { $0 = $0 ?? code }
                return .cancel
            }
            return path.isAbsolute || path.components.contains { $0.string == ".." } ? .skip : .ok
        }
        guard let extract = ArchiveStream.extractStream(extractingTo: FilePath(directory.path(percentEncoded: false)), selectUsing: inside,
                                                        flags: [.ignoreOperationNotPermitted]) else { throw CocoaError(.fileWriteUnknown) }
        var finished = true
        do { _ = try ArchiveStream.process(readingFrom: decode, writingTo: extract) } catch { finished = false }
        do { try extract.close() } catch { finished = false }
        if let code = failed.withLock({ $0 }) { throw code == ENOSPC ? UpdateError.noRoom : UpdateError.damaged }
        guard finished else { throw UpdateError.damaged }
    }
}
