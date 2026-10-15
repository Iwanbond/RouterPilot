import Foundation
#if os(iOS)
import Security
#endif

/// Router passwords keyed by **profile UUID** (`credentialsRef`).
///
/// Legacy entries keyed by host (`routerHost`) are migrated once into the
/// profile store by `DeviceManager` via `migratePassword(fromHost:toProfile:)`.
///
/// macOS: a file in Application Support (mode 600). The login keychain was
/// tied to the ad-hoc code signature and popped a system dialog on every
/// launch — and often rejected the password the user typed, because that
/// dialog wants the *keychain* password, not the router’s.
///
/// iOS: the app's own keychain, which never prompts.
enum Keychain {
    #if os(iOS)
    private static let profileService = "RouterPilot.profile-password"
    private static let legacyHostService = "RouterPilot.router-password"

    static func password(forProfile id: UUID) -> String? {
        read(service: profileService, account: id.uuidString)
    }

    static func save(_ password: String, forProfile id: UUID) {
        write(password, service: profileService, account: id.uuidString)
    }

    static func delete(forProfile id: UUID) {
        delete(service: profileService, account: id.uuidString)
    }

    /// Copies a pre-2.0 host-keyed password onto a profile, then removes the host entry.
    static func migratePassword(fromHost host: String, toProfile id: UUID) {
        guard password(forProfile: id) == nil,
              let pw = read(service: legacyHostService, account: host), !pw.isEmpty
        else { return }
        save(pw, forProfile: id)
        delete(service: legacyHostService, account: host)
    }

    private static func read(service: String, account: String) -> String? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(_ password: String, service: String, account: String) {
        let data = Data(password.utf8)
        let update = [kSecValueData as String: data] as CFDictionary
        if SecItemUpdate(baseQuery(service: service, account: account) as CFDictionary, update) == errSecItemNotFound {
            var add = baseQuery(service: service, account: account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func delete(service: String, account: String) {
        SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
    #else
    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RouterPilot", isDirectory: true)
            .appendingPathComponent("passwords", isDirectory: true)
    }

    static func password(forProfile id: UUID) -> String? {
        read(url: profileURL(id))
    }

    static func save(_ password: String, forProfile id: UUID) {
        write(password, to: profileURL(id))
    }

    static func delete(forProfile id: UUID) {
        try? FileManager.default.removeItem(at: profileURL(id))
    }

    static func migratePassword(fromHost host: String, toProfile id: UUID) {
        guard password(forProfile: id) == nil,
              let pw = read(url: hostURL(host)), !pw.isEmpty
        else { return }
        save(pw, forProfile: id)
        try? FileManager.default.removeItem(at: hostURL(host))
    }

    private static func read(url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(_ password: String, to url: URL) {
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? Data(password.utf8).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func profileURL(_ id: UUID) -> URL {
        dir.appendingPathComponent("profile-\(id.uuidString)")
    }

    private static func hostURL(_ host: String) -> URL {
        let safe = host.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(safe)
    }
    #endif
}
