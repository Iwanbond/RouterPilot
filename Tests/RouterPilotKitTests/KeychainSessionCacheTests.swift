import XCTest
import Security
@testable import RouterPilotKit
@testable import RouterPilotSSH

private final class IsolatedDualStoreKeychain: @unchecked Sendable {
    private let lock = NSLock()
    var dpStore: [String: Data] = [:]
    var legacyStore: [String: Data] = [:]

    var dpAvailable = true
    var dpAddFails = false
    var dpVerificationCorrupts = false
    var legacyRequiresInteraction = false

    var dpProbeCalls = 0
    var dpCopyCalls = 0
    var dpAddCalls = 0
    var dpUpdateCalls = 0
    var dpDeleteCalls = 0

    var legacyCopyCalls = 0
    var legacyCopyWithUIFailCalls = 0
    var legacyAddCalls = 0
    var legacyUpdateCalls = 0
    var legacyDeleteCalls = 0

    var totalCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return dpCopyCalls + dpAddCalls + dpUpdateCalls + dpDeleteCalls
            + legacyCopyCalls + legacyAddCalls + legacyUpdateCalls + legacyDeleteCalls
    }

    var totalDPOperationsExcludingProbe: Int {
        lock.lock()
        defer { lock.unlock() }
        return (dpCopyCalls - dpProbeCalls) + dpAddCalls + dpUpdateCalls + dpDeleteCalls
    }

    private func key(for dict: CFDictionary) -> String? {
        let ns = dict as NSDictionary
        guard let service = ns[kSecAttrService as String] as? String,
              let account = ns[kSecAttrAccount as String] as? String else {
            return nil
        }
        return "\(service)|\(account)"
    }

    private func isDP(_ dict: CFDictionary) -> Bool {
        let ns = dict as NSDictionary
        if let on = ns[kSecUseDataProtectionKeychain as String] as? Bool { return on }
        if let num = ns[kSecUseDataProtectionKeychain as String] as? NSNumber { return num.boolValue }
        return false
    }

    private func isProbe(_ dict: CFDictionary) -> Bool {
        let ns = dict as NSDictionary
        return (ns[kSecAttrService as String] as? String) == "RouterPilot.dp-probe"
    }

    private func hasUIFail(_ dict: CFDictionary) -> Bool {
        let ns = dict as NSDictionary
        return (ns[kSecUseAuthenticationUI as String] as? String) == (kSecUseAuthenticationUIFail as String)
    }

    func install() {
        Keychain.secItemCopyMatchingOverride = { [weak self] query, result in
            self?.handleCopyMatching(query, result) ?? errSecItemNotFound
        }
        Keychain.secItemAddOverride = { [weak self] attrs in
            self?.handleAdd(attrs) ?? errSecParam
        }
        Keychain.secItemUpdateOverride = { [weak self] query, update in
            self?.handleUpdate(query, update) ?? errSecItemNotFound
        }
        Keychain.secItemDeleteOverride = { [weak self] query in
            self?.handleDelete(query) ?? errSecSuccess
        }
    }

    private func handleCopyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        let dp = isDP(query)
        if dp {
            dpCopyCalls += 1
            if isProbe(query) { dpProbeCalls += 1 }
            guard dpAvailable else { return errSecMissingEntitlement }
            guard let k = key(for: query), let data = dpStore[k] else { return errSecItemNotFound }
            if dpVerificationCorrupts {
                result?.pointee = Data("corrupted".utf8) as CFData
            } else {
                result?.pointee = data as CFData
            }
            return errSecSuccess
        } else {
            legacyCopyCalls += 1
            if hasUIFail(query) {
                legacyCopyWithUIFailCalls += 1
            }
            if legacyRequiresInteraction && hasUIFail(query) {
                return errSecInteractionNotAllowed
            }
            guard let k = key(for: query), let data = legacyStore[k] else { return errSecItemNotFound }
            result?.pointee = data as CFData
            return errSecSuccess
        }
    }

    private func handleAdd(_ attrs: CFDictionary) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let k = key(for: attrs),
              let data = (attrs as NSDictionary)[kSecValueData as String] as? Data else {
            return errSecParam
        }
        if isDP(attrs) {
            dpAddCalls += 1
            guard dpAvailable else { return errSecMissingEntitlement }
            if dpAddFails { return errSecAuthFailed }
            if dpStore[k] != nil { return errSecDuplicateItem }
            dpStore[k] = data
            return errSecSuccess
        } else {
            legacyAddCalls += 1
            if legacyStore[k] != nil { return errSecDuplicateItem }
            legacyStore[k] = data
            return errSecSuccess
        }
    }

    private func handleUpdate(_ query: CFDictionary, _ update: CFDictionary) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let k = key(for: query),
              let data = (update as NSDictionary)[kSecValueData as String] as? Data else {
            return errSecParam
        }
        if isDP(query) {
            dpUpdateCalls += 1
            guard dpAvailable else { return errSecMissingEntitlement }
            guard dpStore[k] != nil else { return errSecItemNotFound }
            dpStore[k] = data
            return errSecSuccess
        } else {
            legacyUpdateCalls += 1
            guard legacyStore[k] != nil else { return errSecItemNotFound }
            legacyStore[k] = data
            return errSecSuccess
        }
    }

    private func handleDelete(_ query: CFDictionary) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let k = key(for: query) else { return errSecParam }
        if isDP(query) {
            dpDeleteCalls += 1
            guard dpAvailable else { return errSecMissingEntitlement }
            dpStore.removeValue(forKey: k)
            return errSecSuccess
        } else {
            legacyDeleteCalls += 1
            legacyStore.removeValue(forKey: k)
            return errSecSuccess
        }
    }
}

final class KeychainSessionCacheTests: XCTestCase {
    private var defaultsSuiteName: String!
    private var testDefaults: UserDefaults!
    private var tempLegacyDir: URL!

    @MainActor
    override func setUp() async throws {
        try await super.setUp()
        defaultsSuiteName = "KeychainSessionCacheTests-\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: defaultsSuiteName)!
        RouterService.defaultDefaults = testDefaults
        #if os(macOS)
        tempLegacyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kc-cache-legacy-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempLegacyDir, withIntermediateDirectories: true)
        Keychain.legacyPasswordsDirOverride = tempLegacyDir
        #endif
    }

    @MainActor
    override func tearDown() async throws {
        Keychain.resetTestingOverrides()
        if let defaultsSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }
        RouterService.defaultDefaults = .standard
        #if os(macOS)
        if let tempLegacyDir {
            try? FileManager.default.removeItem(at: tempLegacyDir)
        }
        #endif
        try await super.tearDown()
    }

    private func cleanupDefaults(for host: String, interfaces: [String] = []) {
        let std = UserDefaults.standard
        std.removeObject(forKey: "routerPasswordRevision.\(host)")
        std.removeObject(forKey: "routerHostKeyRevision.\(host)")
        std.removeObject(forKey: "routerInterfacePasswordAccounts.\(host)")
        std.removeObject(forKey: "routerXraySubscriptionAccounts.\(host)")
        std.removeObject(forKey: "sshPresentedHostKey.\(host)")
        std.removeObject(forKey: "sshHostKey.\(host)")
        std.removeObject(forKey: "sshHostKeyApproved.\(host)")
        std.removeObject(forKey: "explicitlyDisconnected.\(host)")
        for iface in interfaces {
            std.removeObject(forKey: "xrayActiveProfile.\(host).\(iface)")
            std.removeObject(forKey: "xrayUpdatedAt.\(host).\(iface)")
        }
    }

    #if os(macOS)
    func testMacOSSingleStoragePathAfterDataProtectionProbe() {
        let host = "single-store-\(UUID().uuidString).invalid"
        defer { cleanupDefaults(for: host, interfaces: ["wan", "xray0"]) }

        let mock = IsolatedDualStoreKeychain()
        mock.dpAvailable = false
        mock.install()

        XCTAssertTrue(Keychain.savePassword("pw-1", for: host))
        XCTAssertTrue(Keychain.saveInterfacePassword("ifpw-1", host: host, interface: "wan"))
        XCTAssertTrue(Keychain.saveXraySubscriptionURL("https://sub.example.invalid/1", host: host, interface: "xray0"))
        XCTAssertTrue(Keychain.savePinnedHostKey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISingleStoreKey1111111111", for: host))
        XCTAssertTrue(Keychain.setHostKeyApproved(true, for: host))

        // Clear session cache to force real reads from the resolved store.
        Keychain.resetSessionCache()

        XCTAssertFalse(Keychain.isUsingDataProtectionOnMac)
        XCTAssertEqual(Keychain.password(for: host), "pw-1")
        XCTAssertEqual(Keychain.interfacePassword(host: host, interface: "wan"), "ifpw-1")
        XCTAssertEqual(Keychain.xraySubscriptionURL(host: host, interface: "xray0"), "https://sub.example.invalid/1")
        XCTAssertEqual(Keychain.pinnedHostKey(for: host), "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISingleStoreKey1111111111")
        XCTAssertTrue(Keychain.isHostKeyApproved(for: host))

        Keychain.delete(for: host)
        Keychain.removeInterfacePassword(host: host, interface: "wan")
        Keychain.removeXraySubscriptionURL(host: host, interface: "xray0")
        Keychain.deletePinnedHostKey(for: host)
        Keychain.setHostKeyApproved(false, for: host)

        XCTAssertEqual(mock.dpProbeCalls, 1, "DP availability must be probed only once")
        XCTAssertEqual(mock.totalDPOperationsExcludingProbe, 0, "Once DP is unavailable, all operations must target legacy store only")
        XCTAssertGreaterThan(mock.legacyAddCalls, 0)
        XCTAssertGreaterThan(mock.legacyCopyCalls, 0)
        XCTAssertGreaterThan(mock.legacyDeleteCalls, 0)
        XCTAssertTrue(mock.dpStore.isEmpty)
        XCTAssertTrue(mock.legacyStore.isEmpty)

        // When DP is available, writes and reads target DP only (zero legacy writes/reads).
        let dpMock = IsolatedDualStoreKeychain()
        dpMock.dpAvailable = true
        dpMock.install()

        XCTAssertTrue(Keychain.savePassword("dp-pw", for: host))
        XCTAssertTrue(Keychain.savePinnedHostKey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISingleStoreDPKey222222222", for: host))
        XCTAssertTrue(Keychain.setHostKeyApproved(true, for: host))
        let legacyCopiesBeforeReads = dpMock.legacyCopyCalls
        Keychain.resetSessionCache()
        XCTAssertEqual(Keychain.password(for: host), "dp-pw")
        XCTAssertEqual(Keychain.pinnedHostKey(for: host), "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISingleStoreDPKey222222222")
        XCTAssertTrue(Keychain.isHostKeyApproved(for: host))
        XCTAssertEqual(dpMock.dpProbeCalls, 1)
        XCTAssertEqual(dpMock.legacyAddCalls, 0)
        XCTAssertEqual(dpMock.legacyUpdateCalls, 0)
        XCTAssertEqual(dpMock.legacyDeleteCalls, 0)
        XCTAssertEqual(dpMock.legacyCopyCalls, legacyCopiesBeforeReads)
    }

    func testMacOSLosslessMigrationFromLegacyToDataProtectionWithoutUI() {
        let host = "migrate-dp-\(UUID().uuidString).invalid"
        defer { cleanupDefaults(for: host, interfaces: ["wan", "xray0"]) }

        let mock = IsolatedDualStoreKeychain()
        mock.dpAvailable = true
        mock.legacyStore["\(Keychain.passwordService)|\(host)"] = Data("router-legacy-pw".utf8)
        mock.legacyStore["\(Keychain.interfacePasswordService)|\(host):wan"] = Data("wan-legacy-pw".utf8)
        mock.legacyStore["\(Keychain.xraySubscriptionService)|\(host):xray0"] = Data("https://sub.example.invalid/legacy".utf8)
        mock.legacyStore["\(Keychain.hostKeyService)|\(host)"] = Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMigrateKey11111111111111".utf8)
        mock.legacyStore["\(Keychain.hostKeyApprovedService)|\(host)"] = Data("true".utf8)
        mock.install()

        XCTAssertEqual(Keychain.password(for: host), "router-legacy-pw")
        XCTAssertEqual(Keychain.interfacePassword(host: host, interface: "wan"), "wan-legacy-pw")
        XCTAssertEqual(Keychain.xraySubscriptionURL(host: host, interface: "xray0"), "https://sub.example.invalid/legacy")
        XCTAssertEqual(Keychain.pinnedHostKey(for: host), "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMigrateKey11111111111111")
        XCTAssertTrue(Keychain.isHostKeyApproved(for: host))

        XCTAssertGreaterThanOrEqual(mock.legacyCopyWithUIFailCalls, 5, "Migration reads from the other store must use kSecUseAuthenticationUIFail")
        XCTAssertTrue(mock.legacyStore.isEmpty, "Verified migrated items must be removed from legacy store")
        XCTAssertEqual(mock.dpStore["\(Keychain.passwordService)|\(host)"], Data("router-legacy-pw".utf8))
        XCTAssertEqual(mock.dpStore["\(Keychain.interfacePasswordService)|\(host):wan"], Data("wan-legacy-pw".utf8))
        XCTAssertEqual(mock.dpStore["\(Keychain.xraySubscriptionService)|\(host):xray0"], Data("https://sub.example.invalid/legacy".utf8))
        XCTAssertEqual(mock.dpStore["\(Keychain.hostKeyService)|\(host)"], Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMigrateKey11111111111111".utf8))
        XCTAssertEqual(mock.dpStore["\(Keychain.hostKeyApprovedService)|\(host)"], Data("true".utf8))

        // After resetting the in-memory cache, reads must come straight from DP without touching legacy.
        let legacyCopiesBefore = mock.legacyCopyCalls
        Keychain.resetSessionCache()
        XCTAssertEqual(Keychain.password(for: host), "router-legacy-pw")
        XCTAssertEqual(Keychain.pinnedHostKey(for: host), "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMigrateKey11111111111111")
        XCTAssertEqual(mock.legacyCopyCalls, legacyCopiesBefore)
    }

    func testMacOSMigrationPreservesLegacyRecordWhenWriteOrVerificationFails() {
        let host = "migrate-fail-\(UUID().uuidString).invalid"
        defer { cleanupDefaults(for: host) }

        // 1. Write failure keeps legacy record intact.
        let writeFailMock = IsolatedDualStoreKeychain()
        writeFailMock.dpAvailable = true
        writeFailMock.dpAddFails = true
        writeFailMock.legacyStore["\(Keychain.passwordService)|\(host)"] = Data("keep-me-1".utf8)
        writeFailMock.install()

        XCTAssertEqual(Keychain.password(for: host), "keep-me-1")
        XCTAssertEqual(writeFailMock.legacyDeleteCalls, 0)
        XCTAssertEqual(writeFailMock.legacyStore["\(Keychain.passwordService)|\(host)"], Data("keep-me-1".utf8))

        // 2. Verification mismatch keeps legacy record intact.
        let verifyFailMock = IsolatedDualStoreKeychain()
        verifyFailMock.dpAvailable = true
        verifyFailMock.dpVerificationCorrupts = true
        verifyFailMock.legacyStore["\(Keychain.passwordService)|\(host)"] = Data("keep-me-2".utf8)
        verifyFailMock.install()

        XCTAssertEqual(Keychain.password(for: host), "keep-me-2")
        XCTAssertEqual(verifyFailMock.legacyDeleteCalls, 0)
        XCTAssertEqual(verifyFailMock.legacyStore["\(Keychain.passwordService)|\(host)"], Data("keep-me-2".utf8))

        // 3. Legacy item requiring UI returns nil without prompting or deleting.
        let uiBlockedMock = IsolatedDualStoreKeychain()
        uiBlockedMock.dpAvailable = true
        uiBlockedMock.legacyRequiresInteraction = true
        uiBlockedMock.legacyStore["\(Keychain.passwordService)|\(host)"] = Data("locked-secret".utf8)
        uiBlockedMock.install()

        XCTAssertNil(Keychain.password(for: host))
        XCTAssertEqual(uiBlockedMock.legacyCopyWithUIFailCalls, 1)
        XCTAssertEqual(uiBlockedMock.legacyDeleteCalls, 0)
        XCTAssertEqual(uiBlockedMock.legacyStore["\(Keychain.passwordService)|\(host)"], Data("locked-secret".utf8))
    }
    #endif

    @MainActor
    func testKeychainAccessCountDoesNotGrowAcrossRefreshesRedrawsAndSanitization() async {
        let host = "cache-hotpath-\(UUID().uuidString).invalid"
        defer { cleanupDefaults(for: host, interfaces: ["wan", "xray0", "xray1"]) }

        let mock = IsolatedDualStoreKeychain()
        mock.dpAvailable = false
        mock.install()

        let sampleKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICacheHotPathHostKey000000000000"
        let routerSecret = "RouterAdminSecret_9911"
        let wanSecret = "PPPoEInterfaceSecret_8822"
        let xrayURL = "https://sub.example.invalid/token/XraySecret_7733"

        SSHSessionPool.recordPresentedHostKey(sampleKey, host: host)
        XCTAssertTrue(SSHSessionPool.pinPresented(host: host))
        XCTAssertTrue(Keychain.savePassword(routerSecret, for: host))
        XCTAssertTrue(Keychain.saveInterfacePassword(wanSecret, host: host, interface: "wan"))
        XCTAssertTrue(Keychain.saveXraySubscriptionURL(xrayURL, host: host, interface: "xray0"))

        let service = RouterService(defaults: testDefaults)
        service.host = host
        service.rememberPassword = true
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("helper-current") || cmd.contains("pilot.sh") || cmd.contains("mkdir") {
                return SSHResult(code: 0, out: "helper-current\n", err: "")
            }
            if cmd.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            if cmd.contains("iface-list") {
                return SSHResult(
                    code: 0,
                    out: #"[{"name":"wan","device":"eth0","proto":"pppoe","isUp":true,"isVPN":false},{"name":"xray0","device":"xray0","proto":"static","isUp":true,"isVPN":true}]"#,
                    err: ""
                )
            }
            if cmd.contains("devices") {
                return SSHResult(code: 0, out: "", err: "")
            }
            if cmd.contains("domains") {
                return SSHResult(code: 0, out: "dnsmasq_nftset=1\n", err: "")
            }
            if cmd.contains("health") {
                return SSHResult(code: 0, out: "state=xray0\nprobe_age=3\nwan_state=ok\n", err: "")
            }
            if cmd.contains("status") {
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=xray0\ndefault_dev=xray0\nprobe_age=3\nwan_state=ok\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        await service.connect()
        XCTAssertEqual(service.connection, .connected)

        let callsAfterConnect = mock.totalCalls

        // 1. Repeated refreshes, health polls, interface loads, split loads, and alert scoping.
        for _ in 0..<5 {
            await service.refresh()
            await service.pollHealth()
            await service.loadInterfaces()
            await service.loadSplit(force: true)
            _ = LocalAlerts.scopeKey(for: host)
        }

        // 2. Repeated UI redraw / view evaluation paths.
        for _ in 0..<20 {
            _ = service.canAutoConnect
            _ = service.hostStatus(for: host)
            _ = service.hostKeyState(for: host)
            _ = service.pinnedHostKeyFingerprint(for: host)
            XCTAssertTrue(service.hasXraySubscription(for: "xray0"))
            XCTAssertFalse(service.hasXraySubscription(for: "xray1"))
            XCTAssertEqual(service.savedPassword(for: host), routerSecret)
            XCTAssertEqual(service.interfacePassword(interface: "wan"), wanSecret)
            _ = Keychain.passwordRevision(for: host)
            _ = Keychain.hostKeyMaterialRevision(for: host)
        }

        // 3. Repeated error sanitization and diagnostic report generation.
        for i in 0..<10 {
            let known = service.allKnownSecrets()
            XCTAssertTrue(known.contains(routerSecret))
            XCTAssertTrue(known.contains(wanSecret))
            XCTAssertTrue(known.contains(xrayURL))

            let event = service.recordError(
                category: .ssh,
                functionName: "refresh-\(i)",
                operationStage: "poll",
                outcome: .confirmedFailure,
                errorMessage: "Failed with \(routerSecret) and \(wanSecret) and \(xrayURL)"
            )
            XCTAssertFalse(event.errorMessage.contains(routerSecret))
            XCTAssertFalse(event.errorMessage.contains(wanSecret))
            XCTAssertFalse(event.errorMessage.contains(xrayURL))
        }
        let report = service.generateDiagnosticReport()
        XCTAssertFalse(report.exportableText.contains(routerSecret))
        XCTAssertFalse(report.exportableText.contains(wanSecret))
        XCTAssertFalse(report.exportableText.contains(xrayURL))

        XCTAssertEqual(
            mock.totalCalls,
            callsAfterConnect,
            "Keychain must not be queried on refreshes, UI redraws, clicks, or error sanitization"
        )

        // Disconnect resets the in-memory session cache; a subsequent lookup reads Keychain once and re-caches.
        service.disconnect()
        XCTAssertFalse(service.allKnownSecrets().contains(routerSecret))
        let beforeLookup = mock.totalCalls
        XCTAssertEqual(Keychain.password(for: host), routerSecret)
        XCTAssertEqual(mock.totalCalls, beforeLookup + 1)
        XCTAssertEqual(Keychain.password(for: host), routerSecret)
        XCTAssertEqual(mock.totalCalls, beforeLookup + 1)
    }
}
