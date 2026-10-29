import Foundation
import Security

/// Secure storage in the Apple Keychain for router credentials, pinned SSH host keys,
/// and approval verdicts.
///
/// Falls back to UserDefaults when Keychain is not accessible (e.g. simulator without
/// entitlements, or headless test runners).
public enum Keychain {
    public static let passwordService = "RouterPilot.router-password"
    public static let hostKeyService = "RouterPilot.ssh-host-key"
    public static let hostKeyApprovedService = "RouterPilot.ssh-host-key-approved"

    // MARK: - Passwords

    public static func password(for host: String) -> String? {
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

    public static func save(_ password: String, for host: String) {
        set(password, service: passwordService, account: host)
        #if os(macOS)
        removeLegacyFile(for: host)
        #endif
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
        if let val = get(service: hostKeyApprovedService, account: host) {
            return val == "true"
        }
        if UserDefaults.standard.bool(forKey: "sshHostKeyApproved.\(host)") {
            return true
        }
        return false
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
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data, !data.isEmpty,
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        if status == errSecMissingEntitlement || status == errSecNotAvailable || status == errSecAuthFailed {
            return UserDefaults.standard.string(forKey: fallbackKey(service: service, account: account))
        }
        #if targetEnvironment(simulator)
        return UserDefaults.standard.string(forKey: fallbackKey(service: service, account: account))
        #else
        return nil
        #endif
    }

    public static func set(_ value: String, service: String, account: String) {
        let data = Data(value.utf8)
        let query = baseQuery(service: service, account: account)
        let update = [kSecValueData as String: data] as CFDictionary
        let status = SecItemUpdate(query as CFDictionary, update)
        if status != errSecSuccess {
            SecItemDelete(query as CFDictionary)
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            if addStatus == errSecMissingEntitlement || addStatus == errSecNotAvailable || addStatus == errSecAuthFailed {
                UserDefaults.standard.set(value, forKey: fallbackKey(service: service, account: account))
            } else if addStatus == errSecSuccess {
                UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
            }
            #if targetEnvironment(simulator)
            if addStatus == errSecMissingEntitlement {
                UserDefaults.standard.set(value, forKey: fallbackKey(service: service, account: account))
            } else {
                UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
            }
            #endif
        } else {
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
        }
    }

    public static func remove(service: String, account: String) {
        SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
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
