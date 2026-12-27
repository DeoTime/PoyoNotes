import Foundation
import Observation
import Security

/// The user's own OpenAI key. It is kept in this device's Keychain: never in a notebook, a backup or the app's settings.
@MainActor
@Observable
final class SolveKey {
    static let shared = SolveKey()
    private(set) var value: String?
    /// Off when the Keychain refused it, so that it lasts only until the app is closed.
    private(set) var isStored = true

    private init() { value = Self.read() }

    /// The key as it can be sent, or nil when what was typed can't be one.
    nonisolated static func tidied(_ typed: String) -> String? {
        let key = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-"), key.count >= 20, key.count <= 512,
              key.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else { return nil }
        return key
    }

    /// False when it doesn't look like a key, and nothing was changed.
    func save(_ typed: String) -> Bool {
        guard let key = Self.tidied(typed) else { return false }
        SecItemDelete(Self.item as CFDictionary)
        var item = Self.item
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        isStored = SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        value = key
        return true
    }

    func remove() {
        SecItemDelete(Self.item as CFDictionary)
        value = nil
        isStored = true
        Toolbox.shared.typesMath = false
    }

    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "MathNotes.OpenAI", kSecAttrAccount as String: "key"]
    }

    private static func read() -> String? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return tidied(String(decoding: data, as: UTF8.self))
    }
}
