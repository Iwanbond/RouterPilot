import XCTest
@testable import RouterPilotKit
@testable import RouterPilotSSH
import NIOCore

private actor HeldReply {
    private var reply: CheckedContinuation<SSHResult, Never>?
    var started: Bool { reply != nil }
    func wait() async -> SSHResult { await withCheckedContinuation { reply = $0 } }
    func finish(_ result: SSHResult) { reply?.resume(returning: result); reply = nil }
}

final class SessionRegressionTests: XCTestCase {
    @MainActor
    func testFullModeRequiresPolicyConfirmationAndActiveTunnel() async {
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
        service.commandRunner = { _, _, _ in SSHResult(code: 0, out: "mode=full\nstate=wan\n", err: "") }
        await service.setMode(.full)
        XCTAssertNil(service.lastError)
        XCTAssertNil(service.lastSuccess)
        XCTAssertEqual(service.modeApply, .applying)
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
            service.commandRunner = { _, _, _ in await held.wait() }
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
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "explicitlyDisconnected.\(host)"))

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
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "explicitlyDisconnected.\(host)"))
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
            Keychain.resetTestingOverrides()
            Keychain.delete(for: host)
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
            Keychain.resetTestingOverrides()
            Keychain.delete(for: host)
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
                // Poll 1: 1 bad probe (ru_probe down)
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=10\nprobe_mtime=1001\nprobe_ru=0\nprobe_ru_addr=1.1.1.1\n", err: "")
            } else if pollCount == 2 {
                // Poll 2: 2 bad probes -> triggers linkNote and alert
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=12\nprobe_mtime=1002\nprobe_ru=0\nprobe_ru_addr=1.1.1.1\n", err: "")
            } else if pollCount == 3 {
                // Poll 3: stale probe (probe_age > 120s) -> streak cleared, banner removed, no recovery alert
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=135\nprobe_mtime=1003\nprobe_ru=0\nprobe_ru_addr=1.1.1.1\n", err: "")
            } else {
                // Poll 4: fresh probe with internet restored -> triggers recovery alert
                return SSHResult(code: 0, out: "hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=5\nprobe_mtime=1004\nprobe_ru=1\nprobe_ru_addr=1.1.1.1\n", err: "")
            }
        }

        // Poll 1: 1st bad probe
        await service.pollHealth()
        XCTAssertNil(service.linkNote)
        XCTAssertTrue(postedAlerts.isEmpty)

        // Poll 2: 2nd bad probe -> linkNote appears and "У роутера нет интернета" alert is posted
        await service.pollHealth()
        XCTAssertNotNil(service.linkNote)
        XCTAssertTrue(service.linkNote?.contains("молчит 1.1.1.1") == true)
        XCTAssertEqual(postedAlerts, ["У роутера нет интернета"])
        XCTAssertEqual(UserDefaults.standard.string(forKey: "localAlertKind"), "internet")

        // Poll 3: Stale probe (> 120s) -> linkNote cleared, NO false recovery alert sent
        await service.pollHealth()
        XCTAssertNil(service.linkNote, "Stale probe should clear linkNote")
        XCTAssertEqual(postedAlerts, ["У роутера нет интернета"], "Stale probe must not post recovery alert")
        XCTAssertNotEqual(UserDefaults.standard.string(forKey: "localAlertKind"), "ok", "Alert state must not reset to ok on stale probe")

        // Poll 4: Fresh probe with recovery -> recovery alert is delivered
        await service.pollHealth()
        XCTAssertNil(service.linkNote)
        XCTAssertEqual(postedAlerts, ["У роутера нет интернета", "Интернет роутера снова есть"])
        XCTAssertEqual(UserDefaults.standard.string(forKey: "localAlertKind"), "ok")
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
}
