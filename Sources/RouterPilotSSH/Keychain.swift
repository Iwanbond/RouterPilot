import Foundation
import Security

/// Secure storage in the Apple Keychain for router credentials, pinned SSH host keys,
/// and approval verdicts.
///
/// Falls back to UserDefaults ONLY in the simulator when Keychain is not accessible.
/// On physical devices and macOS, plain-text fallback in UserDefaults is strictly forbidden.
public enum Keychain {
    public static let passwordService = "RouterPilot.router-password"
    public static let hostKeyService = "RouterPilot.ssh-host-key"
    public static let hostKeyApprovedService = "RouterPilot.ssh-host-key-approved"

    // MARK: - Testing Hooks
    public static var secItemAddOverride: ((CFDictionary) -> OSStatus)?
    public static var secItemCopyMatchingOverride: ((CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus)?
    public static var secItemUpdateOverride: ((CFDictionary, CFDictionary) -> OSStatus)?
    public static var secItemDeleteOverride: ((CFDictionary) -> OSStatus)?

    public static func resetTestingOverrides() {
        secItemAddOverride = nil
        secItemCopyMatchingOverride = nil
        secItemUpdateOverride = nil
        secItemDeleteOverride = nil
    }

    // MARK: - Passwords

    public static func password(for host: String) -> String? {
        #if !targetEnvironment(simulator)
        let simKey = "simKeychain.\(host)"
        if UserDefaults.standard.object(forKey: simKey) != nil {
            UserDefaults.standard.removeObject(forKey: simKey)
        }
        #endif
        if let pw = get(service: passwordService, account: host) {
            #if os(macOS)
            removeLegacyFile(for: host)
            #endif
            return pw
        }
        #if os(macOS)
        let legacy = legacyURL(for: host)
        guard let data = try? Data(contentsOf: legacy), !data.isEmpty,
              let password = String(data: data, encoding: .utf8) else { return nil }
        save(password, for: host)
        removeLegacyFile(for: host)
        return password
        #else
        return nil
        #endif
    }

    @discardableResult
    public static func savePassword(_ password: String, for host: String) -> Bool {
        let ok = set(password, service: passwordService, account: host)
        #if os(macOS)
        removeLegacyFile(for: host)
        #endif
        return ok
    }

    @discardableResult
    public static func save(_ password: String, for host: String) -> Bool {
        savePassword(password, for: host)
    }

    public static func delete(for host: String) {
        remove(service: passwordService, account: host)
        #if os(macOS)
        removeLegacyFile(for: host)
        #endif
    }

    // MARK: - Host Keys

    public static func pinnedHostKey(for host: String) -> String? {
        if let key = get(service: hostKeyService, account: host), !key.isEmpty {
            return key
        }
        if let legacy = UserDefaults.standard.string(forKey: "sshHostKey.\(host)"), !legacy.isEmpty {
            return legacy
        }
        return nil
    }

    public static func savePinnedHostKey(_ key: String, for host: String) {
        set(key, service: hostKeyService, account: host)
        UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
    }

    public static func deletePinnedHostKey(for host: String) {
        remove(service: hostKeyService, account: host)
        UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
    }

    // MARK: - Host Key Approvals

    public static func isHostKeyApproved(for host: String) -> Bool {
        let legacyKey = "sshHostKeyApproved.\(host)"
        if UserDefaults.standard.object(forKey: legacyKey) != nil {
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }
        guard let val = get(service: hostKeyApprovedService, account: host) else {
            return false
        }
        return val == "true"
    }

    public static func setHostKeyApproved(_ approved: Bool, for host: String) {
        if approved {
            set("true", service: hostKeyApprovedService, account: host)
        } else {
            remove(service: hostKeyApprovedService, account: host)
        }
        UserDefaults.standard.removeObject(forKey: "sshHostKeyApproved.\(host)")
    }

    public static func forgetHostKey(for host: String) {
        deletePinnedHostKey(for: host)
        setHostKeyApproved(false, for: host)
        UserDefaults.standard.removeObject(forKey: "sshPresentedHostKey.\(host)")
        UserDefaults.standard.removeObject(forKey: "sshApproveNextHostKey.\(host)")
        UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
        UserDefaults.standard.removeObject(forKey: "sshHostKeyApproved.\(host)")
    }

    // MARK: - Generic Keychain Primitives

    public static func get(service: String, account: String) -> String? {
        #if !targetEnvironment(simulator)
        let simKey = fallbackKey(service: service, account: account)
        if UserDefaults.standard.object(forKey: simKey) != nil {
            UserDefaults.standard.removeObject(forKey: simKey)
        }
        if service == passwordService {
            let directKey = "simKeychain.\(account)"
            if UserDefaults.standard.object(forKey: directKey) != nil {
                UserDefaults.standard.removeObject(forKey: directKey)
            }
        }
        #endif

        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = secItemCopyMatchingOverride?(query as CFDictionary, &item)
            ?? SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data, !data.isEmpty,
           let str = String(data: data, encoding: .utf8) {
            return str
        }

        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement || status == errSecNotAvailable || status == errSecAuthFailed || status == errSecItemNotFound {
            return UserDefaults.standard.string(forKey: fallbackKey(service: service, account: account))
        }
        return UserDefaults.standard.string(forKey: fallbackKey(service: service, account: account))
        #else
        return nil
        #endif
    }

    @discardableResult
    public static func set(_ value: String, service: String, account: String) -> Bool {
        #if !targetEnvironment(simulator)
        UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
        if service == passwordService {
            UserDefaults.standard.removeObject(forKey: "simKeychain.\(account)")
        }
        #endif

        let data = Data(value.utf8)
        let query = baseQuery(service: service, account: account)
        let update = [kSecValueData as String: data] as CFDictionary
        let status = secItemUpdateOverride?(query as CFDictionary, update)
            ?? SecItemUpdate(query as CFDictionary, update)
        if status == errSecSuccess {
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
            #endif
            return true
        }

        _ = secItemDeleteOverride?(query as CFDictionary)
            ?? SecItemDelete(query as CFDictionary)

        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = secItemAddOverride?(add as CFDictionary)
            ?? SecItemAdd(add as CFDictionary, nil)
        if addStatus == errSecSuccess {
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
            #endif
            return true
        }

        #if targetEnvironment(simulator)
        if addStatus == errSecMissingEntitlement || addStatus == errSecNotAvailable || addStatus == errSecAuthFailed {
            UserDefaults.standard.set(value, forKey: fallbackKey(service: service, account: account))
            return true
        }
        #endif

        return false
    }

    public static func remove(service: String, account: String) {
        _ = secItemDeleteOverride?(baseQuery(service: service, account: account) as CFDictionary)
            ?? SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
        if service == passwordService {
            UserDefaults.standard.removeObject(forKey: "simKeychain.\(account)")
        }
    }

    public static func purgeLegacySimStorage() {
        #if !targetEnvironment(simulator)
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("simKeychain.") {
            defaults.removeObject(forKey: key)
        }
        #endif
    }

    private static func fallbackKey(service: String, account: String) -> String {
        if service == passwordService {
            return "simKeychain.\(account)"
        }
        return "simKeychain.\(service).\(account)"
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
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
