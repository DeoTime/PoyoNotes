import XCTest
@testable import OwlLuna

/// The app signed by the notes server and installed by iPadOS: how it knows, and how it asks for a newer one.
@MainActor
final class SignedCopyTests: XCTestCase {
    private let server = URL(string: "https://notes.example.com")!
    private let key = String(repeating: "a1", count: 32)

    /// An app folder as the signer leaves it, with a profile inside something like a signature.
    private func makeApp(build: Int = 5, feed: Bool = true, devices: [String]? = ["an iPad"], debugs: Bool = false, hasProfile: Bool = true) throws -> URL {
        let app = temporaryRoot(self).url.appending(path: "App.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": "dev.test.Signed", "CFBundleVersion": String(build), "CFBundleShortVersionString": "1.2.0"]
        if feed { info["UpdateFeed"] = "https://example.com/latest/update.json" }
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: app.appending(path: "Info.plist"))
        var profile: [String: Any] = ["Entitlements": ["get-task-allow": debugs], "ExpirationDate": Date(timeIntervalSince1970: 1_800_000_000)]
        profile["ProvisionedDevices"] = devices
        let list = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
        if hasProfile { try (Data([0x30, 0x82, 0xFF]) + list + Data([0xA0, 0x00])).write(to: app.appending(path: "embedded.mobileprovision")) }
        return app
    }

    private func newer(_ build: Int = 6, bundle: String? = "dev.test.Signed", key: String? = nil) -> SignedApp {
        SignedApp(version: "1.\(build).0", build: build, key: key ?? self.key, bundle: bundle)
    }

    /// What the server has, which a test changes, and what was opened.
    @MainActor
    private final class Shelf {
        var app: SignedApp?, address: URL?, error: (any Error)?
        var timesAsked = 0, opened: [URL] = [], opens = true

        init(_ app: SignedApp?, at address: URL?) {
            self.app = app
            self.address = address
        }
    }

    private func makeCenter(_ shelf: Shelf, defaults kept: UserDefaults? = nil) throws -> (center: UpdateCenter, copy: SignedCopy) {
        let defaults = try kept ?? XCTUnwrap(UserDefaults(suiteName: "signed-\(UUID().uuidString)"))
        let copy = try XCTUnwrap(SignedCopy(app: makeApp()) { shelf.address } ask: {
            shelf.timesAsked += 1
            if let error = shelf.error { throw error }
            return shelf.app
        })
        let center = UpdateCenter(slot: nil, signed: copy, feed: nil, isWindowed: false, defaults: defaults) { _ in
            throw UpdateError.unreachable
        } download: { _ in
            throw UpdateError.unreachable
        } open: { address in
            shelf.opened.append(address)
            return shelf.opens
        }
        return (center, copy)
    }

    func testOnlyAReleaseSignedForCertainIPadsIsASignedCopy() throws {
        func copy(_ app: URL) -> SignedCopy? { SignedCopy(app: app) { nil } ask: { nil } }
        let found = try XCTUnwrap(copy(makeApp()))
        XCTAssertEqual(found.build, 5)
        XCTAssertEqual(found.version, "1.2.0")
        XCTAssertEqual(found.bundle, "dev.test.Signed")
        XCTAssertEqual(found.ends, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNil(copy(try makeApp(feed: false)), "a build that wasn't released")
        XCTAssertNil(copy(try makeApp(devices: nil)), "one from the App Store or an enterprise")
        XCTAssertNil(copy(try makeApp(debugs: true)), "one that SideStore or Xcode signed")
        XCTAssertNil(copy(try makeApp(hasProfile: false)), "one in LiveContainer")
        XCTAssertNil(SignedCopy.current, "nor is the app under test one")
    }

    func testANewerOneIsAskedAboutAndLaterPutsItOff() async throws {
        let shelf = Shelf(newer(), at: server), (center, _) = try makeCenter(shelf)
        XCTAssertTrue(center.isAvailable)
        XCTAssertEqual(center.fullName, "1.2.0 (5)")
        center.lookIfDue()
        await center.finishLooking()
        XCTAssertEqual(center.toOffer(), 6)
        XCTAssertEqual(center.name(of: 6), "1.6.0")
        center.lookIfDue()
        await center.finishLooking()
        XCTAssertEqual(shelf.timesAsked, 1, "not again so soon")
        center.lookIfDue(now: .now.addingTimeInterval(UpdateCenter.signedPause + 60))
        await center.finishLooking()
        XCTAssertEqual(shelf.timesAsked, 2)
        center.putOff(6)
        XCTAssertNil(center.toOffer())
        XCTAssertEqual(center.toOffer(now: .now.addingTimeInterval(UpdateCenter.putOffFor + 60)), 6)
        XCTAssertEqual(shelf.opened, [], "nothing is installed until that is asked for")
    }

    func testTheSameOneOrAnotherAppIsNotOffered() async throws {
        let shelf = Shelf(newer(5), at: server), (center, _) = try makeCenter(shelf)
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .current)
        for other in [newer(6, bundle: "dev.test.Other"), newer(6, bundle: nil), nil] {
            shelf.app = other
            center.look()
            await center.finishLooking()
            XCTAssertEqual(center.status, .failed(SignedCopyError.nothingSigned.localizedDescription))
            XCTAssertNil(center.toOffer())
        }
    }

    func testWhatWasFoundIsKnownAtTheNextOpeningUntilTheServerTakesItBack() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "signed-\(UUID().uuidString)"))
        let shelf = Shelf(newer(), at: server), first = try makeCenter(shelf, defaults: defaults).center
        first.look()
        await first.finishLooking()
        let second = try makeCenter(shelf, defaults: defaults).center
        second.settle()
        XCTAssertEqual(second.toOffer(), 6)
        XCTAssertEqual(second.name(of: 6), "1.6.0")
        shelf.app = nil
        second.look()
        await second.finishLooking()
        let third = try makeCenter(shelf, defaults: defaults).center
        third.settle()
        XCTAssertNil(third.toOffer())
    }

    func testWithoutAServerOnlyALookThatWasAskedForSaysSo() async throws {
        let shelf = Shelf(newer(), at: nil), (center, _) = try makeCenter(shelf)
        XCTAssertTrue(center.needsServer)
        center.lookIfDue()
        await center.finishLooking()
        XCTAssertEqual(center.status, .idle)
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .failed(SignedCopyError.notConnected.localizedDescription))
        XCTAssertEqual(shelf.timesAsked, 0)
        shelf.address = server
        shelf.error = ServerError.offline
        XCTAssertFalse(center.needsServer)
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .failed(ServerError.offline.localizedDescription), "it isn't GitHub that is away")
    }

    func testInstallOpensWhatTheServerHasAtThatMoment() async throws {
        let shelf = Shelf(newer(), at: server), (center, copy) = try makeCenter(shelf)
        center.look()
        await center.finishLooking()
        let later = String(repeating: "b2", count: 32)
        shelf.app = newer(7, key: later)
        try await center.openInstaller(copy)
        XCTAssertEqual(shelf.opened.map(\.absoluteString),
                       ["itms-services://?action=download-manifest&url=https%3A%2F%2Fnotes%2Eexample%2Ecom%2Finstall%2F\(later)%2Fapp%2Eplist"])
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(shelf.opened.first), resolvingAgainstBaseURL: false)?.queryItems?.last?.value,
                       "https://notes.example.com/install/\(later)/app.plist")
        XCTAssertEqual(center.status, .ready(7))
        XCTAssertNil(center.toOffer(), "not while iPadOS downloads it")

        shelf.opens = false
        await assertThrows(.notOpened) { try await center.openInstaller(copy) }
        shelf.app = newer(7, key: "../../v1/library")
        await assertThrows(.notOpened) { try await center.openInstaller(copy) }
        XCTAssertEqual(shelf.opened.count, 2, "a key that isn't one goes into no address")
        shelf.app = newer(5)
        await assertThrows(.nothingNewer) { try await center.openInstaller(copy) }
        XCTAssertEqual(center.status, .current)
    }

    func testWhatCannotBeInstalledIsNotAskedAboutAgain() async throws {
        let shelf = Shelf(newer(), at: server), (center, copy) = try makeCenter(shelf)
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.toOffer(), 6)
        shelf.address = nil
        XCTAssertNil(center.toOffer(), "the server was let go")
        shelf.address = server
        XCTAssertEqual(center.toOffer(), 6)

        await assertThrows(.inTheWay("busy")) { try await center.openInstaller(copy) { throw SignedCopyError.inTheWay("busy") } }
        XCTAssertEqual(shelf.opened, [], "something began while the server was asked")
        XCTAssertEqual(center.toOffer(), 6, "so it is asked about another time")

        shelf.error = ServerError.offline
        center.look()
        await center.finishLooking()
        XCTAssertEqual(center.status, .failed(ServerError.offline.localizedDescription), "and not that one is ready")
        shelf.error = nil
        center.look()
        await center.finishLooking()
        shelf.app = nil
        await assertThrows(.nothingSigned) { try await center.openInstaller(copy) }
        XCTAssertEqual(center.status, .idle)
        XCTAssertNil(center.toOffer(), "the server took it back")
    }

    private func assertThrows(_ wanted: SignedCopyError, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("nothing was thrown", line: line)
        } catch {
            XCTAssertEqual(error as? SignedCopyError, wanted, line: line)
        }
    }

    func testTheServerIsAskedWithTheTokenAndMayBeOlder() async throws {
        func client(_ status: Int, _ body: String) -> ServerClient {
            ServerClient(base: server, token: "secret") { request in
                XCTAssertEqual(request.url?.absoluteString, "https://notes.example.com/v1/install")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
        let app = try await client(200, #"{"app":{"version":"1.6.0","build":6,"size":9,"key":"\#(key)","bundle":"dev.test.Signed"}}"#).signedApp()
        XCTAssertEqual(app, newer())
        let nothing = try await client(200, #"{"app":null}"#).signedApp()
        XCTAssertNil(nothing)
        let older = try await client(404, #"{"error":"not_found"}"#).signedApp()
        XCTAssertNil(older)
        do {
            _ = try await client(401, "{}").signedApp()
            XCTFail("a token that is no longer known")
        } catch {
            XCTAssertEqual(error as? ServerError, .notPaired)
        }
    }
}
