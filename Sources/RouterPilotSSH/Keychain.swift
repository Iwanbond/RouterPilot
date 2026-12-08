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
    nonisolated(unsafe) public static var secItemAddOverride: (@Sendable (CFDictionary) -> OSStatus)? {
        didSet { invalidateCacheAndStore() }
    }
    nonisolated(unsafe) public static var secItemCopyMatchingOverride: (@Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus)? {
        didSet { invalidateCacheAndStore() }
    }
    nonisolated(unsafe) public static var secItemUpdateOverride: (@Sendable (CFDictionary, CFDictionary) -> OSStatus)? {
        didSet { invalidateCacheAndStore() }
    }
    nonisolated(unsafe) public static var secItemDeleteOverride: (@Sendable (CFDictionary) -> OSStatus)? {
        didSet { invalidateCacheAndStore() }
    }
    nonisolated(unsafe) public static var dataProtectionAvailableOverride: Bool? {
        didSet { invalidateCacheAndStore() }
    }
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
        dataProtectionAvailableOverride = nil
        legacyPasswordsDirOverride = nil
        invalidateCacheAndStore()
    }

    // MARK: - Unified In-Memory Session Cache & macOS Store Selection

    private enum CachedEntry: Equatable {
        case value(String)
        case missing
    }

    private struct SessionCache {
        var items: [String: CachedEntry] = [:]
        var approvals: [String: Bool] = [:]
        var passwordRevisions: [String: Int] = [:]
        var hostKeyRevisions: [String: Int] = [:]
        var scopedAccounts: [String: [String]] = [:]
    }

    #if os(macOS)
    private enum MacKeychainStore {
        case dataProtection
        case legacy
    }

    nonisolated(unsafe) private static var resolvedMacStore: MacKeychainStore?
    #endif

    private static let stateLock = NSLock()
    nonisolated(unsafe) private static var sessionCache = SessionCache()

    private static func cacheKey(service: String, account: String) -> String {
        "\(service)\0\(account)"
    }

    private static func scopedCacheKey(prefix: String, host: String) -> String {
        "\(prefix)\0\(host)"
    }

    private static func invalidateCacheAndStore() {
        stateLock.lock()
        #if os(macOS)
        resolvedMacStore = nil
        #endif
        sessionCache = SessionCache()
        stateLock.unlock()
    }

    /// Clears all in-memory Keychain secrets, host-key metadata, and revisions for the current session.
    /// Keeps the resolved macOS storage backend (`dataProtection` vs `legacy`) intact across disconnects.
    public static func resetSessionCache() {
        stateLock.lock()
        sessionCache = SessionCache()
        stateLock.unlock()
    }

    private static func cachedItem(service: String, account: String) -> CachedEntry? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return sessionCache.items[cacheKey(service: service, account: account)]
    }

    private static func setCachedItem(_ entry: CachedEntry, service: String, account: String) {
        stateLock.lock()
        sessionCache.items[cacheKey(service: service, account: account)] = entry
        stateLock.unlock()
    }

    /// Pure in-memory lookup for already-loaded secrets belonging to `host`. Never touches Keychain.
    public static func cachedSecrets(for host: String, includeRouterPassword: Bool = true) -> [String] {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let prefix = "\(trimmed):"
        let pwKey = cacheKey(service: passwordService, account: trimmed)
        let ifacePrefix = "\(interfacePasswordService)\0\(prefix)"
        let xrayPrefix = "\(xraySubscriptionService)\0\(prefix)"

        stateLock.lock()
        defer { stateLock.unlock() }
        var secrets: [String] = []
        if includeRouterPassword, case .value(let pw) = sessionCache.items[pwKey], !pw.isEmpty {
            secrets.append(pw)
        }
        for (key, entry) in sessionCache.items where key.hasPrefix(ifacePrefix) || key.hasPrefix(xrayPrefix) {
            if case .value(let val) = entry, !val.isEmpty {
                secrets.append(val)
            }
        }
        return secrets
    }

    /// True when the router password for `host` is already present in the in-memory session cache.
    public static func hasCachedPassword(for host: String) -> Bool {
        cachedItem(service: passwordService, account: host) != nil
    }

    /// True when the interface password for `(host, interface)` is already present in the in-memory session cache.
    public static func hasCachedInterfacePassword(host: String, interface: String) -> Bool {
        cachedItem(service: interfacePasswordService, account: "\(host):\(interface)") != nil
    }

    /// True when the Xray subscription URL for `(host, interface)` is already present in the in-memory session cache.
    public static func hasCachedXraySubscriptionURL(host: String, interface: String) -> Bool {
        cachedItem(service: xraySubscriptionService, account: "\(host):\(interface)") != nil
    }

    #if os(macOS)
    /// Determined once per process launch so macOS builds without `keychain-access-groups`
    /// never probe Data Protection on every Keychain operation.
    private static func activeMacStore() -> MacKeychainStore {
        stateLock.lock()
        if let resolved = resolvedMacStore {
            stateLock.unlock()
            return resolved
        }
        stateLock.unlock()

        let probed = probeDataProtectionAvailability()
        stateLock.lock()
        if let resolved = resolvedMacStore {
            stateLock.unlock()
            return resolved
        }
        resolvedMacStore = probed
        stateLock.unlock()
        return probed
    }

    private static func probeDataProtectionAvailability() -> MacKeychainStore {
        if let override = dataProtectionAvailableOverride {
            return override ? .dataProtection : .legacy
        }
        if hasAnyTestingOverride {
            if secItemCopyMatchingOverride == nil {
                return .dataProtection
            }
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "RouterPilot.dp-probe",
                kSecAttrAccount as String: "probe",
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrSynchronizable as String: false,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var item: CFTypeRef?
            let status = callSecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecMissingEntitlement || status == errSecNotAvailable {
                return .legacy
            }
            return .dataProtection
        }
        // On macOS, SecItemCopyMatching returns errSecItemNotFound (-25300) even without
        // Data Protection entitlements; SecItemUpdate checks entitlement (-34018) immediately
        // without creating items or prompting SecurityAgent.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "RouterPilot.dp-probe",
            kSecAttrAccount as String: "probe",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
        ]
        let update = [kSecAttrLabel as String: "probe"] as CFDictionary
        let status = SecItemUpdate(query as CFDictionary, update)
        if status == errSecMissingEntitlement || status == errSecNotAvailable {
            return .legacy
        }
        return .dataProtection
    }

    static var isUsingDataProtectionOnMac: Bool {
        activeMacStore() == .dataProtection
    }
    #endif

    private static var hasAnyTestingOverride: Bool {
        secItemAddOverride != nil
            || secItemCopyMatchingOverride != nil
            || secItemUpdateOverride != nil
            || secItemDeleteOverride != nil
    }

    private static func callSecItemAdd(_ attrs: CFDictionary) -> OSStatus {
        if let override = secItemAddOverride { return override(attrs) }
        if hasAnyTestingOverride { return errSecMissingEntitlement }
        return SecItemAdd(attrs, nil)
    }

    private static func callSecItemCopyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        if let override = secItemCopyMatchingOverride { return override(query, result) }
        if hasAnyTestingOverride { return errSecItemNotFound }
        return SecItemCopyMatching(query, result)
    }

    private static func callSecItemUpdate(_ query: CFDictionary, _ update: CFDictionary) -> OSStatus {
        if let override = secItemUpdateOverride { return override(query, update) }
        if hasAnyTestingOverride { return errSecItemNotFound }
        return SecItemUpdate(query, update)
    }

    private static func callSecItemDelete(_ query: CFDictionary) -> OSStatus {
        if let override = secItemDeleteOverride { return override(query) }
        if hasAnyTestingOverride { return errSecItemNotFound }
        return SecItemDelete(query)
    }

    // MARK: - Passwords

    public static func password(for host: String) -> String? {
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
        stateLock.lock()
        if let cached = sessionCache.passwordRevisions[host] {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()
        let rev = UserDefaults.standard.integer(forKey: passwordRevisionKey(host))
        stateLock.lock()
        sessionCache.passwordRevisions[host] = rev
        stateLock.unlock()
        return rev
    }

    private static func passwordRevisionKey(_ host: String) -> String {
        "routerPasswordRevision.\(host)"
    }

    private static func bumpPasswordRevision(for host: String) {
        let key = passwordRevisionKey(host)
        let next = UserDefaults.standard.integer(forKey: key) &+ 1
        UserDefaults.standard.set(next, forKey: key)
        stateLock.lock()
        sessionCache.passwordRevisions[host] = next
        stateLock.unlock()
    }

    // MARK: - Interface Passwords

    public static let interfacePasswordService = "RouterPilot.interface-password"
    public static let xraySubscriptionService = "RouterPilot.xray-subscription"

    private static func scopedAccountsKey(prefix: String, host: String) -> String {
        "\(prefix).\(host)"
    }

    private static func scopedAccounts(prefix: String, host: String) -> [String] {
        let cacheKey = scopedCacheKey(prefix: prefix, host: host)
        stateLock.lock()
        if let cached = sessionCache.scopedAccounts[cacheKey] {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()
        let list = UserDefaults.standard.stringArray(forKey: scopedAccountsKey(prefix: prefix, host: host)) ?? []
        stateLock.lock()
        sessionCache.scopedAccounts[cacheKey] = list
        stateLock.unlock()
        return list
    }

    private static func recordScopedAccount(_ interface: String, prefix: String, host: String) {
        let key = scopedAccountsKey(prefix: prefix, host: host)
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !list.contains(interface) {
            list.append(interface)
            UserDefaults.standard.set(list, forKey: key)
        }
        stateLock.lock()
        sessionCache.scopedAccounts[scopedCacheKey(prefix: prefix, host: host)] = list
        stateLock.unlock()
    }

    private static func forgetScopedAccount(_ interface: String, prefix: String, host: String) {
        let key = scopedAccountsKey(prefix: prefix, host: host)
        guard var list = UserDefaults.standard.stringArray(forKey: key) else {
            stateLock.lock()
            sessionCache.scopedAccounts[scopedCacheKey(prefix: prefix, host: host)] = []
            stateLock.unlock()
            return
        }
        list.removeAll { $0 == interface }
        if list.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(list, forKey: key)
        }
        stateLock.lock()
        sessionCache.scopedAccounts[scopedCacheKey(prefix: prefix, host: host)] = list
        stateLock.unlock()
    }

    private static func deleteAllScopedItems(service: String, indexPrefix: String, for host: String) {
        guard !host.isEmpty else { return }
        let recorded = UserDefaults.standard.stringArray(forKey: scopedAccountsKey(prefix: indexPrefix, host: host)) ?? []
        for iface in recorded {
            remove(service: service, account: "\(host):\(iface)")
        }
        UserDefaults.standard.removeObject(forKey: scopedAccountsKey(prefix: indexPrefix, host: host))
        stateLock.lock()
        sessionCache.scopedAccounts[scopedCacheKey(prefix: indexPrefix, host: host)] = []
        let itemPrefix = "\(service)\0\(host):"
        for key in sessionCache.items.keys where key.hasPrefix(itemPrefix) {
            sessionCache.items[key] = .missing
        }
        stateLock.unlock()

        guard secItemCopyMatchingOverride == nil && !hasAnyTestingOverride else { return }
        let prefix = "\(host):"
        var queries: [[String: Any]] = []
        #if os(macOS)
        let store = activeMacStore()
        switch store {
        case .dataProtection:
            queries.append([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrSynchronizable as String: false,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll
            ])
            queries.append([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll
            ])
        case .legacy:
            queries.append([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll
            ])
        }
        #else
        queries.append([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ])
        #endif
        for query in queries {
            var result: CFTypeRef?
            let status = callSecItemCopyMatching(query as CFDictionary, &result)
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
        return get(service: interfacePasswordService, account: account)
    }

    @discardableResult
    public static func saveInterfacePassword(_ password: String, host: String, interface: String) -> Bool {
        let account = "\(host):\(interface)"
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
        return get(service: xraySubscriptionService, account: account)
    }

    @discardableResult
    public static func saveXraySubscriptionURL(_ url: String, host: String, interface: String) -> Bool {
        let account = "\(host):\(interface)"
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
            setCachedItem(.value(key), service: hostKeyService, account: host)
            bumpHostKeyRevision(for: host)
            return true
        }
        cleanSimStorage(service: hostKeyService, account: host)
        let data = Data(key.utf8)
        let update = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary

        #if os(macOS)
        let store = activeMacStore()
        let query = macQuery(for: store, service: hostKeyService, account: host)
        #else
        let query = baseQuery(service: hostKeyService, account: host)
        #endif

        let status = callSecItemUpdate(query as CFDictionary, update)
        if status == errSecSuccess {
            #if os(macOS)
            if store == .dataProtection {
                cleanLegacyAfterVerifiedDataProtectionWrite(data, service: hostKeyService, account: host)
            }
            #endif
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

        var addStatus = addItem(data, query: query)
        if addStatus == errSecDuplicateItem {
            addStatus = replaceVisibleLocalItem(service: hostKeyService, account: host, data: data, query: query)
        }
        if addStatus == errSecSuccess {
            #if os(macOS)
            if store == .dataProtection {
                cleanLegacyAfterVerifiedDataProtectionWrite(data, service: hostKeyService, account: host)
            }
            #endif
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
        stateLock.lock()
        if let cached = sessionCache.approvals[host] {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()

        let approved = get(service: hostKeyApprovedService, account: host) == "true"
        stateLock.lock()
        sessionCache.approvals[host] = approved
        stateLock.unlock()
        return approved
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
        if ok {
            stateLock.lock()
            sessionCache.approvals[host] = approved
            stateLock.unlock()
            bumpHostKeyRevision(for: host)
        }
        return ok
    }

    /// Changes when the pin or its approval is written or removed.
    public static func hostKeyMaterialRevision(for host: String) -> Int {
        stateLock.lock()
        if let cached = sessionCache.hostKeyRevisions[host] {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()
        let rev = UserDefaults.standard.integer(forKey: hostKeyRevisionKey(host))
        stateLock.lock()
        sessionCache.hostKeyRevisions[host] = rev
        stateLock.unlock()
        return rev
    }

    private static func hostKeyRevisionKey(_ host: String) -> String {
        "routerHostKeyRevision.\(host)"
    }

    private static func bumpHostKeyRevision(for host: String) {
        let key = hostKeyRevisionKey(host)
        let next = UserDefaults.standard.integer(forKey: key) &+ 1
        UserDefaults.standard.set(next, forKey: key)
        stateLock.lock()
        sessionCache.hostKeyRevisions[host] = next
        stateLock.unlock()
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
        if let cached = cachedItem(service: service, account: account) {
            switch cached {
            case .value(let str): return str
            case .missing: return nil
            }
        }

        cleanSimStorage(service: service, account: account)

        #if os(macOS)
        let store = activeMacStore()
        if let stored = copyStoredPassword(service: service, account: account, dataProtection: store == .dataProtection) {
            setCachedItem(.value(stored), service: service, account: account)
            return stored
        }
        if store == .dataProtection,
           let migrated = migrateItemFromLegacyToDataProtection(service: service, account: account) {
            setCachedItem(.value(migrated), service: service, account: account)
            return migrated
        }
        #else
        if let stored = copyStoredPassword(service: service, account: account, dataProtection: false) {
            setCachedItem(.value(stored), service: service, account: account)
            return stored
        }
        #endif

        #if targetEnvironment(simulator)
        if let sim = UserDefaults.standard.string(forKey: fallbackKey(service: service, account: account)) {
            setCachedItem(.value(sim), service: service, account: account)
            return sim
        }
        #endif
        setCachedItem(.missing, service: service, account: account)
        return nil
    }

    @discardableResult
    public static func set(_ value: String, service: String, account: String) -> Bool {
        cleanSimStorage(service: service, account: account)

        let data = Data(value.utf8)
        // Refresh accessibility on an existing item so an older attribute
        // does not stay behind after a successful password change.
        let update = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary

        #if os(macOS)
        let store = activeMacStore()
        let query = macQuery(for: store, service: service, account: account)
        #else
        let query = baseQuery(service: service, account: account)
        #endif

        let status = callSecItemUpdate(query as CFDictionary, update)
        if status == errSecSuccess {
            #if os(macOS)
            if store == .dataProtection {
                cleanLegacyAfterVerifiedDataProtectionWrite(data, service: service, account: account)
            }
            #endif
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
            #endif
            setCachedItem(.value(value), service: service, account: account)
            return true
        }

        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement || status == errSecNotAvailable || status == errSecAuthFailed {
            UserDefaults.standard.set(value, forKey: fallbackKey(service: service, account: account))
            setCachedItem(.value(value), service: service, account: account)
            return true
        }
        #endif

        // A locked keychain (errSecInteractionNotAllowed) and other update
        // failures must keep the existing item.
        // https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility
        if status != errSecItemNotFound && status != errSecDuplicateItem {
            return false
        }

        var addStatus = addItem(data, query: query)
        if addStatus == errSecDuplicateItem {
            // Add can see a record this query cannot. That record may be the
            // iCloud copy. Do not delete it. Replace a local record only when
            // we can read that exact record first, and put those bytes back
            // into the same keychain if the new write does not land.
            addStatus = replaceVisibleLocalItem(service: service, account: account, data: data, query: query)
        }
        if addStatus == errSecSuccess {
            #if os(macOS)
            if store == .dataProtection {
                cleanLegacyAfterVerifiedDataProtectionWrite(data, service: service, account: account)
            }
            #endif
            #if targetEnvironment(simulator)
            UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
            #endif
            setCachedItem(.value(value), service: service, account: account)
            return true
        }

        #if targetEnvironment(simulator)
        UserDefaults.standard.set(value, forKey: fallbackKey(service: service, account: account))
        setCachedItem(.value(value), service: service, account: account)
        return true
        #else
        return false
        #endif
    }

    public static func remove(service: String, account: String) {
        #if os(macOS)
        switch activeMacStore() {
        case .dataProtection:
            let protected = localDataProtectionQuery(service: service, account: account)
            _ = callSecItemDelete(protected as CFDictionary)
            if copyItemData(legacyNoUIQuery(service: service, account: account)) != nil {
                _ = callSecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
            }
        case .legacy:
            _ = callSecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        }
        #else
        _ = callSecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        #endif
        cleanSimStorage(service: service, account: account)
        #if targetEnvironment(simulator)
        UserDefaults.standard.removeObject(forKey: fallbackKey(service: service, account: account))
        if service == passwordService {
            UserDefaults.standard.removeObject(forKey: "simKeychain.\(account)")
        }
        #endif
        setCachedItem(.missing, service: service, account: account)
        if service == hostKeyApprovedService {
            stateLock.lock()
            sessionCache.approvals[account] = false
            stateLock.unlock()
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

    #if os(macOS)
    private static func macQuery(for store: MacKeychainStore, service: String, account: String) -> [String: Any] {
        switch store {
        case .dataProtection:
            return localDataProtectionQuery(service: service, account: account)
        case .legacy:
            return baseQuery(service: service, account: account)
        }
    }

    /// Local data-protection item for this service and account.
    /// `kSecAttrSynchronizable` stays false, so an iCloud item is not matched.
    private static func localDataProtectionQuery(service: String, account: String) -> [String: Any] {
        var query = baseQuery(service: service, account: account)
        query[kSecUseDataProtectionKeychain as String] = true
        query[kSecAttrSynchronizable as String] = false
        return query
    }

    /// Reads from the legacy login keychain without ever triggering SecurityAgent UI.
    private static func legacyNoUIQuery(service: String, account: String) -> [String: Any] {
        var query = baseQuery(service: service, account: account)
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        return query
    }

    /// Migrates an existing legacy item into Data Protection without showing UI,
    /// verifies read-back from Data Protection, and only then removes the legacy copy.
    private static func migrateItemFromLegacyToDataProtection(service: String, account: String) -> String? {
        guard let data = copyItemData(legacyNoUIQuery(service: service, account: account)),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        let dpQuery = localDataProtectionQuery(service: service, account: account)
        let update = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary
        var writeStatus = callSecItemUpdate(dpQuery as CFDictionary, update)
        if writeStatus == errSecItemNotFound {
            writeStatus = addItem(data, query: dpQuery)
            if writeStatus == errSecDuplicateItem {
                writeStatus = replaceVisibleLocalItem(service: service, account: account, data: data, query: dpQuery)
            }
        }
        guard writeStatus == errSecSuccess, copyItemData(dpQuery) == data else {
            return str
        }
        _ = deleteItem(baseQuery(service: service, account: account))
        return str
    }

    private static func cleanLegacyAfterVerifiedDataProtectionWrite(_ data: Data, service: String, account: String) {
        let legacyQuery = legacyNoUIQuery(service: service, account: account)
        guard let stale = copyItemData(legacyQuery), stale != data else { return }
        let dpQuery = localDataProtectionQuery(service: service, account: account)
        guard copyItemData(dpQuery) == data else { return }
        _ = deleteItem(baseQuery(service: service, account: account))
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
        let status = callSecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data, !data.isEmpty,
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return nil
    }

    /// Replaces a local item the query can read. The caller has already
    /// tried to write the new value and was told it is a duplicate, so this
    /// item is what blocks the add. If the new write fails, those bytes go back
    /// into this same query. An item this query cannot read is left alone.
    private static func replaceVisibleLocalItem(service: String, account: String, data: Data, query: [String: Any]) -> OSStatus {
        guard let backup = copyItemData(query) else {
            return errSecDuplicateItem
        }
        guard deleteItem(query) else { return errSecDuplicateItem }
        let added = addItem(data, query: query)
        if added != errSecSuccess {
            restoreItem(backup, query: query)
        }
        return added
    }

    private static func addItem(_ data: Data, query: [String: Any]) -> OSStatus {
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return callSecItemAdd(add as CFDictionary)
    }

    /// Bytes of the item `query` matches. Empty and missing items are nil,
    /// so a backup is never taken from a different keychain.
    private static func copyItemData(_ query: [String: Any]) -> Data? {
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = callSecItemCopyMatching(read as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, !data.isEmpty else { return nil }
        return data
    }

    private static func deleteItem(_ query: [String: Any]) -> Bool {
        let status = callSecItemDelete(query as CFDictionary)
        return status == errSecSuccess
    }

    /// Puts `data` back into the keychain `query` names. Add is enough after
    /// a successful delete; update covers an item that reappeared underneath.
    private static func restoreItem(_ data: Data, query: [String: Any]) {
        if addItem(data, query: query) == errSecSuccess { return }
        let update = [kSecValueData as String: data] as CFDictionary
        _ = callSecItemUpdate(query as CFDictionary, update)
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
