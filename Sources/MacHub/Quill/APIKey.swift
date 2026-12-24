import Foundation
import Security

/// The OpenRouter key, kept in the login keychain and nowhere else.
/// Mac Hub isn't signed by Apple, so macOS asks for permission again the first time a new version reads it.
@MainActor
enum APIKey {
    private static var known: String?
    nonisolated private static func query(_ service: String, _ more: [CFString: Any] = [:]) -> CFDictionary {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "OpenRouter"].merging(more) { $1 } as CFDictionary
    }
    nonisolated static let service = "Mac Hub"

    /// Reading the key itself can bring up macOS's question; asking whether there is one never does.
    static var exists: Bool { SecItemCopyMatching(query(service), nil) == errSecSuccess }

    static func value() async -> String? {
        if known == nil { known = await Task.detached { read() }.value }
        return known
    }

    nonisolated static func read(service: String = service) -> String? {
        var data: CFTypeRef?
        guard SecItemCopyMatching(query(service, [kSecReturnData: true]), &data) == errSecSuccess else { return nil }
        return (data as? Data).map { String(decoding: $0, as: UTF8.self) }
    }

    nonisolated static func write(_ key: String?, service: String = service) -> Bool {
        // Not SecItemDelete: macOS refuses that for a key an earlier version of Mac Hub saved.
        var item: CFTypeRef?
        if SecItemCopyMatching(query(service, [kSecReturnRef: true]), &item) == errSecSuccess, let item {
            guard SecKeychainItemDelete(item as! SecKeychainItem) == errSecSuccess else { return false }
        }
        guard let key else { return true }
        return SecItemAdd(query(service, [kSecValueData: Data(key.utf8), kSecAttrLabel: "Mac Hub: OpenRouter API key"]), nil) == errSecSuccess
    }

    static func save(_ key: String?) -> Bool {
        known = nil
        guard write(key) else { return false }
        known = key
        return true
    }
}
