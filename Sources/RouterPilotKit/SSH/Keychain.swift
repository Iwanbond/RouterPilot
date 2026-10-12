import Foundation
#if os(iOS)
import Security
#endif

/// Router passwords, one per host.
///
/// macOS: a file in Application Support (mode 600). The login keychain was
/// tied to the ad-hoc code signature and popped a system dialog on every
/// launch — and often rejected the password the user typed, because that
/// dialog wants the *keychain* password, not the router’s.
///
/// iOS: the app's own keychain, which never prompts.
enum Keychain {
    #if os(iOS)
    private static let service = "RouterPilot.router-password"

    static func password(for host: String) -> String? {
        var query = baseQuery(host)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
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
    }

    static func delete(for host: String) {
        SecItemDelete(baseQuery(host) as CFDictionary)
    }

    private static func baseQuery(_ host: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: host,
        ]
    }
    #else
    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RouterPilot", isDirectory: true)
            .appendingPathComponent("passwords", isDirectory: true)
    }

    static func password(for host: String) -> String? {
        let u = url(for: host)
        guard let data = try? Data(contentsOf: u), !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for host: String) {
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let u = url(for: host)
        try? Data(password.utf8).write(to: u, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }

    static func delete(for host: String) {
        try? FileManager.default.removeItem(at: url(for: host))
    }

    private static func url(for host: String) -> URL {
        let safe = host.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(safe)
    }
    #endif
}
