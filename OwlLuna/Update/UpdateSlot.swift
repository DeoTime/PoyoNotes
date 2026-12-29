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
    /// What people call it, such as 1.2.0. Only the build says which of two is newer.
    var version: String?
}

enum UpdateError: LocalizedError, Equatable {
    case unreachable, notGitHub, notThisApp, needsNewerSystem, notOpened, noRoom, couldNotReplace, nothingToGoBackTo
    /// Other bytes than the release's came, this many of the number it has.
    case damaged(got: Int64, of: Int64)
    /// Where putting it beside the app stopped, and what the system said.
    case couldNotUnpack(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: String(localized: "GitHub couldn't be reached. Check the connection and try again.")
        case .notGitHub: String(localized: "The answer wasn't GitHub's. Something on this network may be in the way. Try again on another one.")
        case .damaged(let got, let whole): String(localized: "The update didn't arrive whole, so it wasn't used. Try again. (\(got) of \(whole) bytes)")
        case .couldNotUnpack(let why): String(localized: "The update couldn't be unpacked. This version is still here and nothing was changed. (\(why))")
        case .notOpened: String(localized: "LiveContainer couldn't be asked to update the app, and nothing was changed. Open the app full screen from LiveContainer's list and update it there.")
        case .notThisApp: String(localized: "The update isn't a newer build of this app, so it wasn't used.")
        case .needsNewerSystem: String(localized: "The update needs a newer version of iPadOS.")
        case .noRoom: String(localized: "There isn't enough free space for the update.")
        case .couldNotReplace: String(localized: "The app couldn't be replaced. This version is still here and nothing was changed.")
        case .nothingToGoBackTo: String(localized: "There is no earlier version to go back to.")
        }
    }
}

/// The app's own place in LiveContainer, and beside it the versions waiting to go there or taken from there.
///
/// LiveContainer keeps an app as a folder this app may write to, with its own notes on it in LCAppInfo.plist. A new
/// version is put there without the note of what was patched, so LiveContainer patches and signs it when it is next
/// opened, as it does an app just installed. The version it replaces stays patched and signed, and is kept out of
/// LiveContainer's list: deleting it there could delete the notebooks with it.
struct UpdateSlot: Sendable {
    static let notes = "LCAppInfo.plist"

    /// Launches of a new version that never got as far as showing the library before the old one is put back.
    static let triesAllowed = 2
    /// How often leaving a new version before it is ready is taken for impatience, and not for one that never gets ready.
    static let excusesAllowed = 3

    /// Kept beside the versions, where both of them can read it.
    struct Record: Codable, Equatable, Sendable {
        /// The build being tried out, until it has shown the library once.
        var trial: Int?
        /// How many times it has been opened without getting there.
        var tries = 0
        /// How many of those weren't counted, because the app was left before the library was up.
        var excused = 0
        /// The newest build that was given up. Only a newer one is offered.
        var skipped = 0
        /// The build given up without being asked, until that has been said.
        var failed: Int?
        /// That build's version, as nothing is left of it to read it from.
        var failedVersion: String?
        /// The build being given up, from before the one before it is put back until everything about that is done.
        var returning: Int?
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

    static let current = UpdateSlot(live: Bundle.main.bundleURL)

    /// The versions are kept beside the app, where every data folder it is opened with finds the same ones and changing places
    /// never crosses to another disk. LiveContainer lists only what ends in ".app".
    init?(live: URL) {
        self.init(live: live, folder: live.deletingLastPathComponent().appending(path: live.lastPathComponent + ".updates", directoryHint: .isDirectory))
    }

    // MARK: What is where

    static func build(of bundle: URL) -> Int? {
        (plist(bundle.appending(path: "Info.plist"))?["CFBundleVersion"] as? String).flatMap(Int.init)
    }

    /// Such as 1.2.0. Nil for a build from before releases had versions: they all said 1.0.
    static func version(of bundle: URL) -> String? {
        guard let version = plist(bundle.appending(path: "Info.plist"))?["CFBundleShortVersionString"] as? String else { return nil }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { Int($0) != nil } ? version : nil
    }

    /// Whether LiveContainer has opened this version. One it hasn't is without its notes, and would open with none of the notebooks.
    private static func hasRun(_ bundle: URL) -> Bool { plist(bundle.appending(path: notes))?["LCPatchRevision"] != nil }

    /// The newest build that was given up, as far as can be told: in a window only the app's own folder can be read, so it is in there too.
    var skipped: Int {
        let inside = (try? String(contentsOf: skippedFile, encoding: .utf8)).flatMap { Int($0) } ?? 0
        return max(inside, record.skipped)
    }

    private var skippedFile: URL { live.appending(path: "SkippedUpdate") }

    private func noteSkipped() {
        let skipped = record.skipped
        guard skipped > 0, skipped > Self.build(of: live) ?? 0, (try? String(contentsOf: skippedFile, encoding: .utf8)) != String(skipped) else { return }
        try? Data(String(skipped).utf8).write(to: skippedFile, options: .atomic)
    }

    /// The data folders LiveContainer lists as this app's.
    var dataFolders: Set<String> {
        guard let notes = Self.plist(live.appending(path: Self.notes)) else { return [] }
        let listed = (notes["LCContainers"] as? [[String: Any]] ?? []).compactMap { $0["folderName"] as? String }
        return Set(listed + [notes["LCDataUUID"] as? String].compactMap(\.self))
    }

    var canGoBack: Bool { Self.build(of: previous) != nil && Self.hasRun(previous) }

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

    /// Why a version can't be put beside the app, nil when it can. LiveContainer lets an app of its own that runs in a
    /// window write to the app's folder and its data, and to nothing beside them.
    func refusal() -> UpdateError? {
        let probe = folder.appending(path: "probe")
        do {
            try makeFolder()
            try Data([1]).write(to: probe)
            try Self.remove(probe)
            return nil
        } catch {
            return Self.failure(error, at: "folder")
        }
    }

    /// What went wrong and where, in few enough words to read from a picture of the screen.
    private static func failure(_ error: any Error, at step: String) -> UpdateError {
        if let error = error as? UpdateError { return error }
        if (error as NSError).isOutOfSpace { return .noRoom }
        var words: [String] = [], next: NSError? = error as NSError
        while let cause = next, words.count < 3 {
            words.append("\(cause.domain) \(cause.code)")
            next = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .couldNotUnpack("\(step): \(words.joined(separator: ", "))")
    }

    /// Unpacks a downloaded archive and checks it is this app, newer than `installed`. Only one that passes becomes `incoming`.
    func prepare(_ archive: URL, as release: UpdateRelease, over installed: Int,
                 system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) throws {
        let files = FileManager.default
        var step = "read"
        do {
            guard try Self.digest(of: archive) == release.sha256.lowercased() else {
                let got = try files.attributesOfItem(atPath: archive.path(percentEncoded: false))[.size] as? Int64
                throw UpdateError.damaged(got: got ?? 0, of: release.size)
            }
            step = "folder"
            try makeFolder()
            try Self.remove(unpacking)
            try files.createDirectory(at: unpacking, withIntermediateDirectories: true)
            defer { try? Self.remove(unpacking) }
            step = "unpack"
            try Self.unpack(archive, to: unpacking)
            step = "check"
            try check(unpacking, is: release.build, over: installed, system: system)
            step = "keep"
            try discard(incoming)
            try files.moveItem(at: unpacking, to: incoming)
        } catch {
            throw Self.failure(error, at: step)
        }
    }

    private func check(_ bundle: URL, is build: Int, over installed: Int, system: OperatingSystemVersion) throws {
        guard let info = Self.plist(bundle.appending(path: "Info.plist")), let program = info["CFBundleExecutable"] as? String,
              !program.isEmpty, !program.contains("/") else { throw UpdateError.couldNotUnpack("no Info.plist") }
        let file = bundle.appending(path: program).path(percentEncoded: false)
        guard let size = try FileManager.default.attributesOfItem(atPath: file)[.size] as? Int, size > 0 else { throw UpdateError.couldNotUnpack("no program") }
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
            try carryNotes(to: incoming, asItWas: false)
            try discard(previous)
            var record = before
            record.trial = build
            record.tries = 0
            record.excused = 0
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
        guard let given = Self.build(of: live), canGoBack else { throw UpdateError.nothingToGoBackTo }
        let before = record
        do {
            // With notes that can't be read it still goes back, with the ones it had.
            try? carryNotes(to: previous, asItWas: true)
            // A build on trial stays so until it is gone, so being stopped here only means trying again.
            var record = before
            record.returning = given
            record.failed = unasked ? given : nil
            record.failedVersion = unasked ? Self.version(of: live) : nil
            try save(record)
            try Self.swap(live, previous)
        } catch {
            try? save(before)
            throw UpdateError.couldNotReplace
        }
        finishReturn(from: given)
    }

    /// What `previous` holds now is the version given up.
    private func finishReturn(from given: Int) {
        try? discard(previous)
        try? discard(incoming)
        var record = record
        record.trial = nil
        record.tries = 0
        record.skipped = max(given, record.skipped)
        record.returning = nil
        try? save(record)
        noteSkipped()
    }

    /// Called first thing at every launch. True when a new version has failed to get going too often and the one before
    /// it was put back, so the app should close.
    func beginLaunch() -> Bool {
        let build = Self.build(of: live)
        var record = record
        if let given = record.returning {
            if given == build {
                // It was stopped before they changed places.
                record.returning = nil
                record.failed = nil
                try? save(record)
            } else {
                finishReturn(from: given)
                record = self.record
            }
        }
        noteSkipped()
        if let build, let left = Self.build(of: incoming), left <= build {
            // Stopped between changing places and putting the old version away, or else fetched and never used.
            if left < build, Self.build(of: previous) == nil, Self.hasRun(incoming) {
                try? FileManager.default.moveItem(at: incoming, to: previous)
            } else {
                try? discard(incoming)
            }
        }
        guard let trial = record.trial else { return false }
        guard trial == build else {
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

    /// The app was left before the library was up, which isn't the new version's failure unless it happens every time.
    func leftEarly() {
        var record = record
        guard record.trial != nil, record.tries > 0, record.excused < Self.excusesAllowed else { return }
        record.tries -= 1
        record.excused += 1
        try? save(record)
    }

    /// The new version has shown the library and gone on running, so it stays.
    func launchWorked() {
        var record = record
        guard record.trial != nil else { return }
        record.trial = nil
        record.tries = 0
        try? save(record)
    }

    /// LiveContainer's notes as they are now go along, with the app's data folders, its lock and its settings in them. What
    /// they say of the program itself, how it was patched and signed, belongs to one version: a version `asItWas` keeps
    /// its own, and a new one has none yet, so LiveContainer patches and signs it.
    private func carryNotes(to bundle: URL, asItWas: Bool) throws {
        guard var notes = Self.plist(live.appending(path: Self.notes)), var info = Self.plist(bundle.appending(path: "Info.plist")),
              let identifier = Self.plist(live.appending(path: "Info.plist"))?["CFBundleIdentifier"] as? String else { throw UpdateError.couldNotReplace }
        let own = asItWas ? Self.plist(bundle.appending(path: Self.notes)) ?? [:] : [:]
        // LiveContainer turned this off itself for a program it had no room in.
        if asItWas || notes["LCTweakLoaderCantInject"] != nil { notes["dontInjectTweakLoader"] = own["dontInjectTweakLoader"] }
        for key in ["LCPatchRevision", "LCExpirationDate", "LCJITLessSignID", "segCountMismatch", "LCTweakLoaderCantInject"] { notes[key] = own[key] }
        if asItWas {
            notes["spoofSDKVersion"] = own["spoofSDKVersion"]
        } else if let old = notes["spoofSDKVersion"] as? Int, old != 0, let sdk = Self.sdk(in: info) {
            notes["spoofSDKVersion"] = sdk
        }
        try Self.write(notes, to: bundle.appending(path: Self.notes))
        // LiveContainer can lend the app its own ID, or have taken it back since.
        if info["CFBundleIdentifier"] as? String != identifier {
            info["CFBundleIdentifier"] = identifier
            try Self.write(info, to: bundle.appending(path: "Info.plist"))
        }
    }

    /// The SDK a build was made with, as a program says it: 26.1 is 0x1A0100.
    private static func sdk(in info: [String: Any]) -> Int? {
        guard let parts = (info["DTPlatformVersion"] as? String)?.split(separator: ".").map({ Int($0) }), let major = parts.first ?? nil else { return nil }
        let minor = parts.count > 1 ? parts[1] ?? 0 : 0, patch = parts.count > 2 ? parts[2] ?? 0 : 0
        return major << 16 | minor << 8 | patch
    }

    // MARK: Files

    private static func swap(_ one: URL, _ other: URL) throws {
        guard renamex_np(one.path(percentEncoded: false), other.path(percentEncoded: false), UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Takes a version away under another name first, so one that is half deleted is never taken for a whole one.
    func discard(_ bundle: URL) throws {
        guard FileManager.default.fileExists(atPath: bundle.path(percentEncoded: false)) else { return }
        let gone = folder.appending(path: Self.discarded + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: bundle, to: gone)
        try? FileManager.default.removeItem(at: gone)
    }

    private static let discarded = "discarded-"

    /// What was being deleted when the app was stopped.
    func sweep() {
        for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where item.lastPathComponent.hasPrefix(Self.discarded) { try? FileManager.default.removeItem(at: item) }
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
                                                      permissions: FilePermissions(rawValue: 0o644)) else { throw UpdateError.couldNotUnpack("open") }
        defer { try? file.close() }
        guard let decompress = ArchiveByteStream.decompressionStream(readingFrom: file) else { throw UpdateError.couldNotUnpack("decompress") }
        defer { try? decompress.close() }
        guard let decode = ArchiveStream.decodeStream(readingFrom: decompress) else { throw UpdateError.couldNotUnpack("decode") }
        defer { try? decode.close() }
        // A file that can't be written is only named here, from another thread.
        let failed = OSAllocatedUnfairLock<Refused?>(initialState: nil)
        let inside: ArchiveHeader.EntryFilter = { message, path, _ in
            if message == .extractFail {
                let refused = Refused(code: errno, path: path.string)
                failed.withLock { $0 = $0 ?? refused }
                return .cancel
            }
            return path.isAbsolute || path.components.contains { $0.string == ".." } ? .skip : .ok
        }
        guard let extract = ArchiveStream.extractStream(extractingTo: FilePath(directory.path(percentEncoded: false)), selectUsing: inside,
                                                        flags: [.ignoreOperationNotPermitted]) else { throw CocoaError(.fileWriteUnknown) }
        var stopped: (any Error)?
        do { _ = try ArchiveStream.process(readingFrom: decode, writingTo: extract) } catch { stopped = error }
        do { try extract.close() } catch { stopped = stopped ?? error }
        if let refused = failed.withLock({ $0 }) {
            throw refused.code == ENOSPC ? UpdateError.noRoom : UpdateError.couldNotUnpack("\(refused.path): \(refused.code)")
        }
        if let stopped { throw stopped }
    }

    /// The first file that couldn't be written, with the system's number for why.
    private struct Refused: Sendable {
        let code: Int32
        let path: String
    }
}
