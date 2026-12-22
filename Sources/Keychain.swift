import Foundation
import Security

/// The Apple account for automatic renewal. Readable after the first unlock, so a renewal can run in the background,
/// and never copied to another device or into a backup.
enum Keychain {
    private static let service = "XLauncher.AppleAccount"

    static func value<T: Decodable>(_ key: String, as type: T.Type) -> T? {
        var result: CFTypeRef?
        let query = base(key).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Nil deletes.
    static func set<T: Encodable>(_ key: String, _ value: T?) throws {
        SecItemDelete(base(key) as CFDictionary)
        guard let value else { return }
        let item = base(key).merging([kSecValueData as String: try JSONEncoder().encode(value),
                                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw InstallError("Could not save to the Keychain (\(status)).") }
    }

    private static func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }
}
