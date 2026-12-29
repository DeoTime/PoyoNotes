import AppleArchive
import System
import XCTest
@testable import OwlLuna

/// The app replacing itself in LiveContainer: what is accepted, what goes along, and the way back.
@MainActor
final class UpdateTests: XCTestCase {
    private let feed = URL(string: "https://example.com/latest/update.json")!

    /// An app folder as a build leaves it, with a file of its own to tell it by.
    private func fill(_ bundle: URL, build: Int, id: String = "dev.test.App", least: String = "18.0", sdk: String = "27.1",
                      version: String = "1.0") throws {
        try FileManager.default.createDirectory(at: bundle.appending(path: "Assets"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleVersion": String(build), "CFBundleExecutable": "App", "MinimumOSVersion": least,
                                   "DTPlatformVersion": sdk, "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: bundle.appending(path: "Info.plist"))
        try Data("program \(build)".utf8).write(to: bundle.appending(path: "App"))
        try Data("picture \(build)".utf8).write(to: bundle.appending(path: "Assets/one"))
    }

    private func plist(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
    }

    /// The app installed as LiveContainer keeps it.
    private func makeSlot(build: Int, notes extra: [String: Any] = [:]) throws -> UpdateSlot {
        let root = temporaryRoot(self).url, live = root.appending(path: "Applications/dev.test.App.app", directoryHint: .isDirectory)
        try fill(live, build: build)
        let notes = ["LCPatchRevision": 7, "LCDataUUID": "data", "LCContainers": [["folderName": "data"]], "isLocked": true].merging(extra) { $1 }
        try PropertyListSerialization.data(fromPropertyList: notes, format: .binary, options: 0).write(to: live.appending(path: UpdateSlot.notes))
        return try XCTUnwrap(UpdateSlot(live: live, folder: root.appending(path: "Updates", directoryHint: .isDirectory)))
    }

    private func makeArchive(build: Int, id: String = "dev.test.App", least: String = "18.0", version: String = "1.0") throws -> (file: URL, release: UpdateRelease) {
        let root = temporaryRoot(self).url, bundle = root.appending(path: "bundle"), file = root.appending(path: "app.aar")
        try fill(bundle, build: build, id: id, least: least, version: version)
        let out = try XCTUnwrap(ArchiveByteStream.fileStream(path: FilePath(file.path(percentEncoded: false)), mode: .writeOnly,
                                                             options: [.create, .truncate], permissions: FilePermissions(rawValue: 0o644)))
        let compress = try XCTUnwrap(ArchiveByteStream.compressionStream(using: .lzfse, writingTo: out))
        let encode = try XCTUnwrap(ArchiveStream.encodeStream(writingTo: compress))
        try encode.writeDirectoryContents(archiveFrom: FilePath(bundle.path(percentEncoded: false)), keySet: XCTUnwrap(ArchiveHeader.FieldKeySet("TYP,PAT,DAT,MOD,MTM")))
        try encode.close()
        try compress.close()
        try out.close()
        return (file, UpdateRelease(build: build, archive: URL(string: "https://example.com/\(build)/app.aar")!, sha256: try UpdateSlot.digest(of: file), size: try size(of: file),
                                    version: UpdateSlot.version(of: bundle)))
    }

    private func size(of file: URL) throws -> Int64 { Int64(try Data(contentsOf: file).count) }

    private func prepare(_ slot: UpdateSlot, build: Int) throws {
        let (file, release) = try makeArchive(build: build)
        try slot.prepare(file, as: release, over: try XCTUnwrap(UpdateSlot.build(of: slot.live)))
    }

    /// Changes LiveContainer's notes on the app, as its settings do.
    private func note(_ slot: UpdateSlot, _ change: (inout [String: Any]) -> Void) throws {
        let file = slot.live.appending(path: UpdateSlot.notes)
        var notes = try plist(file)
        change(&notes)
        try PropertyListSerialization.data(fromPropertyList: notes, format: .binary, options: 0).write(to: file)
    }

    private func text(_ file: String, in bundle: URL) -> String? { try? String(contentsOf: bundle.appending(path: file), encoding: .utf8) }

    func testOnlyAnAppInLiveContainerHasAPlace() throws {
        let root = temporaryRoot(self).url, folder = root.appending(path: "Updates")
        let app = root.appending(path: "Applications/App.app")
        try fill(app, build: 1)
        XCTAssertNil(UpdateSlot(live: app, folder: folder), "installed the usual way, it has no notes of LiveContainer's")
        XCTAssertNil(UpdateSlot(live: root.appending(path: "Elsewhere/App.app"), folder: folder))
        XCTAssertNil(UpdateSlot.current, "nor has the app under test")
    }

    func testANewVersionTakesThePlaceAndTheNotesGoAlong() throws {
        let slot = try makeSlot(build: 5)
        try prepare(slot, build: 6)
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 5, "nothing changes until it is asked to")
        try slot.install()
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 6)
        XCTAssertEqual(text("App", in: slot.live), "program 6")
        XCTAssertEqual(text("Assets/one", in: slot.live), "picture 6")
        let notes = try plist(slot.live.appending(path: UpdateSlot.notes))
        XCTAssertNil(notes["LCPatchRevision"], "so LiveContainer patches and signs it")
        XCTAssertEqual(notes["LCDataUUID"] as? String, "data", "with the same notebooks")
        XCTAssertEqual((notes["LCContainers"] as? [[String: String]])?.first?["folderName"], "data")
        XCTAssertEqual(notes["isLocked"] as? Bool, true)
        XCTAssertEqual(UpdateSlot.build(of: slot.previous), 5)
        XCTAssertEqual(try plist(slot.previous.appending(path: UpdateSlot.notes))["LCPatchRevision"] as? Int, 7, "the old one is ready to run")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: slot.live.deletingLastPathComponent().path), ["dev.test.App.app"],
                       "LiveContainer lists one app, not two that share their notebooks")
    }

    func testAnAppLentLiveContainersIDKeepsIt() throws {
        let slot = try makeSlot(build: 5, notes: ["doUseLCBundleId": true, "LCOrignalBundleIdentifier": "dev.test.App"])
        var info = try plist(slot.live.appending(path: "Info.plist"))
        info["CFBundleIdentifier"] = "com.live.container"
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: slot.live.appending(path: "Info.plist"))
        try prepare(slot, build: 6)
        try slot.install()
        XCTAssertEqual(try plist(slot.live.appending(path: "Info.plist"))["CFBundleIdentifier"] as? String, "com.live.container")
        XCTAssertEqual(try plist(slot.live.appending(path: UpdateSlot.notes))["LCOrignalBundleIdentifier"] as? String, "dev.test.App")
    }

    func testWhatIsWrongIsNeverUsed() throws {
        let slot = try makeSlot(build: 5)
        func refused(_ wanted: UpdateError, _ made: (file: URL, release: UpdateRelease), line: UInt = #line) {
            XCTAssertThrowsError(try slot.prepare(made.file, as: made.release, over: 5), line: line) { XCTAssertEqual($0 as? UpdateError, wanted, line: line) }
            XCTAssertNil(UpdateSlot.build(of: slot.incoming), line: line)
        }
        refused(.notThisApp, try makeArchive(build: 5))
        refused(.notThisApp, try makeArchive(build: 4))
        refused(.notThisApp, try makeArchive(build: 6, id: "dev.test.Other"))
        refused(.needsNewerSystem, try makeArchive(build: 6, least: "99.0"))
        var made = try makeArchive(build: 6)
        made.release = UpdateRelease(build: 7, archive: made.release.archive, sha256: made.release.sha256, size: 1)
        refused(.notThisApp, made)
        made = try makeArchive(build: 6)
        try (Data(contentsOf: made.file) + Data([0])).write(to: made.file)
        refused(.damaged(got: made.release.size + 1, of: made.release.size), made)
        try Data("not an archive".utf8).write(to: made.file)
        made.release = UpdateRelease(build: 6, archive: made.release.archive, sha256: try UpdateSlot.digest(of: made.file), size: 14)
        XCTAssertThrowsError(try slot.prepare(made.file, as: made.release, over: 5)) {
            guard case .couldNotUnpack(let why) = $0 as? UpdateError else { return XCTFail("\($0)") }
            XCTAssertFalse(why.isEmpty)
        }
        XCTAssertNil(UpdateSlot.build(of: slot.incoming))
        XCTAssertThrowsError(try slot.install(), "with nothing ready")
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 5)
        XCTAssertNil(slot.record.trial)
    }

    func testAVersionThatNeverStartsIsPutBack() throws {
        let slot = try makeSlot(build: 5)
        try prepare(slot, build: 6)
        try slot.install()
        XCTAssertFalse(slot.beginLaunch())
        XCTAssertFalse(slot.beginLaunch())
        XCTAssertTrue(slot.beginLaunch(), "it stopped twice before the library showed")
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 5)
        XCTAssertEqual(try plist(slot.live.appending(path: UpdateSlot.notes))["LCPatchRevision"] as? Int, 7)
        XCTAssertEqual(slot.record, .init(trial: nil, tries: 0, skipped: 6, failed: 6))
        XCTAssertFalse(slot.beginLaunch(), "the old one just runs")
    }

    func testAVersionThatStartsStays() throws {
        let slot = try makeSlot(build: 5)
        try prepare(slot, build: 6)
        try slot.install()
        XCTAssertFalse(slot.beginLaunch())
        slot.launchWorked()
        for _ in 0..<5 { XCTAssertFalse(slot.beginLaunch()) }
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 6)
        try slot.goBack()
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 5)
        XCTAssertEqual(slot.record, .init(trial: nil, tries: 0, skipped: 6, failed: nil))
        XCTAssertThrowsError(try slot.goBack()) { XCTAssertEqual($0 as? UpdateError, .nothingToGoBackTo) }
    }

    func testGoingBackKeepsWhatLiveContainerWasToldSince() throws {
        let slot = try makeSlot(build: 5, notes: ["spoofSDKVersion": 0x1A0000])
        try prepare(slot, build: 6)
        try slot.install()
        XCTAssertEqual(try plist(slot.live.appending(path: UpdateSlot.notes))["spoofSDKVersion"] as? Int, 0x1B0100, "the new build's own")
        try note(slot) {
            $0["LCPatchRevision"] = 8
            $0["segCountMismatch"] = true
            $0["LCContainers"] = [["folderName": "data"], ["folderName": "second"]]
            $0["isLocked"] = false
        }
        try slot.goBack()
        let notes = try plist(slot.live.appending(path: UpdateSlot.notes))
        XCTAssertEqual((notes["LCContainers"] as? [[String: String]])?.map { $0["folderName"] }, ["data", "second"], "or its notebooks would seem gone")
        XCTAssertEqual(notes["isLocked"] as? Bool, false)
        XCTAssertEqual(notes["LCPatchRevision"] as? Int, 7, "how the program was patched is its own")
        XCTAssertNil(notes["segCountMismatch"])
        XCTAssertEqual(notes["spoofSDKVersion"] as? Int, 0x1A0000)
    }

    func testAFetchedBuildThatWasNeverUsedIsNoWayBack() throws {
        let slot = try makeSlot(build: 5)
        try prepare(slot, build: 7)
        // A newer one is installed by hand meanwhile.
        try fill(slot.live, build: 8)
        XCTAssertFalse(slot.beginLaunch())
        XCTAssertFalse(slot.canGoBack)
        XCTAssertNil(UpdateSlot.build(of: slot.incoming))
        XCTAssertThrowsError(try slot.goBack()) { XCTAssertEqual($0 as? UpdateError, .nothingToGoBackTo) }
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 8)
    }

    func testLeavingBeforeTheLibraryIsUpIsNotAFailure() throws {
        let slot = try makeSlot(build: 5)
        try prepare(slot, build: 6)
        try slot.install()
        for _ in 0..<UpdateSlot.excusesAllowed {
            XCTAssertFalse(slot.beginLaunch())
            slot.leftEarly()
        }
        XCTAssertEqual(slot.record.tries, 0)
        for _ in 0..<UpdateSlot.triesAllowed {
            XCTAssertFalse(slot.beginLaunch())
            slot.leftEarly()
        }
        XCTAssertTrue(slot.beginLaunch(), "one that is never ready is given up all the same")
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 5)
    }

    func testAReturnThatWasStoppedIsFinished() throws {
        let slot = try makeSlot(build: 5)
        try prepare(slot, build: 6)
        try slot.install()
        // Before they changed places: the build is still on trial, and is given up at the next launch.
        try slot.save(.init(trial: 6, tries: 2, failed: 6, returning: 6))
        XCTAssertTrue(slot.beginLaunch())
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 5)

        // And after: what was given up is cleared away and not offered again.
        let other = try makeSlot(build: 5)
        try fill(other.previous, build: 6)
        try other.save(.init(trial: 6, tries: 2, failed: 6, returning: 6))
        XCTAssertFalse(other.beginLaunch())
        XCTAssertEqual(other.record, .init(skipped: 6, failed: 6))
        XCTAssertNil(UpdateSlot.build(of: other.previous))
    }

    func testEveryDataFolderOfTheAppSharesTheVersions() throws {
        let slot = try makeSlot(build: 5), one = try XCTUnwrap(UpdateSlot(live: slot.live)), other = try XCTUnwrap(UpdateSlot(live: slot.live))
        try prepare(one, build: 6)
        XCTAssertEqual(UpdateSlot.build(of: other.incoming), 6)
        try other.install()
        XCTAssertEqual(one.record.trial, 6)
        let apps = try FileManager.default.contentsOfDirectory(atPath: slot.live.deletingLastPathComponent().path).filter { $0.hasSuffix(".app") }
        XCTAssertEqual(apps, ["dev.test.App.app"])
        try FileManager.default.createDirectory(at: one.folder.appending(path: "discarded-1"), withIntermediateDirectories: true)
        one.sweep()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: one.folder.path).sorted(), ["previous", "record.json"])
    }

    func testAnUpdateWaitsForWorkUnderWay() async {
        // The app around the tests may still be saving something of its own.
        await waitUntil { !WorkUnderWay.isAny }
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let work = UIApplication.shared.withBackgroundTime("Test") { for await _ in gate {} }
        XCTAssertTrue(WorkUnderWay.isAny)
        open.finish()
        await work.value
        await waitUntil { !WorkUnderWay.isAny }
        XCTAssertFalse(WorkUnderWay.isAny)
    }

    func testAnAppStoppedHalfwayThroughStillHasItsWayBack() throws {
        let slot = try makeSlot(build: 5)
        try prepare(slot, build: 6)
        try slot.install()
        try FileManager.default.moveItem(at: slot.previous, to: slot.incoming)
        XCTAssertFalse(slot.beginLaunch())
        XCTAssertEqual(UpdateSlot.build(of: slot.previous), 5)
        XCTAssertNil(UpdateSlot.build(of: slot.incoming))
    }

    // MARK: Looking

    private func makeCenter(_ slot: UpdateSlot, release: UpdateRelease?, archive: URL? = nil, asked: AskedURLs = AskedURLs(),
                            isWindowed: Bool = false, defaults kept: UserDefaults? = nil, host: LiveContainerHost = LiveContainerHost(),
                            home: URL? = nil, open: @escaping @MainActor (URL) async -> Bool = { _ in false }) throws -> UpdateCenter {
        let defaults = try kept ?? XCTUnwrap(UserDefaults(suiteName: "update-\(UUID().uuidString)"))
        return UpdateCenter(slot: slot, feed: feed, isWindowed: isWindowed, defaults: defaults, home: home ?? temporaryRoot(self).url) { request in
            asked.add(request)
            guard let release else { throw UpdateError.unreachable }
            return try JSONEncoder().encode(release)
        } download: { request in
            asked.add(request)
            guard let archive else { throw UpdateError.unreachable }
            let copy = archive.deletingLastPathComponent().appending(path: UUID().uuidString)
            try FileManager.default.copyItem(at: archive, to: copy)
            return copy
        } open: { await open($0) } host: { host }
    }

    func testANewBuildIsFetchedOnceAndMadeReady() async throws {
        let slot = try makeSlot(build: 5), made = try makeArchive(build: 6), asked = AskedURLs()
        let center = try makeCenter(slot, release: made.release, archive: made.file, asked: asked)
        center.lookIfDue()
        await center.finishLooking()
        XCTAssertEqual(center.status, .ready(6))
        XCTAssertEqual(asked.all.map(\.url), [feed, made.release.archive])
        XCTAssertFalse(try XCTUnwrap(asked.all.first).allowsExpensiveNetworkAccess, "unasked, only over Wi-Fi")
        center.lookIfDue()
        await center.finishLooking()
        XCTAssertEqual(asked.all.count, 2, "not again so soon")
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .ready(6))
        XCTAssertEqual(asked.all.count, 3, "what is ready isn't fetched again")
    }

    /// The build says which is newer, and the version is what is shown.
    func testABuildIsCalledByItsVersion() async throws {
        let slot = try makeSlot(build: 5), made = try makeArchive(build: 6, version: "1.2.0")
        let center = try makeCenter(slot, release: made.release, archive: made.file)
        XCTAssertEqual(center.fullName, "5", "every build from before versions said 1.0")
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .ready(6))
        XCTAssertEqual([center.name(of: 5), center.name(of: 6)], ["build 5", "1.2.0"])
        let again = try makeCenter(slot, release: nil)
        again.settle()
        XCTAssertEqual(again.name(of: 6), "1.2.0", "read from what was fetched")

        try slot.install()
        XCTAssertEqual(try makeCenter(slot, release: nil).fullName, "1.2.0 (6)")
        for _ in 0..<UpdateSlot.triesAllowed { XCTAssertFalse(slot.beginLaunch()) }
        XCTAssertTrue(slot.beginLaunch())
        XCTAssertEqual(slot.record.failed, 6)
        XCTAssertEqual(slot.record.failedVersion, "1.2.0", "nothing else is left of it")

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "update-\(UUID().uuidString)"))
        let next = try makeArchive(build: 7, version: "1.2.1"), window = try makeCenter(slot, release: next.release, isWindowed: true, defaults: defaults)
        window.look()
        await window.finishLooking()
        let reopened = try makeCenter(slot, release: nil, isWindowed: true, defaults: defaults)
        reopened.settle()
        XCTAssertEqual([window.name(of: 7), reopened.name(of: 7)], ["1.2.1", "1.2.1"])
    }

    func testAReleaseFromBeforeVersionsIsStillRead() throws {
        let old = #"{"build": 35, "archive": "https://example.com/app.aar", "sha256": "ab", "size": 1}"#
        let release = try JSONDecoder().decode(UpdateRelease.self, from: Data(old.utf8))
        XCTAssertEqual(release.build, 35)
        XCTAssertNil(release.version)
    }

    func testAReadyBuildIsAskedAboutAndLaterPutsItOffForADay() async throws {
        let slot = try makeSlot(build: 5), made = try makeArchive(build: 6)
        let center = try makeCenter(slot, release: made.release, archive: made.file), now = Date.now
        XCTAssertNil(center.toOffer(now: now), "nothing is ready")
        center.lookIfDue()
        await center.finishLooking()
        XCTAssertEqual(center.toOffer(now: now), 6)
        XCTAssertEqual(UpdateSlot.build(of: slot.live), 5, "it is only put in place when that is asked for")

        center.putOff(6, now: now)
        XCTAssertNil(center.toOffer(now: now.addingTimeInterval(3600)))
        XCTAssertEqual(center.toOffer(now: now.addingTimeInterval(UpdateCenter.putOffFor)), 6)
        XCTAssertEqual(center.toOffer(now: now.addingTimeInterval(-60)), 6, "a clock set back doesn't put it off for longer")
        center.putOff(5, now: now)
        XCTAssertEqual(center.toOffer(now: now), 6, "a newer build is asked about at once")
        center.isAutomatic = false
        XCTAssertNil(center.toOffer(now: now), "turned off, only Settings offers it")
    }

    func testABuildGivenUpIsNotOfferedAgain() async throws {
        let slot = try makeSlot(build: 5), made = try makeArchive(build: 6)
        try slot.save(.init(skipped: 6))
        let center = try makeCenter(slot, release: made.release, archive: made.file)
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .current)
        let next = try makeArchive(build: 7), later = try makeCenter(slot, release: next.release, archive: next.file)
        later.look()
        await later.finishLooking()
        XCTAssertEqual(later.status, .ready(7))
    }

    func testAnUpdateThatIsRefusedIsNotFetchedAtEveryOpening() async throws {
        let slot = try makeSlot(build: 5), made = try makeArchive(build: 6, least: "99.0"), asked = AskedURLs()
        let center = try makeCenter(slot, release: made.release, archive: made.file, asked: asked)
        for _ in 0..<2 {
            center.lookIfDue()
            await center.finishLooking()
        }
        XCTAssertEqual(asked.all.map(\.url), [feed, made.release.archive])
        center.lookIfDue(now: .now.addingTimeInterval(UpdateCenter.pause + 60))
        await center.finishLooking()
        XCTAssertEqual(asked.all.count, 4, "but it is tried again later")
        XCTAssertEqual(center.status, .idle)
    }

    func testABuildThatWasWithdrawnIsNotPutInPlace() async throws {
        let slot = try makeSlot(build: 5), old = try makeArchive(build: 5)
        try prepare(slot, build: 6)
        let center = try makeCenter(slot, release: old.release, archive: old.file)
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .current)
        XCTAssertNil(UpdateSlot.build(of: slot.incoming))
    }

    func testAnArchiveFromElsewhereIsNotFetched() async throws {
        let slot = try makeSlot(build: 5), asked = AskedURLs()
        for address in ["https://elsewhere.com/app.aar", "http://example.com/app.aar"] {
            let release = UpdateRelease(build: 6, archive: URL(string: address)!, sha256: "", size: 1)
            let center = try makeCenter(slot, release: release, asked: asked)
            center.look()
            await center.finishLooking()
            XCTAssertEqual(center.status, .failed(UpdateError.notThisApp.localizedDescription), address)
        }
        XCTAssertEqual(asked.all.map(\.url), [feed, feed])
    }

    /// In a LiveContainer window the app may write to its own folder and to nothing beside it.
    func testWhereNothingCanBePutBesideTheAppNothingIsDownloaded() async throws {
        let live = try makeSlot(build: 5).live, slot = try XCTUnwrap(UpdateSlot(live: live)), made = try makeArchive(build: 6), files = FileManager.default
        let around = live.deletingLastPathComponent().path
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: around)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: around) }

        let asked = AskedURLs(), full = try makeCenter(slot, release: made.release, archive: made.file, asked: asked)
        full.look()
        await full.finishLooking()
        guard case .failed(let words) = full.status else { return XCTFail("\(full.status)") }
        XCTAssertTrue(words.contains("folder: "), words)
        XCTAssertEqual(asked.all.map(\.url), [feed])

        let unasked = AskedURLs(), alone = try makeCenter(slot, release: made.release, archive: made.file, asked: unasked)
        for _ in 0..<2 {
            alone.lookIfDue()
            await alone.finishLooking()
        }
        XCTAssertEqual(unasked.all.map(\.url), [feed], "GitHub isn't asked at every opening")
        XCTAssertEqual(alone.status, .idle)

        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: around)
        full.look()
        await full.finishLooking()
        XCTAssertEqual(full.status, .ready(6))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: slot.folder.path), ["incoming"])
    }

    func testInAWindowLiveContainerIsAskedToInstallIt() async throws {
        let slot = try makeSlot(build: 5), made = try makeArchive(build: 6), asked = AskedURLs()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "update-\(UUID().uuidString)"))
        let opener = Opener()
        let center = try makeCenter(slot, release: made.release, archive: made.file, asked: asked, isWindowed: true, defaults: defaults) { opener.open($0) }
        center.lookIfDue()
        await center.finishLooking()
        XCTAssertEqual(center.toOffer(), 6)
        XCTAssertEqual(asked.all.map(\.url), [feed], "LiveContainer downloads it")
        XCTAssertNil(UpdateSlot.build(of: slot.incoming))
        XCTAssertTrue(center.howInWindow.contains("dev.test.App.app"), "the one to tap in LiveContainer's question")

        try await center.handOver()
        let address = try XCTUnwrap(opener.opened.first), parts = try XCTUnwrap(URLComponents(url: address, resolvingAgainstBaseURL: false))
        XCTAssertEqual([parts.scheme, parts.host], ["livecontainer", "install"])
        XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "url", value: "https://example.com/latest/MathNotes.ipa")])
        opener.isThere = false
        do {
            try await center.handOver()
            XCTFail("the app would close with nothing to replace it")
        } catch {
            XCTAssertEqual(error as? UpdateError, .notOpened)
        }

        // Opened again before the next look, it still knows. Once LiveContainer has put the build there, it is the newest.
        let again = try makeCenter(slot, release: nil, isWindowed: true, defaults: defaults)
        again.settle()
        XCTAssertEqual(again.toOffer(), 6)
        try fill(slot.live, build: 6)
        let updated = try makeCenter(slot, release: made.release, isWindowed: true, defaults: defaults)
        updated.settle()
        XCTAssertNil(updated.toOffer())
        updated.look()
        await updated.finishLooking()
        XCTAssertEqual(updated.status, .current)
    }

    func testAWindowDoesNotAskALiveContainerThatWouldGetItWrong() async throws {
        let slot = try makeSlot(build: 5), made = try makeArchive(build: 6), opener = Opener()
        for host in [LiveContainerHost(isFirst: false), LiveContainerHost(isShared: true), LiveContainerHost(restartsApps: true)] {
            let center = try makeCenter(slot, release: made.release, isWindowed: true, host: host) { opener.open($0) }
            center.look()
            await center.finishLooking()
            XCTAssertEqual(center.status, .ready(6), "Settings says what to do")
            XCTAssertNil(center.toOffer())
            let refusal = await center.installNow()
            XCTAssertEqual(refusal, center.obstacle)
            XCTAssertNotNil(refusal)
        }
        XCTAssertEqual(opener.opened, [])
        XCTAssertNil(try makeCenter(slot, release: nil, host: LiveContainerHost(isFirst: false)).obstacle, "full screen it replaces itself")
    }

    /// In a window the versions beside the app can't be read, only what is in its own folder.
    func testABuildGivenUpIsNotOfferedInAWindow() async throws {
        let slot = try makeSlot(build: 5), made = try makeArchive(build: 6)
        try prepare(slot, build: 6)
        try slot.install()
        try note(slot) { $0["LCPatchRevision"] = 7 }
        try slot.goBack()
        try FileManager.default.removeItem(at: slot.folder)
        XCTAssertEqual(slot.skipped, 6)
        let center = try makeCenter(slot, release: made.release, isWindowed: true)
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .current)
    }

    /// LiveContainer, stopped while it signs the new build, opens it with a new data folder.
    func testAnUpdateCutShortSaysWhereTheNotebooksAre() async throws {
        let slot = try makeSlot(build: 5), folders = temporaryRoot(self).url
        let shared = try XCTUnwrap(UserDefaults(suiteName: "update-\(UUID().uuidString)")), host = LiveContainerHost(shared: shared)
        func opened(in folder: String, isWindowed: Bool = false, later: TimeInterval = 0) throws -> UpdateCenter {
            let center = try makeCenter(slot, release: nil, isWindowed: isWindowed, host: host, home: folders.appending(path: folder)) { _ in true }
            center.findLostFolders(now: .now.addingTimeInterval(later))
            return center
        }
        func list(_ names: String...) throws {
            try note(slot) {
                $0["LCDataUUID"] = names[0]
                $0["LCContainers"] = names.map { ["folderName": $0] }
            }
        }
        try list("data", "second")
        try await opened(in: "data", isWindowed: true).handOver()
        XCTAssertEqual(try opened(in: "data").lostFolders, [], "opened again before it was replaced")
        try list("other")
        XCTAssertEqual(try opened(in: "other").lostFolders, [], "never replaced, and the folder was taken away on purpose")

        try fill(slot.live, build: 6)
        try list("new")
        for isWindowed in [true, false] {
            let center = try opened(in: "new", isWindowed: isWindowed)
            XCTAssertEqual(center.lostFolders, ["data", "second"])
            XCTAssertTrue(try XCTUnwrap(center.howToFindFolders).contains("data, second"))
        }
        let refusal = try await opened(in: "new", isWindowed: true).installNow()
        XCTAssertTrue(try XCTUnwrap(refusal).contains("data, second"), "another update would forget them")
        try list("new", "data")
        XCTAssertEqual(try opened(in: "data").lostFolders, ["second"], "one is back")
        let told = try opened(in: "new")
        told.clearHandOver()
        XCTAssertEqual(told.lostFolders, [])
        XCTAssertEqual(try opened(in: "new").lostFolders, [], "it was told not to say so again")

        // An update that went well, with a second data folder opened first after it.
        try list("data", "other")
        try await opened(in: "data", isWindowed: true).handOver()
        try fill(slot.live, build: 7)
        XCTAssertEqual(try opened(in: "other").lostFolders, [])
        try list("other")
        XCTAssertEqual(try opened(in: "other").lostFolders, [], "one taken away later on purpose")

        try await opened(in: "other", isWindowed: true).handOver()
        try fill(slot.live, build: 8)
        try list("new")
        XCTAssertEqual(try opened(in: "new", later: 60 * 24 * 3600).lostFolders, [], "long ago")
    }

    func testAnAnswerThatIsNotGitHubsIsNotCalledDamage() async throws {
        let slot = try makeSlot(build: 5), defaults = try XCTUnwrap(UserDefaults(suiteName: "update-\(UUID().uuidString)"))
        let center = UpdateCenter(slot: slot, feed: feed, isWindowed: false, defaults: defaults) { _ in
            Data("<html>Blocked</html>".utf8)
        } download: { _ in
            throw UpdateError.unreachable
        }
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .failed(UpdateError.notGitHub.localizedDescription))
    }

    func testWithoutAConnectionOnlyALookThatWasAskedForSaysSo() async throws {
        let slot = try makeSlot(build: 5), center = try makeCenter(slot, release: nil)
        center.lookIfDue()
        await center.finishLooking()
        XCTAssertEqual(center.status, .idle)
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .failed(UpdateError.unreachable.localizedDescription))
    }
}

/// Stands in for what opens an address in another app.
@MainActor
private final class Opener {
    var opened: [URL] = [], isThere = true

    func open(_ address: URL) -> Bool {
        opened.append(address)
        return isThere
    }
}

/// What was asked of the network, in order.
private final class AskedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    var all: [URLRequest] { lock.withLock { requests } }
    func add(_ request: URLRequest) { lock.withLock { requests.append(request) } }
}
