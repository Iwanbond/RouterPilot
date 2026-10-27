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
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data, !data.isEmpty {
            #if os(macOS)
            removeLegacyFile(for: host)
            #endif
            return String(data: data, encoding: .utf8)
        }
        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement {
            return UserDefaults.standard.string(forKey: "simKeychain.\(host)")
        }
        #endif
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
        let status = SecItemUpdate(baseQuery(host) as CFDictionary, update)
        if status != errSecSuccess {
            SecItemDelete(baseQuery(host) as CFDictionary)
            var add = baseQuery(host)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            #if targetEnvironment(simulator)
            if addStatus == errSecMissingEntitlement {
                UserDefaults.standard.set(password, forKey: "simKeychain.\(host)")
            } else {
                UserDefaults.standard.removeObject(forKey: "simKeychain.\(host)")
            }
            #else
            _ = addStatus
            #endif
        } else {
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: "simKeychain.\(host)")
            #endif
        }
        #if os(macOS)
        removeLegacyFile(for: host)
        #endif
    }

    static func delete(for host: String) {
        SecItemDelete(baseQuery(host) as CFDictionary)
        #if targetEnvironment(simulator)
        UserDefaults.standard.removeObject(forKey: "simKeychain.\(host)")
        #endif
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
