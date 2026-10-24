import Foundation
import Security

/// Router passwords, one per host.
///
/// Both platforms use Keychain instead of a password file. macOS uses the
/// login Keychain because the local ad-hoc signed build cannot access the
/// Data Protection Keychain; a legacy password file is removed on first read.
enum Keychain {
    private static let service = "RouterPilot.router-password"

    static func password(for host: String) -> String? {
        var query = baseQuery(host)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, !data.isEmpty {
            #if os(macOS)
            removeLegacyFile(for: host)
            #endif
            return String(data: data, encoding: .utf8)
        }
        #if os(macOS)
        let legacy = legacyURL(for: host)
        guard let data = try? Data(contentsOf: legacy), !data.isEmpty,
              let password = String(data: data, encoding: .utf8) else { return nil }
        save(password, for: host)
        // Never keep a second, unprotected copy, even if Keychain was denied.
        removeLegacyFile(for: host)
        return password
        #else
        return nil
        #endif
    }

    static func save(_ password: String, for host: String) {
        let data = Data(password.utf8)
        let update = [kSecValueData as String: data] as CFDictionary
        if SecItemUpdate(baseQuery(host) as CFDictionary, update) == errSecItemNotFound {
            var add = baseQuery(host)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
        #if os(macOS)
        removeLegacyFile(for: host)
        #endif
    }

    static func delete(for host: String) {
        SecItemDelete(baseQuery(host) as CFDictionary)
        #if os(macOS)
        removeLegacyFile(for: host)
        #endif
    }

    private static func baseQuery(_ host: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: host,
        ]
    }

    #if os(macOS)
    private static var legacyDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RouterPilot", isDirectory: true)
            .appendingPathComponent("passwords", isDirectory: true)
    }

    private static func legacyURL(for host: String) -> URL {
        let safe = host.replacingOccurrences(of: "/", with: "_")
        return legacyDir.appendingPathComponent(safe)
    }

    private static func removeLegacyFile(for host: String) {
        try? FileManager.default.removeItem(at: legacyURL(for: host))
    }
    #endif
}
