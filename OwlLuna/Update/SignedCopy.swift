import Foundation

/// The app as the notes server has signed it for this iPad.
struct SignedApp: Decodable, Equatable, Sendable {
    var version: String
    var build: Int
    /// Part of the address iPadOS fetches it from without signing in. It is another one with every build, so it is never kept.
    var key: String
    /// The bundle ID it is signed with. Nil from a signer that doesn't say.
    var bundle: String?

    /// What has iPadOS ask whether to install it from the server at `server`. Nil when the key isn't one.
    func installer(on server: URL) -> URL? {
        guard key.count == 64, key.allSatisfy({ $0.isASCII && $0.isHexDigit }), server.scheme == "https" else { return nil }
        let list = server.appending(path: "install/\(key)/app.plist").absoluteString
        return list.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { URL(string: "itms-services://?action=download-manifest&url=\($0)") }
    }
}

enum SignedCopyError: LocalizedError, Equatable {
    case notConnected, nothingSigned, nothingNewer, notOpened
    /// Something that the app mustn't be closed in the middle of, in words.
    case inTheWay(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: String(localized: "New versions of this app come from your notes server. Connect it in Settings › Server first.")
        case .nothingSigned: String(localized: "Your notes server has no signed version of this app right now.")
        case .nothingNewer: String(localized: "This is the newest version.")
        case .inTheWay(let what): what
        case .notOpened: String(localized: "iPadOS couldn't be asked to install the update, and nothing was changed. Try again, or install it from your notes server's page in Safari.")
        }
    }
}

/// This app, when the notes server's signer signed it and iPadOS installed it by itself, outside LiveContainer. It can't
/// replace itself, but it can have iPadOS put the server's newest one over it, which keeps the notebooks.
struct SignedCopy {
    let build: Int
    let version: String?
    let bundle: String
    /// When it stops opening, unless a newer one has been installed over it.
    let ends: Date?
    /// The address of the server that is connected. Nil too when that no longer knows this device.
    let server: @MainActor () -> URL?
    /// What that server has. Nil when it has nothing.
    let ask: @MainActor () async throws -> SignedApp?

    static var current: SignedCopy? {
        SignedCopy(app: Bundle.main.bundleURL) {
            let server = AppModel.shared.server
            return server.needsPairing ? nil : server.pairing?.address
        } ask: {
            try await AppModel.shared.server.signedApp()
        }
    }

    /// Nil unless it is a released build signed ad hoc, for certain iPads: SideStore and Xcode sign for development, and the App Store leaves no profile.
    init?(app: URL, server: @escaping @MainActor () -> URL?, ask: @escaping @MainActor () async throws -> SignedApp?) {
        guard let info = Self.plist(try? Data(contentsOf: app.appending(path: "Info.plist"))), info["UpdateFeed"] != nil,
              let bundle = info["CFBundleIdentifier"] as? String, let build = UpdateSlot.build(of: app),
              let profile = Self.profile(try? Data(contentsOf: app.appending(path: "embedded.mobileprovision"))),
              (profile["ProvisionedDevices"] as? [String])?.isEmpty == false,
              (profile["Entitlements"] as? [String: Any])?["get-task-allow"] as? Bool != true else { return nil }
        self.build = build
        self.bundle = bundle
        ends = profile["ExpirationDate"] as? Date
        self.server = server
        self.ask = ask
        version = UpdateSlot.version(of: app)
    }

    /// What is there to install. An app with another bundle ID would be installed beside this one, without its notebooks.
    @MainActor
    func offer() async throws -> SignedApp {
        guard server() != nil else { throw SignedCopyError.notConnected }
        guard let app = try await ask(), app.bundle == bundle else { throw SignedCopyError.nothingSigned }
        return app
    }

    /// A profile is a property list inside a signature.
    private static func profile(_ data: Data?) -> [String: Any]? {
        guard let data, let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        return plist(data.subdata(in: start.lowerBound..<end.upperBound))
    }

    private static func plist(_ data: Data?) -> [String: Any]? {
        data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    }
}
