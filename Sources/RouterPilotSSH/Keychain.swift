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
    nonisolated(unsafe) public static var secItemAddOverride: (@Sendable (CFDictionary) -> OSStatus)?
    nonisolated(unsafe) public static var secItemCopyMatchingOverride: (@Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus)?
    nonisolated(unsafe) public static var secItemUpdateOverride: (@Sendable (CFDictionary, CFDictionary) -> OSStatus)?
    nonisolated(unsafe) public static var secItemDeleteOverride: (@Sendable (CFDictionary) -> OSStatus)?
    nonisolated(unsafe) public static var legacyPasswordsDirOverride: URL?
    public static var legacyDir: URL {
        legacyPasswordsDirOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RouterPilot", isDirectory: true)
            .appendingPathComponent("passwords", isDirectory: true)
    }

    public static func resetTestingOverrides() {
        secItemAddOverride = nil
        secItemCopyMatchingOverride = nil
        secItemUpdateOverride = nil
        secItemDeleteOverride = nil
        legacyPasswordsDirOverride = nil
    }

    // MARK: - Passwords

    public static func password(for host: String) -> String? {
        cleanSimStorage(service: passwordService, account: host)
        if let pw = get(service: passwordService, account: host) {
            #if os(macOS)
            removeLegacyFile(for: host)
            #endif
            return pw
        }
        #if os(macOS)
        guard let legacy = legacyURL(for: host) else { return nil }
        guard let data = try? Data(contentsOf: legacy), !data.isEmpty,
              let password = String(data: data, encoding: .utf8) else { return nil }
        save(password, for: host)
        return password
        #else
        return nil
        #endif
    }

    @discardableResult
    public static func savePassword(_ password: String, for host: String) -> Bool {
        let ok = set(password, service: passwordService, account: host)
        #if os(macOS)
        if ok {
            removeLegacyFile(for: host)
        }
        #endif
        if ok { bumpPasswordRevision(for: host) }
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
        bumpPasswordRevision(for: host)
    }

    /// Changes when the saved router password is written or removed.
    /// `canAutoConnect` watches this instead of reading the keychain on every redraw.
    public static func passwordRevision(for host: String) -> Int {
        UserDefaults.standard.integer(forKey: passwordRevisionKey(host))
    }

    private static func passwordRevisionKey(_ host: String) -> String {
        "routerPasswordRevision.\(host)"
    }

    private static func bumpPasswordRevision(for host: String) {
        let key = passwordRevisionKey(host)
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: key) &+ 1, forKey: key)
    }

    // MARK: - Interface Passwords

    public static let interfacePasswordService = "RouterPilot.interface-password"
    public static let xraySubscriptionService = "RouterPilot.xray-subscription"

    private static func scopedAccountsKey(prefix: String, host: String) -> String {
        "\(prefix).\(host)"
    }

    private static func scopedAccounts(prefix: String, host: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: scopedAccountsKey(prefix: prefix, host: host)) ?? []
    }

    private static func recordScopedAccount(_ interface: String, prefix: String, host: String) {
        let key = scopedAccountsKey(prefix: prefix, host: host)
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !list.contains(interface) {
            list.append(interface)
            UserDefaults.standard.set(list, forKey: key)
        }
    }

    private static func forgetScopedAccount(_ interface: String, prefix: String, host: String) {
        let key = scopedAccountsKey(prefix: prefix, host: host)
        guard var list = UserDefaults.standard.stringArray(forKey: key) else { return }
        list.removeAll { $0 == interface }
        if list.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(list, forKey: key)
        }
    }

    private static func deleteAllScopedItems(service: String, indexPrefix: String, for host: String) {
        guard !host.isEmpty else { return }
        let recorded = UserDefaults.standard.stringArray(forKey: scopedAccountsKey(prefix: indexPrefix, host: host)) ?? []
        for iface in recorded {
            remove(service: service, account: "\(host):\(iface)")
        }
        UserDefaults.standard.removeObject(forKey: scopedAccountsKey(prefix: indexPrefix, host: host))

        guard secItemCopyMatchingOverride == nil else { return }
        let prefix = "\(host):"
        var queries: [[String: Any]] = [[
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]]
        #if os(macOS)
        var protected = queries[0]
        protected[kSecUseDataProtectionKeychain as String] = true
        protected[kSecAttrSynchronizable as String] = false
        queries.insert(protected, at: 0)
        #endif
        for query in queries {
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let rows = result as? [[String: Any]] else { continue }
            for row in rows {
                guard let account = row[kSecAttrAccount as String] as? String,
                      account.hasPrefix(prefix) else { continue }
                let suffix = account.dropFirst(prefix.count)
                guard !suffix.isEmpty, !suffix.contains(":") else { continue }
                remove(service: service, account: account)
            }
        }
    }

    public static func interfacePasswordAccounts(for host: String) -> [String] {
        scopedAccounts(prefix: "routerInterfacePasswordAccounts", host: host)
    }

    public static func interfacePassword(host: String, interface: String) -> String? {
        let account = "\(host):\(interface)"
        cleanSimStorage(service: interfacePasswordService, account: account)
        return get(service: interfacePasswordService, account: account)
    }

    @discardableResult
    public static func saveInterfacePassword(_ password: String, host: String, interface: String) -> Bool {
        let account = "\(host):\(interface)"
        cleanSimStorage(service: interfacePasswordService, account: account)
        let ok = set(password, service: interfacePasswordService, account: account)
        if ok {
            recordScopedAccount(interface, prefix: "routerInterfacePasswordAccounts", host: host)
        }
        return ok
    }

    public static func removeInterfacePassword(host: String, interface: String) {
        let account = "\(host):\(interface)"
        remove(service: interfacePasswordService, account: account)
        forgetScopedAccount(interface, prefix: "routerInterfacePasswordAccounts", host: host)
    }

    /// Removes all interface passwords stored for `host` (e.g. when deleting a router profile).
    public static func deleteAllInterfacePasswords(for host: String) {
        deleteAllScopedItems(service: interfacePasswordService, indexPrefix: "routerInterfacePasswordAccounts", for: host)
    }

    // MARK: - Xray Subscription URLs

    public static func xraySubscriptionAccounts(for host: String) -> [String] {
        scopedAccounts(prefix: "routerXraySubscriptionAccounts", host: host)
    }

    public static func xraySubscriptionURL(host: String, interface: String) -> String? {
        let account = "\(host):\(interface)"
        cleanSimStorage(service: xraySubscriptionService, account: account)
        return get(service: xraySubscriptionService, account: account)
    }

    @discardableResult
    public static func saveXraySubscriptionURL(_ url: String, host: String, interface: String) -> Bool {
        let account = "\(host):\(interface)"
        cleanSimStorage(service: xraySubscriptionService, account: account)
        let ok = set(url, service: xraySubscriptionService, account: account)
        if ok {
            recordScopedAccount(interface, prefix: "routerXraySubscriptionAccounts", host: host)
        }
        return ok
    }

    public static func removeXraySubscriptionURL(host: String, interface: String) {
        let account = "\(host):\(interface)"
        remove(service: xraySubscriptionService, account: account)
        forgetScopedAccount(interface, prefix: "routerXraySubscriptionAccounts", host: host)
    }

    public static func deleteAllXraySubscriptions(for host: String) {
        deleteAllScopedItems(service: xraySubscriptionService, indexPrefix: "routerXraySubscriptionAccounts", for: host)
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

    /// Writes the pin. On failure the previous pin, including the legacy
    /// UserDefaults copy, is left in place.
    @discardableResult
    public static func savePinnedHostKey(_ key: String, for host: String) -> Bool {
        func succeed() -> Bool {
            bumpHostKeyRevision(for: host)
            return true
        }
        cleanSimStorage(service: hostKeyService, account: host)
        let data = Data(key.utf8)
        let query = baseQuery(service: hostKeyService, account: host)
        let update = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary
        #if os(macOS)
        // Keep macOS data-protection keychain synchronized with `get()`, which reads it first.
        if updateLocalDataProtectionItem(service: hostKeyService, account: host, data: data) {
            _ = secItemUpdateOverride?(query as CFDictionary, update)
                ?? SecItemUpdate(query as CFDictionary, update)
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            return succeed()
        }
        #endif
        let status = secItemUpdateOverride?(query as CFDictionary, update)
            ?? SecItemUpdate(query as CFDictionary, update)
        if status == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: hostKeyService, account: host))
            #endif
            return succeed()
        }

        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement || status == errSecNotAvailable || status == errSecAuthFailed {
            UserDefaults.standard.set(key, forKey: fallbackKey(service: hostKeyService, account: host))
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            return succeed()
        }
        #endif

        // Anything other than "not there yet" must not delete the current pin.
        guard status == errSecItemNotFound else {
            #if targetEnvironment(simulator)
            UserDefaults.standard.set(key, forKey: fallbackKey(service: hostKeyService, account: host))
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            return succeed()
            #else
            return false
            #endif
        }

        var addStatus = writeLocalItem(data, service: hostKeyService, account: host)
        if addStatus == errSecDuplicateItem {
            addStatus = replaceVisibleLocalItem(service: hostKeyService, account: host, data: data, query: query)
        }
        if addStatus == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: hostKeyService, account: host))
            #endif
            return succeed()
        }
        #if targetEnvironment(simulator)
        UserDefaults.standard.set(key, forKey: fallbackKey(service: hostKeyService, account: host))
        UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
        return succeed()
        #else
        return false
        #endif
    }

    public static func deletePinnedHostKey(for host: String) {
        remove(service: hostKeyService, account: host)
        UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
        bumpHostKeyRevision(for: host)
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

    @discardableResult
    public static func setHostKeyApproved(_ approved: Bool, for host: String) -> Bool {
        let ok: Bool
        if approved {
            ok = set("true", service: hostKeyApprovedService, account: host)
        } else {
            remove(service: hostKeyApprovedService, account: host)
            ok = true
        }
        UserDefaults.standard.removeObject(forKey: "sshHostKeyApproved.\(host)")
        if ok { bumpHostKeyRevision(for: host) }
        return ok
    }

    /// Changes when the pin or its approval is written or removed.
    public static func hostKeyMaterialRevision(for host: String) -> Int {
        UserDefaults.standard.integer(forKey: hostKeyRevisionKey(host))
    }

    private static func hostKeyRevisionKey(_ host: String) -> String {
        "routerHostKeyRevision.\(host)"
    }

    private static func bumpHostKeyRevision(for host: String) {
        let key = hostKeyRevisionKey(host)
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: key) &+ 1, forKey: key)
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
        cleanSimStorage(service: service, account: account)

        #if os(macOS)
        // Save updates this local data-protection item. Read it with the same
        // attributes, then the legacy store when that item is absent.
        if let stored = copyStoredPassword(service: service, account: account, dataProtection: true) {
            return stored
        }
        #endif
        if let stored = copyStoredPassword(service: service, account: account, dataProtection: false) {
            return stored
        }

        #if targetEnvironment(simulator)
        return UserDefaults.standard.string(forKey: fallbackKey(service: service, account: account))
        #else
        return nil
        #endif
    }

    @discardableResult
    public static func set(_ value: String, service: String, account: String) -> Bool {
        cleanSimStorage(service: service, account: account)

        let data = Data(value.utf8)
        let query = baseQuery(service: service, account: account)
        // Refresh accessibility on an existing item so an older attribute
        // does not stay behind after a successful password change.
        let update = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary
        let status = secItemUpdateOverride?(query as CFDictionary, update)
            ?? SecItemUpdate(query as CFDictionary, update)
        if status == errSecSuccess {
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
            #endif
            return true
        }

        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement || status == errSecNotAvailable || status == errSecAuthFailed {
            UserDefaults.standard.set(value, forKey: fallbackKey(service: service, account: account))
            return true
        }
        #endif

        // A locked keychain (errSecInteractionNotAllowed) and other update
        // failures must keep the existing item.
        // https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility
        #if os(macOS)
        // A local data-protection item is invisible to the default query but
        // is still this app's own record. Update it in place. synchronizable
        // stays false, so an iCloud copy is not touched and nothing is deleted.
        if status == errSecItemNotFound || status == errSecDuplicateItem,
           updateLocalDataProtectionItem(service: service, account: account, data: data) {
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
            #endif
            return true
        }
        #endif

        if status != errSecItemNotFound && status != errSecDuplicateItem {
            return false
        }

        // Store the new password before removing anything. On macOS the
        // data-protection keychain is tried first. errSecMissingEntitlement
        // (-34018) and any other failure there fall back to the legacy
        // keychain, which is where swift test and an unsigned build write.
        var addStatus = writeLocalItem(data, service: service, account: account)
        if addStatus == errSecDuplicateItem {
            // Add can see a record this query cannot. That record may be the
            // iCloud copy. Do not delete it. Replace a local record only when
            // we can read that exact record first, and put those bytes back
            // into the same keychain if the new write does not land.
            addStatus = replaceVisibleLocalItem(service: service, account: account, data: data, query: query)
        }
        if addStatus == errSecSuccess {
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
            #endif
            return true
        }

        #if targetEnvironment(simulator)
        UserDefaults.standard.set(value, forKey: fallbackKey(service: service, account: account))
        return true
        #else
        return false
        #endif
    }

    public static func remove(service: String, account: String) {
        #if os(macOS)
        let protected = localDataProtectionQuery(service: service, account: account)
        _ = secItemDeleteOverride?(protected as CFDictionary)
            ?? SecItemDelete(protected as CFDictionary)
        #endif
        _ = secItemDeleteOverride?(baseQuery(service: service, account: account) as CFDictionary)
            ?? SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        cleanSimStorage(service: service, account: account)
        #if targetEnvironment(simulator)
        UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
        if service == passwordService {
            UserDefaults.standard.removeObject(forKey: "simKeychain.\(account)")
        }
        #endif
    }

    public static func purgeLegacySimStorage() {
        #if !targetEnvironment(simulator)
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("simKeychain.") {
            defaults.removeObject(forKey: key)
        }
        #endif
    }

    public static func migrateAndPurgeLegacyFiles() {
        #if os(macOS)
        let dir = legacyDir
        guard FileManager.default.fileExists(atPath: dir.path),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            return
        }
        for fileURL in files {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true,
                  (values?.fileSize ?? 0) <= 4096 else {
                continue
            }
            let host = fileURL.lastPathComponent
            guard legacyURL(for: host) != nil else { continue }
            if get(service: passwordService, account: host) == nil {
                guard let data = try? Data(contentsOf: fileURL), !data.isEmpty,
                      let password = String(data: data, encoding: .utf8) else {
                    // Corrupted or empty file, remove it
                    try? FileManager.default.removeItem(at: fileURL)
                    continue
                }
                guard savePassword(password, for: host) else {
                    NSLog("RouterPilot: Keychain write failed for %@, retaining legacy file", host)
                    continue
                }
            }
            if FileManager.default.fileExists(atPath: fileURL.path) {
                do {
                    try FileManager.default.removeItem(at: fileURL)
                } catch {
                    NSLog("RouterPilot: Failed to remove legacy password file at %@: %@", fileURL.path, error.localizedDescription)
                }
            }
        }
        #endif
    }

    private static func cleanSimStorage(service: String, account: String) {
        #if !targetEnvironment(simulator)
        let simKey = fallbackKey(service: service, account: account)
        UserDefaults.standard.removeObject(forKey: simKey)
        if service == passwordService {
            UserDefaults.standard.removeObject(forKey: "simKeychain.\(account)")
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

    /// Local data-protection item for this service and account.
    /// `kSecAttrSynchronizable` stays false, so an iCloud item is not matched.
    #if os(macOS)
    private static func localDataProtectionQuery(service: String, account: String) -> [String: Any] {
        var query = baseQuery(service: service, account: account)
        query[kSecUseDataProtectionKeychain as String] = true
        query[kSecAttrSynchronizable as String] = false
        return query
    }

    /// Updates this app's local data-protection item in place.
    private static func updateLocalDataProtectionItem(service: String, account: String, data: Data) -> Bool {
        let query = localDataProtectionQuery(service: service, account: account)
        let update = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary
        let status = secItemUpdateOverride?(query as CFDictionary, update)
            ?? SecItemUpdate(query as CFDictionary, update)
        return status == errSecSuccess
    }
    #endif

    private static func copyStoredPassword(service: String, account: String, dataProtection: Bool) -> String? {
        #if os(macOS)
        var query = dataProtection
            ? localDataProtectionQuery(service: service, account: account)
            : baseQuery(service: service, account: account)
        #else
        var query = baseQuery(service: service, account: account)
        _ = dataProtection
        #endif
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
        return nil
    }

    /// Replaces a local item the default query can read. The caller has already
    /// tried to write the new value and was told it is a duplicate, so this
    /// item is what blocks the add. The backup is that item's own bytes, not
    /// `get()`: on macOS `get()` prefers the data-protection item, which can
    /// be a different password. If the new write fails, those bytes go back
    /// into this same query. An item this query cannot read is left alone.
    private static func replaceVisibleLocalItem(service: String, account: String, data: Data, query: [String: Any]) -> OSStatus {
        guard let backup = copyItemData(query) else {
            return errSecDuplicateItem
        }
        guard deleteItem(query) else { return errSecDuplicateItem }
        let added = writeLocalItem(data, service: service, account: account)
        if added != errSecSuccess {
            restoreItem(backup, query: query)
        }
        return added
    }

    /// Writes `data` for this service and account.
    /// On macOS the data-protection keychain is preferred. Any failure there,
    /// including a missing entitlement, is retried in the legacy keychain.
    /// Success means a later `get()` observes `data`: a data-protection item
    /// that still holds something else hides a legacy write, so that write is
    /// not reported as saved.
    private static func writeLocalItem(_ data: Data, service: String, account: String) -> OSStatus {
        #if os(macOS)
        let protectedQuery = localDataProtectionQuery(service: service, account: account)
        let protected = addItem(data, query: protectedQuery)
        // Read the bytes back before touching the legacy item. A reported
        // success that get() cannot see must not be a reason to delete the
        // password the legacy keychain still holds.
        if protected == errSecSuccess, copyItemData(protectedQuery) == data {
            let legacyQuery = baseQuery(service: service, account: account)
            if let stale = copyItemData(legacyQuery), stale != data {
                _ = deleteItem(legacyQuery)
            }
            return errSecSuccess
        }
        let legacyStatus = addItem(data, query: baseQuery(service: service, account: account))
        if legacyStatus == errSecSuccess,
           let visible = copyItemData(protectedQuery),
           visible != data {
            // get() still returns the data-protection item. Drop the legacy
            // row just added so it cannot resurface later, and do not report
            // success. A data-protection status of errSecSuccess is not
            // reused here: that add was not readable.
            let legacyQuery = baseQuery(service: service, account: account)
            if copyItemData(legacyQuery) == data {
                _ = deleteItem(legacyQuery)
            }
            return protected == errSecSuccess ? errSecDuplicateItem : protected
        }
        return legacyStatus
        #else
        return addItem(data, query: baseQuery(service: service, account: account))
        #endif
    }

    private static func addItem(_ data: Data, query: [String: Any]) -> OSStatus {
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return secItemAddOverride?(add as CFDictionary) ?? SecItemAdd(add as CFDictionary, nil)
    }

    /// Bytes of the item `query` matches. Empty and missing items are nil,
    /// so a backup is never taken from a different keychain.
    private static func copyItemData(_ query: [String: Any]) -> Data? {
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = secItemCopyMatchingOverride?(read as CFDictionary, &item)
            ?? SecItemCopyMatching(read as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, !data.isEmpty else { return nil }
        return data
    }

    private static func deleteItem(_ query: [String: Any]) -> Bool {
        let status = secItemDeleteOverride?(query as CFDictionary) ?? SecItemDelete(query as CFDictionary)
        return status == errSecSuccess
    }

    /// Puts `data` back into the keychain `query` names. Add is enough after
    /// a successful delete; update covers an item that reappeared underneath.
    private static func restoreItem(_ data: Data, query: [String: Any]) {
        if addItem(data, query: query) == errSecSuccess { return }
        let update = [kSecValueData as String: data] as CFDictionary
        _ = secItemUpdateOverride?(query as CFDictionary, update)
            ?? SecItemUpdate(query as CFDictionary, update)
    }

    public static func legacyURL(for host: String) -> URL? {
        guard !host.contains("/"), !host.contains("\\") else { return nil }
        let filtered = host.filter { c in
            c.isASCII && (c.isLetter || c.isNumber || c == "." || c == ":" || c == "_" || c == "-")
        }
        guard !filtered.isEmpty, filtered != ".", filtered != "..", !filtered.contains("..") else { return nil }
        guard filtered == host else { return nil }
        return legacyDir.appendingPathComponent(filtered)
    }

    #if os(macOS)
    private static func removeLegacyFile(for host: String) {
        guard let fileURL = legacyURL(for: host) else { return }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch {
            NSLog("RouterPilot: Failed to remove legacy password file at %@: %@", fileURL.path, error.localizedDescription)
        }
    }
    #endif
}
