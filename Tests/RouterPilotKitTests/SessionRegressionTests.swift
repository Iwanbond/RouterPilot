import XCTest
import Security
@testable import RouterPilotKit
@testable import RouterPilotSSH
import NIOCore

private final class MockKeychainStorage: @unchecked Sendable {
    static let shared = MockKeychainStorage()
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    private init() {}

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }

    private func storageKey(for dict: CFDictionary) -> String? {
        let nsDict = dict as NSDictionary
        guard let service = nsDict[kSecAttrService as String] as? String,
              let account = nsDict[kSecAttrAccount as String] as? String else {
            return nil
        }
        return "\(service)|\(account)"
    }

    func secItemAdd(_ attributes: CFDictionary) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let key = storageKey(for: attributes) else { return errSecParam }
        let nsDict = attributes as NSDictionary
        guard let data = nsDict[kSecValueData as String] as? Data else { return errSecParam }
        if storage[key] != nil {
            return errSecDuplicateItem
        }
        storage[key] = data
        return errSecSuccess
    }

    func secItemCopyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let key = storageKey(for: query) else { return errSecParam }
        guard let data = storage[key] else { return errSecItemNotFound }
        result?.pointee = (data as CFData)
        return errSecSuccess
    }

    func secItemUpdate(_ query: CFDictionary, _ attributesToUpdate: CFDictionary) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let key = storageKey(for: query) else { return errSecParam }
        guard storage[key] != nil else { return errSecItemNotFound }
        let nsDict = attributesToUpdate as NSDictionary
        guard let data = nsDict[kSecValueData as String] as? Data else { return errSecParam }
        storage[key] = data
        return errSecSuccess
    }

    func secItemDelete(_ query: CFDictionary) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let key = storageKey(for: query) else { return errSecParam }
        storage.removeValue(forKey: key)
        return errSecSuccess
    }

    func install() {
        Keychain.secItemAddOverride = { [weak self] dict in
            self?.secItemAdd(dict) ?? errSecParam
        }
        Keychain.secItemCopyMatchingOverride = { [weak self] query, result in
            self?.secItemCopyMatching(query, result) ?? errSecItemNotFound
        }
        Keychain.secItemUpdateOverride = { [weak self] query, update in
            self?.secItemUpdate(query, update) ?? errSecItemNotFound
        }
        Keychain.secItemDeleteOverride = { [weak self] query in
            self?.secItemDelete(query) ?? errSecSuccess
        }
    }
}

private actor HeldReply {
    private var reply: CheckedContinuation<SSHResult, Never>?
    var started: Bool { reply != nil }
    func wait() async -> SSHResult { await withCheckedContinuation { reply = $0 } }
    func finish(_ result: SSHResult) { reply?.resume(returning: result); reply = nil }
}

final class SessionRegressionTests: XCTestCase {
    @MainActor
    override func setUp() async throws {
        try await super.setUp()
        let suite = UserDefaults(suiteName: "RouterPilotKitTests")!
        suite.removePersistentDomain(forName: "RouterPilotKitTests")
        RouterService.defaultDefaults = suite
        MockKeychainStorage.shared.reset()
        MockKeychainStorage.shared.install()
        #if os(macOS)
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test-legacy-passwords-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        Keychain.legacyPasswordsDirOverride = tempDir
        #endif
    }

    @MainActor
    override func tearDown() async throws {
        let suite = UserDefaults(suiteName: "RouterPilotKitTests")!
        suite.removePersistentDomain(forName: "RouterPilotKitTests")
        RouterService.defaultDefaults = .standard
        #if os(macOS)
        if let dir = Keychain.legacyPasswordsDirOverride {
            try? FileManager.default.removeItem(at: dir)
        }
        #endif
        Keychain.resetTestingOverrides()
        MockKeychainStorage.shared.reset()
        try await super.tearDown()
    }
    @MainActor
    func testFullModeRequiresPolicyConfirmationAndActiveVPN() async {
        for reply in ["state=awg0\n", "mode=auto\nstate=awg0\n"] {
            let service = RouterService()
            service.commandRunner = { _, _, _ in SSHResult(code: 0, out: reply, err: "") }
            await service.setMode(.full)
            XCTAssertNotNil(service.lastError, reply)
            XCTAssertNil(service.lastSuccess)
        }
    }

    /// A written full-VPN policy is not a failure while the watchdog file still says wan.
    /// The card says the mode is still applying. It is not a green success either.
    @MainActor
    func testFullModeLaggingStateIsNotAnError() async {
        let service = RouterService()
        service.commandRunner = { _, _, _ in SSHResult(code: 0, out: "mode=full\nstate=wan\nvpns=awg0\nawg0_present=1\n", err: "") }
        await service.setMode(.full)
        XCTAssertNil(service.lastError)
        XCTAssertNil(service.lastSuccess)
        XCTAssertEqual(service.modeApply, .applying)
    }

    @MainActor
    func testFullModeRefusedWhenNoVPNsExist() async {
        let service = RouterService()
        service.commandRunner = { _, _, _ in SSHResult(code: 0, out: "mode=full\nfull=1\nvpns=\nstate=wan\n", err: "") }
        await service.setMode(.full)
        XCTAssertEqual(service.lastError, "Режим «Всё через VPN» не применён: VPN нет.")
        XCTAssertNil(service.lastSuccess)
        XCTAssertEqual(service.modeApply, .noVPNs)
    }

    @MainActor
    func testPointVPNModeRecordedVPNIdleWhenVPNsEmpty() async {
        let service = RouterService()
        service.commandRunner = { _, _, _ in SSHResult(code: 0, out: "mode=awg0\nfull=0\nvpns=\nstate=wan\n", err: "") }
        await service.setMode(.awg0)
        XCTAssertNil(service.lastError)
        XCTAssertNil(service.lastSuccess)
        XCTAssertEqual(service.modeApply, .recordedVPNIdle)
    }

    @MainActor
    func testFullModePropagatesRouterRuleFailure() async {
        let service = RouterService()
        service.commandRunner = { _, _, _ in SSHResult(code: 1, out: "", err: "nft rejected transaction") }
        await service.setMode(.full)
        XCTAssertEqual(service.lastError, "nft rejected transaction")
        XCTAssertNil(service.lastSuccess)
    }

    @MainActor
    func testHostChangeWhileForgettingDeviceCannotReloadReplacement() async {
        let held = HeldReply()
        let service = RouterService()
        var commands: [String] = []
        service.commandRunner = { host, command, _ in
            commands.append(host + " " + command)
            return await held.wait()
        }
        service.host = "audit-original.invalid"
        let device = LANDevice(ip: "192.0.2.2", mac: "aa:bb:cc:dd:ee:ff", bypass: false, blocked: false, online: false)
        let pending = Task { await service.forgetDevice(device) }
        while !(await held.started) { await Task.yield() }
        service.host = "audit-replacement.invalid"
        await held.finish(SSHResult(code: 0, out: "", err: ""))
        await pending.value
        XCTAssertEqual(commands.count, 1)
        XCTAssertTrue(service.devices.isEmpty)
    }

    @MainActor
    func testSplitResultsCannotSurviveHostChangeWhileMetadataWaits() async {
        let held = HeldReply()
        let service = RouterService()
        var completedReads = 0
        service.host = "audit-original.invalid"
        service.commandRunner = { _, command, _ in
            if command.hasSuffix(" device-info") { return await held.wait() }
            completedReads += 1
            return SSHResult(code: 0, out: "vpn:old.example\n", err: "")
        }
        let pending = Task { await service.loadSplit() }
        while !(await held.started) || completedReads < 2 { await Task.yield() }
        for _ in 0..<10 { await Task.yield() }
        service.host = "audit-replacement.invalid"
        await held.finish(SSHResult(code: 0, out: "", err: ""))
        await pending.value
        XCTAssertTrue(service.vpnDomains.isEmpty)
        XCTAssertTrue(service.devices.isEmpty)
        XCTAssertNil(service.devicesRefreshedAt)
    }

    @MainActor
    func testHostChangeCannotRedirectContinuationOfMutation() async {
        let held = HeldReply()
        let service = RouterService()
        var commands: [String] = []
        service.commandRunner = { host, command, _ in
            commands.append(host + " " + command)
            return await held.wait()
        }
        service.host = "audit-original.invalid"
        let cfg = AWGConfig.parse("PrivateKey=test\nPublicKey=test\nAddress=10.0.0.2/32\nJc=4\nEndpoint=vpn.example:443\n")
        let pending = Task { await service.applyKey(cfg, to: "awg0", originalName: "test.conf") }
        while !(await held.started) { await Task.yield() }
        service.host = "audit-replacement.invalid"
        await held.finish(SSHResult(code: 0, out: "exported", err: ""))
        await pending.value
        XCTAssertEqual(commands.count, 1)
        XCTAssertTrue(commands[0].hasPrefix("audit-original.invalid "))
        XCTAssertNil(service.keyResult)
        XCTAssertFalse(service.isBusy)
    }

    @MainActor
    func testLateStatusCannotUndoDisconnectOrHostChange() async {
        for changeHost in [false, true] {
            let held = HeldReply()
            let service = RouterService()
            service.commandRunner = { _, command, _ in
                // refresh() now fetches status and iface-list together; hold only status.
                if command.contains("status") { return await held.wait() }
                return SSHResult(code: 0, out: "", err: "")
            }
            let host = "audit-\(UUID().uuidString).invalid"
            defer {
                UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(host)")
                UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.audit-next-router.invalid")
            }
            service.host = host
            service.connection = .connected
            let pending = Task { await service.refresh() }
            while !(await held.started) { await Task.yield() }
            if changeHost { service.host = "audit-next-router.invalid" }
            else { service.disconnect() }
            await held.finish(SSHResult(code: 0, out: "hostname=old-router\n", err: ""))
            await pending.value
            XCTAssertNil(service.status)
            XCTAssertEqual(service.connection, .disconnected)
        }
    }

    @MainActor
    func testDeviceReplyUsesIdentityAfterListReplacement() async {
        let held = HeldReply()
        let service = RouterService()
        service.commandRunner = { _, _, _ in await held.wait() }
        let original = LANDevice(ip: "192.0.2.2", mac: "aa:bb:cc:dd:ee:ff", bypass: false, blocked: false, online: true)
        let other = LANDevice(ip: "192.0.2.3", mac: "11:22:33:44:55:66", bypass: false, blocked: false, online: true)
        service.devices = [other, original]
        let pending = Task { await service.setBlocked(original, on: true) }
        while !(await held.started) { await Task.yield() }
        service.devices = [other]
        await held.finish(SSHResult(code: 1, out: "", err: "rejected"))
        await pending.value
        XCTAssertEqual(service.devices.count, 1)
        XCTAssertFalse(service.devices[0].blocked)
    }

    @MainActor
    func testSavedConfigNamesAreUniqueAndUploadsDoNotClobber() async {
        let service = RouterService()
        var commands: [String] = []
        var uploadsData: [Data] = []
        service.commandRunner = { _, command, data in
            commands.append(command)
            if let data { uploadsData.append(data) }
            return SSHResult(code: 0, out: "", err: "")
        }
        let original = "[Interface]\nPrivateKey=test\nAddress=10.0.0.2/32\nJc=4\nDNS=1.1.1.1\n[Peer]\nPublicKey=test\nEndpoint=vpn.example:443\nAllowedIPs=0.0.0.0/0\n"
        let cfg = AWGConfig.parse(original)
        await service.saveKeyOnly(cfg, originalName: "same.conf")
        await service.saveKeyOnly(cfg, originalName: "same.conf")
        let uploads = commands.filter { $0.contains("cat >") }
        XCTAssertEqual(uploads.count, 2)
        XCTAssertNotEqual(uploads[0], uploads[1])
        XCTAssertTrue(uploads.allSatisfy { $0.contains("set -C") })
        XCTAssertEqual(uploadsData, [Data(original.utf8), Data(original.utf8)])
    }

    @MainActor
    func testPasswordlessConnectAndBlankPasswordChangeAreRefused() async {
        let service = RouterService()
        var ranCommands = 0
        service.commandRunner = { _, _, _ in
            ranCommands += 1
            return SSHResult(code: 0, out: "state=awg0\n", err: "")
        }
        service.host = "audit-nopw-\(UUID().uuidString).invalid"
        service.password = nil
        await service.connect(with: "")
        XCTAssertEqual(ranCommands, 0)
        XCTAssertTrue(service.needsPassword)
        if case .failed = service.connection {} else {
            XCTFail("Expected failed connection when password is empty")
        }

        let changed = await service.setRouterPassword("", old: "currentpw")
        XCTAssertFalse(changed)
        XCTAssertEqual(ranCommands, 0)

        service.password = "oldpass123"
        service.connection = .connected
        let okChange = await service.setRouterPassword("newpass456", old: "oldpass123")
        XCTAssertTrue(okChange)
        XCTAssertTrue(service.needsPassword)
        XCTAssertNil(service.password)
        if case .failed = service.connection {} else {
            XCTFail("Expected session to end after password change")
        }
    }

    @MainActor
    func testCancelledChangeStillRollsBackAndDoesNotDropTheLink() async {
        let service = RouterService()
        service.host = "rollback-cancel.invalid"
        service.connection = .connected
        let probe = CancelProbe()
        var rolledBack = false
        service.commandRunner = { _, command, _ in
            if command.contains("safe-arm") {
                return SSHResult(code: 0, out: "remaining=90\n", err: "")
            }
            if command.contains("set-wifi") {
                probe.started = true
                try await Task.sleep(for: .seconds(5))
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("safe-rollback") {
                rolledBack = true
                return SSHResult(code: 0, out: "rolled_back=wireless\n", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=90\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let radio = WiFiRadio(
            id: 0, on: true, band: "2g", channel: "6", ssid: "home",
            key: "passphrase-correct-horse", encryption: "psk2", clients: 0
        )
        let change = Task { await service.saveWiFi(radio) }
        let deadline = Date().addingTimeInterval(2)
        while !probe.started, Date() < deadline { await Task.yield() }
        XCTAssertTrue(probe.started)
        change.cancel()
        _ = await change.value
        XCTAssertTrue(rolledBack, "a cancelled change that was already armed must still roll back")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertFalse(service.isBusy)
        if case .executing = service.commandStage {
            XCTFail("the progress dialog must not stay on executing after cancel")
        }
    }

    /// set-wifi has already returned. The three-second settle and the settings
    /// reload used to swallow cancellation, so an armed change was left in place.
    @MainActor
    func testCancelledWiFiApplyDuringSettleStillRollsBack() async throws {
        let service = RouterService()
        service.host = "rollback-settle.invalid"
        service.connection = .connected
        let probe = CancelProbe()
        var rolledBack = false
        service.commandRunner = { _, command, _ in
            if command.contains("safe-arm") {
                return SSHResult(code: 0, out: "remaining=90\n", err: "")
            }
            if command.contains("set-wifi") {
                probe.started = true
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("safe-rollback") {
                rolledBack = true
                return SSHResult(code: 0, out: "rolled_back=wireless\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let radio = WiFiRadio(
            id: 0, on: true, band: "2g", channel: "6", ssid: "home",
            key: "passphrase-correct-horse", encryption: "psk2", clients: 0
        )
        let change = Task { await service.saveWiFi(radio) }
        let deadline = Date().addingTimeInterval(2)
        while !probe.started, Date() < deadline { await Task.yield() }
        XCTAssertTrue(probe.started)
        // Let set-wifi return and the settle pause begin. Cancelling inside
        // set-wifi itself is a different path and already rolls back.
        try await Task.sleep(for: .milliseconds(100))
        change.cancel()
        _ = await change.value
        XCTAssertTrue(rolledBack, "cancel during the settle pause must still roll back an armed change")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertNil(service.lastError)
        XCTAssertFalse(service.isBusy)
        if case .error = service.commandStage {
            XCTFail("cancel during the settle pause must not surface as an error")
        }
    }

    /// Cancellation during the settings reload must not publish the pre-rollback
    /// values. The reload used to run to the end on its own task.
    @MainActor
    func testCancelledWiFiApplyDuringSettingsReloadDoesNotPublish() async {
        let service = RouterService()
        service.host = "rollback-settings.invalid"
        service.connection = .connected
        let probe = CancelProbe()
        var rolledBack = false
        service.commandRunner = { _, command, _ in
            if command.contains("safe-arm") {
                return SSHResult(code: 0, out: "remaining=90\n", err: "")
            }
            if command.contains("set-wifi") {
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("settings") {
                probe.started = true
                try await Task.sleep(for: .seconds(5))
                return SSHResult(code: 0, out: "hostname=after-apply\n", err: "")
            }
            if command.contains("safe-rollback") {
                rolledBack = true
                return SSHResult(code: 0, out: "rolled_back=wireless\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let radio = WiFiRadio(
            id: 0, on: true, band: "2g", channel: "6", ssid: "home",
            key: "passphrase-correct-horse", encryption: "psk2", clients: 0
        )
        let change = Task { await service.saveWiFi(radio) }
        let deadline = Date().addingTimeInterval(6)
        while !probe.started, Date() < deadline { await Task.yield() }
        XCTAssertTrue(probe.started)
        change.cancel()
        _ = await change.value
        XCTAssertTrue(rolledBack)
        XCTAssertNil(service.settings)
        XCTAssertNil(service.lastError)
        XCTAssertEqual(service.connection, .connected)
        if case .error = service.commandStage {
            XCTFail("cancel during the settings reload must not surface as an error")
        }
    }

    /// Pull-to-refresh joined the settings read that Apply later cancelled.
    /// The refresh starts that read again and does not report a lost link.
    @MainActor
    func testSettingsRefreshRestartsWhenTheSharedLoadIsCancelled() async {
        let service = RouterService()
        service.host = "settings-refresh.invalid"
        service.connection = .connected
        let probe = CancelProbe()
        var settingsCalls = 0
        service.commandRunner = { _, command, _ in
            if command.contains("settings") {
                settingsCalls += 1
                if settingsCalls == 1 {
                    probe.started = true
                    try await Task.sleep(for: .seconds(30))
                }
                return SSHResult(code: 0, out: "hostname=from-refresh\n", err: "")
            }
            if command.contains("caps") {
                return SSHResult(code: 0, out: "caps_key=1\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let apply = Task { await service.loadSettings(force: true) }
        let deadline = Date().addingTimeInterval(2)
        while !probe.started, Date() < deadline { await Task.yield() }
        XCTAssertTrue(probe.started)
        let refresh = Task { await service.loadSettings() }
        for _ in 0..<30 { await Task.yield() }
        apply.cancel()
        _ = await apply.value
        _ = await refresh.value
        XCTAssertEqual(service.settings?.hostname, "from-refresh")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertNil(service.lastError)
        XCTAssertGreaterThanOrEqual(settingsCalls, 2)
    }

    /// The shared read failed on its own. The waiter used to treat "nothing
    /// published" as cancellation and send the request again.
    @MainActor
    func testSettingsRefreshDoesNotRestartWhenTheSharedLoadFails() async {
        let service = RouterService()
        service.host = "settings-error.invalid"
        service.connection = .connected
        let probe = CancelProbe()
        let gate = HeldReply()
        var settingsCalls = 0
        service.commandRunner = { _, command, _ in
            if command.contains("settings") {
                settingsCalls += 1
                if settingsCalls == 1 {
                    probe.started = true
                    _ = await gate.wait()
                }
                return SSHResult(code: 1, out: "", err: "router refused settings")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let first = Task { await service.loadSettings(force: true) }
        let deadline = Date().addingTimeInterval(2)
        while !probe.started, Date() < deadline { await Task.yield() }
        XCTAssertTrue(probe.started)
        let refresh = Task { await service.loadSettings() }
        let joined = Date().addingTimeInterval(1)
        while Date() < joined { await Task.yield() }
        await gate.finish(SSHResult(code: 0, out: "", err: ""))
        _ = await first.value
        _ = await refresh.value
        XCTAssertEqual(settingsCalls, 1, "a failed shared read must not be sent again")
        XCTAssertEqual(service.lastError, "router refused settings")
        XCTAssertNil(service.settings?.hostname)
        XCTAssertEqual(service.connection, .connected)
        XCTAssertFalse(service.isBusy)
    }

    func testCancelledExecRetiresTheSessionWithoutATransportFailure() {
        let cancelled = SSHSessionPool.execOutcome(CancellationError())
        XCTAssertTrue(cancelled.retireConnection)
        XCTAssertTrue(cancelled.cancellation)
        let closed = SSHSessionPool.execOutcome(SSHTransportError.closed)
        XCTAssertTrue(closed.retireConnection)
        XCTAssertFalse(closed.cancellation)
        let auth = SSHSessionPool.execOutcome(SSHTransportError.auth)
        XCTAssertFalse(auth.retireConnection)
        XCTAssertFalse(auth.cancellation)
        let cancel = SSHSessionPool.execOutcome(CancellationError())
        XCTAssertFalse(
            SSHSessionPool.shouldCloseConnection(outcome: cancel, channelActive: true, othersInFlight: true),
            "cancelling one exec must not close a lane another command is using"
        )
        XCTAssertTrue(SSHSessionPool.shouldCloseConnection(outcome: cancel, channelActive: true, othersInFlight: false))
        XCTAssertTrue(SSHSessionPool.shouldCloseConnection(outcome: cancel, channelActive: false, othersInFlight: true))
    }

    func testSSHSessionPoolErrorMapping() {
        let closedErr = SSHSessionPool.map(ChannelError.ioOnClosedChannel)
        XCTAssertEqual(closedErr.kind, .closed)

        let alreadyClosedErr = SSHSessionPool.map(ChannelError.alreadyClosed)
        XCTAssertEqual(alreadyClosedErr.kind, .closed)

        let pipeErr = SSHSessionPool.map(IOError(errnoCode: EPIPE, reason: "Broken pipe"))
        XCTAssertEqual(pipeErr.kind, .closed)

        let resetErr = SSHSessionPool.map(IOError(errnoCode: ECONNRESET, reason: "Connection reset"))
        XCTAssertEqual(resetErr.kind, .closed)

        let timeoutErr = SSHSessionPool.map(ChannelError.connectTimeout(.seconds(5)))
        XCTAssertEqual(timeoutErr.kind, .timeout)
    }

    @MainActor
    func testDidBecomeActiveAfterIdleDropsConnectionsAndResumes() async {
        let service = RouterService()
        var ranStatus = false
        var ranSafeStatus = false
        service.commandRunner = { _, command, _ in
            if command.contains("safe-status") {
                ranSafeStatus = true
                return SSHResult(code: 0, out: "nothing pending\n", err: "")
            }
            if command.contains("status") {
                ranStatus = true
                return SSHResult(code: 0, out: "hostname=test-router\n", err: "")
            }
            if command.contains("installed") {
                return SSHResult(code: 0, out: "installed", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        service.host = "192.168.1.1"
        service.password = "secret"
        await service.connect(with: "secret")
        XCTAssertEqual(service.connection, .connected)

        await service.didBecomeActive()

        XCTAssertTrue(ranSafeStatus || ranStatus)
    }

    func testHostKeyPinIsKeptUntilThatExactKeyIsTrusted() {
        let host = "audit-hk-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            UserDefaults.standard.removeObject(forKey: "sshPresentedHostKey.\(host)")
            UserDefaults.standard.removeObject(forKey: "sshApproveNextHostKey.\(host)")
        }
        let pinned = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPinnedKeyMaterialForTestOnlyAAAA"
        let presented = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPresentedKeyMaterialForTestOnlyA"
        UserDefaults.standard.set(pinned, forKey: "sshHostKey.\(host)")
        UserDefaults.standard.set(true, forKey: "sshApproveNextHostKey.\(host)")

        XCTAssertEqual(SSHSessionPool.recordPresentedHostKey(presented, host: host), .differs)
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: host), pinned)
        XCTAssertEqual(SSHSessionPool.presentedHostKey(host: host), presented)

        XCTAssertTrue(SSHSessionPool.pinPresentedHostKey(host: host))
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: host), presented)
        XCTAssertEqual(SSHSessionPool.hostKeyVerdict(host: host), .matches)
        XCTAssertNil(UserDefaults.standard.object(forKey: "sshApproveNextHostKey.\(host)"))
    }

    func testUnknownHostKeyIsNotAcceptedWithoutTrust() {
        let host = "audit-hk-new-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            UserDefaults.standard.removeObject(forKey: "sshPresentedHostKey.\(host)")
            UserDefaults.standard.removeObject(forKey: "sshApproveNextHostKey.\(host)")
        }
        UserDefaults.standard.set(true, forKey: "sshApproveNextHostKey.\(host)")
        let presented = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIUnknownKeyMaterialForTestOnlyAAAA"
        XCTAssertEqual(SSHSessionPool.recordPresentedHostKey(presented, host: host), .unknown)
        XCTAssertNil(SSHSessionPool.pinnedHostKey(host: host))
        XCTAssertFalse(SSHSessionPool.hasKnownHostKey(host: host))
        XCTAssertTrue(SSHSessionPool.pinPresentedHostKey(host: host))
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: host), presented)
    }

    func testDropbearFingerprintMatchesDropbearkey() {
        let line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"
        XCTAssertEqual(
            SSHSessionPool.dropbearFingerprint(openSSHPublicKey: line),
            "SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA"
        )
    }

    @MainActor
    func testUntrustedHostKeyDoesNotStartASessionOrKeepThePassword() async {
        let service = RouterService()
        let host = "audit-hk-session-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            UserDefaults.standard.removeObject(forKey: "sshPresentedHostKey.\(host)")
        }
        let pinned = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPinnedKeyMaterialForTestOnlyAAAA"
        let presented = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPresentedKeyMaterialForTestOnlyA"
        UserDefaults.standard.set(pinned, forKey: "sshHostKey.\(host)")
        XCTAssertEqual(SSHSessionPool.recordPresentedHostKey(presented, host: host), .differs)

        var runs = 0
        service.commandRunner = { _, _, _ in
            runs += 1
            return SSHResult(code: 255, out: "", err: "Host key verification failed")
        }
        service.host = host
        service.rememberPassword = false
        service.password = "home-secret"
        await service.connect(with: "home-secret")
        XCTAssertEqual(runs, 0)
        XCTAssertTrue(service.hostKeyChanged)
        XCTAssertTrue(service.hostKeyDiffers)
        XCTAssertNil(service.password)
        XCTAssertFalse(service.needsPassword)
        if case .connected = service.connection {
            XCTFail("saved password must not start a session")
        }
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: host), pinned)

        service.trustPresentedHostKey()
        XCTAssertEqual(runs, 0)
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: host), presented)
        XCTAssertNil(service.password)
        XCTAssertTrue(service.needsPassword)
        XCTAssertFalse(service.hostKeyChanged)
        if case .connected = service.connection {
            XCTFail("trust must not start a session")
        }
    }

    func testSilentlyStoredHostKeyIsNotTrusted() {
        let host = "audit-hk-silent-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            UserDefaults.standard.removeObject(forKey: "sshPresentedHostKey.\(host)")
            UserDefaults.standard.removeObject(forKey: "sshHostKeyApproved.\(host)")
        }
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISilentPinMaterialForTestOnlyAAAAAA"
        UserDefaults.standard.set(key, forKey: "sshHostKey.\(host)")
        XCTAssertEqual(SSHSessionPool.recordPresentedHostKey(key, host: host), .unknown)
        XCTAssertFalse(SSHSessionPool.isHostKeyApproved(host: host))
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: host), key)
        XCTAssertTrue(SSHSessionPool.pinPresentedHostKey(host: host))
        XCTAssertTrue(SSHSessionPool.isHostKeyApproved(host: host))
        XCTAssertEqual(SSHSessionPool.hostKeyVerdict(host: host), .matches)
    }

    @MainActor
    func testSilentHostKeyShowsCheckpointWithoutContactingTheRouter() async {
        let service = RouterService()
        let host = "audit-hk-ui-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "sshHostKey.\(host)")
            UserDefaults.standard.removeObject(forKey: "sshPresentedHostKey.\(host)")
            UserDefaults.standard.removeObject(forKey: "sshHostKeyApproved.\(host)")
        }
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISilentPinMaterialForTestOnlyAAAAAA"
        UserDefaults.standard.set(key, forKey: "sshHostKey.\(host)")
        XCTAssertEqual(SSHSessionPool.recordPresentedHostKey(key, host: host), .unknown)
        var runs = 0
        service.commandRunner = { _, _, _ in
            runs += 1
            return SSHResult(code: 0, out: "installed", err: "")
        }
        service.host = host
        service.rememberPassword = false
        service.password = "secret"
        await service.connect(with: "secret")
        XCTAssertEqual(runs, 0)
        XCTAssertTrue(service.hostKeyChanged)
        XCTAssertFalse(service.hostKeyDiffers)
        XCTAssertNil(service.password)
        if case .connected = service.connection {
            XCTFail("an unapproved key must not start a session")
        }
    }

    @MainActor
    func testExplicitDisconnectStaysDisconnected() async {
        let service = RouterService()
        let host = "audit-disc-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(host)")
        }
        service.commandRunner = { _, command, _ in
            if command.contains("installed") {
                return SSHResult(code: 0, out: "installed", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "nothing pending\n", err: "")
            }
            return SSHResult(code: 0, out: "hostname=test\n", err: "")
        }
        service.host = host
        service.rememberPassword = false
        service.password = "secret"
        await service.connect(with: "secret")
        XCTAssertEqual(service.connection, .connected)
        service.disconnect()
        XCTAssertEqual(service.connection, .disconnected)
        let reached = await service.runBackgroundHealth()
        XCTAssertFalse(reached)
        XCTAssertEqual(service.connection, .disconnected)
    }

    @MainActor
    func testBackgroundHealthReconnectsWhenConnectionFailed() async {
        let service = RouterService()
        let host = "audit-reconnect-failed-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(host)")
            service.defaults.removeObject(forKey: "authorizedHost.\(host)")
            Keychain.delete(for: host)
        }
        var connectCalls = 0
        service.commandRunner = { _, command, _ in
            if command.contains("installed") {
                connectCalls += 1
                return SSHResult(code: 0, out: "installed", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "nothing pending\n", err: "")
            }
            if command.contains("health") {
                return SSHResult(code: 0, out: "state=awg0\nmode=auto\n", err: "")
            }
            return SSHResult(code: 0, out: "hostname=test\n", err: "")
        }
        service.host = host
        service.password = "secret"
        service.rememberPassword = true
        _ = Keychain.save("secret", for: host)
        service.defaults.set(true, forKey: "authorizedHost.\(host)")

        // Connection state is .failed after previous failures
        service.connection = .failed("Предыдущий сбой связи")
        XCTAssertTrue(service.isConnectionFailed)

        let success = await service.runBackgroundHealth()
        XCTAssertTrue(success)
        XCTAssertEqual(connectCalls, 1)
        XCTAssertEqual(service.connection, .connected)
        XCTAssertFalse(service.isConnectionFailed)
    }

    @MainActor
    func testExplicitDisconnectPersistsAcrossColdStart() async {
        let host = "audit-cold-disc-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(host)")
            Keychain.delete(for: host)
        }
        _ = Keychain.save("secret", for: host)

        var connectCalls = 0
        let runner: (String, String, Data?) async throws -> SSHResult = { _, command, _ in
            if command.contains("installed") {
                connectCalls += 1
                return SSHResult(code: 0, out: "installed", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "nothing pending\n", err: "")
            }
            if command.contains("health") {
                return SSHResult(code: 0, out: "state=awg0\nmode=auto\n", err: "")
            }
            return SSHResult(code: 0, out: "hostname=test\n", err: "")
        }

        let service1 = RouterService()
        service1.commandRunner = runner
        service1.host = host
        service1.password = "secret"
        await service1.connect(with: "secret")
        XCTAssertEqual(service1.connection, .connected)
        XCTAssertFalse(service1.explicitlyDisconnected)

        // User explicitly disconnects
        service1.disconnect()
        XCTAssertEqual(service1.connection, .disconnected)
        XCTAssertTrue(service1.explicitlyDisconnected)
        XCTAssertTrue(service1.defaults.bool(forKey: "explicitlyDisconnected.\(host)"))

        // Simulating cold start: a fresh RouterService instance targeting the same host
        let service2 = RouterService()
        service2.commandRunner = runner
        service2.host = host
        XCTAssertTrue(service2.explicitlyDisconnected)

        // Background health on cold start must not auto-connect because explicitlyDisconnected is true
        let reached = await service2.runBackgroundHealth()
        XCTAssertFalse(reached)
        XCTAssertEqual(service2.connection, .disconnected)
        XCTAssertEqual(connectCalls, 1) // Only service1 connected, service2 did not attempt

        // When user explicitly connects, explicitlyDisconnected is cleared
        service2.password = "secret"
        await service2.connect(with: "secret")
        XCTAssertEqual(service2.connection, .connected)
        XCTAssertFalse(service2.explicitlyDisconnected)
        XCTAssertFalse(service2.defaults.bool(forKey: "explicitlyDisconnected.\(host)"))
        XCTAssertEqual(connectCalls, 2)
    }

    func testHostKeyAndApprovalStoredInKeychain() {
        let host = "audit-kc-\(UUID().uuidString).invalid"
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKeychainStorageTestMaterialAAAAAA"
        defer {
            Keychain.forgetHostKey(for: host)
        }

        XCTAssertNil(Keychain.pinnedHostKey(for: host))
        XCTAssertFalse(Keychain.isHostKeyApproved(for: host))
        XCTAssertFalse(SSHSessionPool.hasKnownHostKey(host: host))

        Keychain.savePinnedHostKey(key, for: host)
        XCTAssertEqual(Keychain.pinnedHostKey(for: host), key)
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: host), key)
        XCTAssertTrue(SSHSessionPool.hasKnownHostKey(host: host))
        XCTAssertFalse(Keychain.isHostKeyApproved(for: host))

        Keychain.setHostKeyApproved(true, for: host)
        XCTAssertTrue(Keychain.isHostKeyApproved(for: host))
        XCTAssertTrue(SSHSessionPool.isHostKeyApproved(host: host))

        SSHSessionPool.forgetHostKey(host: host)
        XCTAssertNil(Keychain.pinnedHostKey(for: host))
        XCTAssertFalse(Keychain.isHostKeyApproved(for: host))
        XCTAssertFalse(SSHSessionPool.hasKnownHostKey(host: host))
    }

    @MainActor
    func testDisconnectClearsRouterDataAndDropsConnections() async {
        let service = RouterService()
        let host = "audit-disc-data-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(host)")
        }
        service.commandRunner = { _, command, _ in
            if command.contains("installed") {
                return SSHResult(code: 0, out: "installed", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "state=awg0\nmode=auto\n", err: "")
            }
            return SSHResult(code: 0, out: "hostname=openwrt\nmodel=OpenWrt-Test\n", err: "")
        }
        service.host = host
        service.rememberPassword = false
        service.password = "secret"
        await service.connect(with: "secret")

        XCTAssertEqual(service.connection, .connected)

        service.disconnect()

        XCTAssertEqual(service.connection, .disconnected)
        XCTAssertNil(service.password)
        XCTAssertTrue(service.explicitlyDisconnected)
        XCTAssertNil(service.status)
        XCTAssertNil(service.settings)
        XCTAssertTrue(service.devices.isEmpty)
        XCTAssertTrue(service.lanPorts.isEmpty)
        XCTAssertFalse(service.devicesConfirmed)
    }

    @MainActor
    func testDisconnectClearsCatalogDownloadProgress() {
        let service = RouterService()
        service.commandRunner = { _, _, _ in SSHResult(code: 0, out: "", err: "") }
        service.downloadFraction = 0.42
        service.canCancelCommand = true
        service.beginProgressCreep(upTo: 0.9)

        service.disconnect()

        XCTAssertNil(service.downloadFraction)
        XCTAssertFalse(service.canCancelCommand)
        XCTAssertFalse(service.isBusy)
    }

    @MainActor
    func testNewRouterHostKeyRegistrationAndApproval() {
        let service = RouterService()
        let host = "audit-register-\(UUID().uuidString).invalid"
        defer {
            SSHSessionPool.forgetHostKey(host: host)
        }

        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINewHostKeyMaterialRegistrationTest12345"
        XCTAssertNil(service.pinnedHostKey(for: host))
        XCTAssertNil(service.presentedHostKey(for: host))

        _ = SSHSessionPool.recordPresentedHostKey(key, host: host)
        XCTAssertNil(service.pinnedHostKey(for: host))
        XCTAssertEqual(service.presentedHostKey(for: host), key)
        XCTAssertFalse(SSHSessionPool.isHostKeyApproved(host: host))

        service.trustPresentedHostKey(for: host)

        XCTAssertEqual(service.pinnedHostKey(for: host), key)
        XCTAssertEqual(service.presentedHostKey(for: host), key)
        XCTAssertTrue(SSHSessionPool.isHostKeyApproved(host: host))
        XCTAssertEqual(SSHSessionPool.hostKeyVerdict(host: host), .matches)
        XCTAssertEqual(service.connection, .disconnected)
        XCTAssertFalse(service.hostKeyChanged)
    }

    func testLegacyUserDefaultsHostKeyApprovalIsNotTrustedAndIsRemoved() {
        let host = "audit-hk-legacy-ud-\(UUID().uuidString).invalid"
        let legacyKey = "sshHostKeyApproved.\(host)"
        defer {
            Keychain.forgetHostKey(for: host)
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }

        Keychain.forgetHostKey(for: host)
        XCTAssertFalse(Keychain.isHostKeyApproved(for: host))

        UserDefaults.standard.set(true, forKey: legacyKey)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: legacyKey))

        XCTAssertFalse(Keychain.isHostKeyApproved(for: host))
        XCTAssertFalse(SSHSessionPool.isHostKeyApproved(host: host))
        XCTAssertNil(UserDefaults.standard.object(forKey: legacyKey))
    }

    func testPasswordNotSavedToUserDefaultsOnKeychainErrorOutsideSimulator() {
        #if !targetEnvironment(simulator)
        let host = "audit-kc-err-\(UUID().uuidString).invalid"
        let fallbackKey = "simKeychain.\(host)"
        defer {
            MockKeychainStorage.shared.install()
            Keychain.delete(for: host)
            Keychain.resetTestingOverrides()
            UserDefaults.standard.removeObject(forKey: fallbackKey)
        }

        Keychain.secItemUpdateOverride = { _, _ in errSecItemNotFound }
        Keychain.secItemAddOverride = { _ in errSecMissingEntitlement }

        let saved = Keychain.savePassword("super-secret-password", for: host)
        XCTAssertFalse(saved)
        XCTAssertNil(UserDefaults.standard.object(forKey: fallbackKey))

        UserDefaults.standard.set("stale-leaked-password", forKey: fallbackKey)
        XCTAssertEqual(UserDefaults.standard.string(forKey: fallbackKey), "stale-leaked-password")

        Keychain.secItemCopyMatchingOverride = { _, _ in errSecMissingEntitlement }
        let fetched = Keychain.password(for: host)
        XCTAssertNil(fetched)
        XCTAssertNil(UserDefaults.standard.object(forKey: fallbackKey))
        #endif
    }

    @MainActor
    func testRouterServiceShowsWarningWhenKeychainUnavailableWithoutBreakingSession() async {
        #if !targetEnvironment(simulator)
        let host = "audit-kc-warning-\(UUID().uuidString).invalid"
        let fallbackKey = "simKeychain.\(host)"
        defer {
            MockKeychainStorage.shared.install()
            Keychain.delete(for: host)
            Keychain.resetTestingOverrides()
            UserDefaults.standard.removeObject(forKey: fallbackKey)
        }

        let service = RouterService()
        service.commandRunner = { _, command, _ in
            if command.contains("installed") {
                return SSHResult(code: 0, out: "installed", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "state=awg0\nmode=auto\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        service.host = host
        service.rememberPassword = true

        Keychain.secItemUpdateOverride = { _, _ in errSecItemNotFound }
        Keychain.secItemAddOverride = { _ in errSecMissingEntitlement }

        await service.connect(with: "secret")

        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(service.lastError, "Пароль не сохранён, связка ключей недоступна")
        XCTAssertNil(UserDefaults.standard.object(forKey: fallbackKey))
        #endif
    }

    @MainActor
    func testHostKeyProbePublicationUpdatesStatusFromAwaitingResponse() {
        let service = RouterService()
        let host = "probe-reactive-\(UUID().uuidString).invalid"
        defer {
            SSHSessionPool.forgetHostKey(host: host)
        }

        service.host = host
        let initialRevision = service.hostKeyProbeRevision

        // Before probe: no key presented or pinned -> awaitingResponse
        XCTAssertEqual(service.hostStatus(for: host), .awaitingResponse)
        XCTAssertEqual(service.hostKeyState(for: host), .awaitingResponse)

        let testKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIProbeReactiveTestKeyMaterial12345678"
        let verdict = service.recordPresentedHostKey(testKey, for: host)
        XCTAssertEqual(verdict, .unknown)
        XCTAssertGreaterThan(service.hostKeyProbeRevision, initialRevision)

        // After publishing verdict via test seam: status transitions from awaitingResponse to needsRegistration
        let status = service.hostStatus(for: host)
        XCTAssertNotEqual(status, .awaitingResponse)
        XCTAssertEqual(status, .needsRegistration)

        // Trusting the key pins it and bumps revision
        let revBeforeTrust = service.hostKeyProbeRevision
        service.trustPresentedHostKey(for: host)
        XCTAssertGreaterThan(service.hostKeyProbeRevision, revBeforeTrust)
        XCTAssertEqual(service.hostStatus(for: host), .verified)
    }

    @MainActor
    func testStaleProbeClearsLinkNoteAndDoesNotSendFalseRecoveryAlert() async {
        defer {
            LocalAlerts.resetTestingState()
        }
        LocalAlerts.resetTestingState()

        var postedAlerts: [String] = []
        LocalAlerts.onPost = { msg in
            postedAlerts.append(msg)
        }

        let service = RouterService()
        service.host = "stale-probe-\(UUID().uuidString).invalid"
        service.connection = .connected

        var pollCount = 0
        service.commandRunner = { _, _, _ in
            pollCount += 1
            if pollCount == 1 {
                // Poll 1: 1 bad probe (isp_only)
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=10\nprobe_mtime=1001\nprobe_ru=0\nprobe_gw=1\nwan_state=isp_only\nprobe_ru_addr=195.208.4.1\n", err: "")
            } else if pollCount == 2 {
                // Poll 2: 2 bad probes -> triggers linkNote and alert
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=12\nprobe_mtime=1002\nprobe_ru=0\nprobe_gw=1\nwan_state=isp_only\nprobe_ru_addr=195.208.4.1\n", err: "")
            } else if pollCount == 3 {
                // Poll 3: stale probe (probe_age > 120s) with a known path.
                // Internet state is unknown. Neither "down" nor "back" may be sent.
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=180\nprobe_mtime=1003\nprobe_ru=0\nprobe_ru_addr=195.208.4.1\n", err: "")
            } else if pollCount == 4 {
                // Poll 4: 1st new outage probe
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=5\nprobe_mtime=1004\nprobe_ru=0\nprobe_gw=0\nwan_state=no_isp\nprobe_ru_addr=100.64.0.1\n", err: "")
            } else if pollCount == 5 {
                // Poll 5: 2nd new outage probe -> triggers alert again
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=8\nprobe_mtime=1005\nprobe_ru=0\nprobe_gw=0\nwan_state=no_isp\nprobe_ru_addr=100.64.0.1\n", err: "")
            } else {
                // Poll 6: fresh probe with internet restored -> resets alert and sends recovery notification
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=4\nprobe_mtime=1006\nprobe_ru=1\nprobe_gw=1\nwan_state=ok\nprobe_ru_addr=195.208.4.1\n", err: "")
            }
        }

        // Poll 1: 1st bad probe
        await service.pollHealth()
        XCTAssertNil(service.linkNote)
        XCTAssertTrue(postedAlerts.isEmpty)

        // Poll 2: 2nd bad probe -> linkNote appears and "У Wi‑Fi роутера нет интернета" alert is posted
        await service.pollHealth()
        XCTAssertNotNil(service.linkNote)
        XCTAssertTrue(service.linkNote?.contains("провайдер есть, внешка молчит") == true)
        XCTAssertTrue(service.linkNote?.contains("молчит 195.208.4.1") == true)
        XCTAssertEqual(postedAlerts, ["У Wi‑Fi роутера нет интернета"])
        XCTAssertEqual(LocalAlerts.currentKind(for: service.host), "internet")

        // Poll 3: stale probe + known path (state=awg0). Do not announce recovery or a new outage.
        await service.pollHealth()
        XCTAssertEqual(service.status?.internetState, .unknown)
        XCTAssertEqual(service.status?.reading.shown, .vpn("awg0"))
        XCTAssertNil(service.linkNote, "Stale probe should clear linkNote")
        XCTAssertEqual(LocalAlerts.currentKind(for: service.host), "internet", "Stored outage must stay while the probe is unknown")
        XCTAssertEqual(postedAlerts, ["У Wi‑Fi роутера нет интернета"])

        // Poll 4 & 5: the outage is still the same incident, so it is not announced again
        await service.pollHealth()
        await service.pollHealth()
        XCTAssertEqual(service.status?.internetState, .noISP)
        XCTAssertEqual(LocalAlerts.currentKind(for: service.host), "internet")
        XCTAssertEqual(postedAlerts, ["У Wi‑Fi роутера нет интернета"])

        // Poll 6: a fresh probe that really sees the internet sends recovery
        await service.pollHealth()
        XCTAssertEqual(service.status?.internetState, .ok)
        XCTAssertNil(service.linkNote)
        XCTAssertEqual(LocalAlerts.currentKind(for: service.host), "ok")
        XCTAssertEqual(postedAlerts.last, "Интернет Wi‑Fi роутера снова есть")
        XCTAssertEqual(postedAlerts.count, 2)
    }

    @MainActor
    func testStaleProbeFollowedByOutageAndThenRecoveryEmitsSingleRecoveryAlert() async {
        defer { LocalAlerts.resetTestingState() }
        LocalAlerts.resetTestingState()
        UserDefaults.standard.set(true, forKey: "localAlerts")

        var postedAlerts: [String] = []
        LocalAlerts.onPost = { postedAlerts.append($0) }

        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected

        var pollCount = 0
        service.commandRunner = { _, _, _ in
            pollCount += 1
            switch pollCount {
            case 1:
                // Stale probe: internetState unknown. No alerts should fire.
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=200\nprobe_mtime=2001\n", err: "")
            case 2:
                // Outage starts (1st bad probe): badInternet = 1, threshold not yet reached, no alert.
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=5\nprobe_mtime=2002\nwan_state=no_isp\nprobe_ru=0\n", err: "")
            case 3:
                // Outage confirmed (2nd bad probe): badInternet = 2, sends "У Wi‑Fi роутера нет интернета".
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=7\nprobe_mtime=2003\nwan_state=no_isp\nprobe_ru=0\n", err: "")
            case 4:
                // Probe goes stale again: internetState unknown, streak preserved, no recovery sent.
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=190\nprobe_mtime=2004\n", err: "")
            case 5:
                // Outage continues (bad probe): no duplicate outage alert, no false recovery.
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=4\nprobe_mtime=2005\nwan_state=no_isp\nprobe_ru=0\n", err: "")
            default:
                // Real recovery: fresh probe with wan_state=ok. Sends single "Интернет Wi‑Fi роутера снова есть".
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\nprobe_age=3\nprobe_mtime=2006\nwan_state=ok\nprobe_ru=1\n", err: "")
            }
        }

        // Poll 1: Stale probe -> 0 alerts
        await service.pollHealth()
        XCTAssertEqual(service.status?.internetState, .unknown)
        XCTAssertTrue(postedAlerts.isEmpty)

        // Poll 2: 1st bad probe -> 0 alerts
        await service.pollHealth()
        XCTAssertEqual(service.status?.internetState, .noISP)
        XCTAssertTrue(postedAlerts.isEmpty)

        // Poll 3: 2nd bad probe -> outage alert posted
        await service.pollHealth()
        XCTAssertEqual(service.status?.internetState, .noISP)
        XCTAssertEqual(postedAlerts, ["У Wi‑Fi роутера нет интернета"])

        // Poll 4: Probe becomes stale -> no new alert, no recovery alert
        await service.pollHealth()
        XCTAssertEqual(service.status?.internetState, .unknown)
        XCTAssertEqual(postedAlerts, ["У Wi‑Fi роутера нет интернета"])

        // Poll 5: Outage resumes -> still only the 1 outage alert
        await service.pollHealth()
        XCTAssertEqual(service.status?.internetState, .noISP)
        XCTAssertEqual(postedAlerts, ["У Wi‑Fi роутера нет интернета"])

        // Poll 6: Real verified recovery -> single recovery alert emitted
        await service.pollHealth()
        XCTAssertEqual(service.status?.internetState, .ok)
        XCTAssertEqual(postedAlerts, ["У Wi‑Fi роутера нет интернета", "Интернет Wi‑Fi роутера снова есть"])
        XCTAssertEqual(postedAlerts.filter { $0 == "Интернет Wi‑Fi роутера снова есть" }.count, 1)
    }

    @MainActor
    func testLocalAlertsIsolationAcrossRoutersByHostKeyAndAddress() {
        defer { LocalAlerts.resetTestingState() }
        LocalAlerts.resetTestingState()

        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        let keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAlertKeyRouterA111111111111111"
        let keyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAlertKeyRouterB222222222222222"

        // Router A goes down (internetDown = true)
        LocalAlerts.shared.consider(
            host: "192.168.1.1",
            hostKey: keyA,
            internetDown: true,
            vpnDown: false,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted, ["У Wi‑Fi роутера нет интернета"])
        XCTAssertEqual(LocalAlerts.currentKind(for: "192.168.1.1", hostKey: keyA), "internet")
        XCTAssertEqual(LocalAlerts.currentKind(for: "192.168.1.1", hostKey: keyB), "ok")

        // Switching to Router B (healthy) must NOT emit a false recovery notification for Router A
        LocalAlerts.shared.consider(
            host: "192.168.1.1",
            hostKey: keyB,
            internetDown: false,
            vpnDown: false,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted, ["У Wi‑Fi роутера нет интернета"], "Healthy Router B must not trigger false recovery from Router A")
        XCTAssertEqual(LocalAlerts.currentKind(for: "192.168.1.1", hostKey: keyA), "internet", "Router A state must remain internet")

        // If Router B also loses internet within 15 minutes, its alert must NOT be suppressed by Router A's timer
        LocalAlerts.shared.consider(
            host: "192.168.1.1",
            hostKey: keyB,
            internetDown: true,
            vpnDown: false,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted, ["У Wi‑Fi роутера нет интернета", "У Wi‑Fi роутера нет интернета"])
        XCTAssertEqual(LocalAlerts.currentKind(for: "192.168.1.1", hostKey: keyB), "internet")

        // Address fallback when hostKey is nil
        LocalAlerts.shared.consider(
            host: "10.0.0.1",
            hostKey: nil,
            internetDown: false,
            vpnDown: true,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(LocalAlerts.currentKind(for: "10.0.0.1", hostKey: nil), "vpn")
        XCTAssertEqual(LocalAlerts.currentKind(for: "10.0.0.2", hostKey: nil), "ok")
    }

    @MainActor
    func testLocalAlertsLegacyGlobalKeysMigration() {
        defer { LocalAlerts.resetTestingState() }
        LocalAlerts.resetTestingState()

        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        UserDefaults.standard.set("internet", forKey: "localAlertKind")
        UserDefaults.standard.set(12345.0, forKey: "localAlertTroubleAt")

        let host = "192.168.88.1"
        XCTAssertEqual(LocalAlerts.currentKind(for: host), "internet")
        XCTAssertNil(UserDefaults.standard.object(forKey: "localAlertKind"))
        XCTAssertNil(UserDefaults.standard.object(forKey: "localAlertTroubleAt"))

        // Recovery on the migrated router posts recovery notification and resets to ok
        LocalAlerts.shared.consider(
            host: host,
            hostKey: nil,
            internetDown: false,
            vpnDown: false,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted, ["Интернет Wi‑Fi роутера снова есть"])
        XCTAssertEqual(LocalAlerts.currentKind(for: host), "ok")
    }

    @MainActor
    func testLocalAlertsDefersRecoveryWhilePathIsUnknown() {
        defer { LocalAlerts.resetTestingState() }
        LocalAlerts.resetTestingState()

        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        let host = "path-unknown-\(UUID().uuidString).invalid"

        // 1. Trigger a VPN incident
        LocalAlerts.shared.consider(
            host: host,
            hostKey: nil,
            internetDown: false,
            vpnDown: true,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted, ["VPN не отвечает"])
        XCTAssertEqual(LocalAlerts.currentKind(for: host), "vpn")

        // 2. While pathUnknown == true, even if internetDown/vpnDown/unreachable are false,
        // recovery must NOT be posted and stored incident kind must NOT be cleared.
        LocalAlerts.shared.consider(
            host: host,
            hostKey: nil,
            internetDown: false,
            vpnDown: false,
            unreachable: false,
            fromCache: false,
            pathUnknown: true
        )
        XCTAssertEqual(posted, ["VPN не отвечает"], "Unknown route must not emit a false recovery notification")
        XCTAssertEqual(LocalAlerts.currentKind(for: host), "vpn", "Stored incident kind must be preserved while path is unknown")

        // 3. Once pathUnknown == false with all-clear flags, recovery IS posted and kind resets to ok
        LocalAlerts.shared.consider(
            host: host,
            hostKey: nil,
            internetDown: false,
            vpnDown: false,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted, ["VPN не отвечает", "VPN снова отвечает"])
        XCTAssertEqual(LocalAlerts.currentKind(for: host), "ok")
    }

    @MainActor
    func testVPNStatusChangeDoesNotTriggerInternetAlerts() {
        defer { LocalAlerts.resetTestingState() }
        LocalAlerts.resetTestingState()

        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        let host = "vpn-isolated-alerts-\(UUID().uuidString).invalid"

        // 1. Internet OK, VPN goes down
        LocalAlerts.shared.consider(
            host: host,
            hostKey: nil,
            internetDown: false,
            vpnDown: true,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted, ["VPN не отвечает"])
        XCTAssertFalse(posted.contains("У Wi‑Fi роутера нет интернета"))

        // 2. VPN recovers
        LocalAlerts.shared.consider(
            host: host,
            hostKey: nil,
            internetDown: false,
            vpnDown: false,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted, ["VPN не отвечает", "VPN снова отвечает"])
        XCTAssertFalse(posted.contains("Интернет Wi‑Fi роутера снова есть"))

        // 3. Internet goes down independently
        LocalAlerts.shared.consider(
            host: host,
            hostKey: nil,
            internetDown: true,
            vpnDown: false,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted.last, "У Wi‑Fi роутера нет интернета")

        // 4. Internet recovers
        LocalAlerts.shared.consider(
            host: host,
            hostKey: nil,
            internetDown: false,
            vpnDown: false,
            unreachable: false,
            fromCache: false,
            pathUnknown: false
        )
        XCTAssertEqual(posted.last, "Интернет Wi‑Fi роутера снова есть")
    }

    @MainActor
    func testStartDoesNotResetActiveConnectedSession() async {
        let service = RouterService()
        let host = "active-connected-\(UUID().uuidString).invalid"
        service.host = host
        service.connection = .connected

        var connectCalled = false
        service.commandRunner = { _, _, _ in
            connectCalled = true
            return SSHResult(code: 0, out: "installed", err: "")
        }

        await service.start()

        XCTAssertEqual(service.connection, .connected)
        XCTAssertFalse(connectCalled, "service.start() must not call connect() if connection is already .connected")
    }

    @MainActor
    func testHostStatusDiffersPreventsConnection() async {
        let service = RouterService()
        let host = "differs-test-\(UUID().uuidString).invalid"
        defer {
            SSHSessionPool.forgetHostKey(host: host)
            Keychain.forgetHostKey(for: host)
        }
        service.host = host

        // Pin key A
        let keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHostStatusDiffersPinnedKey111111"
        Keychain.savePinnedHostKey(keyA, for: host)
        Keychain.setHostKeyApproved(true, for: host)

        // Present key B (differs from key A)
        let keyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHostStatusDiffersPresentedKey22222"
        _ = service.recordPresentedHostKey(keyB, for: host)

        XCTAssertEqual(service.hostStatus(for: host), .differs)
        XCTAssertFalse(service.canConnect(password: "secret", for: host))
        XCTAssertFalse(ConnectView.canConnect(hostStatus: service.hostStatus(for: host), password: "secret", connection: service.connection))

        // Even with a typed password, attempting to connect must not run commands or enter connected state
        var connectCommandsExecuted = 0
        service.commandRunner = { _, _, _ in
            connectCommandsExecuted += 1
            return SSHResult(code: 0, out: "installed", err: "")
        }
        await service.connect(with: "secret")

        XCTAssertEqual(connectCommandsExecuted, 0, "No SSH command should be executed when hostStatus differs")
        XCTAssertNotEqual(service.connection, .connected)
        XCTAssertTrue(service.hostKeyDiffers)
    }

    @MainActor
    func testSavedKeyPathTraversalIsRejected() async {
        let service = RouterService()
        let maliciousFiles = [
            "../secrets.conf",
            "/etc/shadow",
            "dir/name.conf",
            "foo\\bar.conf",
            "....",
            "safe..name.conf"
        ]
        for file in maliciousFiles {
            let key = SavedKey(file: file, endpoint: "1.2.3.4:51820", address: "10.0.0.2/32", activeOn: [], modified: nil)
            await service.useKey(key, on: "awg0")
            XCTAssertEqual(service.lastError, "Недопустимое имя файла конфигурации")

            await service.deleteKey(key)
            XCTAssertEqual(service.lastError, "Недопустимое имя файла конфигурации")
        }
    }

    @MainActor
    func testRouterServiceDefaultsIsolation() {
        let customSuite = UserDefaults(suiteName: "CustomRouterPilotSuite")!
        customSuite.removePersistentDomain(forName: "CustomRouterPilotSuite")
        defer { customSuite.removePersistentDomain(forName: "CustomRouterPilotSuite") }

        let service = RouterService(defaults: customSuite)
        let testHost = "10.20.30.40"
        service.host = testHost
        XCTAssertEqual(customSuite.string(forKey: "routerHost"), testHost)
        XCTAssertNotEqual(UserDefaults.standard.string(forKey: "routerHost"), testHost)

        service.rememberPassword = false
        XCTAssertEqual(customSuite.object(forKey: "rememberPassword") as? Bool, false)

        service.explicitlyDisconnected = true
        XCTAssertTrue(customSuite.bool(forKey: "explicitlyDisconnected.\(testHost)"))
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "explicitlyDisconnected.\(testHost)"))
    }

    #if os(macOS)
    func testLegacyPasswordFileMigrationAndPurge() {
        let host = "legacy-migration-\(UUID().uuidString).invalid"
        let legacyDir = Keychain.legacyDir
        let fileURL = legacyDir.appendingPathComponent(host)
        try? FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try? "legacySecretP@ss".data(using: .utf8)?.write(to: fileURL)
        defer {
            try? FileManager.default.removeItem(at: fileURL)
            Keychain.delete(for: host)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertNil(Keychain.get(service: Keychain.passwordService, account: host))

        Keychain.migrateAndPurgeLegacyFiles()

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(Keychain.get(service: Keychain.passwordService, account: host), "legacySecretP@ss")
        XCTAssertEqual(Keychain.password(for: host), "legacySecretP@ss")
    }

    func testLegacyPasswordFileMigrationRetainsFileOnKeychainErrorAndPurgesCorrupt() {
        let hostFail = "legacy-fail-\(UUID().uuidString).invalid"
        let hostEmpty = "legacy-empty-\(UUID().uuidString).invalid"
        let legacyDir = Keychain.legacyDir
        let failURL = legacyDir.appendingPathComponent(hostFail)
        let emptyURL = legacyDir.appendingPathComponent(hostEmpty)
        try? FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try? "retainedSecretP@ss".data(using: .utf8)?.write(to: failURL)
        try? Data().write(to: emptyURL)

        defer {
            MockKeychainStorage.shared.install()
            try? FileManager.default.removeItem(at: failURL)
            try? FileManager.default.removeItem(at: emptyURL)
            Keychain.delete(for: hostFail)
            Keychain.delete(for: hostEmpty)
        }

        // Force Keychain writes to fail
        Keychain.secItemUpdateOverride = { _, _ in errSecItemNotFound }
        Keychain.secItemAddOverride = { _ in errSecMissingEntitlement }

        Keychain.migrateAndPurgeLegacyFiles()

        // Empty file should be removed
        XCTAssertFalse(FileManager.default.fileExists(atPath: emptyURL.path))
        // File whose keychain write failed should be retained
        XCTAssertTrue(FileManager.default.fileExists(atPath: failURL.path))
    }

    func testLegacyPasswordFileRetainedWhenPasswordLookupKeychainMigrationFails() {
        let host = "legacy-lookup-fail-\(UUID().uuidString).invalid"
        let legacyDir = Keychain.legacyDir
        let fileURL = legacyDir.appendingPathComponent(host)
        try? FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try? "retainedLookupP@ss".data(using: .utf8)?.write(to: fileURL)

        defer {
            MockKeychainStorage.shared.install()
            try? FileManager.default.removeItem(at: fileURL)
            Keychain.delete(for: host)
        }

        // Force Keychain writes to fail
        Keychain.secItemUpdateOverride = { _, _ in errSecItemNotFound }
        Keychain.secItemAddOverride = { _ in errSecMissingEntitlement }

        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(Keychain.password(for: host), "retainedLookupP@ss")
        // Legacy file must be retained because Keychain write failed
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        // Subsequent lookup still succeeds from retained legacy file
        XCTAssertEqual(Keychain.password(for: host), "retainedLookupP@ss")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }
    #endif

    func testWiFiSSIDAndKeyValidation() {
        // SSID validation
        XCTAssertEqual(WiFiValidator.problem(ssid: "", key: "validPass123"), "Название не может быть пустым.")
        XCTAssertEqual(WiFiValidator.problem(ssid: "   ", key: "validPass123"), "Название не может быть пустым.")
        XCTAssertNil(WiFiValidator.problem(ssid: "HomeWiFi", key: "validPass123"))
        XCTAssertNil(WiFiValidator.problem(ssid: String(repeating: "a", count: 32), key: "validPass123"))
        XCTAssertEqual(WiFiValidator.problem(ssid: String(repeating: "a", count: 33), key: "validPass123"),
                       "Название сети не может превышать 32 байта (в UTF-8).")

        // Cyrillic characters are 2 bytes each in UTF-8:
        // 16 characters = 32 bytes (valid)
        let cyrillic16 = String(repeating: "Сеть", count: 4)
        XCTAssertEqual(cyrillic16.count, 16)
        XCTAssertEqual(cyrillic16.utf8.count, 32)
        XCTAssertNil(WiFiValidator.problem(ssid: cyrillic16, key: "validPass123"))

        // 17 characters = 34 bytes (exceeds 32 bytes even though count <= 32)
        let cyrillic17 = cyrillic16 + "я"
        XCTAssertEqual(cyrillic17.count, 17)
        XCTAssertEqual(cyrillic17.utf8.count, 34)
        XCTAssertEqual(WiFiValidator.problem(ssid: cyrillic17, key: "validPass123"),
                       "Название сети не может превышать 32 байта (в UTF-8).")

        // Password validation
        // Non-printable ASCII
        XCTAssertEqual(WiFiValidator.problem(ssid: "HomeWiFi", key: "пароль12345"),
                       "Пароль Wi‑Fi может содержать только печатные символы ASCII.")
        XCTAssertEqual(WiFiValidator.problem(ssid: "HomeWiFi", key: "pass\u{1F}word123"),
                       "Пароль Wi‑Fi может содержать только печатные символы ASCII.")
        XCTAssertEqual(WiFiValidator.problem(ssid: "HomeWiFi", key: "🔒password123"),
                       "Пароль Wi‑Fi может содержать только печатные символы ASCII.")

        // Short password (< 8 chars)
        XCTAssertEqual(WiFiValidator.problem(ssid: "HomeWiFi", key: "short"),
                       "Пароль короче 8 символов.")
        XCTAssertEqual(WiFiValidator.problem(ssid: "HomeWiFi", key: "1234567"),
                       "Пароль короче 8 символов.")

        // Valid 8..63 chars
        XCTAssertNil(WiFiValidator.problem(ssid: "HomeWiFi", key: "12345678"))
        XCTAssertNil(WiFiValidator.problem(ssid: "HomeWiFi", key: String(repeating: "x", count: 63)))

        // 64-char hex key (valid PSK)
        let valid64Hex = "0123456789abcdef0123456789ABCDEF0123456789abcdef0123456789ABCDEF"
        XCTAssertEqual(valid64Hex.count, 64)
        XCTAssertNil(WiFiValidator.problem(ssid: "HomeWiFi", key: valid64Hex))

        // 64-char non-hex key
        let nonHex64 = String(repeating: "z", count: 64)
        XCTAssertEqual(WiFiValidator.problem(ssid: "HomeWiFi", key: nonHex64),
                       "Пароль длиннее 63 символов (допускается ровно 64 только в виде 16-ричного ключа).")

        // > 64 chars
        let hex65 = valid64Hex + "a"
        XCTAssertEqual(WiFiValidator.problem(ssid: "HomeWiFi", key: hex65),
                       "Пароль длиннее 63 символов (допускается ровно 64 только в виде 16-ричного ключа).")
    }

    @MainActor
    func testDeviceRenamingWithSpacesAndUTF8() async {
        let service = RouterService()
        var executedCommands: [String] = []
        service.commandRunner = { _, command, _ in
            executedCommands.append(command)
            return SSHResult(code: 0, out: "", err: "")
        }
        let testDev = LANDevice(ip: "192.168.1.55", mac: "00:11:22:33:44:55", bypass: false, blocked: false, online: true)
        service.devices = [testDev]

        // Rename with UTF-8 and spaces
        let newAlias = "Телевизор в спальне 📺"
        await service.renameDevice(testDev, to: "  \(newAlias)  ")

        XCTAssertEqual(executedCommands.count, 1)
        XCTAssertTrue(executedCommands[0].contains("set-alias"))
        XCTAssertTrue(executedCommands[0].contains("00:11:22:33:44:55"))
        XCTAssertTrue(executedCommands[0].contains(newAlias))
        XCTAssertEqual(service.devices.first?.alias, newAlias)

        // Clear alias
        await service.renameDevice(testDev, to: "   ")
        XCTAssertEqual(executedCommands.count, 2)
        XCTAssertEqual(service.devices.first?.alias, "")
    }

    func testLANDeviceParseWithValidAndMalformedLines() {
        let validNow = Date()
        let sample = """
        port|lan1|1000|up
        192.168.1.10|00:11:22:33:44:01|device-one|0|0|1|Мой Mac|||wifi5|3600|-42|mac|phy0-ap0|866

        invalid_short_line|col1|col2
        ||hostname_without_ip_or_mac|0|0|1
        |00:11:22:33:44:02|mac-only-device|1|0|1
        192.168.1.20|00:11:22:33:44:03|device-two|0|1|0||||||||
        """

        let parsed = LANDevice.parse(sample, at: validNow)
        // Should parse 3 valid devices (192.168.1.10, 192.168.1.20, and the mac-only device)
        XCTAssertEqual(parsed.count, 3)

        // Verify sorted: devices with IP come first (sorted by last octet), then devices without IP
        let d10 = parsed.first { $0.ip == "192.168.1.10" }
        XCTAssertNotNil(d10)
        XCTAssertEqual(d10?.mac, "00:11:22:33:44:01")
        XCTAssertEqual(d10?.hostname, "device-one")
        XCTAssertEqual(d10?.alias, "Мой Mac")
        XCTAssertEqual(d10?.online, true)
        XCTAssertEqual(d10?.link, "wifi5")
        XCTAssertEqual(d10?.connectedSeconds, 3600)
        XCTAssertEqual(d10?.signal, -42)
        XCTAssertEqual(d10?.blockedBy, "mac")
        XCTAssertEqual(d10?.iface, "phy0-ap0")
        XCTAssertEqual(d10?.rateMbps, 866)

        let d20 = parsed.first { $0.ip == "192.168.1.20" }
        XCTAssertNotNil(d20)
        XCTAssertEqual(d20?.mac, "00:11:22:33:44:03")
        XCTAssertEqual(d20?.blocked, true)
        XCTAssertEqual(d20?.online, false)

        let dMacOnly = parsed.first { $0.ip.isEmpty }
        XCTAssertNotNil(dMacOnly)
        XCTAssertEqual(dMacOnly?.mac, "00:11:22:33:44:02")
        XCTAssertEqual(dMacOnly?.bypass, true)
        XCTAssertEqual(dMacOnly?.online, true)
    }

    @MainActor
    func testConnectionDisconnectAndHostChangeWorkflow() async {
        let service = RouterService()
        let hostA = "audit-workflow-a-\(UUID().uuidString).invalid"
        let hostB = "audit-workflow-b-\(UUID().uuidString).invalid"
        defer {
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(hostA)")
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(hostB)")
        }

        var commandsExecuted: [(host: String, command: String)] = []
        service.commandRunner = { host, command, _ in
            commandsExecuted.append((host: host, command: command))
            if command.contains("installed") {
                return SSHResult(code: 0, out: "installed", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "state=awg0\nmode=auto\n", err: "")
            }
            return SSHResult(code: 0, out: "hostname=\(host)\nmodel=OpenWrt-Test\n", err: "")
        }

        // 1. Connect to Host A
        service.host = hostA
        service.rememberPassword = false
        await service.connect(with: "pass-a")

        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(service.host, hostA)
        XCTAssertEqual(service.password, "pass-a")
        XCTAssertFalse(service.explicitlyDisconnected)
        XCTAssertNotNil(service.status)
        XCTAssertTrue(commandsExecuted.allSatisfy { $0.host == hostA })

        // 2. Disconnect from Host A
        service.disconnect()

        XCTAssertEqual(service.connection, .disconnected)
        XCTAssertNil(service.password)
        XCTAssertTrue(service.explicitlyDisconnected)
        XCTAssertNil(service.status)
        XCTAssertTrue(service.devices.isEmpty)

        // 3. Change host to Host B
        commandsExecuted.removeAll()
        service.host = hostB

        XCTAssertEqual(service.host, hostB)
        XCTAssertEqual(service.defaults.string(forKey: "routerHost"), hostB)
        XCTAssertNil(service.password)
        XCTAssertFalse(service.hostKeyChanged)
        XCTAssertFalse(service.hostKeyDiffers)
        XCTAssertNil(service.status)

        // 4. Connect to Host B
        await service.connect(with: "pass-b")

        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(service.host, hostB)
        XCTAssertEqual(service.password, "pass-b")
        XCTAssertFalse(service.explicitlyDisconnected)
        XCTAssertNotNil(service.status)
        XCTAssertTrue(commandsExecuted.allSatisfy { $0.host == hostB })
    }

    @MainActor
    func testBackupDownloadAndExportExecutedTwiceInSuccession() async throws {
        let service = RouterService()
        let host = "audit-backup-\(UUID().uuidString).invalid"
        service.host = host

        let backupPayload1 = "archive-data-content-1-\(UUID().uuidString)".data(using: .utf8)!
        let backupPayload2 = "archive-data-content-2-\(UUID().uuidString)".data(using: .utf8)!
        var backupCallCount = 0

        service.commandRunner = { _, command, _ in
            if command.hasSuffix(" backup") {
                backupCallCount += 1
                let payload = backupCallCount == 1 ? backupPayload1 : backupPayload2
                return SSHResult(code: 0, out: payload.base64EncodedString() + "\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // First backup download & export
        guard let data1 = await service.downloadBackup() else {
            XCTFail("First backup download failed")
            return
        }
        XCTAssertEqual(data1, backupPayload1)
        XCTAssertEqual(backupCallCount, 1)

        let targetURL = tempDir.appendingPathComponent("router-backup.tar.gz")
        try data1.write(to: targetURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)

        XCTAssertTrue(FileManager.default.fileExists(atPath: targetURL.path))
        XCTAssertEqual(try Data(contentsOf: targetURL), backupPayload1)
        let attrs1 = try FileManager.default.attributesOfItem(atPath: targetURL.path)
        XCTAssertEqual(attrs1[.posixPermissions] as? Int, 0o600)

        // Second backup download & export to the same file path (testing overwrite/collision/dead link handling)
        guard let data2 = await service.downloadBackup() else {
            XCTFail("Second backup download failed")
            return
        }
        XCTAssertEqual(data2, backupPayload2)
        XCTAssertEqual(backupCallCount, 2)

        try data2.write(to: targetURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)

        XCTAssertTrue(FileManager.default.fileExists(atPath: targetURL.path))
        XCTAssertEqual(try Data(contentsOf: targetURL), backupPayload2)
        let attrs2 = try FileManager.default.attributesOfItem(atPath: targetURL.path)
        XCTAssertEqual(attrs2[.posixPermissions] as? Int, 0o600)

        // Also test export to a second distinct file
        let targetURL2 = tempDir.appendingPathComponent("router-backup-2.tar.gz")
        try data2.write(to: targetURL2, options: .atomic)
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetURL2.path))
        XCTAssertEqual(try Data(contentsOf: targetURL), backupPayload2)
        XCTAssertEqual(try Data(contentsOf: targetURL2), backupPayload2)
    }

    @MainActor
    func testClearPresentedKeyAndHostKeyVerdictWithoutPresentedKey() {
        let host = "host-key-verdict-\(UUID().uuidString).invalid"
        defer {
            SSHSessionPool.forgetHostKey(host: host)
            Keychain.forgetHostKey(for: host)
        }

        let testKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIClearPresentedKeyTest12345678"
        // Pin and approve the key
        Keychain.savePinnedHostKey(testKey, for: host)
        Keychain.setHostKeyApproved(true, for: host)
        XCTAssertTrue(SSHSessionPool.isHostKeyApproved(host: host))
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: host), testKey)

        // With no presented key stored, verdict MUST be .unknown (not falling back to pinned)
        SSHSessionPool.clearPresentedHostKey(host: host)
        XCTAssertNil(SSHSessionPool.presentedHostKey(host: host))
        XCTAssertEqual(HostKeyPin.verdict(host: host), .unknown)
        XCTAssertEqual(SSHSessionPool.hostKeyVerdict(host: host), .unknown)

        // Record presented key -> now matches
        XCTAssertEqual(SSHSessionPool.recordPresentedHostKey(testKey, host: host), .matches)
        XCTAssertEqual(SSHSessionPool.hostKeyVerdict(host: host), .matches)

        // Clear presented key via SSHSessionPool
        SSHSessionPool.clearPresentedHostKey(host: host)
        XCTAssertNil(SSHSessionPool.presentedHostKey(host: host))
        XCTAssertEqual(SSHSessionPool.hostKeyVerdict(host: host), .unknown)

        // Record again, then forgetHostKey
        SSHSessionPool.recordPresentedHostKey(testKey, host: host)
        XCTAssertNotNil(SSHSessionPool.presentedHostKey(host: host))
        SSHSessionPool.forgetHostKey(host: host)
        XCTAssertNil(SSHSessionPool.presentedHostKey(host: host))
        XCTAssertNil(SSHSessionPool.pinnedHostKey(host: host))
        XCTAssertFalse(SSHSessionPool.isHostKeyApproved(host: host))
    }

    @MainActor
    func testKnownHostsHistoryAndRouterSelection() {
        let suiteName = "test-known-hosts-\(UUID().uuidString)"
        guard let customDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        let service = RouterService(defaults: customDefaults)
        XCTAssertEqual(service.knownHosts, [])

        // Setting host triggers recordKnownHost
        service.host = "  192.168.1.1  \n"
        XCTAssertEqual(service.knownHosts, ["192.168.1.1"])

        // Adding more hosts
        service.recordKnownHost("192.168.2.1")
        XCTAssertEqual(service.knownHosts, ["192.168.2.1", "192.168.1.1"])

        // Recording existing host deduplicates and moves to front
        service.recordKnownHost("  192.168.1.1  ")
        XCTAssertEqual(service.knownHosts, ["192.168.1.1", "192.168.2.1"])

        // Recording empty or whitespace ignored
        service.recordKnownHost("   ")
        XCTAssertEqual(service.knownHosts, ["192.168.1.1", "192.168.2.1"])

        // Max 10 hosts limit
        for i in 3...15 {
            service.recordKnownHost("192.168.\(i).1")
        }
        XCTAssertEqual(service.knownHosts.count, 10)
        XCTAssertEqual(service.knownHosts.first, "192.168.15.1")

        // Removing a host also cleans up discovered and switches to next host or resets if none remain
        service.discovered = [DiscoveredRouter(host: "192.168.15.1", label: "OpenWrt", isOpenWrt: true, sshOpen: true)]
        service.host = "192.168.15.1"
        service.removeKnownHost("192.168.15.1")
        XCTAssertEqual(service.knownHosts.count, 9)
        XCTAssertFalse(service.knownHosts.contains("192.168.15.1"))
        XCTAssertFalse(service.discovered.contains(where: { $0.host == "192.168.15.1" }))
        XCTAssertEqual(service.host, "192.168.14.1")

        // When all remaining hosts are removed, host becomes empty
        for h in service.knownHosts { service.removeKnownHost(h) }
        XCTAssertEqual(service.host, "")
        XCTAssertTrue(service.knownHosts.isEmpty)

        // selectRouter trims whitespace, updates host and increments revision
        let revBefore = service.hostKeyProbeRevision
        service.selectRouter("  192.168.50.1  ")
        XCTAssertEqual(service.host, "192.168.50.1")
        XCTAssertEqual(service.knownHosts.first, "192.168.50.1")
        XCTAssertGreaterThan(service.hostKeyProbeRevision, revBefore)
    }

    @MainActor
    func testHostStatusRequiresLiveProbeAndForgetHostKey() {
        let suiteName = "test-host-status-\(UUID().uuidString)"
        guard let customDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        let service = RouterService(defaults: customDefaults)
        let host = "probe-required-\(UUID().uuidString).invalid"
        defer {
            service.forgetHostKey(for: host)
        }

        service.host = host

        // Pin and approve key A
        let keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHostStatusLiveProbeKeyA1234567"
        Keychain.savePinnedHostKey(keyA, for: host)
        Keychain.setHostKeyApproved(true, for: host)

        // Without a presented key, hostStatus MUST be .awaitingResponse (NOT .verified!)
        SSHSessionPool.clearPresentedHostKey(host: host)
        XCTAssertNil(service.presentedHostKey(for: host))
        XCTAssertEqual(service.hostStatus(for: host), .awaitingResponse)

        // Presenting matching key A makes status .verified
        service.recordPresentedHostKey(keyA, for: host)
        XCTAssertEqual(service.hostStatus(for: host), .verified)

        // Presenting differing key B makes status .differs
        let keyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHostStatusLiveProbeKeyB7654321"
        service.recordPresentedHostKey(keyB, for: host)
        XCTAssertEqual(service.hostStatus(for: host), .differs)

        // Calling forgetHostKey clears pins, presented keys, and resets state to .awaitingResponse
        service.forgetHostKey(for: host)
        XCTAssertNil(service.pinnedHostKey(for: host))
        XCTAssertNil(service.presentedHostKey(for: host))
        XCTAssertEqual(service.hostStatus(for: host), .awaitingResponse)
    }

    @MainActor
    func testFriendlyErrorMessageFormatting() {
        let service = RouterService()
        service.host = "192.168.1.1"

        let timeoutMsg = service.friendly("Connection timed out")
        let noRouteMsg = service.friendly("No route to host")

        #if os(macOS)
        XCTAssertEqual(timeoutMsg, "Wi‑Fi Роутер 192.168.1.1 недоступен. Проверьте, что Wi‑Fi роутер включён и Mac подключён к его сети.")
        XCTAssertEqual(noRouteMsg, "Wi‑Fi Роутер 192.168.1.1 недоступен. Проверьте, что Wi‑Fi роутер включён и Mac подключён к его сети.")
        #else
        if service.localNetworkAccessGranted {
            XCTAssertEqual(timeoutMsg, "Wi‑Fi Роутер 192.168.1.1 недоступен. Проверьте, что Wi‑Fi роутер включён и iPhone подключён к его сети.")
        }
        #endif

        XCTAssertEqual(service.friendly("Permission denied (publickey,password)."), "Неверный пароль администратора.")
        XCTAssertEqual(service.friendly("Connection refused"), "На 192.168.1.1 закрыт SSH (порт 22).")
        XCTAssertEqual(
            service.friendly("dnsmasq does not support nftset; install dnsmasq-full"),
            "Установленный dnsmasq не поддерживает nftset. Установите пакет dnsmasq-full на Wi‑Fi роутере."
        )
        XCTAssertEqual(
            service.friendly("could not install vpn scripts"),
            "Не удалось установить скрипты маршрутизации VPN на роутере."
        )
    }

    @MainActor
    func testPinPresentedKeepsTheOldPinWhenTheWriteFails() {
        let host = "pin-fail-\(UUID().uuidString).invalid"
        defer {
            Keychain.resetTestingOverrides()
            Keychain.forgetHostKey(for: host)
        }
        let oldKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOldPinMustStay11111111111111"
        let newKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINewPinMustNotReplace222222222"
        XCTAssertTrue(Keychain.savePinnedHostKey(oldKey, for: host))
        Keychain.setHostKeyApproved(true, for: host)
        UserDefaults.standard.set(oldKey, forKey: "sshHostKey.\(host)")
        _ = SSHSessionPool.recordPresentedHostKey(newKey, host: host)

        Keychain.secItemUpdateOverride = { _, _ in errSecAuthFailed }
        Keychain.secItemAddOverride = { _ in errSecAuthFailed }
        Keychain.secItemDeleteOverride = { _ in
            XCTFail("a failed pin write must not delete the old pin")
            return errSecSuccess
        }

        XCTAssertFalse(SSHSessionPool.pinPresented(host: host))
        XCTAssertEqual(Keychain.pinnedHostKey(for: host), oldKey)
        XCTAssertTrue(Keychain.isHostKeyApproved(for: host))
        XCTAssertEqual(UserDefaults.standard.string(forKey: "sshHostKey.\(host)"), oldKey)

        let service = RouterService()
        service.recordPresentedHostKey(newKey, for: host)
        service.trustPresentedHostKey(for: host)
        XCTAssertEqual(service.lastError, "Не удалось сохранить ключ Wi‑Fi роутера. Связка ключей недоступна.")
        XCTAssertEqual(service.pinnedHostKey(for: host), oldKey)
    }

    @MainActor
    func testPinPresentedFailsAndRestoresOldPinWhenApprovalWriteFails() {
        let host = "pin-approval-fail-\(UUID().uuidString).invalid"
        defer {
            Keychain.resetTestingOverrides()
            Keychain.forgetHostKey(for: host)
        }
        let oldKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOldPinMustStay11111111111111"
        let newKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINewPinMustNotReplace222222222"
        XCTAssertTrue(Keychain.savePinnedHostKey(oldKey, for: host))
        XCTAssertTrue(Keychain.setHostKeyApproved(true, for: host))
        _ = SSHSessionPool.recordPresentedHostKey(newKey, host: host)

        Keychain.secItemUpdateOverride = { query, update in
            let nsDict = query as NSDictionary
            if let service = nsDict[kSecAttrService as String] as? String,
               service == Keychain.hostKeyApprovedService || service.contains("host-key-approved") || service.contains("hostKeyApproved") {
                return errSecAuthFailed
            }
            return MockKeychainStorage.shared.secItemUpdate(query, update)
        }
        Keychain.secItemAddOverride = { dict in
            let nsDict = dict as NSDictionary
            if let service = nsDict[kSecAttrService as String] as? String,
               service == Keychain.hostKeyApprovedService || service.contains("host-key-approved") || service.contains("hostKeyApproved") {
                return errSecAuthFailed
            }
            return MockKeychainStorage.shared.secItemAdd(dict)
        }

        XCTAssertFalse(SSHSessionPool.pinPresented(host: host))
        XCTAssertEqual(Keychain.pinnedHostKey(for: host), oldKey)

        let service = RouterService()
        service.recordPresentedHostKey(newKey, for: host)
        service.trustPresentedHostKey(for: host)
        XCTAssertEqual(service.lastError, "Не удалось сохранить ключ Wi‑Fi роутера. Связка ключей недоступна.")
        XCTAssertEqual(Keychain.pinnedHostKey(for: host), oldKey)
    }

    @MainActor
    func testProbeHostKeyDropsSessionsBeforeTheHandshake() async {
        let service = RouterService()
        let host = "probe-drop-\(UUID().uuidString).invalid"
        defer { service.forgetHostKey(for: host) }
        var dropped: [String] = []
        service.dropHostSessions = { dropped.append($0) }
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIProbeDropKeyMaterial1234567890"
        var commandRanAfterDrop = false
        service.commandRunner = { target, cmd, _ in
            if cmd == "exit 0" || cmd.hasSuffix("exit 0") {
                commandRanAfterDrop = dropped.contains(target)
                _ = service.recordPresentedHostKey(key, for: target)
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.probeHostKey(for: host, force: true)
        XCTAssertFalse(dropped.isEmpty)
        XCTAssertTrue(dropped.allSatisfy { $0 == host })
        XCTAssertTrue(commandRanAfterDrop)
        XCTAssertEqual(service.presentedHostKey(for: host), key)
    }

    @MainActor
    func testProbeHostKeyDetectsKeyChangeImmediately() async {
        let suiteName = "test-probe-detect-\(UUID().uuidString)"
        guard let customDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        let service = RouterService(defaults: customDefaults)
        let host = "probe-detect-\(UUID().uuidString).invalid"
        defer {
            service.forgetHostKey(for: host)
        }

        let keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIProbeKeyA1111111111111111"
        let keyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIProbeKeyB2222222222222222"

        // Host has a pinned key Key A
        Keychain.savePinnedHostKey(keyA, for: host)
        Keychain.setHostKeyApproved(true, for: host)
        XCTAssertEqual(service.pinnedHostKey(for: host), keyA)

        // Mock command runner or SSH probe returns Key B
        service.commandRunner = { targetHost, cmd, _ in
            if cmd == "exit 0" {
                service.recordPresentedHostKey(keyB, for: targetHost)
                return SSHResult(code: 0, out: "", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        // Run live probe
        await service.probeHostKey(for: host, force: true)

        // Verify service.hostStatus(for: host) == .differs
        XCTAssertEqual(service.hostStatus(for: host), .differs)

        // Verify service.pinnedHostKey(for: host) != service.presentedHostKey(for: host)
        XCTAssertNotEqual(service.pinnedHostKey(for: host), service.presentedHostKey(for: host))
        XCTAssertEqual(service.pinnedHostKey(for: host), keyA)
        XCTAssertEqual(service.presentedHostKey(for: host), keyB)

        // Verify ConnectView.canConnect is false with .differs
        XCTAssertFalse(ConnectView.canConnect(hostStatus: service.hostStatus(for: host), password: "secretPassword"))
        XCTAssertFalse(ConnectView.canConnect(hostStatus: service.hostStatus(for: host), password: ""))
        XCTAssertFalse(service.canConnect(password: "secretPassword", for: host))
    }

    @MainActor
    func testTrustingNewKeyUpdatesPinAndPreservesHost() async {
        let suiteName = "test-trust-new-key-\(UUID().uuidString)"
        guard let customDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        let service = RouterService(defaults: customDefaults)
        let host = "trust-key-\(UUID().uuidString).invalid"
        defer {
            service.forgetHostKey(for: host)
        }

        let keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITrustOldKeyA1111111111"
        let keyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITrustNewKeyB2222222222"

        service.selectRouter(host)
        Keychain.savePinnedHostKey(keyA, for: host)
        Keychain.setHostKeyApproved(true, for: host)
        Keychain.save("oldPassword", for: host)

        service.recordPresentedHostKey(keyB, for: host)
        XCTAssertEqual(service.hostStatus(for: host), .differs)

        // With .differs, calling service.trustPresentedHostKey(for: host) pins Key B
        service.trustPresentedHostKey(for: host)

        // Verify service.host remains the chosen host
        XCTAssertEqual(service.host, host)

        // Verify Key B is now pinned and approved
        XCTAssertEqual(service.pinnedHostKey(for: host), keyB)
        XCTAssertEqual(service.presentedHostKey(for: host), keyB)

        // Verify service.hostStatus(for: host) becomes .verified after password
        XCTAssertTrue(service.needsPassword)
        XCTAssertNil(service.password)
        XCTAssertNil(Keychain.password(for: host))
        XCTAssertEqual(service.hostStatus(for: host), .verified)
        XCTAssertFalse(service.canConnect(password: nil, for: host))
        XCTAssertTrue(service.canConnect(password: "newPassword", for: host))
        XCTAssertTrue(ConnectView.canConnect(hostStatus: service.hostStatus(for: host), password: "newPassword"))
    }

    @MainActor
    func testTrustPresentedHostKeyRejectsChangedKeyAndDropsSessions() async {
        let suiteName = "test-trust-toctou-\(UUID().uuidString)"
        guard let customDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        let service = RouterService(defaults: customDefaults)
        let host = "trust-toctou-\(UUID().uuidString).invalid"
        defer { service.forgetHostKey(for: host) }

        var dropped: [String] = []
        service.dropHostSessions = { dropped.append($0) }
        service.selectRouter(host)

        let keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIToctouShownKeyA11111111"
        let keyMITM = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIToctouMitmKeyB222222222"

        let revBeforeRecord = service.hostKeyProbeRevision
        // Simulate background SSH handshake recording a key directly via SSHSessionPool
        _ = SSHSessionPool.recordPresentedHostKey(keyA, host: host)
        await Task.yield()
        XCTAssertGreaterThan(service.hostKeyProbeRevision, revBeforeRecord)

        let shownKey = service.presentedHostKey(for: host)
        XCTAssertEqual(shownKey, keyA)

        // Attacker swaps the presented key in the background before user taps Trust
        let revBeforeMitm = service.hostKeyProbeRevision
        _ = SSHSessionPool.recordPresentedHostKey(keyMITM, host: host)
        let revBeforeTrust = service.hostKeyProbeRevision
        let acceptedStale = service.trustPresentedHostKey(expectedKey: shownKey, for: host)
        XCTAssertFalse(acceptedStale)
        XCTAssertNil(service.pinnedHostKey(for: host))
        XCTAssertFalse(SSHSessionPool.isHostKeyApproved(host: host))
        XCTAssertEqual(service.presentedHostKey(for: host), keyMITM)
        XCTAssertGreaterThan(service.hostKeyProbeRevision, revBeforeTrust)
        await Task.yield()
        XCTAssertGreaterThan(service.hostKeyProbeRevision, revBeforeMitm)
        XCTAssertTrue(dropped.isEmpty)

        // Trusting the actual currently displayed key succeeds and drops pooled sessions
        let acceptedCurrent = service.trustPresentedHostKey(expectedKey: keyMITM, for: host)
        XCTAssertTrue(acceptedCurrent)
        XCTAssertEqual(service.pinnedHostKey(for: host), keyMITM)
        XCTAssertTrue(SSHSessionPool.isHostKeyApproved(host: host))
        XCTAssertEqual(dropped, [host])
    }

    @MainActor
    func testLiveSessionHostKeyChangeTriggersUntrustedStateInsteadOfOffline() async {
        let host = "live-hostkey-change-\(UUID().uuidString).invalid"
        let keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILiveSessionOrigKey111111111"
        let keyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILiveSessionChangedKey22222"
        defer {
            SSHSessionPool.forgetHostKey(host: host)
            Keychain.delete(for: host)
        }

        _ = SSHSessionPool.recordPresentedHostKey(keyA, host: host)
        XCTAssertTrue(SSHSessionPool.pinPresented(host: host))

        let service = RouterService()
        service.selectRouter(host)
        service.connection = .connected
        service.hostKeyChanged = false
        service.hostKeyDiffers = false

        service.commandRunner = { h, _, _ in
            _ = SSHSessionPool.recordPresentedHostKey(keyB, host: h)
            return SSHResult(code: 255, out: "", err: "Host key verification failed")
        }

        await service.pollHealth()
        XCTAssertTrue(service.hostKeyChanged, "Live health failure on host key change must set hostKeyChanged")
        XCTAssertTrue(service.hostKeyDiffers, "Differing host key must set hostKeyDiffers")
        XCTAssertFalse(service.canAutoConnect)
        if case .failed(let why) = service.connection {
            XCTAssertTrue(why.contains("Ключ другой"), "Expected differing host key message, got: \(why)")
        } else {
            XCTFail("Expected .failed state with host key warning")
        }

        // Also verify refresh() handles host key change even when starting connected.
        service.connection = .connected
        service.hostKeyChanged = false
        service.hostKeyDiffers = false
        await service.refresh()
        XCTAssertTrue(service.hostKeyChanged)
        XCTAssertTrue(service.hostKeyDiffers)
    }

    #if os(macOS)
    @MainActor
    func testSavePinnedHostKeyUsesDataProtectionKeychainOnMacOS() {
        let host = "dp-hostkey-\(UUID().uuidString).invalid"
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDataProtectionPinnedKey123456"
        defer {
            Keychain.resetTestingOverrides()
            Keychain.forgetHostKey(for: host)
        }

        final class Capture: @unchecked Sendable {
            let lock = NSLock()
            var addedProtected = false
            var synchronizableFalse = false
            var dataProtectionStored: Data?
        }
        let capture = Capture()

        Keychain.secItemUpdateOverride = { _, _ in errSecItemNotFound }
        Keychain.secItemDeleteOverride = { _ in errSecItemNotFound }
        Keychain.secItemCopyMatchingOverride = { query, result in
            let dict = query as NSDictionary
            let isDP = (dict[kSecUseDataProtectionKeychain as String] as? Bool) == true
            capture.lock.lock()
            let data = isDP ? capture.dataProtectionStored : nil
            capture.lock.unlock()
            guard let data else { return errSecItemNotFound }
            if let result {
                result.pointee = data as CFData
            }
            return errSecSuccess
        }
        Keychain.secItemAddOverride = { attrs in
            let dict = attrs as NSDictionary
            let isDP = (dict[kSecUseDataProtectionKeychain as String] as? Bool) == true
            let sync = dict[kSecAttrSynchronizable as String] as? Bool
            if isDP {
                capture.lock.lock()
                capture.addedProtected = true
                capture.synchronizableFalse = (sync == false)
                capture.dataProtectionStored = dict[kSecValueData as String] as? Data
                capture.lock.unlock()
                return errSecSuccess
            }
            return errSecParam
        }

        XCTAssertTrue(Keychain.savePinnedHostKey(key, for: host))
        capture.lock.lock()
        let addedProtected = capture.addedProtected
        let syncFalse = capture.synchronizableFalse
        capture.lock.unlock()
        XCTAssertTrue(addedProtected, "New host key pin on macOS must target the data-protection keychain first")
        XCTAssertTrue(syncFalse, "Pinned host key must stay non-synchronizable (local device only)")
    }
    #endif

    @MainActor
    func testRemoveKnownHostDeletesRouterCacheAndInterfacePasswords() {
        let hostA = "remove-host-a-\(UUID().uuidString).invalid"
        let hostB = "remove-host-b-\(UUID().uuidString).invalid"
        let service = RouterService()
        defer {
            RouterCache.remove(host: hostA)
            RouterCache.remove(host: hostB)
            Keychain.deleteAllInterfacePasswords(for: hostA)
            Keychain.deleteAllInterfacePasswords(for: hostB)
            SSHSessionPool.forgetHostKey(host: hostA)
            SSHSessionPool.forgetHostKey(host: hostB)
        }

        var cacheA = RouterCache(helper: RouterHelperScript.version)
        cacheA.store("status", "active=direct\n")
        cacheA.save(host: hostA)
        var cacheB = RouterCache(helper: RouterHelperScript.version)
        cacheB.store("status", "active=awg0\n")
        cacheB.save(host: hostB)

        XCTAssertNotNil(RouterCache.load(host: hostA)["status"])
        XCTAssertTrue(Keychain.saveInterfacePassword("SecretWanA", host: hostA, interface: "wan"))
        XCTAssertTrue(Keychain.saveInterfacePassword("SecretWanB", host: hostB, interface: "wan"))

        service.selectRouter(hostA)
        service.removeKnownHost(hostA)

        XCTAssertNil(RouterCache.load(host: hostA)["status"], "Deleting router must remove its RouterCache file")
        XCTAssertNil(Keychain.interfacePassword(host: hostA, interface: "wan"), "Deleting router must remove its interface passwords")
        XCTAssertEqual(RouterCache.load(host: hostB)["status"], "active=awg0\n", "Other router's cache must stay intact")
        XCTAssertEqual(Keychain.interfacePassword(host: hostB, interface: "wan"), "SecretWanB", "Other router's interface password must stay intact")
    }

    @MainActor
    func testForgetHostKeyWorkflow() async {
        let suiteName = "test-forget-workflow-\(UUID().uuidString)"
        guard let customDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        let service = RouterService(defaults: customDefaults)
        let host = "forget-workflow-\(UUID().uuidString).invalid"
        defer {
            service.forgetHostKey(for: host)
        }

        service.selectRouter(host)
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIForgetWorkflowKey12345"
        Keychain.savePinnedHostKey(key, for: host)
        Keychain.setHostKeyApproved(true, for: host)
        Keychain.save("savedAdminPass", for: host)
        service.recordPresentedHostKey(key, for: host)

        XCTAssertEqual(service.hostStatus(for: host), .verified)
        XCTAssertNotNil(service.pinnedHostKey(for: host))
        XCTAssertNotNil(Keychain.password(for: host))

        // Calling service.forgetHostKey(for: host) removes pin and password from Keychain
        service.forgetHostKey(for: host)

        XCTAssertNil(Keychain.pinnedHostKey(for: host))
        XCTAssertNil(Keychain.password(for: host))
        XCTAssertNil(service.pinnedHostKey(for: host))
        XCTAssertNil(service.presentedHostKey(for: host))
        XCTAssertNil(service.password)
        XCTAssertTrue(service.needsPassword)

        // Status transitions to .awaitingResponse
        XCTAssertEqual(service.hostStatus(for: host), .awaitingResponse)

        // On probe presenting a key, status transitions to .needsRegistration (since no pin exists)
        service.commandRunner = { targetHost, cmd, _ in
            if cmd == "exit 0" {
                service.recordPresentedHostKey(key, for: targetHost)
                return SSHResult(code: 0, out: "", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.probeHostKey(for: host, force: false)

        XCTAssertEqual(service.hostStatus(for: host), .needsRegistration)
        XCTAssertNil(service.pinnedHostKey(for: host))
        XCTAssertEqual(service.presentedHostKey(for: host), key)
    }

    @MainActor
    func testDeletingTheCurrentRouterSelectsAnotherOrClearsTheAddress() {
        let suiteName = "test-delete-current-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let service = RouterService(defaults: defaults)
        service.selectRouter("192.168.1.1")
        service.selectRouter("192.168.1.2")
        service.removeKnownHost("192.168.1.2")
        XCTAssertEqual(service.host, "192.168.1.1")
        XCTAssertEqual(service.knownHosts, ["192.168.1.1"])
        service.removeKnownHost("192.168.1.1")
        XCTAssertEqual(service.host, "")
        XCTAssertTrue(service.knownHosts.isEmpty)
    }

    @MainActor
    func testRouterSelectionAndHistoryInclusion() async {
        let suiteName = "test-router-selection-\(UUID().uuidString)"
        guard let customDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        let service = RouterService(defaults: customDefaults)
        let targetHost = "192.168.1.250"

        // service.selectRouter("192.168.1.250") updates service.host = "192.168.1.250" and appends to service.knownHosts
        service.selectRouter(targetHost)
        XCTAssertEqual(service.host, targetHost)
        XCTAssertTrue(service.knownHosts.contains(targetHost))
        XCTAssertEqual(service.knownHosts.first, targetHost)

        // Discovery scan candidates include 192.168.1.250
        let candidates = RouterDiscovery.scanCandidates(extra: [service.host] + service.knownHosts)
        XCTAssertTrue(candidates.contains(targetHost))
    }

    @MainActor
    func testFriendlyErrorMessageForLocalNetworkAccess() {
        let service = RouterService()
        let host = "192.168.1.200"
        service.host = host

        // service.localNetworkAccessGranted = true -> friendly error says
        // "Роутер \(host) недоступен. Проверьте, что роутер включён и Mac/iPhone подключён к его сети."
        service.localNetworkAccessGranted = true

        let timeoutMsg = service.friendly("Connection timed out")
        let noRouteMsg = service.friendly("No route to host")

        #if os(macOS)
        let expectedMsg = "Wi‑Fi Роутер \(host) недоступен. Проверьте, что Wi‑Fi роутер включён и Mac подключён к его сети."
        #else
        let expectedMsg = "Wi‑Fi Роутер \(host) недоступен. Проверьте, что Wi‑Fi роутер включён и iPhone подключён к его сети."
        #endif

        XCTAssertEqual(timeoutMsg, expectedMsg)
        XCTAssertEqual(noRouteMsg, expectedMsg)

        // Tests verify no unwanted Settings redirection when access is already granted
        XCTAssertFalse(timeoutMsg.contains("Настройки"))
        XCTAssertFalse(timeoutMsg.contains("Конфиденциальность"))
        XCTAssertFalse(noRouteMsg.contains("Настройки"))
        XCTAssertFalse(noRouteMsg.contains("Конфиденциальность"))

        #if os(iOS)
        // When local network access is not granted on iOS, it should guide to Settings
        service.localNetworkAccessGranted = false
        let ungrantedMsg = service.friendly("Connection timed out")
        XCTAssertTrue(ungrantedMsg.contains("Настройки"))
        XCTAssertTrue(ungrantedMsg.contains("Локальная сеть"))
        #endif
    }

    @MainActor
    func testForgetHostKeyClearsTargetHostPasswordWhilePreservingOtherHosts() async {
        let hostA = "router-a-\(UUID().uuidString).invalid"
        let hostB = "router-b-\(UUID().uuidString).invalid"
        defer {
            Keychain.delete(for: hostA)
            Keychain.delete(for: hostB)
            SSHSessionPool.forgetHostKey(host: hostA)
            SSHSessionPool.forgetHostKey(host: hostB)
        }

        let keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKeyA1111111111111111111111"
        let keyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKeyB2222222222222222222222"

        Keychain.savePinnedHostKey(keyA, for: hostA)
        Keychain.setHostKeyApproved(true, for: hostA)
        Keychain.savePassword("password-router-A", for: hostA)

        Keychain.savePinnedHostKey(keyB, for: hostB)
        Keychain.setHostKeyApproved(true, for: hostB)
        Keychain.savePassword("password-router-B", for: hostB)

        let service = RouterService()
        service.host = hostA
        service.password = "password-router-A"

        XCTAssertEqual(Keychain.password(for: hostA), "password-router-A")
        XCTAssertEqual(Keychain.password(for: hostB), "password-router-B")
        XCTAssertEqual(service.password, "password-router-A")

        service.forgetHostKey(for: hostA)

        XCTAssertNil(Keychain.password(for: hostA), "Keychain password for hostA must be deleted")
        XCTAssertNil(service.password, "service.password must be nil after forgetting hostA")
        XCTAssertEqual(Keychain.password(for: hostB), "password-router-B", "Keychain password for hostB must remain unchanged")
    }

    @MainActor
    func testDisconnectPersistsAcrossColdLaunchAndPreventsAutoConnectUntilManualConnect() async {
        let suiteName = "test-cold-launch-\(UUID().uuidString)"
        guard let customDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        let host = "router-\(UUID().uuidString).invalid"
        defer {
            Keychain.delete(for: host)
            SSHSessionPool.forgetHostKey(host: host)
        }

        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIColdLaunchKeyMaterial12345"
        Keychain.savePinnedHostKey(key, for: host)
        Keychain.setHostKeyApproved(true, for: host)
        Keychain.savePassword("router-secret-password", for: host)
        _ = SSHSessionPool.recordPresentedHostKey(key, host: host)

        var commandCalls = 0
        let runner: (String, String, Data?) async throws -> SSHResult = { _, command, _ in
            commandCalls += 1
            if command.contains("installed") {
                return SSHResult(code: 0, out: "installed", err: "")
            }
            return SSHResult(code: 0, out: "hostname=test-box\n", err: "")
        }

        // 1. Given a service connected to a router with a saved password
        let service = RouterService(defaults: customDefaults)
        service.host = host
        service.rememberPassword = true
        service.commandRunner = runner

        await service.connect(with: "router-secret-password")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertFalse(service.explicitlyDisconnected)
        let commandsAfterConnect = commandCalls
        XCTAssertGreaterThan(commandsAfterConnect, 0)

        // 2. User calls service.disconnect(). Verify explicitlyDisconnected == true and connection == .disconnected
        service.disconnect()
        XCTAssertTrue(service.explicitlyDisconnected)
        XCTAssertEqual(service.connection, .disconnected)
        XCTAssertNil(service.password)

        // 3. Simulate cold launch on a new RouterService instance using the same defaults/keychain
        let coldService = RouterService(defaults: customDefaults)
        coldService.host = host
        coldService.rememberPassword = true
        coldService.commandRunner = runner

        let commandsBeforeStart = commandCalls
        await coldService.start()

        // 4. Assert that connection remains .disconnected, no connection is established, and session is not restored
        XCTAssertEqual(coldService.connection, .disconnected)
        XCTAssertEqual(commandCalls, commandsBeforeStart, "Cold launch start() must not auto-connect when explicitlyDisconnected is true")
        XCTAssertNil(coldService.status, "Session status must not be restored from cache on cold start when disconnected")

        // 5. Manually call service.connect(). Assert connection succeeds and explicitlyDisconnected becomes false
        await coldService.connect()
        XCTAssertEqual(coldService.connection, .connected)
        XCTAssertFalse(coldService.explicitlyDisconnected)
        XCTAssertGreaterThan(commandCalls, commandsBeforeStart, "Manual connect() must establish connection")
    }

    @MainActor
    func testZeroTouchRouterHostKeyFingerprintIdentityAndExplicitDisconnect() async {
        let testHost = "192.168.99.1"
        let customDefaults = UserDefaults(suiteName: "test.router.identity.\(UUID().uuidString)")!
        defer {
            customDefaults.removePersistentDomain(forName: customDefaults.description)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
        }

        let samplePubKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExamplePublicKeyFingerprintTest0000000000 root@openwrt"
        let expectedFingerprint = SSHSessionPool.dropbearFingerprint(openSSHPublicKey: samplePubKey)
        XCTAssertNotNil(expectedFingerprint)
        XCTAssertTrue(expectedFingerprint!.hasPrefix("SHA256:"))

        // 1. Record and pin presented key
        SSHSessionPool.recordPresentedHostKey(samplePubKey, host: testHost)
        XCTAssertEqual(SSHSessionPool.presentedHostKeyFingerprint(host: testHost), expectedFingerprint)

        let pinSuccess = SSHSessionPool.pinPresented(host: testHost)
        XCTAssertTrue(pinSuccess)
        XCTAssertEqual(SSHSessionPool.pinnedHostKeyFingerprint(host: testHost), expectedFingerprint)
        XCTAssertEqual(SSHSessionPool.hostKeyFingerprint(host: testHost), expectedFingerprint)
        XCTAssertEqual(SSHSessionPool.lastKnownHost(forFingerprint: expectedFingerprint!), testHost)

        // 2. Test RouterService identity and fingerprint tracking
        let service = RouterService(defaults: customDefaults)
        service.selectRouter(testHost)
        XCTAssertEqual(service.host, testHost)
        XCTAssertEqual(service.currentHostKeyFingerprint, expectedFingerprint)
        XCTAssertEqual(service.hostKeyFingerprint(for: testHost), expectedFingerprint)
        XCTAssertFalse(service.explicitlyDisconnected)

        // 3. User disconnects
        service.disconnect()
        XCTAssertTrue(service.explicitlyDisconnected)
        XCTAssertFalse(service.canAutoConnect, "canAutoConnect must be false when explicitlyDisconnected")

        // 4. Discovery scan or cold start must not auto-connect
        XCTAssertFalse(service.canAutoConnect)

        // 5. Selecting a router before signing in keeps explicitlyDisconnected true so relaunch still requires login
        service.selectRouter(testHost)
        XCTAssertTrue(service.explicitlyDisconnected)
        XCTAssertFalse(service.canAutoConnect)
    }

    @MainActor
    func testForceQuitDuringLoginAfterDisconnectDoesNotAutoConnectOnRelaunch() async {
        let testHost = "192.168.10.251"
        let suiteName = "test.login.forcequit.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(testHost)")
        }

        let sampleKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIForceQuitLoginRegressionKey00000001 root@openwrt"
        SSHSessionPool.recordPresentedHostKey(sampleKey, host: testHost)
        XCTAssertTrue(SSHSessionPool.pinPresented(host: testHost))
        XCTAssertTrue(Keychain.savePassword("saved-secret", for: testHost))

        var commandCalls = 0
        let runner: (String, String, Data?) async throws -> SSHResult = { _, cmd, _ in
            commandCalls += 1
            if cmd.contains("pilot.sh") || cmd.contains("mkdir -p /etc/vpnsplit") {
                return SSHResult(code: 0, out: "installed\n", err: "")
            }
            return SSHResult(code: 0, out: "hostname=router\n", err: "")
        }

        // 1. User was connected, then explicitly disconnected.
        let service1 = RouterService(defaults: customDefaults)
        service1.host = testHost
        service1.rememberPassword = true
        service1.commandRunner = runner
        await service1.connect(with: "saved-secret")
        XCTAssertEqual(service1.connection, .connected)
        service1.disconnect()
        XCTAssertTrue(service1.explicitlyDisconnected)

        // 2. User opens router from list and passes SSH key probe, but does NOT tap "Войти".
        service1.probeHostKeyRunner = { _ in sampleKey }
        service1.selectRouter(testHost)
        await service1.probeHostKey(for: testHost, force: true)
        XCTAssertEqual(service1.hostStatus(for: testHost), .verified)
        XCTAssertTrue(service1.explicitlyDisconnected)
        XCTAssertFalse(service1.canAutoConnect)

        // 3. User force-quits and relaunches: must NOT auto-connect into workspace without password/login.
        let callsBeforeRelaunch = commandCalls
        let relaunched = RouterService(defaults: customDefaults)
        relaunched.rememberPassword = true
        relaunched.commandRunner = runner
        XCTAssertEqual(relaunched.host, testHost)
        XCTAssertTrue(relaunched.explicitlyDisconnected)
        XCTAssertFalse(relaunched.canAutoConnect)
        await relaunched.start()
        XCTAssertEqual(relaunched.connection, .disconnected)
        XCTAssertEqual(commandCalls, callsBeforeRelaunch)
    }

    @MainActor
    func testAutoReconnectionPersistsAcrossProcessTerminationWhenNotExplicitlyDisconnected() async {
        let testHost = "192.168.10.1"
        let customDefaults = UserDefaults(suiteName: "test.auto.reconnect.\(UUID().uuidString)")!
        defer {
            customDefaults.removePersistentDomain(forName: customDefaults.description)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(testHost)")
        }

        let sampleKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAutoReconnectSampleHostKey000000000 root@openwrt"
        SSHSessionPool.recordPresentedHostKey(sampleKey, host: testHost)
        let pinned = SSHSessionPool.pinPresented(host: testHost)
        XCTAssertTrue(pinned)
        XCTAssertTrue(SSHSessionPool.isHostKeyApproved(host: testHost))

        var commandCalls = 0
        let runner: (String, String, Data?) async throws -> SSHResult = { h, cmd, stdin in
            commandCalls += 1
            if cmd.contains("pilot.sh") || cmd.contains("mkdir -p /etc/vpnsplit") {
                return SSHResult(code: 0, out: "installed\n", err: "")
            }
            return SSHResult(code: 0, out: "ok=1\n", err: "")
        }

        // 1. Given an active session connected with saved password
        let service1 = RouterService(defaults: customDefaults)
        service1.host = testHost
        service1.rememberPassword = true
        service1.commandRunner = runner

        await service1.connect(with: "correct-password-123")
        XCTAssertEqual(service1.connection, .connected)
        XCTAssertFalse(service1.explicitlyDisconnected)
        XCTAssertFalse(customDefaults.bool(forKey: "explicitlyDisconnected.\(testHost)"))
        let callsAfterConnect = commandCalls
        XCTAssertGreaterThan(callsAfterConnect, 0)

        // 2. Simulate process termination without calling disconnect()
        // Instantiate a new RouterService on the same UserDefaults/Keychain
        let service2 = RouterService(defaults: customDefaults)
        service2.host = testHost
        service2.rememberPassword = true
        service2.commandRunner = runner

        XCTAssertFalse(service2.explicitlyDisconnected, "Auto-reconnection intent must persist when user did not tap Disconnect")
        XCTAssertTrue(service2.canAutoConnect, "canAutoConnect must be true on relaunch when credentials and approved host key exist")

        // 3. Trigger auto-connect on launch (start)
        await service2.start()

        // 4. Assert seamless auto-reconnect to .connected state
        XCTAssertEqual(service2.connection, .connected)
        XCTAssertFalse(service2.explicitlyDisconnected)
        XCTAssertGreaterThan(commandCalls, callsAfterConnect, "Auto-connect must execute SSH connectSession")
    }

    @MainActor
    func testExplicitDisconnectSuppressesAutoConnectImmediately() async {
        let testHost = "192.168.10.2"
        let customDefaults = UserDefaults(suiteName: "test.explicit.disconnect.\(UUID().uuidString)")!
        defer {
            customDefaults.removePersistentDomain(forName: customDefaults.description)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(testHost)")
        }

        let sampleKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExplicitDisconnectSampleHostKey0000 root@openwrt"
        SSHSessionPool.recordPresentedHostKey(sampleKey, host: testHost)
        _ = SSHSessionPool.pinPresented(host: testHost)

        var commandCalls = 0
        let runner: (String, String, Data?) async throws -> SSHResult = { _, cmd, _ in
            commandCalls += 1
            return SSHResult(code: 0, out: "installed\n", err: "")
        }

        let service = RouterService(defaults: customDefaults)
        service.host = testHost
        service.rememberPassword = true
        service.commandRunner = runner

        await service.connect(with: "pass123")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertFalse(service.explicitlyDisconnected)

        // 1. User explicitly disconnects
        service.disconnect()
        XCTAssertTrue(service.explicitlyDisconnected)
        XCTAssertFalse(service.canAutoConnect, "canAutoConnect must be false immediately after disconnect()")
        XCTAssertTrue(customDefaults.bool(forKey: "explicitlyDisconnected.\(testHost)"))

        // 2. Cold relaunch must not auto-connect
        let coldService = RouterService(defaults: customDefaults)
        coldService.host = testHost
        coldService.rememberPassword = true
        coldService.commandRunner = runner

        XCTAssertTrue(coldService.explicitlyDisconnected)
        XCTAssertFalse(coldService.canAutoConnect)

        let callsBeforeStart = commandCalls
        await coldService.start()
        XCTAssertEqual(coldService.connection, .disconnected)
        XCTAssertEqual(commandCalls, callsBeforeStart, "start() must not attempt auto-connect when explicitlyDisconnected is true")
    }

    @MainActor
    func testForegroundDidBecomeActiveReconnectsWhenCanAutoConnect() async {
        let testHost = "192.168.10.3"
        let customDefaults = UserDefaults(suiteName: "test.active.reconnect.\(UUID().uuidString)")!
        defer {
            customDefaults.removePersistentDomain(forName: customDefaults.description)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(testHost)")
        }

        let sampleKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIActiveReconnectSampleHostKey000000 root@openwrt"
        SSHSessionPool.recordPresentedHostKey(sampleKey, host: testHost)
        _ = SSHSessionPool.pinPresented(host: testHost)

        var commandCalls = 0
        let runner: (String, String, Data?) async throws -> SSHResult = { _, cmd, _ in
            commandCalls += 1
            return SSHResult(code: 0, out: "installed\n", err: "")
        }

        let service = RouterService(defaults: customDefaults)
        service.host = testHost
        service.rememberPassword = true
        service.commandRunner = runner

        await service.connect(with: "pass456")
        XCTAssertEqual(service.connection, .connected)

        // Simulate connection dropped (e.g. suspended in background) while canAutoConnect is true
        service.connection = .disconnected
        XCTAssertTrue(service.canAutoConnect)
        XCTAssertFalse(service.explicitlyDisconnected)

        let callsBeforeActive = commandCalls
        await service.didBecomeActive()

        // didBecomeActive should automatically re-establish connection
        XCTAssertEqual(service.connection, .connected)
        XCTAssertGreaterThan(commandCalls, callsBeforeActive)

        // But when explicitly disconnected, didBecomeActive must NOT reconnect
        service.disconnect()
        XCTAssertTrue(service.explicitlyDisconnected)
        XCTAssertFalse(service.canAutoConnect)

        let callsAfterDisconnect = commandCalls
        await service.didBecomeActive()
        XCTAssertEqual(service.connection, .disconnected)
        XCTAssertEqual(commandCalls, callsAfterDisconnect)
    }

    @MainActor
    func testMergeHealthUpdatesRuReachable() async {
        let service = RouterService()
        var initial = RouterStatus()
        initial.ruReachable = true
        service.status = initial
        XCTAssertEqual(service.status?.ruReachable, true)

        // 1. Simulate health text where probe_ru=0 and verify mergeHealth updates status.ruReachable to false
        let healthDown = "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=10\nprobe_ru=0\n"
        service.mergeHealth(healthDown)
        XCTAssertEqual(service.status?.ruReachable, false)

        // 2. Simulate health text where probe_ru=1 with fresh probe and verify mergeHealth updates status.ruReachable to true
        let healthUp = "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=10\nprobe_ru=1\n"
        service.mergeHealth(healthUp)
        XCTAssertEqual(service.status?.ruReachable, true)

        // 3. Verify that when probe_age=300 (stale), ruReachable becomes false
        let healthStale = "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=300\nprobe_ru=1\n"
        service.mergeHealth(healthStale)
        XCTAssertEqual(service.status?.ruReachable, false)

        // Additional guard: missing probe_age must be treated as stale
        let healthNoAge = "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_ru=1\n"
        service.mergeHealth(healthNoAge)
        XCTAssertEqual(service.status?.ruReachable, false)

        // Additional guard: direct ping ru_probe=1 is fresh without probe_age
        let healthRuProbe = "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nru_probe=1\n"
        service.mergeHealth(healthRuProbe)
        XCTAssertEqual(service.status?.ruReachable, true)
    }

    @MainActor
    func testSampleStatsIncludesDynamicVPNsInSpeedTotals() async {
        let suiteName = "RouterPilotTests-dynstats-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var sampleStep = 0
        let service = RouterService(defaults: customDefaults)
        service.status = RouterStatus.parse(
            "hostname=openwrt\nstate=wg0\ndefault_dev=wg0\nvpns=awg0 awg1 wg0\nwg0_present=1\nwg0_hs_age=10\nprobe_age=5\nprobe_wg0_ok=1\n"
        )
        service.commandRunner = { _, command, _ in
            if command.contains("stats") {
                sampleStep += 1
                if sampleStep == 1 {
                    return SSHResult(
                        code: 0,
                        out: "ts=1000\nload=0.10 0.10 0.10\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=256000\nmem_avail_kb=128000\nwan_dev=wan\nif_wan_rx=0\nif_wan_tx=0\nif_wg0_rx=0\nif_wg0_tx=0\nstate=wg0\n",
                        err: ""
                    )
                } else {
                    // 1 second later: wan rx +10_000_000 bytes (80 Mbit/s), wg0 rx +7_500_000 bytes (60 Mbit/s) -> direct 20 Mbit/s
                    return SSHResult(
                        code: 0,
                        out: "ts=1001\nload=0.10 0.10 0.10\ncpu_busy=120\ncpu_idle=980\nmem_total_kb=256000\nmem_avail_kb=128000\nwan_dev=wan\nif_wan_rx=10000000\nif_wan_tx=5000000\nif_wg0_rx=7500000\nif_wg0_tx=3750000\nstate=wg0\n",
                        err: ""
                    )
                }
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        await service.sampleStats()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 1)
        let rate = service.rates[0]
        XCTAssertEqual(rate.vpnDown, 60.0, accuracy: 0.01)
        XCTAssertEqual(rate.vpnUp, 30.0, accuracy: 0.01)
        XCTAssertEqual(rate.directDown, 20.0, accuracy: 0.01)
        XCTAssertEqual(rate.directUp, 10.0, accuracy: 0.01)
    }

    @MainActor
    func testSpeedChartSegmentIncrementsOnUnknownSpeedPoint() async {
        let suiteName = "RouterPilotTests-speedhole-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var sampleStep = 0
        let service = RouterService(defaults: customDefaults)
        service.status = RouterStatus.parse("hostname=openwrt\nstate=wan\ndefault_dev=wan\n")
        service.commandRunner = { _, command, _ in
            if command.contains("stats") {
                sampleStep += 1
                switch sampleStep {
                case 1:
                    return SSHResult(
                        code: 0,
                        out: "ts=1000\nload=0.10 0.10 0.10\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=256000\nmem_avail_kb=128000\nwan_dev=wan\nif_wan_rx=0\nif_wan_tx=0\nstate=wan\n",
                        err: ""
                    )
                case 2:
                    return SSHResult(
                        code: 0,
                        out: "ts=1001\nload=0.10 0.10 0.10\ncpu_busy=120\ncpu_idle=980\nmem_total_kb=256000\nmem_avail_kb=128000\nwan_dev=wan\nif_wan_rx=1000000\nif_wan_tx=500000\nstate=wan\n",
                        err: ""
                    )
                case 3:
                    return SSHResult(
                        code: 0,
                        out: "ts=1002\nload=0.10 0.10 0.10\ncpu_busy=140\ncpu_idle=1060\nmem_total_kb=256000\nmem_avail_kb=128000\nwan_dev=unknown_wan\nif_wan_rx=2000000\nif_wan_tx=1000000\nstate=wan\n",
                        err: ""
                    )
                default:
                    return SSHResult(
                        code: 0,
                        out: "ts=1003\nload=0.10 0.10 0.10\ncpu_busy=160\ncpu_idle=1140\nmem_total_kb=256000\nmem_avail_kb=128000\nwan_dev=wan\nif_wan_rx=3000000\nif_wan_tx=1500000\nstate=wan\n",
                        err: ""
                    )
                }
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 3)
        XCTAssertEqual(service.rates[0].speedKnown, true)
        XCTAssertEqual(service.rates[1].speedKnown, false)
        XCTAssertEqual(service.rates[2].speedKnown, true)
        XCTAssertNotEqual(service.rates[0].segment, service.rates[2].segment)
    }

    @MainActor
    func testClientsJSONDoesNotApplyAfterHostChange() async {
        let held = HeldReply()
        let service = RouterService()
        service.host = "audit-original.invalid"
        let body = "{\"clients\":[{\"mac\":\"00:11:22:33:44:55\",\"ip\":\"10.0.0.5\",\"is_random_mac\":false,\"hostname\":\"\",\"mdns_model\":\"\",\"dhcp_vendor_class\":\"android-dhcp-14\",\"dhcp_options_fingerprint\":\"1,3,6\",\"upnp_model\":\"Speaker\",\"upnp_icon_url\":\"http://10.0.0.5/a.png\",\"oui_vendor\":\"\",\"rssi\":null}]}"
        service.commandRunner = { _, command, _ in
            if command.hasSuffix(" device-info") { return await held.wait() }
            if command.hasSuffix(" clients-json") { return SSHResult(code: 0, out: body, err: "") }
            return SSHResult(code: 0, out: "", err: "")
        }
        let pending = Task { await service.loadSplit() }
        while !(await held.started) { await Task.yield() }
        service.host = "audit-replacement.invalid"
        await held.finish(SSHResult(code: 0, out: "vendor_hook=0\n", err: ""))
        await pending.value
        XCTAssertTrue(service.deviceInfo.isEmpty)
    }

    @MainActor
    func testInterfacePasswordKeychainStorage() {
        let host1 = "192.168.1.1"
        let host2 = "192.168.2.1"
        let iface1 = "wan"
        let iface2 = "wan6"

        // Clean initial state
        XCTAssertNil(Keychain.interfacePassword(host: host1, interface: iface1))

        // Save password
        XCTAssertTrue(Keychain.saveInterfacePassword("secret_wan_1", host: host1, interface: iface1))
        XCTAssertEqual(Keychain.interfacePassword(host: host1, interface: iface1), "secret_wan_1")

        // Isolation across interfaces and hosts
        XCTAssertNil(Keychain.interfacePassword(host: host1, interface: iface2))
        XCTAssertNil(Keychain.interfacePassword(host: host2, interface: iface1))

        // Save password on different interface and host
        XCTAssertTrue(Keychain.saveInterfacePassword("secret_wan_2", host: host2, interface: iface1))
        XCTAssertTrue(Keychain.saveInterfacePassword("secret_wan6_1", host: host1, interface: iface2))
        XCTAssertEqual(Keychain.interfacePassword(host: host2, interface: iface1), "secret_wan_2")
        XCTAssertEqual(Keychain.interfacePassword(host: host1, interface: iface2), "secret_wan6_1")

        // Overwrite password
        XCTAssertTrue(Keychain.saveInterfacePassword("new_secret_wan_1", host: host1, interface: iface1))
        XCTAssertEqual(Keychain.interfacePassword(host: host1, interface: iface1), "new_secret_wan_1")

        // Remove password
        Keychain.removeInterfacePassword(host: host1, interface: iface1)
        XCTAssertNil(Keychain.interfacePassword(host: host1, interface: iface1))
        // Others remain intact
        XCTAssertEqual(Keychain.interfacePassword(host: host2, interface: iface1), "secret_wan_2")
        XCTAssertEqual(Keychain.interfacePassword(host: host1, interface: iface2), "secret_wan6_1")

        // RouterService wrappers
        let service = RouterService()
        service.host = host1
        XCTAssertNil(service.interfacePassword(interface: iface1))
        XCTAssertTrue(service.saveInterfacePassword("service_pw", interface: iface1))
        XCTAssertEqual(service.interfacePassword(interface: iface1), "service_pw")
        XCTAssertEqual(service.interfacePassword(iface1), "service_pw")
        service.removeInterfacePassword(interface: iface1)
        XCTAssertNil(service.interfacePassword(interface: iface1))
        XCTAssertNil(service.interfacePassword(iface1))
    }

    @MainActor
    func testInterfaceMutationsAndRefresh() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        service.status = RouterStatus.parse("mode=auto\nstate=wan\n")

        let ifaceListJSON = """
        [
          {
            "name": "wan",
            "device": "eth0",
            "isUp": true,
            "proto": "pppoe",
            "ipAddress": "198.51.100.2",
            "protection": { "canDelete": false, "canDown": true, "isDefaultGateway": true }
          },
          {
            "name": "lan",
            "device": "br-lan",
            "isUp": true,
            "proto": "static",
            "ipAddress": "192.168.1.1",
            "protection": { "canDelete": false, "canDown": false, "isActiveSession": true }
          }
        ]
        """

        var executedCommands: [(command: String, stdin: String)] = []
        service.commandRunner = { host, command, stdin in
            let input = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            executedCommands.append((command, input))

            if command.contains("iface-list") {
                return SSHResult(code: 0, out: ifaceListJSON, err: "")
            }
            if command.contains("status") {
                return SSHResult(code: 0, out: "mode=auto\nstate=wan\nwan_dev=eth0\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        // Test loadInterfaces directly
        await service.loadInterfaces()
        XCTAssertEqual(service.status?.interfaces.count, 2)
        XCTAssertEqual(service.status?.interfaces.first?.name, "wan")
        XCTAssertEqual(service.status?.interfaces.first?.proto, "pppoe")
        XCTAssertEqual(service.status?.interfaces.first?.ipAddress, "198.51.100.2")

        // Test refresh() calls loadInterfaces()
        service.status?.interfaces = []
        await service.refresh()
        XCTAssertEqual(service.status?.interfaces.count, 2)

        // Test refresh() with failing iface-list preserves previously known interfaces as stale (Issue #6)
        service.commandRunner = { host, command, stdin in
            if command.contains("iface-list") {
                return SSHResult(code: 1, out: "", err: "command failed")
            }
            if command.contains("status") {
                return SSHResult(code: 0, out: "mode=auto\nstate=wan\nwan_dev=eth0\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.refresh()
        XCTAssertEqual(service.status?.interfaces.count, 2, "Transient iface-list failure must not truncate known interfaces")
        let staleLAN = service.status?.interfaces.first(where: { $0.name == "lan" })
        XCTAssertNotNil(staleLAN)
        XCTAssertTrue(staleLAN?.isStale == true, "lan must be preserved as stale")

        // Restore runner
        service.commandRunner = { host, command, stdin in
            let input = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            executedCommands.append((command, input))

            if command.contains("iface-list") {
                return SSHResult(code: 0, out: ifaceListJSON, err: "")
            }
            if command.contains("status") {
                return SSHResult(code: 0, out: "mode=auto\nstate=wan\nwan_dev=eth0\n", err: "")
            }
            if command.contains("iface-live") || (command.contains("iface-state") && !command.contains("iface-set")) {
                return SSHResult(code: 0, out: "name=wan\tts=1\tproto=pppoe\tenabled=1\tipaddr=\tnetmask=\tgateway=\tbroadcast=\tdns=\tzone=\tmtu=\tmetric=\tmacaddr=\tmssfix=\treqprefix=\tip6addr=\tip6gw=\tip6prefix=\tusername=alice\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        // Test ifaceUp (runtime one-shot operation: direct execution, no Safe Apply rollback banner)
        executedCommands.removeAll()
        let upResult = await service.ifaceUp("wan")
        XCTAssertTrue(upResult)
        XCTAssertTrue(executedCommands.contains { $0.command.contains("iface-up wan") })
        XCTAssertFalse(executedCommands.contains { $0.command.contains("safe-arm") })
        XCTAssertNil(service.pendingConfirm, "One-shot ifup must not arm Safe Apply or show rollback banner")

        // Test ifaceDown (runtime one-shot operation: direct execution, no Safe Apply rollback banner)
        executedCommands.removeAll()
        let downResult = await service.ifaceDown("wan")
        XCTAssertTrue(downResult)
        XCTAssertTrue(executedCommands.contains { $0.command.contains("iface-down wan") })
        XCTAssertFalse(executedCommands.contains { $0.command.contains("safe-arm") })
        XCTAssertNil(service.pendingConfirm, "One-shot ifdown must not arm Safe Apply or show rollback banner")

        // Test ifaceSet with password
        executedCommands.removeAll()
        let setResult = await service.ifaceSet("wan", params: [
            "proto": "pppoe",
            "username": "alice",
            "password": "alice-pppoe-secret"
        ])
        XCTAssertTrue(setResult)
        XCTAssertTrue(executedCommands.contains { entry in
            entry.command.contains("iface-set wan") &&
            entry.stdin.contains("password=alice-pppoe-secret") &&
            entry.stdin.contains("proto=pppoe") &&
            entry.stdin.contains("username=alice")
        })
        XCTAssertTrue(executedCommands.contains { $0.command.contains("safe-arm") && $0.command.contains("network") && $0.command.contains("firewall") })
        // Password saved in Keychain
        XCTAssertEqual(service.interfacePassword(interface: "wan"), "alice-pppoe-secret")

        // Test ifaceDelete
        executedCommands.removeAll()
        let deleteResult = await service.ifaceDelete("wan")
        XCTAssertTrue(deleteResult)
        XCTAssertTrue(executedCommands.contains { $0.command.contains("iface-delete wan") })
        XCTAssertTrue(executedCommands.contains { $0.command.contains("safe-arm") && $0.command.contains("network") && $0.command.contains("firewall") })
        // Password removed from Keychain on delete
        XCTAssertNil(service.interfacePassword(interface: "wan"))
    }

    @MainActor
    func testIfaceUpAndDownDoNotArmSafeApply() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0

        var executedCommands: [(command: String, stdin: String)] = []
        service.commandRunner = { host, command, stdin in
            let input = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            executedCommands.append((command, input))
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=90\ntitle=Настройка интерфейса wan\n", err: "")
            }
            if command.contains("iface-live") || command.contains("iface-state") {
                return SSHResult(code: 0, out: "name=wan\tts=1\tproto=dhcp\tenabled=1\tipaddr=\tnetmask=\tgateway=\tbroadcast=\tdns=\tzone=wan\tmtu=\tmetric=\tmacaddr=\tmssfix=\treqprefix=\tip6addr=\tip6gw=\tip6prefix=\tusername=\n", err: "")
            }
            return SSHResult(code: 0, out: "[]", err: "")
        }

        // 1. ifaceUp executes directly without arming Safe Apply
        executedCommands.removeAll()
        let upOk = await service.ifaceUp("awg0")
        XCTAssertTrue(upOk)
        XCTAssertTrue(executedCommands.contains { $0.command.contains("iface-up awg0") })
        XCTAssertFalse(executedCommands.contains { $0.command.contains("safe-arm") })
        XCTAssertNil(service.pendingConfirm, "One-shot iface-up must not set pendingConfirm or trigger Safe Apply banner")

        // 2. ifaceDown executes directly without arming Safe Apply
        executedCommands.removeAll()
        let downOk = await service.ifaceDown("awg0")
        XCTAssertTrue(downOk)
        XCTAssertTrue(executedCommands.contains { $0.command.contains("iface-down awg0") })
        XCTAssertFalse(executedCommands.contains { $0.command.contains("safe-arm") })
        XCTAssertNil(service.pendingConfirm, "One-shot iface-down must not set pendingConfirm or trigger Safe Apply banner")

        // 3. Persistent config change (ifaceSet) continues to arm Safe Apply
        executedCommands.removeAll()
        let setOk = await service.ifaceSet("wan", params: ["proto": "dhcp"])
        XCTAssertTrue(setOk)
        XCTAssertTrue(executedCommands.contains { $0.command.contains("safe-arm") })
        XCTAssertTrue(executedCommands.contains { $0.command.contains("iface-set wan") })
        XCTAssertNotNil(service.pendingConfirm, "UCI config mutation must arm Safe Apply and set pendingConfirm")
    }

    @MainActor
    func testLegacyModeMigrationStatusAndSettings() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected

        // 1. Router health returns confirmed migrated_from
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("health") {
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\nforce=\nmigrated_from=awg0\nprobe_age=1\nprobe_mtime=1000\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.pollHealth()
        XCTAssertEqual(service.status?.migratedFrom, "awg0")
        XCTAssertEqual(service.status?.forcedMode, "")

        // 2. Unmigrated router returning force=awg0 without migrated_from does not fabricate migratedFrom
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("health") {
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\nforce=awg0\nprobe_age=1\nprobe_mtime=1000\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.pollHealth()
        XCTAssertEqual(service.status?.forcedMode, "awg0")
        XCTAssertNil(service.status?.migratedFrom)

        // 3. Router settings returns confirmed migrated_from
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("settings") {
                return SSHResult(code: 0, out: "mode=auto\nmigrated_from=awg1\n", err: "")
            }
            if cmd.contains("caps") {
                return SSHResult(code: 0, out: "caps_key=abc\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.loadSettings(force: true)
        XCTAssertEqual(service.settings?.migratedFrom, "awg1")
        XCTAssertEqual(service.status?.migratedFrom, "awg1")
    }

    @MainActor
    func testZapretCapabilityInService() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected

        // 1. Health with zapret_installed=1
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("health") {
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=direct\ndefault_dev=wan\nzapret_installed=1\nzapret=0\nprobe_age=1\nprobe_mtime=1000\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.pollHealth()
        XCTAssertEqual(service.status?.zapretInstalled, true)
        XCTAssertEqual(service.status?.zapretCapability, .installed)
        XCTAssertFalse(service.status?.zapretRunning ?? true)

        // 2. Subsequent health without zapret_installed (partial answer) does not clear or assume false
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("health") {
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=direct\ndefault_dev=wan\nzapret=1\nprobe_age=2\nprobe_mtime=1001\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.pollHealth()
        XCTAssertEqual(service.status?.zapretInstalled, true) // Preserved!
        XCTAssertEqual(service.status?.zapretCapability, .installed)
        XCTAssertTrue(service.status?.zapretRunning ?? false)

        // 3. Settings with zapret_installed=0
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("settings") {
                return SSHResult(code: 0, out: "mode=auto\nzapret_installed=0\n", err: "")
            }
            if cmd.contains("caps") {
                return SSHResult(code: 0, out: "caps_key=abc\nzapret_installed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.loadSettings(force: true)
        XCTAssertEqual(service.settings?.zapretInstalled, false)
        XCTAssertEqual(service.settings?.zapretCapability, .notInstalled)
        XCTAssertEqual(service.status?.zapretInstalled, false)
        XCTAssertEqual(service.status?.zapretCapability, .notInstalled)
    }

    @MainActor
    func testSafeApplyConfirmWithMatchingAndStaleId() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected

        var executedCommands: [String] = []
        service.commandRunner = { _, cmd, _ in
            executedCommands.append(cmd)
            return SSHResult(code: 0, out: "", err: "")
        }

        let validID = UUID()
        let staleID = UUID()
        service.pendingConfirm = PendingChange(id: validID, titles: ["Смена Wi-Fi"], deadline: Date().addingTimeInterval(60))

        // 1. Stale window action with mismatched ID must be rejected
        await service.confirmPending(id: staleID)
        XCTAssertFalse(executedCommands.contains { $0.contains("safe-confirm") }, "Stale window ID must not trigger safe-confirm")
        XCTAssertEqual(service.pendingConfirm?.id, validID, "Pending change must remain untouched when stale ID is supplied")

        // 2. Action with matching active pending ID must execute safe-confirm and clear pending change
        executedCommands.removeAll()
        await service.confirmPending(id: validID)
        XCTAssertTrue(executedCommands.contains { $0.contains("safe-confirm") }, "Matching window ID must execute safe-confirm")
        XCTAssertNil(service.pendingConfirm, "Pending change must be cleared after confirmed apply")
    }

    @MainActor
    func testSafeApplyConfirmDoesNotRunWithoutASession() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .disconnected
        var executed: [String] = []
        service.commandRunner = { _, cmd, _ in
            executed.append(cmd)
            return SSHResult(code: 0, out: "", err: "")
        }
        let id = UUID()
        service.pendingConfirm = PendingChange(id: id, titles: ["Смена Wi-Fi"], deadline: Date().addingTimeInterval(60))
        await service.confirmPending(id: id)
        XCTAssertFalse(executed.contains { $0.contains("safe-confirm") })
        XCTAssertEqual(service.pendingConfirm?.id, id)
    }

    func testCommandDialogIsASingleNativeState() {
        let pending = PendingChange(titles: ["Смена режима"], deadline: Date().addingTimeInterval(87))
        let confirm = CommandDialog.current(
            pending: pending,
            connected: true,
            isBusy: false,
            stage: .idle,
            lastSuccess: "Готово",
            lastError: nil,
            hasFailureReport: false
        )
        XCTAssertEqual(confirm?.kind, .confirm)
        XCTAssertEqual(confirm?.allowsConfirm, true)
        XCTAssertTrue(confirm?.message.contains("Смена режима") == true)
        XCTAssertTrue(confirm?.message.contains("Отменить") == true)
        XCTAssertTrue(confirm?.message.contains("Продолжить") == true)
        XCTAssertFalse(confirm?.message.contains("%") == true)
        XCTAssertFalse(confirm?.title.contains("Всё работает") == true)

        let offline = CommandDialog.current(
            pending: pending,
            connected: false,
            isBusy: false,
            stage: .idle,
            lastSuccess: nil,
            lastError: nil,
            hasFailureReport: false
        )
        XCTAssertEqual(offline?.kind, .routerWillRevert)
        XCTAssertEqual(offline?.allowsConfirm, false)
        XCTAssertTrue(offline?.message.contains("Подтвердить без связи нельзя") == true)

        let progress = CommandDialog.current(
            pending: nil,
            connected: true,
            isBusy: true,
            stage: .executing(description: "Применяю режим…"),
            lastSuccess: nil,
            lastError: nil,
            hasFailureReport: false
        )
        XCTAssertEqual(progress?.kind, .progress)
        XCTAssertEqual(progress?.message, "Применяю режим…")
        XCTAssertFalse(progress?.message.contains("%") == true)

        let hiddenPoll = CommandDialog.current(
            pending: nil,
            connected: true,
            isBusy: false,
            stage: .idle,
            lastSuccess: nil,
            lastError: nil,
            hasFailureReport: false
        )
        XCTAssertNil(hiddenPoll)

        let reported = CommandDialog.current(
            pending: nil,
            connected: true,
            isBusy: false,
            stage: .error(description: "сбой"),
            lastSuccess: nil,
            lastError: "сбой",
            hasFailureReport: true
        )
        XCTAssertNil(reported, "A diagnostic report alert already covers this error")
    }

    @MainActor
    func testSafeApplyRevertWithMatchingAndStaleId() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected

        var executedCommands: [String] = []
        service.commandRunner = { _, cmd, _ in
            executedCommands.append(cmd)
            return SSHResult(code: 0, out: "", err: "")
        }

        let validID = UUID()
        let staleID = UUID()
        service.pendingConfirm = PendingChange(id: validID, titles: ["Смена DHCP"], deadline: Date().addingTimeInterval(60))

        // 1. Stale window action with mismatched ID must be rejected
        await service.revertPending(id: staleID)
        XCTAssertFalse(executedCommands.contains { $0.contains("safe-rollback") }, "Stale window ID must not trigger safe-rollback")
        XCTAssertEqual(service.pendingConfirm?.id, validID, "Pending change must remain untouched when stale ID is supplied")

        // 2. Action with matching active pending ID must execute safe-rollback and clear pending change
        executedCommands.removeAll()
        await service.revertPending(id: validID)
        XCTAssertTrue(executedCommands.contains { $0.contains("safe-rollback") }, "Matching window ID must execute safe-rollback")
        XCTAssertNil(service.pendingConfirm, "Pending change must be cleared after rollback")
    }

    @MainActor
    func testCommandExecutionStatesAndDuplicateProtection() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected

        // 1. Initial state is idle
        XCTAssertEqual(service.commandStage, .idle)
        XCTAssertFalse(service.isBusy)

        // 2. setCommandStage updates busy state and description
        service.setCommandStage(.executing(description: "Обновляю маршруты…"))
        XCTAssertEqual(service.commandStage, .executing(description: "Обновляю маршруты…"))
        XCTAssertTrue(service.isBusy)
        XCTAssertEqual(service.busyText, "Обновляю маршруты…")

        // 3. Verification stage
        service.setCommandStage(.verifying(description: "Проверяю отклик…"))
        XCTAssertEqual(service.commandStage, .verifying(description: "Проверяю отклик…"))
        XCTAssertTrue(service.isBusy)
        XCTAssertEqual(service.busyText, "Проверяю отклик…")

        // 4. Duplicate command triggers while busy are rejected
        service.commandRunner = { _, cmd, _ in
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.setMode(.direct)
        XCTAssertEqual(service.lastError, "уже выполняется другая команда")
        XCTAssertEqual(service.commandStage, .error(description: "уже выполняется другая команда"))

        // 5. Success stage
        service.setCommandStage(.success(description: "Маршруты обновлены"))
        XCTAssertEqual(service.commandStage, .success(description: "Маршруты обновлены"))
        XCTAssertFalse(service.isBusy)
        XCTAssertEqual(service.lastSuccess, "Маршруты обновлены")

        // 6. Error stage
        service.setCommandStage(.error(description: "Сбой связи"))
        XCTAssertEqual(service.commandStage, .error(description: "Сбой связи"))
        XCTAssertFalse(service.isBusy)
        XCTAssertEqual(service.lastError, "Сбой связи")
    }

    func testPendingChangeParsePreservesExistingId() {
        let raw1 = "armed=1\nremaining=80\ntitle=Wi-Fi 5 GHz\n"
        let p1 = PendingChange.parse(raw1)
        XCTAssertNotNil(p1)
        guard let p1 else { return }
        XCTAssertEqual(p1.titles, ["Wi-Fi 5 GHz"])

        // Preserves ID when titles match
        let raw2 = "armed=1\nremaining=70\ntitle=Wi-Fi 5 GHz\n"
        let p2 = PendingChange.parse(raw2, existing: p1)
        XCTAssertNotNil(p2)
        XCTAssertEqual(p2?.id, p1.id, "Existing ID must be preserved across periodic syncs when titles match")

        // Generates new ID when titles change
        let raw3 = "armed=1\nremaining=90\ntitle=DHCP Pool\n"
        let p3 = PendingChange.parse(raw3, existing: p1)
        XCTAssertNotNil(p3)
        XCTAssertNotEqual(p3?.id, p1.id, "New change with different titles must get a new ID")
    }

    @MainActor
    func testSyncPendingStopsImmediatelyOnTaskCancellation() async {
        let service = RouterService()
        service.connection = .connected
        let initialPending = PendingChange(titles: ["DHCP"], deadline: Date().addingTimeInterval(60))
        service.pendingConfirm = initialPending

        var safeStatusCalls = 0
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("safe-status") {
                safeStatusCalls += 1
                // Fail so syncPending would normally sleep and retry.
                return SSHResult(code: 255, out: "", err: "Connection closed")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let task = Task { await service.syncPending(attempts: 5) }
        while safeStatusCalls == 0 {
            await Task.yield()
        }
        task.cancel()
        let synced = await task.value

        XCTAssertFalse(synced)
        XCTAssertEqual(safeStatusCalls, 1, "Cancelled syncPending must stop without retrying after Task cancellation")
        XCTAssertEqual(service.pendingConfirm?.id, initialPending.id)
    }

    @MainActor
    func testSyncPendingTreatsArmedWithZeroRemainingAsRollingBack() async {
        let service = RouterService()
        service.connection = .connected
        let existing = PendingChange(titles: ["DHCP"], deadline: Date().addingTimeInterval(5))
        service.pendingConfirm = existing

        var statusReloads = 0
        var safeStatusReply = "armed=1\nremaining=0\ntitle=DHCP\n"
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("safe-status") {
                return SSHResult(code: 0, out: safeStatusReply, err: "")
            }
            if cmd.hasSuffix(" status") || cmd.contains(" devices") {
                statusReloads += 1
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let syncedWhileRollingBack = await service.syncPending(attempts: 1)
        XCTAssertTrue(syncedWhileRollingBack)
        XCTAssertNotNil(service.pendingConfirm, "armed=1 with remaining<=0 must not clear pending while router is rolling back")
        XCTAssertEqual(service.pendingConfirm?.id, existing.id)
        XCTAssertEqual(statusReloads, 0, "must not reload config before safe-rollback finishes")

        // Also check parseStatus directly vs parse
        guard case .rollingBack(let rolling) = PendingChange.parseStatus("armed=1\nremaining=-1\ntitle=DHCP\n", existing: existing) else {
            return XCTFail("Expected .rollingBack state")
        }
        XCTAssertEqual(rolling.id, existing.id)
        XCTAssertNil(PendingChange.parse("armed=1\nremaining=0\ntitle=DHCP\n"))

        // Once router finishes rollback (armed=0), pending clears cleanly.
        safeStatusReply = "armed=0\n"
        let syncedAfter = await service.syncPending(attempts: 1)
        XCTAssertTrue(syncedAfter)
        XCTAssertNil(service.pendingConfirm)
    }

    // MARK: - Issue #8: Error Journal and Diagnostic Reports

    func testErrorJournalAndReportSanitizesAllSecrets() {
        let rawPrivateWGKey = "YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXoxMjM0NTY="
        let rawHexKey = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        let rawWiFiKey = "SuperSecretWiFiPassword99!"
        let rawPPPoEPass = "SecretPPPoEUserPass!"
        let rawToken = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9"
        let knownSecretPass = "knownVerySecretAdminPassword"

        // 1. ErrorJournalEvent sanitization
        let msg = "Failed on iface-set: password=\(rawPPPoEPass) and psk=\(rawWiFiKey), PrivateKey = \(rawPrivateWGKey), hex: \(rawHexKey), Bearer \(rawToken)"
        let context = [
            "config": "option password '\(knownSecretPass)'",
            "key": rawPrivateWGKey
        ]

        let event = ErrorJournalEvent(
            category: .interfaces,
            functionName: "iface-set with password=\(rawPPPoEPass)",
            operationStage: "mutation",
            outcome: .confirmedFailure,
            errorMessage: msg,
            diagnosticContext: context,
            knownSecrets: [knownSecretPass]
        )

        // Verify ErrorJournalEvent sanitized fields
        XCTAssertFalse(event.errorMessage.contains(rawPPPoEPass), "PPPoE password must be stripped")
        XCTAssertFalse(event.errorMessage.contains(rawWiFiKey), "Wi-Fi password must be stripped")
        XCTAssertFalse(event.errorMessage.contains(rawPrivateWGKey), "WireGuard private key must be stripped")
        XCTAssertFalse(event.errorMessage.contains(rawHexKey), "Hex key must be stripped")
        XCTAssertFalse(event.errorMessage.contains(rawToken), "Bearer token must be stripped")
        XCTAssertFalse(event.functionName.contains(rawPPPoEPass), "Function name must be sanitized")
        XCTAssertFalse(event.diagnosticContext["config"]?.contains(knownSecretPass) ?? true, "Known secret must be stripped from context")
        XCTAssertFalse(event.diagnosticContext["key"]?.contains(rawPrivateWGKey) ?? true, "Key must be stripped from context")

        // 2. DiagnosticReport export text sanitization
        let report = DiagnosticReport(
            appVersion: "1.0",
            appBuild: "100",
            osVersion: "macOS 14.0",
            routerHost: "192.168.1.1",
            routerModel: "GL-MT3000",
            routerFirmware: "OpenWrt 23.05",
            connectionState: "connected",
            targetError: event,
            recentErrors: [event],
            sanitizedCmdlogSnippet: "cmd=iface-set | args=password=\(rawPPPoEPass) key=\(rawPrivateWGKey)",
            sanitizedActivitySnippet: "Saved Wi-Fi key: \(rawWiFiKey)",
            knownSecrets: [knownSecretPass, rawWiFiKey, rawPPPoEPass, rawPrivateWGKey]
        )

        let exported = report.exportableText
        XCTAssertFalse(exported.contains(rawPPPoEPass), "Exported report must not contain PPPoE password")
        XCTAssertFalse(exported.contains(rawWiFiKey), "Exported report must not contain Wi-Fi key")
        XCTAssertFalse(exported.contains(rawPrivateWGKey), "Exported report must not contain private key")
        XCTAssertFalse(exported.contains(rawHexKey), "Exported report must not contain hex key")
        XCTAssertFalse(exported.contains(rawToken), "Exported report must not contain bearer token")
        XCTAssertFalse(exported.contains(knownSecretPass), "Exported report must not contain admin password")
        XCTAssertTrue(exported.contains("=== RouterPilot Diagnostic Report ==="), "Report must have standard header")
        XCTAssertTrue(exported.contains("GL-MT3000"), "Report must include router model")
    }

    @MainActor
    func testUserActionFailureFlowDismissDoesNotRetry() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected

        var commandCount = 0
        service.commandRunner = { _, cmd, _ in
            commandCount += 1
            if cmd.contains("set-mode") {
                return SSHResult(code: 1, out: "", err: "Connection timed out")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        // 1. Action failure occurs
        await service.setMode(.direct)
        XCTAssertFalse(service.isBusy, "Busy state must be cleared immediately upon failure (control returned)")
        XCTAssertNotNil(service.pendingActionFailure, "Pending action failure alert must be presented")
        XCTAssertEqual(service.errorJournal.count, 1, "Error event must be recorded in errorJournal")
        XCTAssertEqual(service.errorJournal.first?.outcome, .timeout, "Timed out error must map to .timeout outcome")

        let countAtFailure = commandCount
        XCTAssertGreaterThan(countAtFailure, 0)

        // 2. User presses 'Отмена': prompt dismissed without repeating commands
        service.dismissPendingFailure()
        XCTAssertNil(service.pendingActionFailure, "Dismissing failure must clear pendingActionFailure")
        XCTAssertEqual(commandCount, countAtFailure, "Dismissing failure ('Отмена') must not retry or execute additional commands")
    }

    @MainActor
    func testDiagnosticReportGenerationWhenOffline() {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .disconnected
        service.status = nil
        service.settings = nil

        // Record offline error event
        _ = service.recordError(
            category: .ssh,
            functionName: "connect",
            operationStage: "ssh_handshake",
            outcome: .confirmedFailure,
            errorMessage: "No route to host (192.168.1.1)",
            diagnosticContext: ["attempt": "1"]
        )

        // Generate report while router is completely offline
        let report = service.generateDiagnosticReport()
        XCTAssertEqual(report.routerModel, "Недоступно (офлайн)")
        XCTAssertEqual(report.routerFirmware, "Недоступно (офлайн)")
        XCTAssertTrue(report.connectionState.contains("Отключён"), "Connection state must reflect disconnected")
        XCTAssertEqual(report.recentErrors.count, 1)

        let exported = report.exportableText
        XCTAssertTrue(exported.contains("=== RouterPilot Diagnostic Report ==="))
        XCTAssertTrue(exported.contains("Router Address: 192.168.1.1"))
        XCTAssertTrue(exported.contains("Router Model: Недоступно (офлайн)"))
        XCTAssertTrue(exported.contains("No route to host"))
        XCTAssertTrue(exported.contains("=== End of Report ==="))
    }

    @MainActor
    func testRouterSwitchClearsDeviceRates() {
        let service = RouterService()
        let d = LANDevice(ip: "192.168.1.20", mac: "aa:bb:cc:dd:ee:20", bypass: false, blocked: false, online: true)
        service.devices = [d]

        let now = Date()
        service.deviceRates["192.168.1.20"] = DeviceRate(mac: "aa:bb:cc:dd:ee:20", ip: "192.168.1.20", rxRate: 5000, txRate: 1000, timestamp: now)
        service.deviceRateHistory["192.168.1.20"] = [DeviceRatePoint(timestamp: now, rxRate: 5000, txRate: 1000)]

        XCTAssertNotNil(service.rate(for: d))
        XCTAssertFalse(service.rateHistory(for: d).isEmpty)

        // Switching routers / clearing data
        service.disconnect()

        XCTAssertNil(service.rate(for: d))
        XCTAssertTrue(service.rateHistory(for: d).isEmpty)
    }

    @MainActor
    func testNewAddressIsNotASavedSessionUnlessItPresentsTheApprovedProfilePin() async {
        let oldHost = "lan-old-\(UUID().uuidString).invalid"
        let newHost = "lan-new-\(UUID().uuidString).invalid"
        defer {
            SSHSessionPool.forgetHostKey(host: oldHost)
            SSHSessionPool.forgetHostKey(host: newHost)
            Keychain.delete(for: oldHost)
            Keychain.delete(for: newHost)
        }
        let keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExamplePublicKeyFingerprintTest0000000000 root@openwrt"
        let keyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAutoReconnectSampleHostKey000000000 root@openwrt"
        XCTAssertNotNil(SSHSessionPool.dropbearFingerprint(openSSHPublicKey: keyA))
        XCTAssertNotEqual(
            SSHSessionPool.dropbearFingerprint(openSSHPublicKey: keyA),
            SSHSessionPool.dropbearFingerprint(openSSHPublicKey: keyB)
        )

        SSHSessionPool.recordPresentedHostKey(keyA, host: oldHost)
        XCTAssertTrue(SSHSessionPool.pinPresented(host: oldHost))
        XCTAssertEqual(RouterService.hostKeyGate(for: oldHost), .matchesApprovedPin)

        SSHSessionPool.recordPresentedHostKey(keyB, host: newHost)
        XCTAssertEqual(RouterService.hostKeyGate(for: newHost), .needsConfirmation)
        let service = RouterService()
        XCTAssertFalse(service.adoptSameProfilePin(for: newHost))
        XCTAssertNil(SSHSessionPool.pinnedHostKey(host: newHost))
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: oldHost), keyA)

        SSHSessionPool.recordPresentedHostKey(keyB, host: oldHost)
        XCTAssertEqual(RouterService.hostKeyGate(for: oldHost), .changed)
        XCTAssertFalse(service.adoptSameProfilePin(for: oldHost))
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: oldHost), keyA, "a different key must not overwrite the pin")

        SSHSessionPool.recordPresentedHostKey(keyA, host: oldHost)
        SSHSessionPool.recordPresentedHostKey(keyA, host: newHost)
        XCTAssertEqual(RouterService.hostKeyGate(for: newHost), .sameProfilePin)
        XCTAssertTrue(service.adoptSameProfilePin(for: newHost))
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: newHost), keyA)
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: oldHost), keyA)
        XCTAssertEqual(RouterService.hostKeyGate(for: newHost), .matchesApprovedPin)
        XCTAssertEqual(service.hostKeyState(for: newHost), .verified)

        service.host = newHost
        service.recordPresentedHostKey(keyB, for: newHost)
        var commands = 0
        service.commandRunner = { _, _, _ in
            commands += 1
            return SSHResult(code: 0, out: "installed\n", err: "")
        }
        await service.connect(with: "secret")
        XCTAssertEqual(commands, 0)
        XCTAssertNotEqual(service.connection, .connected)
        XCTAssertTrue(service.hostKeyChanged)
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: newHost), keyA)
    }

    @MainActor
    func testHostKeyProbeTimesOutInsteadOfSpinning() async {
        let service = RouterService()
        let host = "probe-timeout-\(UUID().uuidString).invalid"
        defer { service.forgetHostKey(for: host); service.cancelHostKeyProbe(for: host) }
        service.hostKeyProbeTimeout = .milliseconds(200)
        let lateKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILateTimeoutKeyMustNotPin00000000"
        service.probeHostKeyRunner = { _ in
            try? await Task.sleep(for: .seconds(30))
            return lateKey
        }
        await service.probeHostKey(for: host, force: true)
        XCTAssertFalse(service.isProbingHostKey(for: host))
        XCTAssertEqual(service.hostKeyState(for: host), .unavailable(RouterService.hostKeyProbeTimeoutMessage))
        XCTAssertFalse(service.hostKeyChanged)
        XCTAssertFalse(service.hostKeyDiffers)
        XCTAssertNil(service.presentedHostKey(for: host))
        XCTAssertNil(service.pinnedHostKey(for: host))
    }

    @MainActor
    func testCancelledHostKeyProbeDoesNotBlockTheNextCheck() async {
        let service = RouterService()
        let host = "probe-cancel-\(UUID().uuidString).invalid"
        defer { service.forgetHostKey(for: host); service.cancelHostKeyProbe(for: host) }
        service.hostKeyProbeTimeout = .seconds(30)
        let nowKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINowKeyShouldWin11111111111111"
        service.probeHostKeyRunner = { _ in
            try? await Task.sleep(for: .seconds(30))
            return "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHungProbeKeyMustNotStick00000000"
        }
        let hung = Task { await service.probeHostKey(for: host, force: true) }
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(service.isProbingHostKey(for: host))
        service.cancelHostKeyProbe(for: host)
        XCTAssertFalse(service.isProbingHostKey(for: host))
        service.probeHostKeyRunner = { _ in nowKey }
        await service.probeHostKey(for: host, force: true)
        XCTAssertEqual(service.presentedHostKey(for: host), nowKey)
        XCTAssertFalse(service.isProbingHostKey(for: host))
        XCTAssertNotEqual(service.hostKeyState(for: host), .awaitingResponse)
        hung.cancel()
    }

    @MainActor
    func testManualRefreshCompletesWithinTimeoutWhenSSHStalls() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.manualRefreshTimeout = .milliseconds(150)

        let start = Date()
        await service.manualRefresh {
            try? await Task.sleep(for: .seconds(30))
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 1.0, "Pull-to-refresh must always return within its timeout")
    }

    @MainActor
    func testManualRefreshSurvivesSwiftUICancellationAndClearsStaleStatusAndInterfaces() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.statusFromCache = true
        let initialTime = Date().addingTimeInterval(-3600)
        service.lastRefresh = initialTime
        var cachedStatus = RouterStatus()
        cachedStatus.interfaces = [
            NetworkInterfaceInfo(name: "wan", isUp: true, proto: "dhcp", zone: "wan", isStale: true)
        ]
        service.status = cachedStatus

        let ifaceJSON = #"[{"name":"wan","is_up":true,"proto":"dhcp","zone":"wan"}]"#
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("iface-list") {
                return SSHResult(code: 0, out: ifaceJSON, err: "")
            }
            if cmd.contains("status") {
                try? await Task.sleep(for: .milliseconds(80))
                return SSHResult(code: 0, out: "state=auto\nmode=auto\nwan_up=1\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        // Simulate SwiftUI cancelling the outer .refreshable task while SSH is still running.
        let refreshTask = Task { @MainActor in
            await service.manualRefresh(timeout: .seconds(2)) {
                await service.refresh()
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        refreshTask.cancel()
        await refreshTask.value

        // Wait for the inner worker task to finish the SSH reply.
        for _ in 0..<40 where service.statusFromCache {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(service.statusFromCache)
        XCTAssertGreaterThan(service.lastRefresh?.timeIntervalSince(initialTime) ?? 0, 1)
        XCTAssertEqual(service.status?.interfaces.first?.isStale, false)
    }

    @MainActor
    func testManualRefreshPassesForceTrueAndReloadsEmptyScreens() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        var commands: [String] = []
        service.commandRunner = { _, cmd, _ in
            commands.append(cmd)
            if cmd.contains("iface-list") { return SSHResult(code: 0, out: "[]", err: "") }
            return SSHResult(code: 0, out: "state=auto\n", err: "")
        }

        await service.loadSettings()
        XCTAssertEqual(commands.filter { $0.contains(" settings") || $0.hasSuffix("settings") }.count, 1)

        // Within 3s cache window, normal loadSettings() skips; Page.system.reload must pass force: true.
        await service.loadSettings()
        XCTAssertEqual(commands.filter { $0.contains(" settings") || $0.hasSuffix("settings") }.count, 1)
        await Page.system.reload(service)
        XCTAssertEqual(commands.filter { $0.contains(" settings") || $0.hasSuffix("settings") }.count, 2)

        commands.removeAll()
        await Page.diagnostics.reload(service)
        XCTAssertTrue(commands.contains { $0.contains("status") })
        XCTAssertTrue(commands.contains { $0.contains("settings") })

        commands.removeAll()
        await Page.connection.reload(service)
        XCTAssertTrue(commands.contains { $0.contains("status") })
    }

    func testSSHSessionPoolLaneConsolidationAndKeyDigest() {
        XCTAssertEqual(SSHSessionPool.normalizedLane("stats"), "stats")
        XCTAssertEqual(SSHSessionPool.normalizedLane("health"), "poll")
        XCTAssertEqual(SSHSessionPool.normalizedLane("status"), "poll")
        XCTAssertEqual(SSHSessionPool.normalizedLane("poll"), "poll")
        XCTAssertEqual(SSHSessionPool.normalizedLane("main"), "main")
        XCTAssertEqual(SSHSessionPool.normalizedLane("iface"), "main")

        let secret = "SuperSecretRouterPass!"
        let k1 = SSHSessionPool.Key(host: "192.168.1.1", password: secret, lane: "health")
        let k2 = SSHSessionPool.Key(host: "192.168.1.1", password: secret, lane: "status")
        let k3 = SSHSessionPool.Key(host: "192.168.1.1", password: "OtherPassword", lane: "status")
        XCTAssertEqual(k1, k2)
        XCTAssertNotEqual(k1, k3)
        XCTAssertNotNil(k1.passwordDigest)
        XCTAssertFalse(k1.passwordDigest?.contains(secret) ?? true)
        XCTAssertEqual(k1.passwordDigest?.count, 64)
        XCTAssertNil(SSHSessionPool.Key(host: "192.168.1.1", password: "", lane: "main").passwordDigest)
    }

    @MainActor
    func testSSHClientLaneAllowlistRejectsMutatingCommands() async throws {
        XCTAssertTrue(SSHClient.isHelperSubcommandAllowed("stats", lane: "stats"))
        XCTAssertTrue(SSHClient.isHelperSubcommandAllowed("client-rates", lane: "stats"))
        XCTAssertFalse(SSHClient.isHelperSubcommandAllowed("client-usage", lane: "stats"))
        XCTAssertTrue(SSHClient.isHelperSubcommandAllowed("client-usage", lane: "poll"))
        XCTAssertFalse(SSHClient.isHelperSubcommandAllowed("set-mode", lane: "stats"))
        XCTAssertFalse(SSHClient.isHelperSubcommandAllowed("health", lane: "stats"))

        XCTAssertTrue(SSHClient.isHelperSubcommandAllowed("health", lane: "health"))
        XCTAssertTrue(SSHClient.isHelperSubcommandAllowed("status", lane: "status"))
        XCTAssertTrue(SSHClient.isHelperSubcommandAllowed("safe-status", lane: "health"))
        XCTAssertFalse(SSHClient.isHelperSubcommandAllowed("set-dns", lane: "poll"))
        XCTAssertFalse(SSHClient.isHelperSubcommandAllowed("apply-key", lane: "status"))
        XCTAssertTrue(SSHClient.isHelperSubcommandAllowed("set-mode", lane: "main"))

        var executed = false
        let client = SSHClient(host: "192.168.1.1", commandRunner: { _, _, _, _ in
            executed = true
            return SSHResult(code: 0, out: "ok", err: "")
        })
        do {
            _ = try await client.helper(["set-mode", "direct"], lane: "stats")
            XCTFail("Expected stats lane to reject mutating subcommand")
        } catch {
            XCTAssertFalse(executed)
        }

        let statsOut = try await client.helper("stats", lane: "stats")
        XCTAssertEqual(statsOut, "ok")
        XCTAssertTrue(executed)
    }

    @MainActor
    func testConnectSkipsHelperUploadWhenVersionMatches() async {
        let testHost = "192.0.2.77"
        let defaultsSuite = "test.helper.ver.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: defaultsSuite)!
        defer {
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            customDefaults.removePersistentDomain(forName: defaultsSuite)
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(testHost)")
        }

        let sampleKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIVersionCheckSampleHostKey0000000000000 root@openwrt"
        SSHSessionPool.recordPresentedHostKey(sampleKey, host: testHost)
        XCTAssertTrue(SSHSessionPool.pinPresented(host: testHost))

        var helperPresentOnRouter = false
        var uploadCount = 0
        let service = RouterService(defaults: customDefaults)
        service.host = testHost
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("helper-current") {
                return SSHResult(code: 0, out: helperPresentOnRouter ? "helper-current\n" : "", err: "")
            }
            if cmd.contains("cat >") {
                uploadCount += 1
                helperPresentOnRouter = true
                return SSHResult(code: 0, out: "installed\n", err: "")
            }
            if cmd.contains("status") {
                return SSHResult(code: 0, out: "state=auto\nmode=auto\nwan_up=1\n", err: "")
            }
            return SSHResult(code: 0, out: "ok=1\n", err: "")
        }

        await service.connect(with: "router-pass")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(uploadCount, 1)

        service.disconnect()
        await service.connect(with: "router-pass")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(uploadCount, 1)
    }

    @MainActor
    func testHelperFreshnessCheckReinstallsDamagedScriptWithMatchingVersionAndSkipsHealthyScript() async {
        let testHost = "192.0.2.79"
        let defaultsSuite = "helper-md5-check-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: defaultsSuite)!
        defer {
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            customDefaults.removePersistentDomain(forName: defaultsSuite)
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(testHost)")
        }

        let sampleKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHelperMD5CheckSampleHostKey00000000000 root@openwrt"
        SSHSessionPool.recordPresentedHostKey(sampleKey, host: testHost)
        XCTAssertTrue(SSHSessionPool.pinPresented(host: testHost))

        var installedExecutable = true
        var installedVersion = RouterHelperScript.version
        var installedMD5 = RouterHelperScript.md5
        var checkCommands: [String] = []
        var uploadCount = 0

        let service = RouterService(defaults: customDefaults)
        service.host = testHost
        service.commandRunner = { _, cmd, stdin in
            if cmd.contains("helper-current") {
                checkCommands.append(cmd)
                let matches = installedExecutable
                    && installedVersion == RouterHelperScript.version
                    && installedMD5 == RouterHelperScript.md5
                return SSHResult(code: 0, out: matches ? "helper-current\n" : "", err: "")
            }
            if cmd.contains("cat >") {
                uploadCount += 1
                installedExecutable = true
                installedVersion = RouterHelperScript.version
                installedMD5 = RouterHelperScript.md5
                XCTAssertEqual(stdin, Data(RouterHelperScript.text.utf8))
                return SSHResult(code: 0, out: "installed\n", err: "")
            }
            if cmd.contains("status") {
                return SSHResult(code: 0, out: "state=auto\nmode=auto\nwan_up=1\n", err: "")
            }
            return SSHResult(code: 0, out: "ok=1\n", err: "")
        }

        // 1. Healthy script: skipped with one check call and no upload.
        await service.connect(with: "router-pass")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(uploadCount, 0)
        XCTAssertEqual(checkCommands.count, 1)
        XCTAssertTrue(checkCommands[0].contains(RouterHelperScript.version))
        XCTAssertTrue(checkCommands[0].contains(RouterHelperScript.md5))
        XCTAssertTrue(checkCommands[0].contains("md5sum"))
        XCTAssertTrue(service.activity.contains { $0.detail.contains("помощник pilot.sh актуален") })

        // 2. Damaged script with matching .ver: MD5 mismatch forces reinstall.
        service.disconnect()
        installedMD5 = "00000000000000000000000000000000"
        await service.connect(with: "router-pass")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(uploadCount, 1)
        XCTAssertEqual(checkCommands.count, 2)
        XCTAssertTrue(service.activity.contains { $0.detail.contains("помощник pilot.sh обновлён") })

        // 3. Wrong version: reinstalls.
        service.disconnect()
        installedVersion = "stale-ver"
        await service.connect(with: "router-pass")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(uploadCount, 2)
    }

    @MainActor
    func testSampleStatsDoesNotResetHealthFailureCounter() async {
        let service = RouterService()
        service.host = "192.0.2.78"
        service.connection = .connected

        let failHealth = true
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("health") || cmd.contains("safe-status") {
                if failHealth {
                    return SSHResult(code: 255, out: "", err: "Connection timed out", transportKind: .timeout)
                }
                return SSHResult(code: 0, out: "state=auto\nmode=auto\nwan_up=1\n", err: "")
            }
            if cmd.contains("stats") {
                return SSHResult(code: 0, out: "ts=100\nstate=auto\nwan_dev=eth0\nrx_eth0=100\ntx_eth0=50\ncpu_busy=10\ncpu_idle=90\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        service.status = RouterStatus.parse("state=auto\nmode=auto\nwan_up=1\n")

        await service.pollHealth()
        XCTAssertNil(service.linkNote)

        await service.sampleStats()
        await service.pollHealth()
        XCTAssertEqual(service.linkNote?.contains("не достучался до Wi‑Fi роутера"), true)
    }

    func testExitCountryUsesEphemeralURLSessionConfiguration() {
        let session = ExitCountry.makeSession()
        defer { session.finishTasksAndInvalidate() }
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertNil(session.configuration.urlCredentialStorage)
        XCTAssertFalse(session.configuration.httpShouldSetCookies)
        XCTAssertEqual(session.configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNotNil(session.delegate)
    }

    @MainActor
    func testSSHClientRunRejectsRawShellCommandsOnStatsAndPollLanes() async throws {
        var executed = false
        let client = SSHClient(host: "192.168.1.1", commandRunner: { _, _, _, _ in
            executed = true
            return SSHResult(code: 0, out: "ok", err: "")
        })
        for lane in ["stats", "health", "status", "poll"] {
            do {
                _ = try await client.run("rm -rf /tmp/test", lane: lane)
                XCTFail("Expected lane \(lane) to reject non-helper shell command")
            } catch {
                XCTAssertFalse(executed)
            }
            do {
                _ = try await client.run("\(SSHClient.helperCommand) stats; reboot", lane: lane)
                XCTFail("Expected lane \(lane) to reject shell separator injection")
            } catch {
                XCTAssertFalse(executed)
            }
        }
        let valid = try await client.run("\(SSHClient.helperCommand) stats", lane: "stats")
        XCTAssertTrue(valid.ok)
        XCTAssertTrue(executed)
    }

    @MainActor
    func testSampleStatsDoesNotOverwriteFailedConnectionState() async {
        let service = RouterService()
        service.host = "192.0.2.79"
        service.connection = .failed("Wi‑Fi Роутер не отвечает")

        service.commandRunner = { _, cmd, _ in
            if cmd.contains("stats") {
                return SSHResult(code: 0, out: "ts=100\nuptime_s=50.0\nstate=auto\nwan_dev=wan\nif_wan_rx=100\nif_wan_tx=50\ncpu_busy=10\ncpu_idle=90\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        await service.sampleStats()
        XCTAssertEqual(service.connection, .failed("Wi‑Fi Роутер не отвечает"))
        XCTAssertFalse(service.isStatsDelayed())
    }

    @MainActor
    func testResumeDoesNotCancelInProgressConnectingAttempt() async {
        let service = RouterService()
        let host = "resume-connecting-\(UUID().uuidString).invalid"
        defer {
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(host)")
        }
        service.host = host
        service.password = "secret"
        service.rememberPassword = false

        var checkCommands = 0
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("helper-current") {
                checkCommands += 1
                try? await Task.sleep(for: .milliseconds(150))
                return SSHResult(code: 0, out: "helper-current\n", err: "")
            }
            if cmd.contains("safe-status") {
                return SSHResult(code: 0, out: "nothing pending\n", err: "")
            }
            if cmd.contains("status") {
                return SSHResult(code: 0, out: "hostname=fast-router\n", err: "")
            }
            return SSHResult(code: 0, out: "[]", err: "")
        }

        let connectTask = Task { await service.connect(with: "secret") }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(service.connection, .connecting)

        #if os(macOS)
        await service.didWake()
        #else
        await service.didBecomeActive()
        #endif

        await connectTask.value
        XCTAssertEqual(checkCommands, 1, "Resume must not invalidate an in-flight connecting attempt")
        XCTAssertEqual(service.connection, .connected)
        service.disconnect()
    }

    @MainActor
    func testConcurrentWakeAndActiveResumeCoalescesIntoSingleRefresh() async {
        let service = RouterService()
        let host = "resume-coalesce-\(UUID().uuidString).invalid"
        defer {
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(host)")
        }
        service.host = host
        service.password = "secret"
        service.rememberPassword = false

        var statusAfterConnect = 0
        var counting = false
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("helper-current") {
                return SSHResult(code: 0, out: "helper-current\n", err: "")
            }
            if cmd.contains("safe-status") {
                try? await Task.sleep(for: .milliseconds(80))
                return SSHResult(code: 0, out: "nothing pending\n", err: "")
            }
            if cmd.contains("status") {
                if counting { statusAfterConnect += 1 }
                try? await Task.sleep(for: .milliseconds(80))
                return SSHResult(code: 0, out: "hostname=wake-router\n", err: "")
            }
            return SSHResult(code: 0, out: "[]", err: "")
        }

        await service.connect(with: "secret")
        XCTAssertEqual(service.connection, .connected)
        counting = true

        #if os(macOS)
        async let w: Void = service.didWake()
        async let a: Void = service.didWake()
        _ = await (w, a)
        #else
        service.didEnterBackground()
        async let a1: Void = service.didBecomeActive()
        async let a2: Void = service.didBecomeActive()
        _ = await (a1, a2)
        #endif

        XCTAssertLessThanOrEqual(statusAfterConnect, 1, "Concurrent wake/resume triggers must coalesce")
        service.disconnect()
    }

    @MainActor
    func testConnectDoesNotBlockOnSlowReportSelfModel() async {
        let service = RouterService()
        let host = "connect-selfmodel-\(UUID().uuidString).invalid"
        defer {
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "explicitlyDisconnected.\(host)")
        }
        service.host = host
        service.password = "secret"
        service.rememberPassword = false

        service.commandRunner = { _, cmd, _ in
            if cmd.contains("helper-current") {
                return SSHResult(code: 0, out: "helper-current\n", err: "")
            }
            if cmd.contains("set-self-model") {
                try? await Task.sleep(for: .seconds(5))
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if cmd.contains("safe-status") {
                return SSHResult(code: 0, out: "nothing pending\n", err: "")
            }
            if cmd.contains("status") {
                return SSHResult(code: 0, out: "hostname=quick-router\n", err: "")
            }
            return SSHResult(code: 0, out: "[]", err: "")
        }

        let start = ContinuousClock.now
        await service.connect(with: "secret")
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(service.status?.hostname, "quick-router")
        XCTAssertLessThan(elapsed, .seconds(2), "connect() must not block waiting on set-self-model")
        service.disconnect()
    }

    func testSSHRetryDoesNotRepeatMutatingCommandsAndRequiresAFreshConnection() async {
        let setPassword = SSHClient.helperCommand + " set-password"
        let started = SSHResult(
            code: 255, out: "", err: "Connection timed out",
            transportKind: .timeout, commandMayHaveStarted: true
        )
        XCTAssertFalse(SSHClient.shouldRetry(command: setPassword, result: started, retry: true))
        let remote255 = SSHResult(code: 255, out: "", err: "Connection timed out")
        XCTAssertFalse(SSHClient.shouldRetry(command: setPassword, result: remote255, retry: true))
        let beforeExec = SSHResult(
            code: 255, out: "", err: "Connection timed out",
            transportKind: .timeout, commandMayHaveStarted: false
        )
        XCTAssertTrue(SSHClient.shouldRetry(command: setPassword, result: beforeExec, retry: true))
        XCTAssertFalse(SSHClient.shouldRetry(command: setPassword, result: beforeExec, retry: false))
        let status = SSHClient.helperCommand + " status"
        XCTAssertTrue(SSHClient.shouldRetry(command: status, result: beforeExec, retry: true))
        for verb in ["set-mode", "set-wifi", "apply-key", "safe-arm", "iface-up", "iface-down", "iface-delete"] {
            let command = SSHClient.helperCommand + " " + verb + " wan"
            XCTAssertFalse(SSHClient.shouldRetry(command: command, result: started, retry: true), verb)
            XCTAssertFalse(SSHClient.shouldRetry(command: command, result: remote255, retry: true), verb)
        }

        var retries: [Bool] = []
        let client = SSHClient(host: "192.0.2.9", commandRunner: { _, _, _, retry in
            retries.append(retry)
            return started
        })
        _ = try? await client.helper(["set-password"], stdin: Data("old\nnew-password\n".utf8))
        XCTAssertEqual(retries, [false])
        _ = try? await client.helper(["status"])
        XCTAssertEqual(retries, [false, true])
        for verb in ["iface-up", "iface-down", "iface-delete"] {
            _ = try? await client.helper([verb, "wan"])
        }
        XCTAssertEqual(Array(retries.suffix(3)), [false, false, false], "iface-up/down/delete must not run a second time after exit 255")

        let attempt = SSHExecAttempt()
        XCTAssertTrue(attempt.openTimeoutShouldAbort)
        XCTAssertFalse(attempt.timeoutError().commandMayHaveStarted)
        attempt.markChannelReady()
        XCTAssertFalse(attempt.openTimeoutShouldAbort)
        attempt.markCommandSubmitted()
        XCTAssertTrue(attempt.timeoutError().commandMayHaveStarted)
        XCTAssertFalse(attempt.openTimeoutShouldAbort)
    }

    @MainActor
    func testCanAutoConnectRejectsDifferingHostKeyWithoutRereadingKeychain() {
        let host = "192.168.88.41"
        let suiteName = "RouterPilotTests-autoconnect-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: host)
            Keychain.delete(for: host)
            Keychain.deletePinnedHostKey(for: host)
            Keychain.setHostKeyApproved(false, for: host)
            MockKeychainStorage.shared.install()
        }
        let pinned = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAutoConnectPinnedHostKey000000000000 root@openwrt"
        let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAutoConnectDifferingHostKey0000000000 root@openwrt"
        SSHSessionPool.recordPresentedHostKey(pinned, host: host)
        XCTAssertTrue(SSHSessionPool.pinPresented(host: host))
        XCTAssertTrue(Keychain.savePassword("secret-pass", for: host))
        customDefaults.set(true, forKey: "authorizedHost.\(host)")

        let service = RouterService(defaults: customDefaults)
        service.host = host
        service.rememberPassword = true
        service.password = nil

        var reads = 0
        let previous = Keychain.secItemCopyMatchingOverride
        Keychain.secItemCopyMatchingOverride = { query, result in
            reads += 1
            return previous?(query, result) ?? errSecItemNotFound
        }
        XCTAssertTrue(service.canAutoConnect)
        let firstRead = reads
        XCTAssertGreaterThan(firstRead, 0)
        _ = service.canAutoConnect
        _ = service.canAutoConnect
        XCTAssertEqual(reads, firstRead, "canAutoConnect must not query the keychain on every redraw")

        XCTAssertEqual(service.recordPresentedHostKey(other), .differs)
        XCTAssertFalse(service.canAutoConnect)
        XCTAssertEqual(SSHSessionPool.hostKeyVerdict(host: host), .differs)
    }

    @MainActor
    func testCanAutoConnectCacheFollowsPasswordDeletionAndHandshakeKey() {
        let host = "autoconnect-stale.invalid"
        let suiteName = "RouterPilotTests-autoconnect-stale-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: host)
            Keychain.delete(for: host)
            Keychain.deletePinnedHostKey(for: host)
            Keychain.setHostKeyApproved(false, for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
            UserDefaults.standard.removeObject(forKey: "routerHostKeyRevision.\(host)")
        }
        let pinned = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStaleCachePinnedHostKey00000000000000 root@openwrt"
        let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStaleCacheHandshakeHostKey0000000000 root@openwrt"
        SSHSessionPool.recordPresentedHostKey(pinned, host: host)
        XCTAssertTrue(SSHSessionPool.pinPresented(host: host))
        XCTAssertTrue(Keychain.savePassword("secret-pass", for: host))
        customDefaults.set(true, forKey: "authorizedHost.\(host)")

        let service = RouterService(defaults: customDefaults)
        service.host = host
        service.rememberPassword = true
        service.password = nil

        var reads = 0
        let previous = Keychain.secItemCopyMatchingOverride
        Keychain.secItemCopyMatchingOverride = { query, result in
            reads += 1
            return previous?(query, result) ?? errSecItemNotFound
        }
        XCTAssertTrue(service.canAutoConnect)
        let firstRead = reads
        XCTAssertGreaterThan(firstRead, 0)
        _ = service.canAutoConnect
        XCTAssertEqual(reads, firstRead, "an unchanged credential must not re-read the keychain")

        Keychain.delete(for: host)
        XCTAssertFalse(service.canAutoConnect, "deleting the saved password must clear a cached allow")
        XCTAssertGreaterThan(reads, firstRead)

        XCTAssertTrue(Keychain.savePassword("secret-pass", for: host))
        XCTAssertTrue(service.canAutoConnect)

        let revision = service.hostKeyProbeRevision
        XCTAssertEqual(SSHSessionPool.recordPresentedHostKey(other, host: host), .differs)
        XCTAssertEqual(service.hostKeyProbeRevision, revision, "the handshake records the key outside RouterService")
        XCTAssertFalse(service.canAutoConnect, "a key recorded by the SSH handshake must not keep a stale allow")
    }

    @MainActor
    func testInterfaceUpRefreshDoesNotKeepStateFromLoadStartedBeforeChange() async {
        let held = HeldReply()
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        final class Phase: @unchecked Sendable {
            var ifaceLists = 0
            var statusCalls = 0
            var upSeen = false
        }
        let phase = Phase()
        let downList = """
        [{"name":"wan","device":"eth0","isUp":false,"proto":"dhcp","protection":{"canDelete":false,"canDown":true}}]
        """
        let upList = """
        [{"name":"wan","device":"eth0","isUp":true,"proto":"dhcp","protection":{"canDelete":false,"canDown":true}}]
        """
        service.commandRunner = { _, command, _ in
            if command.contains("iface-up") {
                phase.upSeen = true
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("iface-list") {
                phase.ifaceLists += 1
                return SSHResult(code: 0, out: phase.ifaceLists == 1 ? downList : upList, err: "")
            }
            if command.contains("status") {
                phase.statusCalls += 1
                if phase.statusCalls == 1 { return await held.wait() }
                return SSHResult(code: 0, out: "mode=auto\nstate=wan\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let pending = Task { await service.refresh() }
        while !(await held.started) || phase.ifaceLists < 1 { await Task.yield() }
        let upTask = Task { await service.ifaceUp("wan") }
        while !phase.upSeen || service.isBusy { await Task.yield() }
        await Task.yield()
        await held.finish(SSHResult(code: 0, out: "mode=auto\nstate=wan\n", err: ""))
        await pending.value
        let ok = await upTask.value
        XCTAssertTrue(ok)
        XCTAssertGreaterThanOrEqual(phase.statusCalls, 2)
        XCTAssertEqual(service.status?.interfaces.first { $0.name == "wan" }?.isUp, true)
    }

    @MainActor
    func testLiveInterfaceReadIsNotOnThePollLane() async {
        XCTAssertNotEqual(
            SSHSessionPool.normalizedLane("poll"),
            SSHSessionPool.normalizedLane(RouterService.liveInterfaceLane)
        )
        XCTAssertFalse(SSHClient.isHelperSubcommandAllowed("iface-live", lane: "poll"))
        XCTAssertTrue(SSHClient.isHelperSubcommandAllowed("iface-live", lane: RouterService.liveInterfaceLane))
        XCTAssertTrue(SSHClient.isHelperSubcommandAllowed("iface-list", lane: "poll"))

        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        let line = "name=wan\tts=1\tproto=dhcp\tenabled=1\tipaddr=\tnetmask=\tgateway=\tbroadcast=\tdns=\tzone=wan\tmtu=\tmetric=\tmacaddr=\tmssfix=\treqprefix=\tip6addr=\tip6gw=\tip6prefix=\tusername=\n"
        service.commandRunner = { _, command, _ in
            XCTAssertTrue(command.contains("iface-live"))
            return SSHResult(code: 0, out: line, err: "")
        }
        let row = await service.readLiveInterface(router: service.host, port: "wan")
        XCTAssertEqual(row?.name, "wan")
        XCTAssertEqual(row?.proto, "dhcp")
    }

    @MainActor
    func testCancellingHealthAndRefreshStopsTheInFlightRead() async {
        let service = RouterService()
        service.host = "poll-cancel.invalid"
        service.connection = .connected
        let probe = CancelProbe()
        service.commandRunner = { _, command, _ in
            let isHealth = command.contains("health")
            let isStatus = command.contains(" status") || command.hasSuffix("status")
            guard isHealth || isStatus else {
                return SSHResult(code: 0, out: "[]", err: "")
            }
            probe.started = true
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                probe.cancelled = true
                throw error
            }
            if Task.isCancelled {
                probe.cancelled = true
                throw CancellationError()
            }
            return SSHResult(code: 0, out: "state=wan\n", err: "")
        }

        let health = Task { await service.pollHealth() }
        let healthDeadline = Date().addingTimeInterval(2)
        while !probe.started, Date() < healthDeadline { await Task.yield() }
        XCTAssertTrue(probe.started)
        health.cancel()
        let healthCancel = Date().addingTimeInterval(2)
        while !probe.cancelled, Date() < healthCancel { await Task.yield() }
        XCTAssertTrue(probe.cancelled, "cancelling pollHealth must cancel the helper read")
        _ = await health.value
        XCTAssertEqual(service.connection, .connected)

        probe.started = false
        probe.cancelled = false
        let refresh = Task { await service.refresh() }
        let refreshDeadline = Date().addingTimeInterval(2)
        while !probe.started, Date() < refreshDeadline { await Task.yield() }
        XCTAssertTrue(probe.started)
        refresh.cancel()
        let refreshCancel = Date().addingTimeInterval(2)
        while !probe.cancelled, Date() < refreshCancel { await Task.yield() }
        XCTAssertTrue(probe.cancelled, "cancelling refresh must cancel the status read")
        _ = await refresh.value
        XCTAssertEqual(service.connection, .connected)
    }

    @MainActor
    func testCancelledRefreshIsNotALostConnection() async {
        let service = RouterService()
        service.host = "refresh-cancel.invalid"
        service.connection = .connected
        service.status = nil
        let probe = CancelProbe()
        service.commandRunner = { _, command, _ in
            let isStatus = command.contains(" status") || command.hasSuffix("status")
            guard isStatus, !command.contains("safe-status") else {
                return SSHResult(code: 0, out: "[]", err: "")
            }
            probe.started = true
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                // The transport turns a cancelled exec into a closed socket.
                throw SSHError.transport(.closed, "Connection closed")
            }
            return SSHResult(code: 0, out: "hostname=still-up\n", err: "")
        }

        let refresh = Task { await service.refresh() }
        let deadline = Date().addingTimeInterval(2)
        while !probe.started, Date() < deadline { await Task.yield() }
        XCTAssertTrue(probe.started)
        refresh.cancel()
        _ = await refresh.value

        XCTAssertEqual(service.connection, .connected)
        XCTAssertNil(service.lastError)
        XCTAssertFalse(service.activity.contains {
            $0.title.contains("Потеряна связь") || $0.detail.contains("Нет связи")
        })
    }

    @MainActor
    func testWiFiAndInterfacePassphrasesStayOutOfErrors() async {
        let service = RouterService()
        service.host = "secret-redact.invalid"
        service.connection = .connected
        let typed = "passphrase-correct-horse"
        let loaded = "loaded-wifi-passphrase"
        var settings = RouterSettings()
        settings.radios = [WiFiRadio(
            id: 1, on: true, band: "5g", channel: "36", ssid: "net",
            key: loaded, encryption: "psk2", clients: 0
        )]
        service.settings = settings
        service.commandRunner = { _, command, _ in
            if command.contains("set-wifi") {
                return SSHResult(code: 1, out: "", err: "rejected \(typed)")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let radio = WiFiRadio(
            id: 0, on: true, band: "2g", channel: "6", ssid: "home",
            key: typed, encryption: "psk2", clients: 0
        )
        await service.saveWiFi(radio)
        XCTAssertFalse(service.lastError?.contains(typed) ?? false)
        XCTAssertTrue(service.lastError?.contains("(hidden)") ?? false)
        XCTAssertFalse(service.activity.contains { $0.detail.contains(typed) || $0.title.contains(typed) })
        XCTAssertFalse(service.errorJournal.contains { event in
            event.errorMessage.contains(typed)
                || event.diagnosticContext.values.contains { $0.contains(typed) }
        })

        let event = service.recordError(
            category: .wifi,
            functionName: "settings",
            operationStage: "read",
            outcome: .confirmedFailure,
            errorMessage: "radio kept \(loaded)"
        )
        XCTAssertFalse(event.errorMessage.contains(loaded))
        let report = service.generateDiagnosticReport(for: event)
        XCTAssertFalse(report.exportableText.contains(loaded))
        XCTAssertFalse(report.exportableText.contains(typed))
    }

    @MainActor
    func testLoadedKeychainPasswordIsRedactedWithoutAnotherKeychainRead() async {
        let host = "loaded-secret.invalid"
        let secret = "ab"
        let suiteName = "RouterPilotTests-loaded-secret-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let previousAdd = Keychain.secItemAddOverride
        let previousCopy = Keychain.secItemCopyMatchingOverride
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            Keychain.secItemAddOverride = previousAdd
            Keychain.secItemCopyMatchingOverride = previousCopy
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
            UserDefaults.standard.removeObject(forKey: "rememberPassword")
        }
        MockKeychainStorage.shared.install()
        var adds = 0
        let installedAdd = Keychain.secItemAddOverride
        Keychain.secItemAddOverride = { attributes in
            adds += 1
            return installedAdd?(attributes) ?? errSecParam
        }
        XCTAssertTrue(Keychain.savePassword(secret, for: host))
        XCTAssertGreaterThan(adds, 0, "the password must be stored through the test keychain")

        let service = RouterService(defaults: defaults)
        service.host = host
        service.rememberPassword = true
        service.password = nil
        service.commandRunner = { _, _, _ in
            SSHResult(code: 1, out: "", err: "router said \(secret) about")
        }
        await service.connect()

        XCTAssertEqual(service.lastError, "router said (hidden) about")
        XCTAssertFalse(service.activity.contains { $0.detail.contains("said ab") || $0.title.contains("said ab") })
        XCTAssertTrue(service.activity.contains { $0.detail.contains("about") })
        XCTAssertFalse(service.errorJournal.contains { $0.errorMessage.contains("said ab") })

        // The session field is gone. Redaction must use the copy taken at connect.
        service.password = nil
        var reads = 0
        let previous = Keychain.secItemCopyMatchingOverride
        Keychain.secItemCopyMatchingOverride = { query, result in
            reads += 1
            return previous?(query, result) ?? errSecItemNotFound
        }
        let event = service.recordError(
            category: .ssh,
            functionName: "connect",
            operationStage: "ssh_connect",
            outcome: .confirmedFailure,
            errorMessage: "again \(secret) about"
        )
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(event.errorMessage, "again (hidden) about")
        XCTAssertTrue(event.errorMessage.contains("about"))
    }

    @MainActor
    func testLoadedKeychainPasswordIsClearedWhenTheSessionEnds() async {
        let host = "forget-secret.invalid"
        let secret = "ab"
        let suiteName = "RouterPilotTests-forget-secret-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        MockKeychainStorage.shared.install()
        XCTAssertTrue(Keychain.savePassword(secret, for: host))
        let service = RouterService(defaults: defaults)
        service.host = host
        service.rememberPassword = true
        service.commandRunner = { _, _, _ in
            SSHResult(code: 1, out: "", err: "ignored")
        }
        func stillStored(_ label: String) -> Bool {
            let event = service.recordError(
                category: .ssh,
                functionName: label,
                operationStage: "check",
                outcome: .confirmedFailure,
                errorMessage: "token \(secret) about"
            )
            return !event.errorMessage.contains("token \(secret)")
        }

        await service.connect()
        service.password = nil
        XCTAssertTrue(stillStored("loaded"))

        service.disconnect()
        XCTAssertFalse(stillStored("disconnect"))

        await service.connect()
        service.password = nil
        service.rememberPassword = false
        XCTAssertFalse(stillStored("forget-password"))

        service.rememberPassword = true
        XCTAssertTrue(Keychain.savePassword(secret, for: host))
        await service.connect()
        service.forgetHostKey()
        XCTAssertFalse(stillStored("forget-key"))
    }

    @MainActor
    func testKeychainUpdateFailureDoesNotDeleteTheStoredPassword() {
        let host = "keychain-keep.invalid"
        defer {
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        XCTAssertTrue(Keychain.savePassword("stored-secret", for: host))

        var deletes = 0
        let previousDelete = Keychain.secItemDeleteOverride
        let previousUpdate = Keychain.secItemUpdateOverride
        Keychain.secItemDeleteOverride = { query in
            deletes += 1
            return previousDelete?(query) ?? errSecSuccess
        }
        Keychain.secItemUpdateOverride = { _, _ in
            errSecInteractionNotAllowed
        }
        XCTAssertFalse(Keychain.savePassword("replacement-secret", for: host))
        XCTAssertEqual(deletes, 0)
        Keychain.secItemUpdateOverride = previousUpdate
        Keychain.secItemDeleteOverride = previousDelete
        XCTAssertEqual(Keychain.password(for: host), "stored-secret")
    }

    @MainActor
    func testKeychainReplacesAnItemThatAddStillSeesAsDuplicate() {
        let host = "keychain-replace.invalid"
        let suiteName = "RouterPilotTests-keychain-replace-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        MockKeychainStorage.shared.install()
        XCTAssertTrue(Keychain.savePassword("old-secret", for: host))

        var adds = 0
        var deletes = 0
        var updatedAccessibility = false
        let previousAdd = Keychain.secItemAddOverride
        let previousDelete = Keychain.secItemDeleteOverride
        let previousUpdate = Keychain.secItemUpdateOverride
        Keychain.secItemUpdateOverride = { _, update in
            let dict = update as NSDictionary
            let accessible = dict[kSecAttrAccessible as String] as? String
            updatedAccessibility = accessible == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
            return errSecItemNotFound
        }
        Keychain.secItemAddOverride = { attributes in
            adds += 1
            if adds == 1 { return errSecDuplicateItem }
            return previousAdd?(attributes) ?? errSecSuccess
        }
        Keychain.secItemDeleteOverride = { query in
            deletes += 1
            return previousDelete?(query) ?? errSecSuccess
        }

        XCTAssertTrue(Keychain.savePassword("new-secret", for: host))
        XCTAssertTrue(updatedAccessibility)
        XCTAssertEqual(deletes, 1, "only the local record this query can read is removed")
        Keychain.secItemAddOverride = previousAdd
        Keychain.secItemDeleteOverride = previousDelete
        Keychain.secItemUpdateOverride = previousUpdate
        XCTAssertEqual(Keychain.password(for: host), "new-secret")
    }

    /// Add reports a duplicate the default query cannot read. That record may
    /// be the iCloud copy. It must stay, and the save must fail closed.
    @MainActor
    func testKeychainDoesNotDeleteADuplicateTheDefaultQueryCannotRead() {
        let host = "keychain-hidden.\(UUID().uuidString).invalid"
        defer {
            Keychain.resetTestingOverrides()
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        var deletes = 0
        var widened = false
        Keychain.secItemUpdateOverride = { query, _ in
            if Self.queryWidensPastLocalItem(query) { widened = true }
            return errSecItemNotFound
        }
        Keychain.secItemDeleteOverride = { query in
            deletes += 1
            if Self.queryWidensPastLocalItem(query) { widened = true }
            return errSecSuccess
        }
        Keychain.secItemAddOverride = { _ in errSecDuplicateItem }
        XCTAssertFalse(Keychain.savePassword("replaced-secret", for: host))
        XCTAssertEqual(deletes, 0)
        XCTAssertFalse(widened)
    }

    /// The local data-protection item is updated where it sits. Nothing is deleted,
    /// so a failed follow-up write cannot leave the keychain empty.
    @MainActor
    func testKeychainUpdatesLocalDataProtectionItemWithoutDeleting() {
        let host = "keychain-local-dp.\(UUID().uuidString).invalid"
        defer {
            Keychain.resetTestingOverrides()
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        var localUpdates = 0
        var deletes = 0
        Keychain.secItemUpdateOverride = { query, _ in
            if Self.queryWidensPastLocalItem(query) { return errSecParam }
            if Self.isLocalDataProtectionQuery(query) {
                localUpdates += 1
                return errSecSuccess
            }
            return errSecItemNotFound
        }
        Keychain.secItemDeleteOverride = { _ in
            deletes += 1
            return errSecSuccess
        }
        Keychain.secItemAddOverride = { _ in errSecDuplicateItem }
        #if os(macOS)
        XCTAssertTrue(Keychain.savePassword("local-secret", for: host))
        XCTAssertEqual(localUpdates, 1)
        #else
        XCTAssertFalse(Keychain.savePassword("local-secret", for: host))
        XCTAssertEqual(localUpdates, 0)
        #endif
        XCTAssertEqual(deletes, 0)
    }

    /// The data-protection update and the following read must use the same
    /// query. A plain read still sees the previous value and must not win.
    @MainActor
    func testKeychainGetReadsTheDataProtectionItemSaveUpdated() {
        #if os(macOS)
        let host = "keychain-read-dp.\(UUID().uuidString).invalid"
        defer {
            Keychain.resetTestingOverrides()
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        var updated = false
        Keychain.secItemUpdateOverride = { query, _ in
            if Self.queryWidensPastLocalItem(query) { return errSecParam }
            if Self.isLocalDataProtectionQuery(query) {
                updated = true
                return errSecSuccess
            }
            return errSecItemNotFound
        }
        Keychain.secItemCopyMatchingOverride = { query, result in
            let value = (updated && Self.isLocalDataProtectionQuery(query)) ? "new-secret" : "old-secret"
            result?.pointee = Data(value.utf8) as CFData
            return errSecSuccess
        }
        Keychain.secItemDeleteOverride = { _ in errSecSuccess }
        XCTAssertTrue(Keychain.savePassword("new-secret", for: host))
        XCTAssertTrue(updated)
        XCTAssertEqual(Keychain.password(for: host), "new-secret")
        #endif
    }

    /// The local record was removed and the new write failed. The previous
    /// password has to be put back into that same keychain. On macOS a
    /// data-protection add that returns -34018 must not be the only restore
    /// path: an unsigned build and swift test have no entitlement for it.
    @MainActor
    func testKeychainRestoresLocalPasswordWhenReplacementAddFails() {
        let host = "keychain-restore.\(UUID().uuidString).invalid"
        defer {
            Keychain.resetTestingOverrides()
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        MockKeychainStorage.shared.install()
        XCTAssertTrue(Keychain.savePassword("old-secret", for: host))
        let previousAdd = Keychain.secItemAddOverride
        let previousDelete = Keychain.secItemDeleteOverride
        let previousCopy = Keychain.secItemCopyMatchingOverride
        var removedLocal = false
        var removedProtected = false
        Keychain.secItemUpdateOverride = { query, _ in
            if Self.queryWidensPastLocalItem(query) { return errSecParam }
            #if os(macOS)
            if Self.isLocalDataProtectionQuery(query) { return errSecMissingEntitlement }
            #endif
            return errSecItemNotFound
        }
        Keychain.secItemCopyMatchingOverride = { query, result in
            if Self.queryWidensPastLocalItem(query) { return errSecParam }
            #if os(macOS)
            if Self.isLocalDataProtectionQuery(query) { return errSecMissingEntitlement }
            #endif
            return previousCopy?(query, result) ?? errSecItemNotFound
        }
        Keychain.secItemDeleteOverride = { query in
            if Self.queryWidensPastLocalItem(query) { return errSecParam }
            #if os(macOS)
            if Self.isLocalDataProtectionQuery(query) {
                removedProtected = true
                return errSecMissingEntitlement
            }
            #endif
            removedLocal = true
            return previousDelete?(query) ?? errSecSuccess
        }
        Keychain.secItemAddOverride = { attributes in
            if Self.queryWidensPastLocalItem(attributes) { return errSecParam }
            #if os(macOS)
            if Self.isLocalDataProtectionQuery(attributes) { return errSecMissingEntitlement }
            #endif
            let data = (attributes as NSDictionary)[kSecValueData as String] as? Data
            if data == Data("new-secret".utf8) {
                return removedLocal ? errSecAuthFailed : errSecDuplicateItem
            }
            return previousAdd?(attributes) ?? errSecSuccess
        }
        XCTAssertFalse(Keychain.savePassword("new-secret", for: host))
        XCTAssertTrue(removedLocal, "the blocking local item is removed only after the first add collides")
        XCTAssertFalse(removedProtected)
        Keychain.secItemAddOverride = previousAdd
        Keychain.secItemDeleteOverride = previousDelete
        Keychain.secItemCopyMatchingOverride = previousCopy
        Keychain.secItemUpdateOverride = nil
        XCTAssertEqual(Keychain.password(for: host), "old-secret")
    }

    /// swift test and an unsigned Mac build cannot write the data-protection
    /// keychain. The new password still has to land in the legacy item.
    @MainActor
    func testKeychainMissingEntitlementWritesTheLegacyPassword() {
        #if os(macOS)
        let host = "keychain-34018.\(UUID().uuidString).invalid"
        defer {
            Keychain.resetTestingOverrides()
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        MockKeychainStorage.shared.install()
        XCTAssertTrue(Keychain.savePassword("old-secret", for: host))
        let previousAdd = Keychain.secItemAddOverride
        let previousDelete = Keychain.secItemDeleteOverride
        let previousCopy = Keychain.secItemCopyMatchingOverride
        var removedLocal = false
        var removedProtected = false
        Keychain.secItemUpdateOverride = { query, _ in
            if Self.queryWidensPastLocalItem(query) { return errSecParam }
            if Self.isLocalDataProtectionQuery(query) { return errSecMissingEntitlement }
            return errSecItemNotFound
        }
        Keychain.secItemCopyMatchingOverride = { query, result in
            if Self.queryWidensPastLocalItem(query) { return errSecParam }
            if Self.isLocalDataProtectionQuery(query) { return errSecMissingEntitlement }
            return previousCopy?(query, result) ?? errSecItemNotFound
        }
        Keychain.secItemDeleteOverride = { query in
            if Self.queryWidensPastLocalItem(query) { return errSecParam }
            if Self.isLocalDataProtectionQuery(query) {
                removedProtected = true
                return errSecMissingEntitlement
            }
            removedLocal = true
            return previousDelete?(query) ?? errSecSuccess
        }
        Keychain.secItemAddOverride = { attributes in
            if Self.queryWidensPastLocalItem(attributes) { return errSecParam }
            if Self.isLocalDataProtectionQuery(attributes) { return errSecMissingEntitlement }
            let data = (attributes as NSDictionary)[kSecValueData as String] as? Data
            if data == Data("new-secret".utf8), !removedLocal { return errSecDuplicateItem }
            return previousAdd?(attributes) ?? errSecSuccess
        }
        XCTAssertTrue(Keychain.savePassword("new-secret", for: host))
        XCTAssertTrue(removedLocal)
        XCTAssertFalse(removedProtected)
        Keychain.secItemAddOverride = previousAdd
        Keychain.secItemDeleteOverride = previousDelete
        Keychain.secItemCopyMatchingOverride = previousCopy
        Keychain.secItemUpdateOverride = nil
        XCTAssertEqual(Keychain.password(for: host), "new-secret")
        #endif
    }

    /// get() reads the data-protection item first. The backup for a legacy
    /// replace has to be the legacy bytes, or the old data-protection
    /// password is written over the item that was deleted.
    @MainActor
    func testKeychainBackupComesFromTheItemBeingDeleted() {
        #if os(macOS)
        let host = "keychain-backup.\(UUID().uuidString).invalid"
        defer {
            Keychain.resetTestingOverrides()
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        let protected = Data("protected-secret".utf8)
        let legacySecret = Data("legacy-secret".utf8)
        var legacy: Data? = legacySecret
        var deletedProtected = false
        var widened = false
        Keychain.secItemUpdateOverride = { query, _ in
            if Self.queryWidensPastLocalItem(query) {
                widened = true
                return errSecParam
            }
            if Self.isLocalDataProtectionQuery(query) { return errSecAuthFailed }
            return errSecDuplicateItem
        }
        Keychain.secItemCopyMatchingOverride = { query, result in
            if Self.queryWidensPastLocalItem(query) {
                widened = true
                return errSecParam
            }
            if Self.isLocalDataProtectionQuery(query) {
                result?.pointee = protected as CFData
                return errSecSuccess
            }
            guard let legacy else { return errSecItemNotFound }
            result?.pointee = legacy as CFData
            return errSecSuccess
        }
        Keychain.secItemDeleteOverride = { query in
            if Self.queryWidensPastLocalItem(query) {
                widened = true
                return errSecParam
            }
            if Self.isLocalDataProtectionQuery(query) {
                deletedProtected = true
                return errSecSuccess
            }
            legacy = nil
            return errSecSuccess
        }
        Keychain.secItemAddOverride = { attributes in
            if Self.queryWidensPastLocalItem(attributes) {
                widened = true
                return errSecParam
            }
            if Self.isLocalDataProtectionQuery(attributes) { return errSecDuplicateItem }
            if legacy != nil { return errSecDuplicateItem }
            let data = (attributes as NSDictionary)[kSecValueData as String] as? Data
            if data == Data("new-secret".utf8) { return errSecAuthFailed }
            legacy = data
            return errSecSuccess
        }
        XCTAssertFalse(Keychain.savePassword("new-secret", for: host))
        XCTAssertFalse(widened)
        XCTAssertFalse(deletedProtected)
        XCTAssertEqual(legacy, legacySecret)
        XCTAssertEqual(Keychain.password(for: host), "protected-secret")
        #endif
    }

    private static func queryWidensPastLocalItem(_ query: CFDictionary) -> Bool {
        let dict = query as NSDictionary
        guard let value = dict[kSecAttrSynchronizable as String] else { return false }
        if let text = value as? String {
            return text == (kSecAttrSynchronizableAny as String)
        }
        return false
    }

    private static func isLocalDataProtectionQuery(_ query: CFDictionary) -> Bool {
        let dict = query as NSDictionary
        if queryWidensPastLocalItem(query) { return false }
        let flag = dict[kSecUseDataProtectionKeychain as String]
        if let on = flag as? Bool { return on }
        if let number = flag as? NSNumber { return number.boolValue }
        return false
    }

    @MainActor
    func testConnectKeepsTheOldPasswordAndSaysSoWhenSaveFails() async {
        let host = "keychain-unsaved.invalid"
        let suiteName = "RouterPilotTests-keychain-unsaved-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let previousUpdate = Keychain.secItemUpdateOverride
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            Keychain.secItemUpdateOverride = previousUpdate
            Keychain.delete(for: host)
            UserDefaults.standard.removeObject(forKey: "routerPasswordRevision.\(host)")
        }
        MockKeychainStorage.shared.install()
        XCTAssertTrue(Keychain.savePassword("old-secret", for: host))
        let service = RouterService(defaults: defaults)
        service.host = host
        service.rememberPassword = true
        service.commandRunner = { _, command, _ in
            if command.contains("helper-current") || command.contains("pilot.sh") || command.contains("mkdir") {
                return SSHResult(code: 0, out: "helper-current\n", err: "")
            }
            return SSHResult(code: 0, out: "hostname=router\n", err: "")
        }
        Keychain.secItemUpdateOverride = { _, _ in errSecInteractionNotAllowed }
        await service.connect(with: "typed-secret")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(service.lastError, "Пароль не сохранён, связка ключей недоступна")
        Keychain.secItemUpdateOverride = previousUpdate
        XCTAssertEqual(Keychain.password(for: host), "old-secret")
    }

    @MainActor
    func testGuardedCancellationDuringSyncPendingDoesNotDropConnection() async {
        let service = RouterService()
        service.host = "guarded-cancel.invalid"
        service.connection = .connected

        let enteredSync = expectation(description: "syncPending safe-status started")

        service.commandRunner = { _, cmd, _ in
            if cmd.contains("safe-arm") {
                return SSHResult(code: 0, out: "armed\n", err: "")
            }
            if cmd.contains("set-hostname") {
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if cmd.contains("safe-status") {
                await MainActor.run { enteredSync.fulfill() }
                try await Task.sleep(for: .seconds(10))
                return SSHResult(code: 0, out: "armed=1\nremaining=85\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let task = Task { @MainActor in
            await service.setHostname("NewRouter")
        }
        await fulfillment(of: [enteredSync], timeout: 3.0)
        task.cancel()
        await task.value

        XCTAssertEqual(service.connection, .connected, "Cancelling during syncPending must not mark connection failed")
        XCTAssertNil(service.pendingConfirm, "Cancelling during syncPending must not fabricate a fallback PendingChange")
        if case .verifying = service.commandStage {
            XCTFail("commandStage must not stay stuck in .verifying after cancellation")
        }
    }

    @MainActor
    func testReloadAfterRollbackRunsForcedLoadSplitAndRestoresDevices() async {
        let service = RouterService()
        service.host = "rollback-split.invalid"
        service.connection = .connected
        service.pendingConfirm = PendingChange(titles: ["Forget device"], deadline: Date().addingTimeInterval(60))
        service.devices = []

        var commands: [String] = []
        service.commandRunner = { _, cmd, _ in
            await MainActor.run { commands.append(cmd) }
            if cmd.contains("safe-rollback") {
                return SSHResult(code: 0, out: "rolled_back=dhcp\n", err: "")
            }
            if cmd.contains("devices") {
                return SSHResult(code: 0, out: "192.168.1.50|aa:bb:cc:dd:ee:01|RestoredPhone|0|0|1|||restored-phone.local||||||\n", err: "")
            }
            if cmd.contains("domains") {
                return SSHResult(code: 0, out: "direct:example.org\n", err: "")
            }
            if cmd.contains("iface-list") {
                return SSHResult(code: 0, out: "[]", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        await service.revertPending()

        XCTAssertTrue(commands.contains(where: { $0.contains("devices") }), "reloadAfterRollback must invoke loadSplit(force: true)")
        XCTAssertTrue(commands.contains(where: { $0.contains("domains") }), "reloadAfterRollback must reload domain lists via loadSplit")
        XCTAssertEqual(service.devices.map(\.ip), ["192.168.1.50"])
        XCTAssertEqual(service.domains, ["example.org"])
    }

    @MainActor
    func testConnectFailureBeforeRefreshStillWarmsAndRedactsKeychainSecrets() async {
        let host = "pre-refresh-secret-\(UUID().uuidString).invalid"
        let routerSecret = "RouterPreRefreshSecret_42"
        let pppoeSecret = "InterfacePreRefreshSecret_84"
        defer {
            Keychain.delete(for: host)
            Keychain.deleteAllInterfacePasswords(for: host)
            SSHSessionPool.forgetHostKey(host: host)
        }

        XCTAssertTrue(Keychain.savePassword(routerSecret, for: host))
        XCTAssertTrue(Keychain.saveInterfacePassword(pppoeSecret, host: host, interface: "pppoe0"))

        let service = RouterService()
        service.selectRouter(host)
        service.rememberPassword = true
        // Clear in-memory status so connect fails before refresh() ever learns interfaces from the router.
        service.status = nil
        service.commandRunner = { _, _, _ in
            throw SSHError.failed("connect error leaking \(routerSecret) and \(pppoeSecret)")
        }

        await service.connect()

        XCTAssertTrue(service.allKnownSecrets().contains(routerSecret))
        XCTAssertTrue(service.allKnownSecrets().contains(pppoeSecret))

        if case .failed(let msg) = service.connection {
            XCTAssertFalse(msg.contains(routerSecret))
            XCTAssertFalse(msg.contains(pppoeSecret))
        } else {
            XCTFail("Expected failed connection")
        }

        for entry in service.activity {
            XCTAssertFalse(entry.title.contains(routerSecret))
            XCTAssertFalse(entry.detail.contains(routerSecret))
            XCTAssertFalse(entry.title.contains(pppoeSecret))
            XCTAssertFalse(entry.detail.contains(pppoeSecret))
        }
        for event in service.errorJournal {
            XCTAssertFalse(event.errorMessage.contains(routerSecret))
            XCTAssertFalse(event.errorMessage.contains(pppoeSecret))
        }
        let report = service.generateDiagnosticReport()
        XCTAssertFalse(report.connectionState.contains(routerSecret))
        XCTAssertFalse(report.connectionState.contains(pppoeSecret))
        XCTAssertFalse(report.exportableText.contains(routerSecret))
        XCTAssertFalse(report.exportableText.contains(pppoeSecret))
    }

    @MainActor
    func testTrustAndForgetHostKeyPurgeInterfacePasswordsAndRouterCache() {
        let host = "hostkey-purge-\(UUID().uuidString).invalid"
        let key1 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPurgeKeyMaterialOne00000000001"
        let key2 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPurgeKeyMaterialTwo00000000002"
        defer {
            SSHSessionPool.forgetHostKey(host: host)
            Keychain.delete(for: host)
            Keychain.deleteAllInterfacePasswords(for: host)
            RouterCache.remove(host: host)
        }

        let service = RouterService()
        service.selectRouter(host)

        // 1. Seed interfacePassword + RouterCache, then trustPresentedHostKey(key1) -> both must be purged.
        XCTAssertTrue(Keychain.savePassword("admin-pass", for: host))
        XCTAssertTrue(Keychain.saveInterfacePassword("pppoe-pass-1", host: host, interface: "wan"))
        var cache1 = RouterCache(helper: RouterHelperScript.version)
        cache1.store("status", "hostname=old-router\n")
        cache1.save(host: host)
        XCTAssertNotNil(RouterCache.load(host: host)["status"])

        _ = SSHSessionPool.recordPresentedHostKey(key1, host: host)
        XCTAssertTrue(service.trustPresentedHostKey(expectedKey: key1, for: host))
        XCTAssertNil(Keychain.password(for: host))
        XCTAssertNil(Keychain.interfacePassword(host: host, interface: "wan"))
        XCTAssertNil(RouterCache.load(host: host)["status"])

        // 2. Re-seed interfacePassword + RouterCache (plus a new key), then forgetHostKey -> both must be purged.
        XCTAssertTrue(Keychain.savePassword("admin-pass-2", for: host))
        XCTAssertTrue(Keychain.saveInterfacePassword("pppoe-pass-2", host: host, interface: "wan2"))
        var cache2 = RouterCache(helper: RouterHelperScript.version)
        cache2.store("status", "hostname=new-router\n")
        cache2.save(host: host)
        XCTAssertNotNil(RouterCache.load(host: host)["status"])
        _ = SSHSessionPool.recordPresentedHostKey(key2, host: host)

        service.forgetHostKey(for: host)
        XCTAssertNil(Keychain.password(for: host))
        XCTAssertNil(Keychain.interfacePassword(host: host, interface: "wan2"))
        XCTAssertNil(RouterCache.load(host: host)["status"])
    }

    @MainActor
    func testVPNApplyResultUsesInternalAlertAndActivityLog() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.commandRunner = { _, command, _ in
            if command.contains(" apply-key ") {
                return SSHResult(
                    code: 0,
                    out: "endpoint=153.76.144.41:6373\naddress=100.104.57.194/32\nhs_age=4\nhandshake=1\n",
                    err: ""
                )
            }
            if command.contains(" restart-vpn ") {
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let cfg = AWGConfig.parse("PrivateKey=test\nPublicKey=test\nAddress=100.104.57.194/32\nJc=4\nEndpoint=153.76.144.41:6373\n")
        await service.applyKey(cfg, to: "awg1", originalName: "awg1-us.conf")

        XCTAssertNil(service.lastError)
        XCTAssertEqual(service.commandDialog()?.kind, .success)
        XCTAssertEqual(
            service.lastSuccess,
            "VPN awg1 поднялся.\nСервер 153.76.144.41:6373, адрес 100.104.57.194/32."
        )
        let okEntry = service.activity.last { $0.kind == .ok }
        XCTAssertEqual(okEntry?.title, "VPN awg1 поднялся")
        XCTAssertTrue(okEntry?.detail.contains("153.76.144.41:6373") == true)
        XCTAssertTrue(okEntry?.detail.contains("100.104.57.194/32") == true)

        // Switching via useKey when there is no handshake yet still notifies internally without failing.
        service.commandRunner = { _, command, _ in
            if command.contains(" apply-key ") {
                return SSHResult(
                    code: 0,
                    out: "endpoint=78.17.26.32:6373\naddress=100.104.57.195/32\nhs_age=-1\nhandshake=0\n",
                    err: ""
                )
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        let saved = SavedKey(file: "awg1-east.conf", endpoint: "78.17.26.32:6373", address: "100.104.57.195/32", activeOn: [], modified: nil)
        await service.useKey(saved, on: "awg1")

        XCTAssertNil(service.lastError)
        XCTAssertEqual(service.commandDialog()?.kind, .success)
        XCTAssertTrue(service.lastSuccess?.contains("VPN awg1 не получил рукопожатие.") == true)
        XCTAssertTrue(service.lastSuccess?.contains("78.17.26.32:6373") == true)
        let infoEntry = service.activity.last { $0.kind == .info }
        XCTAssertEqual(infoEntry?.title, "VPN awg1 не получил рукопожатие")
        XCTAssertTrue(infoEntry?.detail.contains("78.17.26.32:6373") == true)

        // Restarting a vpn must not reuse the previous apply's endpoint/address.
        service.commandRunner = { _, command, _ in
            if command.contains(" restart-vpn ") {
                return SSHResult(code: 0, out: "handshake=1\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.restartVPN("awg0")
        XCTAssertEqual(service.lastSuccess, "Перезапуск awg0")
        XCTAssertEqual(service.activity.last?.title, "Перезапуск awg0")
    }

    func testRouterConnectFlowBlocksPasswordUntilVerifiedAndRoutesAllKeyVariants() {
        // 1. Awaiting response stays on .checking and blocks password entry.
        XCTAssertEqual(RouterConnectFlow.step(for: .awaitingResponse, currentStep: .checking), .checking)
        XCTAssertFalse(RouterConnectFlow.allowsPasswordEntry(step: .checking, hostStatus: .awaitingResponse))
        XCTAssertFalse(RouterConnectFlow.allowsPasswordEntry(step: .password, hostStatus: .awaitingResponse))

        // 2. Out-of-band updates while already on password or connecting preserve current step.
        XCTAssertEqual(RouterConnectFlow.step(for: .awaitingResponse, currentStep: .password), .password)
        XCTAssertEqual(RouterConnectFlow.step(for: .awaitingResponse, currentStep: .connecting), .connecting)
        XCTAssertEqual(RouterConnectFlow.step(for: .verified, currentStep: .connecting), .connecting)
        XCTAssertEqual(RouterConnectFlow.step(for: .unavailable("timeout"), currentStep: .connecting), .connecting)

        // 3. Variant 1: new or unapproved key routes to .newKey; password remains locked.
        XCTAssertEqual(RouterConnectFlow.step(for: .needsRegistration, currentStep: .checking), .newKey)
        XCTAssertEqual(RouterConnectFlow.step(for: .needsApproval, currentStep: .checking), .newKey)
        XCTAssertFalse(RouterConnectFlow.allowsPasswordEntry(step: .newKey, hostStatus: .needsRegistration))

        // 4. Variant 2: saved & matching key routes automatically to .keyVerified (then .password).
        XCTAssertEqual(RouterConnectFlow.step(for: .verified, currentStep: .checking), .keyVerified)
        XCTAssertEqual(RouterConnectFlow.step(for: .verified, currentStep: .keySaved(updated: false)), .keySaved(updated: false))
        XCTAssertEqual(RouterConnectFlow.step(for: .verified, currentStep: .keySaved(updated: true)), .keySaved(updated: true))
        XCTAssertEqual(RouterConnectFlow.step(for: .verified, currentStep: .password), .password)
        XCTAssertTrue(RouterConnectFlow.allowsPasswordEntry(step: .password, hostStatus: .verified))

        // 5. Variant 3: mismatched key routes to .keyMismatch, even if user was on .password, and blocks password entry.
        XCTAssertEqual(RouterConnectFlow.step(for: .differs, currentStep: .checking), .keyMismatch)
        XCTAssertEqual(RouterConnectFlow.step(for: .differs, currentStep: .password), .keyMismatch)
        XCTAssertEqual(RouterConnectFlow.step(for: .differs, currentStep: .keyCompare), .keyCompare)
        XCTAssertEqual(RouterConnectFlow.step(for: .verified, currentStep: .keyCompare), .keyCompare)
        XCTAssertFalse(RouterConnectFlow.allowsPasswordEntry(step: .keyMismatch, hostStatus: .differs))
        XCTAssertFalse(RouterConnectFlow.allowsPasswordEntry(step: .password, hostStatus: .differs))

        // 6. Unavailable host key routes to .keyUnavailable and blocks password entry.
        XCTAssertEqual(RouterConnectFlow.step(for: .unavailable("timeout"), currentStep: .checking), .keyUnavailable("timeout"))
        XCTAssertFalse(RouterConnectFlow.allowsPasswordEntry(step: .keyUnavailable("timeout"), hostStatus: .unavailable("timeout")))

        // 7. Animation pacing stays comfortably visible (>= 1 s) so the user sees the orb & checkmarks.
        XCTAssertGreaterThanOrEqual(RouterConnectFlow.minimumCheckingDuration, .seconds(1))
        XCTAssertGreaterThanOrEqual(RouterConnectFlow.checkmarkHoldDuration, .seconds(1))
        XCTAssertGreaterThanOrEqual(RouterConnectFlow.minimumConnectSettleDuration, .seconds(1))
        XCTAssertEqual(RouterConnectFlow.minimumConnectSettleDuration, .milliseconds(2500))
        XCTAssertEqual(RouterConnectFlow.postPasswordAnimationDuration, .milliseconds(2500))
    }

    func testThinkingOrbPureSwiftEngineProducesDotsForSolvingAndConnecting() {
        let solving = orbFrame(state: .solving, size: .px64, t: 0.5)
        XCTAssertFalse(solving.dots.isEmpty)

        let connecting = orbFrame(state: .connecting, size: .px64, t: 0.5)
        XCTAssertFalse(connecting.dots.isEmpty)
        XCTAssertFalse(connecting.lines.isEmpty)
    }

    @MainActor
    func testInitialStatusLoadingTracksFirstRefreshAndResetsAfterCompletion() async {
        let heldStatus = HeldReply()
        let service = RouterService()
        service.host = "192.168.1.1"
        service.rememberPassword = false
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("pilot.sh.ver") {
                return SSHResult(code: 0, out: "helper-current\n", err: "")
            }
            if cmd.hasSuffix(" status") {
                return await heldStatus.wait()
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let connectTask = Task { await service.connect(with: "secret123") }
        while !(await heldStatus.started) { await Task.yield() }

        XCTAssertEqual(service.connection, .connected)
        XCTAssertTrue(service.isInitialStatusLoading, "Workspace must wait for initial status refresh to avoid flashing empty state")

        await heldStatus.finish(SSHResult(code: 0, out: "hostname=router\n", err: ""))
        await connectTask.value

        XCTAssertFalse(service.isInitialStatusLoading)
        XCTAssertEqual(service.status?.hostname, "router")
    }

    @MainActor
    func testRouterNameIsRememberedAfterConnectionForConnectSheetHeader() async {
        let testHost = "192.168.10.252"
        let suiteName = "test.routername.remember.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        RouterCache.remove(host: testHost)
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
            RouterCache.remove(host: testHost)
        }

        let service = RouterService(defaults: customDefaults)
        service.rememberPassword = false
        service.selectRouter(testHost)

        // Before the first connection completes, no router name is known yet and key is not pinned.
        XCTAssertTrue(service.isFirstConnection(for: testHost))
        XCTAssertNil(service.routerName(for: testHost))
        XCTAssertEqual(service.connectSheetTitle(for: testHost), "Wi‑Fi роутер: \(testHost)")

        // First connection receives hostname from router status and user pins/trusts the key.
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("pilot.sh.ver") {
                return SSHResult(code: 0, out: "helper-current\n", err: "")
            }
            if cmd.hasSuffix(" status") {
                return SSHResult(code: 0, out: "hostname=HomeKeenetic\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.connect(with: "secret123")
        _ = Keychain.savePinnedHostKey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITESTKEY", for: testHost)
        _ = Keychain.setHostKeyApproved(true, for: testHost)

        XCTAssertFalse(service.isFirstConnection(for: testHost))
        XCTAssertEqual(service.routerName(for: testHost), "HomeKeenetic")
        XCTAssertEqual(service.connectSheetTitle(for: testHost), "Wi‑Fi роутер: HomeKeenetic")

        // Relaunching remembers the router name for subsequent logins.
        let relaunched = RouterService(defaults: customDefaults)
        XCTAssertFalse(relaunched.isFirstConnection(for: testHost))
        XCTAssertEqual(relaunched.routerName(for: testHost), "HomeKeenetic")
        XCTAssertEqual(relaunched.connectSheetTitle(for: testHost), "Wi‑Fi роутер: HomeKeenetic")

        // Removing the router clears the remembered name as well.
        relaunched.removeKnownHost(testHost)
        XCTAssertTrue(relaunched.isFirstConnection(for: testHost))
        XCTAssertNil(relaunched.routerName(for: testHost))
        XCTAssertEqual(relaunched.connectSheetTitle(for: testHost), "Wi‑Fi роутер: \(testHost)")
    }

    @MainActor
    func testRouterNamePrefersHardwareModelOverGenericOpenWrtFirmware() async {
        let testHost = "192.168.10.254"
        let suiteName = "test.generic.openwrt.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        RouterCache.remove(host: testHost)
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
            RouterCache.remove(host: testHost)
        }

        let service = RouterService(defaults: customDefaults)
        service.rememberPassword = false
        service.selectRouter(testHost)

        // 1. Generic firmware hostname "OpenWrt" is rejected as a router name.
        XCTAssertTrue(RouterService.isGenericRouterName("OpenWrt", host: testHost))
        XCTAssertTrue(RouterService.isGenericRouterName("openwrt.lan", host: testHost))
        XCTAssertTrue(RouterService.isGenericRouterName("ImmortalWrt", host: testHost))
        XCTAssertTrue(RouterService.isGenericRouterName(testHost, host: testHost))
        XCTAssertFalse(RouterService.isGenericRouterName("Keenetic Extra KN-1711", host: testHost))
        XCTAssertFalse(RouterService.isGenericRouterName("HomeKeenetic", host: testHost))

        // 2. If an older build previously saved "OpenWrt" into defaults, routerName purges it.
        customDefaults.set("OpenWrt", forKey: "routerName.\(testHost)")
        _ = Keychain.savePinnedHostKey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITESTKEY", for: testHost)
        _ = Keychain.setHostKeyApproved(true, for: testHost)
        customDefaults.set(true, forKey: "authorizedHost.\(testHost)")

        XCTAssertFalse(service.isFirstConnection(for: testHost))
        XCTAssertNil(service.routerName(for: testHost))
        XCTAssertNil(customDefaults.string(forKey: "routerName.\(testHost)"))
        XCTAssertEqual(service.connectSheetTitle(for: testHost), "Wi‑Fi роутер: \(testHost)")

        // 3. Status with hostname=OpenWrt does not set routerName.
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("pilot.sh.ver") {
                return SSHResult(code: 0, out: "helper-current\n", err: "")
            }
            if cmd.hasSuffix(" status") {
                return SSHResult(code: 0, out: "hostname=OpenWrt\n", err: "")
            }
            if cmd.hasSuffix(" settings") {
                return SSHResult(code: 0, out: "hostname=OpenWrt\n", err: "")
            }
            if cmd.hasSuffix(" caps") {
                return SSHResult(code: 0, out: "model=Keenetic Extra (KN-1711)\nfirmware=OpenWrt 23.05.2\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.connect(with: "secret123")
        await service.loadSettings(force: true)

        // Model is learned and preferred over "OpenWrt".
        XCTAssertEqual(service.routerName(for: testHost), "Keenetic Extra (KN-1711)")
        XCTAssertEqual(service.connectSheetTitle(for: testHost), "Wi‑Fi роутер: Keenetic Extra (KN-1711)")

        // 4. On app relaunch, cached model is loaded immediately before SSH connects.
        let relaunched = RouterService(defaults: customDefaults)
        XCTAssertFalse(relaunched.isFirstConnection(for: testHost))
        XCTAssertEqual(relaunched.routerName(for: testHost), "Keenetic Extra (KN-1711)")
        XCTAssertEqual(relaunched.connectSheetTitle(for: testHost), "Wi‑Fi роутер: Keenetic Extra (KN-1711)")
    }

    @MainActor
    func testInvalidPasswordFailsConnectionAndClearsStatusAndKeychain() async {
        let testHost = "192.168.10.253"
        let suiteName = "test.invalidpw.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        RouterCache.remove(host: testHost)
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
            RouterCache.remove(host: testHost)
        }

        let service = RouterService(defaults: customDefaults)
        service.host = testHost
        service.rememberPassword = true
        _ = Keychain.savePassword("saved-wrong-password", for: testHost)
        _ = Keychain.savePinnedHostKey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITESTKEY", for: testHost)
        _ = Keychain.setHostKeyApproved(true, for: testHost)

        // Seed a cached status on disk to ensure failed connect clears it and refuses workspace
        var cache = RouterCache(helper: RouterHelperScript.version)
        cache.store("status", "hostname=CachedRouter\n")
        cache.save(host: testHost)

        service.commandRunner = { _, _, _ in
            return SSHResult(code: 255, out: "", err: "Permission denied (publickey,password).", transportKind: .auth)
        }

        await service.connect(with: "badPassword123")

        XCTAssertEqual(service.connection, .failed("Неверный пароль"))
        XCTAssertNil(service.status, "Failed connection must clear status to prevent workspace admission")
        XCTAssertNil(service.password, "Failed password must be cleared")
        XCTAssertTrue(service.needsPassword)
        XCTAssertNil(Keychain.password(for: testHost), "Rejected password must be deleted from Keychain")
    }

    @MainActor
    func testFirstConnectionUntrustedHostKeyIsErasedOnExitWithoutAuth() {
        let testHost = "192.168.1.99"
        let suiteName = "test.firstconn.erase.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
        }

        let service = RouterService(defaults: customDefaults)
        service.host = testHost

        // User trusts presented host key during first connection
        let dummyKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFirstConnUntrustedKey00000000000"
        SSHSessionPool.recordPresentedHostKey(dummyKey, host: testHost)
        XCTAssertTrue(service.trustPresentedHostKey(expectedKey: dummyKey, for: testHost))
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: testHost), dummyKey)
        XCTAssertFalse(service.hasAuthorizedConnection(for: testHost))

        // Exiting without successful root authorization must erase the key
        service.forgetUntrustedHostKey(for: testHost)

        XCTAssertNil(SSHSessionPool.pinnedHostKey(host: testHost), "Untrusted host key must be erased if root authorization never succeeded")
        XCTAssertFalse(service.hasAuthorizedConnection(for: testHost))
        XCTAssertTrue(service.isFirstConnection(for: testHost))
    }

    @MainActor
    func testAuthorizedHostRetainsHostKeyOnSubsequentPasswordFailure() async {
        let testHost = "192.168.1.88"
        let suiteName = "test.authhost.retain.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
        }

        let service = RouterService(defaults: customDefaults)
        service.host = testHost

        let dummyKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAuthorizedHostKey000000000000"
        _ = Keychain.savePinnedHostKey(dummyKey, for: testHost)
        _ = Keychain.setHostKeyApproved(true, for: testHost)

        // 1. Initial successful connection: marks host as authorized
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("pilot.sh.ver") {
                return SSHResult(code: 0, out: "helper-current\n", err: "")
            }
            return SSHResult(code: 0, out: "hostname=HomeRouter\n", err: "")
        }
        await service.connect(with: "validPassword123")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertTrue(service.hasAuthorizedConnection(for: testHost))

        // 2. Disconnect and simulate entering wrong password later
        service.disconnect()
        service.commandRunner = { _, _, _ in
            return SSHResult(code: 255, out: "", err: "Permission denied (publickey,password).", transportKind: .auth)
        }
        await service.connect(with: "wrongPassword")
        XCTAssertEqual(service.connection, .failed("Неверный пароль"))

        // Exiting sheet/dialog must NOT erase the host key because it was previously authorized
        service.forgetUntrustedHostKey(for: testHost)
        XCTAssertEqual(SSHSessionPool.pinnedHostKey(host: testHost), dummyKey, "Previously authorized router must retain host key across bad password attempts")
        XCTAssertTrue(service.hasAuthorizedConnection(for: testHost))
    }

    @MainActor
    func testAutoConnectRequiresPriorAuthorizedConnection() {
        let testHost = "192.168.1.77"
        let suiteName = "test.autoconnect.auth.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
        }

        let pinned = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAutoConnectAuthGateKey0000000000"
        SSHSessionPool.recordPresentedHostKey(pinned, host: testHost)
        XCTAssertTrue(SSHSessionPool.pinPresented(host: testHost))
        XCTAssertTrue(Keychain.savePassword("saved-pass", for: testHost))

        let service = RouterService(defaults: customDefaults)
        service.host = testHost
        service.rememberPassword = true
        service.password = nil

        // Without prior authorization, canAutoConnect MUST be false
        XCTAssertFalse(service.hasAuthorizedConnection(for: testHost))
        XCTAssertFalse(service.canAutoConnect, "canAutoConnect must be false for an unauthenticated router")

        // Once authorized, canAutoConnect evaluates to true
        customDefaults.set(true, forKey: "authorizedHost.\(testHost)")
        XCTAssertTrue(service.hasAuthorizedConnection(for: testHost))
        XCTAssertTrue(service.canAutoConnect)
    }

    @MainActor
    func testWrongPasswordRepeatedAttemptsNeverAdmitWorkspace() async {
        let testHost = "192.168.1.66"
        let suiteName = "test.repeated.wrongpw.\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer {
            customDefaults.removePersistentDomain(forName: suiteName)
            SSHSessionPool.forgetHostKey(host: testHost)
            Keychain.delete(for: testHost)
            Keychain.deletePinnedHostKey(for: testHost)
            Keychain.setHostKeyApproved(false, for: testHost)
        }

        let service = RouterService(defaults: customDefaults)
        service.host = testHost
        _ = Keychain.savePinnedHostKey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIRepeatedAttemptKey0000", for: testHost)
        _ = Keychain.setHostKeyApproved(true, for: testHost)

        service.commandRunner = { _, _, _ in
            return SSHResult(code: 255, out: "", err: "Permission denied (publickey,password).", transportKind: .auth)
        }

        for attempt in 1...5 {
            await service.connect(with: "wrongPassword\(attempt)")
            XCTAssertEqual(service.connection, .failed("Неверный пароль"), "Attempt \(attempt) must fail")
            XCTAssertNil(service.status, "Attempt \(attempt) must not produce status")
            XCTAssertNil(service.settings, "Attempt \(attempt) must not produce settings")
            XCTAssertNil(service.password, "Attempt \(attempt) must clear typed password")
            XCTAssertFalse(service.connection == .connected, "Attempt \(attempt) must never admit workspace")
        }
    }

    func testRouterRootPhaseColdLaunchAndManualSheetIsolation() {
        // 1. Cold launch with saved session enters autoConnecting until initial status finishes.
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .disconnected,
                isConnectingInSheet: false,
                isSheetPresented: false,
                sheetOrigin: nil,
                isInitialStatusLoading: false,
                canAutoConnect: true,
                hasAuthorizedConnection: true,
                didStart: false,
                hostKeyChanged: false
            ),
            .autoConnecting
        )
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .connected,
                isConnectingInSheet: false,
                isSheetPresented: false,
                sheetOrigin: nil,
                isInitialStatusLoading: true,
                canAutoConnect: true,
                hasAuthorizedConnection: true,
                didStart: true,
                hostKeyChanged: false
            ),
            .autoConnecting
        )
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .connected,
                isConnectingInSheet: false,
                isSheetPresented: false,
                sheetOrigin: nil,
                isInitialStatusLoading: false,
                canAutoConnect: true,
                hasAuthorizedConnection: true,
                didStart: true,
                hostKeyChanged: false
            ),
            .workspace
        )

        // 2. First login inside sheet keeps routerSelection while connecting and during checkmark hold,
        //    then transitions cleanly to workspace once sheet dismissal begins (isConnectingInSheet == false).
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .connecting,
                isConnectingInSheet: true,
                isSheetPresented: true,
                sheetOrigin: .routerSelection,
                isInitialStatusLoading: false,
                canAutoConnect: false,
                hasAuthorizedConnection: false,
                didStart: true,
                hostKeyChanged: false
            ),
            .routerSelection
        )
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .connected,
                isConnectingInSheet: true,
                isSheetPresented: true,
                sheetOrigin: .routerSelection,
                isInitialStatusLoading: false,
                canAutoConnect: false,
                hasAuthorizedConnection: true,
                didStart: true,
                hostKeyChanged: false
            ),
            .routerSelection
        )
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .connected,
                isConnectingInSheet: false,
                isSheetPresented: true,
                sheetOrigin: .routerSelection,
                isInitialStatusLoading: false,
                canAutoConnect: false,
                hasAuthorizedConnection: true,
                didStart: true,
                hostKeyChanged: false
            ),
            .workspace
        )

        // 3. Switching to a previously authorized saved router in sheet (canAutoConnect == true)
        //    must NEVER trigger .autoConnecting underneath the sheet.
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .connecting,
                isConnectingInSheet: true,
                isSheetPresented: true,
                sheetOrigin: .routerSelection,
                isInitialStatusLoading: false,
                canAutoConnect: true,
                hasAuthorizedConnection: true,
                didStart: true,
                hostKeyChanged: false
            ),
            .routerSelection
        )
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .connected,
                isConnectingInSheet: true,
                isSheetPresented: true,
                sheetOrigin: .routerSelection,
                isInitialStatusLoading: true,
                canAutoConnect: true,
                hasAuthorizedConnection: true,
                didStart: true,
                hostKeyChanged: false
            ),
            .routerSelection
        )

        // 4. Wrong password for a previously authorized router inside the sheet keeps .routerSelection
        //    (never switches backdrop to .autoConnectFailed).
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .failed("Неверный пароль"),
                isConnectingInSheet: false,
                isSheetPresented: true,
                sheetOrigin: .routerSelection,
                isInitialStatusLoading: false,
                canAutoConnect: true,
                hasAuthorizedConnection: true,
                didStart: true,
                hostKeyChanged: false
            ),
            .routerSelection
        )

        // 5. Opening the retry sheet from AutoConnectFailedView preserves the .autoConnectFailed backdrop
        //    instead of snapping to .routerSelection or .autoConnecting.
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: .failed("Неверный пароль"),
                isConnectingInSheet: false,
                isSheetPresented: true,
                sheetOrigin: .autoConnectFailed,
                isInitialStatusLoading: false,
                canAutoConnect: true,
                hasAuthorizedConnection: true,
                didStart: true,
                hostKeyChanged: false
            ),
            .autoConnectFailed
        )
    }

    @MainActor
    func testDismissingLoginFailureDoesNotKeepTheRetryScreen() {
        let service = RouterService()
        service.connection = .failed("Неверный пароль")
        service.clearPresentedLoginFailure()
        XCTAssertEqual(service.connection, .disconnected)
        XCTAssertEqual(
            RouterRootPhase.resolve(
                connection: service.connection,
                isConnectingInSheet: false,
                isSheetPresented: false,
                sheetOrigin: nil,
                isInitialStatusLoading: false,
                canAutoConnect: false,
                hasAuthorizedConnection: true,
                didStart: true,
                hostKeyChanged: false
            ),
            .routerSelection
        )
    }

    @MainActor
    func testTodayTrafficUsesOnlyTheProviderInterface() {
        let service = RouterService()
        service.providerInterface = "wan"
        var report = UsageReport()
        let today = Date()
        report.daily["wan"] = [UsagePeriod(date: today, rx: 1_000, tx: 500)]
        report.daily["awg0"] = [UsagePeriod(date: today, rx: 4_000, tx: 4_000)]
        service.usage = report
        XCTAssertEqual(service.todayTrafficText, Format.bytes(1_500))
    }

    func testRouterConnectFlowConnectedStepStaysLocked() {
        XCTAssertEqual(RouterConnectFlow.step(for: .verified, currentStep: .connected), .connected)
        XCTAssertEqual(RouterConnectFlow.step(for: .awaitingResponse, currentStep: .connected), .connected)
        XCTAssertEqual(RouterConnectFlow.step(for: .differs, currentStep: .connected), .connected)
        XCTAssertEqual(RouterConnectFlow.step(for: .unavailable("timeout"), currentStep: .connected), .connected)
        XCTAssertFalse(RouterConnectFlow.allowsPasswordEntry(step: .connected, hostStatus: .verified))
        XCTAssertGreaterThanOrEqual(RouterConnectFlow.connectedCheckmarkHoldDuration, .milliseconds(500))
    }

    func testHDRDisplaySupportFollowsPotentialEDRHeadroom() {
        XCTAssertFalse(HDRDisplaySupport.supportsHDR(potentialEDRHeadroom: 0.0))
        XCTAssertFalse(HDRDisplaySupport.supportsHDR(potentialEDRHeadroom: 1.0))
        XCTAssertTrue(HDRDisplaySupport.supportsHDR(potentialEDRHeadroom: 2.0))
        XCTAssertTrue(HDRDisplaySupport.supportsHDR(potentialEDRHeadroom: 8.0))
    }

    @MainActor
    func testClientUsageRecordsErrorStateAndClearsOnRouterSwitch() async {
        let service = RouterService()
        service.host = "router-a.local"
        let device = LANDevice(ip: "192.168.1.30", mac: "aa:bb:cc:dd:ee:30", bypass: false, blocked: false, online: true)

        service.commandRunner = { _, _, _ in
            throw SSHError.failed("boom")
        }
        await service.loadClientUsage(for: device)
        if case .failed(let msg)? = service.clientUsageState(for: device) {
            XCTAssertFalse(msg.isEmpty)
        } else {
            XCTFail("Expected .failed state on SSH error")
        }

        service.commandRunner = { _, _, _ in
            SSHResult(code: 0, out: #"{"day":"20261201","mac":"aa:bb:cc:dd:ee:30","rx_total":1234,"tx_total":567,"wired":true,"partial":false,"history":[]}"#, err: "")
        }
        await service.loadClientUsage(for: device)
        XCTAssertEqual(service.clientUsage(for: device)?.rx_total, 1234)
        if case .loaded(let resp)? = service.clientUsageState(for: device) {
            XCTAssertEqual(resp.tx_total, 567)
        } else {
            XCTFail("Expected .loaded state after retry")
        }

        service.host = "router-b.local"
        XCTAssertNil(service.clientUsage(for: device))
        XCTAssertNil(service.clientUsageState(for: device))
    }

    @MainActor
    func testSaveDomainListsSupportsBuiltinExceptions() async {
        final class StdinCapture: @unchecked Sendable { var text: String? }
        let service = RouterService()
        service.host = "router-a.local"
        let capture = StdinCapture()
        service.commandRunner = { _, cmd, stdinData in
            if cmd.contains("set-domains"), let stdinData {
                capture.text = String(data: stdinData, encoding: .utf8)
                return SSHResult(code: 0, out: "ok\nsources_saved=1\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        await service.saveDomainLists(
            direct: ["ya.ru"],
            vpn: ["example.org", "ya.ru"],
            builtin: ["custom.ru", "198.51.100.0/24"]
        )

        let payload = try? XCTUnwrap(capture.text)
        XCTAssertNotNil(payload)
        XCTAssertTrue(payload?.contains("builtin_managed=1") ?? false)
        XCTAssertTrue(payload?.contains("builtin=custom.ru") ?? false)
        XCTAssertTrue(payload?.contains("builtin=198.51.100.0/24") ?? false)
        XCTAssertEqual(service.domains, ["ya.ru"])
        XCTAssertEqual(service.vpnDomains, ["example.org"])
        XCTAssertEqual(service.builtinDomains, ["custom.ru", "198.51.100.0/24"])
    }

    @MainActor
    func testApplyDomainsReadsZoneFileWithoutExpandingSubnets() {
        let service = RouterService()
        service.applyDomains("""
        direct:example.org
        zone_file:ru.zone|direct|8664|1
        zone_file:../../etc/passwd|direct|1|1
        zone_file:ru.zone|direct|nope|1
        zone_file:ru.zone|sideways|3|1
        """)
        XCTAssertEqual(service.domains, ["example.org"])
        XCTAssertEqual(service.routingZoneFiles.count, 1)
        XCTAssertEqual(service.routingZoneFiles[0].name, "ru.zone")
        XCTAssertEqual(service.routingZoneFiles[0].target, "direct")
        XCTAssertEqual(service.routingZoneFiles[0].count, 8664)
        XCTAssertTrue(service.routingZoneFiles[0].active)
        let summary = service.routingZoneFiles[0].summary
        XCTAssertEqual(summary.filter(\.isNumber), "8664", summary)
        XCTAssertTrue(summary.hasSuffix(" подсетей · работает") || summary.hasSuffix(" подсети · работает"), summary)
        XCTAssertFalse(summary.contains("напрямую"), summary)
    }

    @MainActor
    func testApplyDomainsReadsNameFileWithoutExpandingNames() {
        let service = RouterService()
        service.applyDomains("""
        direct:example.org
        name_file:svc-telegram|vpn|12|1
        name_file:../etc/passwd|vpn|1|1
        name_file:svc-telegram|vpn|nope|1
        zone_file:ru-aggregated.zone|direct|4|1
        """)
        XCTAssertEqual(service.domains, ["example.org"])
        XCTAssertEqual(service.routingNameFiles.count, 1)
        XCTAssertEqual(service.routingNameFiles[0].name, "svc-telegram")
        XCTAssertEqual(service.routingNameFiles[0].target, "vpn")
        XCTAssertEqual(service.routingNameFiles[0].count, 12)
        XCTAssertTrue(service.routingNameFiles[0].active)
        let merged = RouteListFile.merge(
            zones: service.routingZoneFiles,
            names: service.routingNameFiles,
            target: "vpn"
        )
        XCTAssertEqual(merged.map(\.name), ["svc-telegram"])
        XCTAssertEqual(merged[0].nameCount, 12)
        XCTAssertEqual(merged[0].prefixCount, 0)
    }

    @MainActor
    func testSaveDomainListsAndApplyDomainsRoundtripImportedRuleSources() async {
        final class StdinCapture: @unchecked Sendable { var text: String? }
        let service = RouterService()
        service.host = "router-a.local"
        let capture = StdinCapture()
        service.commandRunner = { _, cmd, stdinData in
            if cmd.contains("set-domains"), let stdinData {
                capture.text = String(data: stdinData, encoding: .utf8)
                return SSHResult(code: 0, out: "ok\nsources_saved=1\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let source = ImportedRuleSource(
            id: "vpn_01",
            target: "vpn",
            kind: "file",
            name: "youtube.json",
            importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            entries: ["youtube.com", "googlevideo.com", "removed.invalid"]
        )
        await service.saveDomainLists(
            direct: ["ya.ru"],
            vpn: ["youtube.com", "googlevideo.com"],
            builtin: [],
            sources: [source]
        )

        let payload = capture.text ?? ""
        XCTAssertTrue(payload.contains("sources_managed=1"))
        XCTAssertTrue(payload.contains("source_meta=vpn_01|vpn|file|youtube.json|1700000000"))
        XCTAssertTrue(payload.contains("source_entry=vpn_01|youtube.com"))
        XCTAssertFalse(payload.contains("removed.invalid"))
        XCTAssertEqual(service.ruleSources.first?.entries, ["youtube.com", "googlevideo.com"])

        service.applyDomains("""
        direct:ya.ru
        vpn:youtube.com
        source_meta:vpn_01|vpn|file|youtube.json|1700000000
        source_entry:vpn_01|youtube.com
        """)
        XCTAssertEqual(service.ruleSources.count, 1)
        XCTAssertEqual(service.ruleSources.first?.name, "youtube.json")
        XCTAssertEqual(service.ruleSources.first?.entries, ["youtube.com"])
    }

    @MainActor
    func testSaveDomainListsFailsWhenHelperDoesNotSupportRuleSources() async {
        let service = RouterService()
        service.host = "router-a.local"
        // Simulate old helper returning bare "ok\n" without `sources_saved=1`.
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("set-domains") {
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let source = ImportedRuleSource(
            id: "dir_01",
            target: "direct",
            kind: "file",
            name: "list.txt",
            entries: ["ya.ru"]
        )
        let ok = await service.saveDomainLists(direct: ["ya.ru"], vpn: [], builtin: [], sources: [source])
        XCTAssertFalse(ok)
        XCTAssertNotNil(service.lastError)
        XCTAssertTrue(service.ruleSources.isEmpty)
    }

    @MainActor
    func testApplyKeyAndUseKeySkipExportKeyForNewInterfaceAndEmptySlot() async {
        final class CommandLog: @unchecked Sendable { var commands: [String] = [] }
        let service = RouterService()
        service.host = "router-a.local"
        let log = CommandLog()
        service.commandRunner = { _, cmd, _ in
            log.commands.append(cmd)
            if cmd.contains(" apply-key ") {
                return SSHResult(code: 0, out: "endpoint=192.0.2.1:51820\naddress=10.0.0.2/32\nhs_age=5\nhandshake=1\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let cfg = AWGConfig.parse("PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\nPublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\nAddress = 10.0.0.2/32\nJc = 4\nEndpoint = 192.0.2.1:51820\n")
        let created = await service.applyKey(cfg, to: "awg2", originalName: "new.conf", isNewInterface: true)
        XCTAssertTrue(created)
        XCTAssertFalse(log.commands.contains { $0.contains("export-key") }, "Create flow must never call export-key")

        // Empty/unconfigured vpn slot on VPNs screen (`awg1`, `present == false`) also skips export-key
        log.commands.removeAll()
        service.status = RouterStatus(
            vpns: [
                VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "1.1.1.1:1", address: "10.0.0.1/32", handshakeAge: 5, probeOK: true, probeAnswered: true, pingMs: 5, rx: "0 B", tx: "0 B"),
                VPNStatus(id: "awg1", role: "Дополнительный", present: false, endpoint: "", address: "", handshakeAge: nil, probeOK: false, probeAnswered: false, pingMs: nil, rx: "0 B", tx: "0 B"),
            ],
            interfaces: [NetworkInterfaceInfo(name: "lan", isUp: true, proto: "static")]
        )
        let saved = SavedKey(file: "backup.conf", endpoint: "192.0.2.2:51820", address: "10.0.0.3/32", activeOn: [], modified: nil)
        let switched = await service.useKey(saved, on: "awg1")
        XCTAssertTrue(switched)
        XCTAssertFalse(log.commands.contains { $0.contains("export-key") })
    }

    @MainActor
    func testCustomRoutingScriptsParsedAndNotified() {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.status = RouterStatus.parse("hostname=Router\nvpns=\nvpns_missing=1\n")
        service.mergeHealth("cron=1\nvpns=\nvpns_missing=1\ncustom_scripts=/etc/vpnsplit/route.sh,/etc/vpnsplit/tunnel-routes.sh\n")
        XCTAssertEqual(
            service.status?.customRoutingScripts,
            ["/etc/vpnsplit/route.sh", "/etc/vpnsplit/tunnel-routes.sh"]
        )
        XCTAssertTrue(service.activity.contains {
            $0.detail.contains("/etc/vpnsplit/route.sh")
        })
    }

    @MainActor
    func testDomainRulesDisabledFlagSyncsInHealthAndDomains() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.status = RouterStatus.parse("hostname=Router\nvpns=\nvpns_missing=1\n")

        service.mergeHealth("cron=1\nvpns=\nvpns_missing=1\ndomain_rules_disabled=1\n")
        XCTAssertEqual(service.status?.domainRulesDisabled, true)
        XCTAssertEqual(service.dnsmasqSupportsNftset, false)

        service.commandRunner = { _, cmd, _ in
            if cmd.contains("domains") {
                return SSHResult(
                    code: 0,
                    out: "direct:ya.ru\ndirect:203.0.113.10\nname_file:telegram|vpn|1|0\ndnsmasq_nftset=0\ndomain_rules_disabled=1\n",
                    err: ""
                )
            }
            return SSHResult(code: 0, out: "", err: "")
        }
        await service.loadSplit(force: true)
        XCTAssertEqual(service.domains, ["ya.ru", "203.0.113.10"])
        XCTAssertEqual(service.routingNameFiles.first?.active, false)
        XCTAssertEqual(service.status?.domainRulesDisabled, true)

        service.mergeHealth("cron=1\nvpns=\nvpns_missing=1\ndomain_rules_disabled=0\n")
        XCTAssertEqual(service.status?.domainRulesDisabled, false)
    }

    @MainActor
    func testCustomScriptsBannerDismissalPerRouterAndFileChangeReappearance() {
        let suiteName = "test.custom.scripts.banner.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = RouterService(defaults: defaults)
        service.host = "192.0.2.1"
        service.connection = .connected
        service.status = RouterStatus.parse(
            "hostname=RouterA\nvpns=\nvpns_missing=1\ncustom_scripts=/etc/vpnsplit/route.sh\ncustom_scripts_sig=sigA1\n"
        )
        XCTAssertEqual(service.visibleCustomRoutingScripts, ["/etc/vpnsplit/route.sh"])

        // "Keep Mine" hides the banner for this router.
        service.dismissCustomRoutingScriptsBanner()
        XCTAssertEqual(service.visibleCustomRoutingScripts, [])

        // Another router with the same files/signature still shows the banner.
        service.host = "198.51.100.1"
        service.connection = .connected
        service.status = RouterStatus.parse(
            "hostname=RouterB\nvpns=\nvpns_missing=1\ncustom_scripts=/etc/vpnsplit/route.sh\ncustom_scripts_sig=sigA1\n"
        )
        XCTAssertEqual(service.visibleCustomRoutingScripts, ["/etc/vpnsplit/route.sh"])

        // Switching back to RouterA keeps it hidden while files remain unchanged.
        service.host = "192.0.2.1"
        service.connection = .connected
        service.status = RouterStatus.parse(
            "hostname=RouterA\nvpns=\nvpns_missing=1\ncustom_scripts=/etc/vpnsplit/route.sh\ncustom_scripts_sig=sigA1\n"
        )
        XCTAssertEqual(service.visibleCustomRoutingScripts, [])

        // Changing file content (signature) on RouterA brings the banner back.
        service.mergeHealth(
            "cron=1\nvpns=\nvpns_missing=1\ncustom_scripts=/etc/vpnsplit/route.sh\ncustom_scripts_sig=sigA2\n"
        )
        XCTAssertEqual(service.visibleCustomRoutingScripts, ["/etc/vpnsplit/route.sh"])

        // Re-dismiss, then clear custom_scripts (matches template); if custom script reappears later, banner shows.
        service.dismissCustomRoutingScriptsBanner()
        XCTAssertEqual(service.visibleCustomRoutingScripts, [])
        service.mergeHealth("cron=1\nvpns=\nvpns_missing=1\n")
        XCTAssertEqual(service.visibleCustomRoutingScripts, [])
        service.mergeHealth(
            "cron=1\nvpns=\nvpns_missing=1\ncustom_scripts=/etc/vpnsplit/route.sh\ncustom_scripts_sig=sigA2\n"
        )
        XCTAssertEqual(service.visibleCustomRoutingScripts, ["/etc/vpnsplit/route.sh"])
    }

    @MainActor
    func testUpgradeCustomRoutingScriptsSafeApplyAndRollback() async {
        XCTAssertTrue(SSHClient.isMutatingHelperCommand(SSHClient.helperCommand + " upgrade-scripts"))

        let suiteName = "test.custom.scripts.upgrade.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = RouterService(defaults: defaults)
        service.host = "192.0.2.1"
        service.connection = .connected
        service.status = RouterStatus.parse(
            "hostname=Router\nvpns=\nvpns_missing=1\ncustom_scripts=/etc/vpnsplit/route.sh,/etc/vpnsplit/tunnel-routes.sh,/etc/hotplug.d/iface/30-pc-bypass\ncustom_scripts_sig=old1\n"
        )

        let devHeader = "BY\t192.0.2.50 198.51.100.60\n192.0.2.50|aa:bb:cc:dd:ee:01|laptop|1|0|1||0||lan1|||||\n198.51.100.60|aa:bb:cc:dd:ee:02|phone|1|0|1||0||wifi5|||||\n"
        var commands: [String] = []
        var safeArmed = false
        var rolledBack = false

        service.commandRunner = { _, cmd, _ in
            commands.append(cmd)
            if cmd.contains("safe-arm") {
                safeArmed = true
                rolledBack = false
                return SSHResult(code: 0, out: "remaining=90\n", err: "")
            }
            if cmd.contains("upgrade-scripts") {
                return SSHResult(
                    code: 0,
                    out: "upgraded=/etc/vpnsplit/route.sh,/etc/vpnsplit/tunnel-routes.sh,/etc/hotplug.d/iface/30-pc-bypass\ncustom_scripts=\ncustom_scripts_sig=\nprimary_ep=192.0.2.10\nbackup_ep=198.51.100.20\nbypass_ips=192.0.2.50 198.51.100.60\n",
                    err: ""
                )
            }
            if cmd.contains("safe-status") {
                return SSHResult(
                    code: 0,
                    out: safeArmed ? "armed=1\nremaining=88\ntitle=Скрипты маршрутизации\n" : "armed=0\n",
                    err: ""
                )
            }
            if cmd.contains("devices") {
                return SSHResult(code: 0, out: devHeader, err: "")
            }
            if cmd.contains("safe-confirm") {
                safeArmed = false
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if cmd.contains("safe-rollback") {
                safeArmed = false
                rolledBack = true
                return SSHResult(code: 0, out: "rolled_back=scripts\n", err: "")
            }
            if cmd.contains("health") {
                let cs = rolledBack
                    ? "custom_scripts=/etc/vpnsplit/route.sh,/etc/vpnsplit/tunnel-routes.sh,/etc/hotplug.d/iface/30-pc-bypass\ncustom_scripts_sig=old1\n"
                    : ""
                return SSHResult(code: 0, out: "cron=1\nvpns=\nvpns_missing=1\n" + cs, err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let ok = await service.upgradeCustomRoutingScripts()
        XCTAssertTrue(ok)
        XCTAssertTrue(commands.contains { $0.contains("safe-arm") && $0.contains("scripts") })
        XCTAssertTrue(commands.contains { $0.contains("upgrade-scripts") })
        XCTAssertNotNil(service.pendingConfirm)
        XCTAssertEqual(service.visibleCustomRoutingScripts, [])
        XCTAssertEqual(service.devices.filter(\.bypass).map(\.ip), ["192.0.2.50", "198.51.100.60"])

        await service.confirmPending()
        XCTAssertTrue(commands.contains { $0.contains("safe-confirm") })
        XCTAssertNil(service.pendingConfirm)
        XCTAssertEqual(service.visibleCustomRoutingScripts, [])

        // Now verify rollback brings back custom_scripts and banner visibility.
        service.mergeHealth(
            "cron=1\nvpns=\nvpns_missing=1\ncustom_scripts=/etc/vpnsplit/route.sh,/etc/vpnsplit/tunnel-routes.sh,/etc/hotplug.d/iface/30-pc-bypass\ncustom_scripts_sig=old1\n"
        )
        XCTAssertEqual(service.visibleCustomRoutingScripts.count, 3)

        let ok2 = await service.upgradeCustomRoutingScripts()
        XCTAssertTrue(ok2)
        XCTAssertEqual(service.visibleCustomRoutingScripts, [])

        await service.revertPending()
        XCTAssertTrue(commands.contains { $0.contains("safe-rollback") })
        XCTAssertNil(service.pendingConfirm)
        XCTAssertEqual(
            service.visibleCustomRoutingScripts,
            ["/etc/vpnsplit/route.sh", "/etc/vpnsplit/tunnel-routes.sh", "/etc/hotplug.d/iface/30-pc-bypass"]
        )
    }
}

private final class CancelProbe: @unchecked Sendable {
    var started = false
    var cancelled = false
}
