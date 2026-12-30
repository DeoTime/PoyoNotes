import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import OwlLuna

@MainActor
@Observable
private final class Shown {
    var outer = true
    var chooser = true
    @ObservationIgnored var arrived: [[URL]] = []
}

/// The chooser over a sheet, as in Settings.
private struct Host: View {
    @Bindable var shown: Shown
    let identity: SignedIdentity

    var body: some View {
        Color.clear.sheet(isPresented: $shown.outer) {
            Color.clear.modifier(FileChooser(isPresented: $shown.chooser, types: [.pdf], several: true, identity: identity) { result in
                if case .success(let files) = result { shown.arrived.append(files) }
            })
        }
    }
}

/// Choosing files in an app whose signature has another ID than the app, as the notes server signs it.
@MainActor
final class FileChooserTests: XCTestCase {
    private var identity: SignedIdentity { SignedIdentity(bundle: Bundle.main.bundleIdentifier ?? "", signed: "io.example.signed") }

    override func tearDown() async throws {
        ChooserIdentity.use(nil)
    }

    private func read(signedAs whole: String?, bundle: String? = "dev.test.Signed") throws -> SignedIdentity? {
        let app = temporaryRoot(self).url.appending(path: "App.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        if let whole {
            let list = try PropertyListSerialization.data(fromPropertyList: ["Entitlements": ["application-identifier": whole]], format: .xml, options: 0)
            try (Data([0x30, 0x82, 0xFF]) + list + Data([0xA0, 0x00])).write(to: app.appending(path: "embedded.mobileprovision"))
        }
        return SignedIdentity(app: app, bundle: bundle)
    }

    func testOnlyASignatureWithAnotherIDNeedsHelp() throws {
        XCTAssertEqual(try read(signedAs: "TEAM123456.io.example.app"), SignedIdentity(bundle: "dev.test.Signed", signed: "io.example.app"))
        XCTAssertNil(try read(signedAs: "TEAM123456.dev.test.Signed"), "the same ID")
        XCTAssertNil(try read(signedAs: "TEAM123456.*"), "a profile for any app")
        XCTAssertNil(try read(signedAs: "TEAM123456"))
        XCTAssertNil(try read(signedAs: "TEAM123456."))
        XCTAssertNil(try read(signedAs: nil), "in LiveContainer or from the App Store")
        XCTAssertNil(try read(signedAs: "TEAM123456.io.example.app", bundle: nil))
        XCTAssertNil(SignedIdentity.current, "nor does the app under test")
    }

    /// Fails when an iPadOS has no such settings any more, or keeps the name somewhere else.
    func testTheChoosersSettingsSayTheSignedID() throws {
        ChooserIdentity.use(identity)
        let type = try XCTUnwrap(NSClassFromString("DOCConfiguration") as? NSObject.Type)
        let settings = type.init()
        XCTAssertTrue(settings.responds(to: NSSelectorFromString("setHostIdentifier:")))
        settings.setValue(identity.bundle, forKey: "hostIdentifier")
        XCTAssertEqual(settings.value(forKey: "hostIdentifier") as? String, "io.example.signed")
        settings.setValue("com.example.other", forKey: "hostIdentifier")
        XCTAssertEqual(settings.value(forKey: "hostIdentifier") as? String, "com.example.other", "another app's name stays")

        ChooserIdentity.use(nil)
        settings.setValue(identity.bundle, forKey: "hostIdentifier")
        XCTAssertEqual(settings.value(forKey: "hostIdentifier") as? String, identity.bundle)
    }

    private func chooser(in controller: UIViewController?) -> UIDocumentPickerViewController? {
        guard let controller else { return nil }
        if let found = controller as? UIDocumentPickerViewController { return found }
        return controller.children.lazy.compactMap { self.chooser(in: $0) }.first ?? chooser(in: controller.presentedViewController)
    }

    /// What is chosen in it can't be tapped from here, as it is another process. The rest is the real thing.
    func testTheRealChooserSaysTheSignedIDAndClosesAloneAndOpensAgain() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let shown = Shown()
        window.rootViewController = UIHostingController(rootView: Host(shown: shown, identity: identity))
        let before = ChooserIdentity.timesGiven
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
        }
        await waitUntil(20) { self.chooser(in: window.rootViewController) != nil }
        let first = try XCTUnwrap(chooser(in: window.rootViewController))
        XCTAssertTrue(first.allowsMultipleSelection)
        await waitUntil(20) { ChooserIdentity.timesGiven > before }
        XCTAssertGreaterThan(ChooserIdentity.timesGiven, before, "the chooser introduced the app by its bundle ID")
        await waitUntil(20) { first.transitionCoordinator == nil && first.viewIfLoaded?.window != nil }

        let folder = temporaryRoot(self).url
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Notes.pdf")
        try Data([1]).write(to: file)
        let delegate = try XCTUnwrap(first.delegate)
        delegate.documentPicker?(first, didPickDocumentsAt: [file])
        XCTAssertTrue(shown.arrived.isEmpty, "the chooser is still there")
        first.dismiss(animated: true)
        await waitUntil(20) { !shown.arrived.isEmpty }
        XCTAssertEqual(shown.arrived.map { $0.map(\.lastPathComponent) }, [["Notes.pdf"]])
        XCTAssertFalse(shown.chooser)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(shown.outer, "what is under the chooser stays")
        XCTAssertNotNil(window.rootViewController?.presentedViewController)
        XCTAssertNil(chooser(in: window.rootViewController))
        shown.arrived.joined().forEach(ExportFolder.discardChosen)

        shown.chooser = true
        await waitUntil(20) { self.chooser(in: window.rootViewController) != nil }
        let second = try XCTUnwrap(chooser(in: window.rootViewController), "it opens again")
        await waitUntil(20) { second.transitionCoordinator == nil && second.viewIfLoaded?.window != nil }
        // One that doesn't close itself is closed.
        second.delegate?.documentPickerWasCancelled?(second)
        await waitUntil(20) { self.chooser(in: window.rootViewController) == nil }
        XCTAssertNil(chooser(in: window.rootViewController))
        XCTAssertFalse(shown.chooser)
        XCTAssertTrue(shown.outer)
        XCTAssertEqual(shown.arrived.count, 1, "and Cancel hands over nothing")
    }

    func testFilesArriveOnceTheChooserIsGoneWhicheverComesFirst() throws {
        for closesFirst in [true, false] {
            let folder = temporaryRoot(self).url
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "Notes.pdf")
            try Data([1, 2, 3]).write(to: file)
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
            var arrived: [[URL]] = []
            let choice = FileChoice(close: {}) { arrived.append($0) }
            if closesFirst { choice.closed() }
            choice.documentPicker(picker, didPickDocumentsAt: [file])
            if !closesFirst {
                XCTAssertTrue(arrived.isEmpty, "the chooser is still there")
                choice.closed()
            }
            choice.closed()
            XCTAssertEqual(arrived.count, 1)
            let kept = try XCTUnwrap(arrived.first?.first)
            XCTAssertEqual(kept.lastPathComponent, "Notes.pdf")
            XCTAssertEqual(try Data(contentsOf: kept), Data([1, 2, 3]))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)), "a copy is moved, not copied again")
            XCTAssertTrue(kept.deletingLastPathComponent().lastPathComponent.hasPrefix("chosen-"), "where the next launch removes it")
            ExportFolder.discardChosen(kept)
            XCTAssertFalse(FileManager.default.fileExists(atPath: kept.deletingLastPathComponent().path(percentEncoded: false)))
        }
    }

    func testFilesArriveEvenIfNothingSaysTheChooserHasGone() async throws {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        let missing = temporaryRoot(self).url.appending(path: "Notes.pdf")
        var arrived: [[URL]] = [], closes = 0
        let choice = FileChoice(close: { closes += 1 }) { arrived.append($0) }
        choice.patience = .milliseconds(50)
        choice.documentPicker(picker, didPickDocumentsAt: [missing])
        await waitUntil(10) { !arrived.isEmpty }
        XCTAssertEqual(arrived, [[missing]], "one that can't be moved is handed over where it is")
        XCTAssertEqual(closes, 0, "there was nothing left to close")

        let cancelled = FileChoice(close: { closes += 1 }) { arrived.append($0) }
        cancelled.documentPickerWasCancelled(picker)
        cancelled.closed()
        XCTAssertEqual(arrived.count, 1, "Cancel hands over nothing")
    }

    func testAFileThatComesLateIsNotTakenForTheNextChoosers() {
        let folder = temporaryRoot(self).url, late = folder.appending(path: "Late.pdf"), next = folder.appending(path: "Next.pdf")
        var arrived: [String] = []
        let pickers = (0..<2).map { _ in UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true) }
        weak var kept: FileChoice?
        autoreleasepool {
            let first = FileChoice(close: {}) { arrived += $0.map { "first \($0.lastPathComponent)" } }
            first.follow(pickers[0])
            first.closed()
            kept = first
        }
        XCTAssertNotNil(kept, "it stays for as long as its chooser can tell it something")
        let second = FileChoice(close: {}) { arrived += $0.map { "second \($0.lastPathComponent)" } }
        second.follow(pickers[1])
        pickers[0].delegate?.documentPicker?(pickers[0], didPickDocumentsAt: [late])
        XCTAssertEqual(arrived, ["first Late.pdf"])
        pickers[1].delegate?.documentPicker?(pickers[1], didPickDocumentsAt: [next])
        XCTAssertEqual(arrived, ["first Late.pdf"], "the second chooser is still there")
        second.closed()
        XCTAssertEqual(arrived, ["first Late.pdf", "second Next.pdf"])
    }

    func testOnlyAChoosersCopiesAreDiscarded() throws {
        let export = try ExportFolder.make(.export), own = temporaryRoot(self).url.appending(path: "chosen-notes", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: export) }
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        for folder in [export, own] {
            let file = folder.appending(path: "Notes.pdf")
            try Data([1]).write(to: file)
            ExportFolder.discardChosen(file)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        }
    }
}
