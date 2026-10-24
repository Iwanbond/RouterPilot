import XCTest
@testable import RouterPilotKit

private actor HeldReply {
    private var reply: CheckedContinuation<SSHResult, Never>?
    var started: Bool { reply != nil }
    func wait() async -> SSHResult { await withCheckedContinuation { reply = $0 } }
    func finish(_ result: SSHResult) { reply?.resume(returning: result); reply = nil }
}

final class SessionRegressionTests: XCTestCase {
    @MainActor
    func testConnectingWithoutHelperOnlyReadsCapabilities() async {
        let service = RouterService()
        service.host = "read-only-\(UUID().uuidString).invalid"
        var commands: [(String, Data?)] = []
        service.commandRunner = { _, command, data in
            commands.append((command, data))
            let script = String(decoding: data ?? Data(), as: UTF8.self)
            if script.contains("routerpilot-capability-fingerprint") {
                return SSHResult(code: 0, out: "fingerprint-1\n", err: "")
            }
            if script.contains("routerpilot-capability-probe") {
                return SSHResult(code: 0, out: "routerpilot_probe=1\nopenwrt=1\nhelper=0\ninternet=1\nwifi=1\nlan=1\n", err: "")
            }
            if script.contains("routerpilot-port-probe") {
                return SSHResult(code: 0, out: "lan1|0|\nlan2|1|1000\n", err: "")
            }
            return SSHResult(code: 1, out: "", err: "Unexpected command")
        }
        await service.connect(with: "")
        XCTAssertEqual(service.connection, .connected)
        XCTAssertEqual(service.capabilities?.helperInstalled, .unavailable)
        XCTAssertEqual(commands.count, 3)
        XCTAssertEqual(service.ports.map(\.name), ["lan1", "lan2"])
        XCTAssertTrue(commands.allSatisfy { $0.0 == "sh -s" })
        XCTAssertTrue(commands.allSatisfy { data in
            let script = String(decoding: data.1 ?? Data(), as: UTF8.self)
            return !script.contains("mkdir -p") && !script.contains("uci commit")
        })
        service.disconnect()
    }

    @MainActor
    func testFullModeRequiresPolicyConfirmationAndActiveTunnel() async {
        for reply in ["state=awg0\n", "mode=auto\nstate=awg0\n", "mode=full\nstate=wan\n"] {
            let service = RouterService()
            service.commandRunner = { _, _, _ in SSHResult(code: 0, out: reply, err: "") }
            await service.setMode(.full)
            XCTAssertNotNil(service.lastError)
            XCTAssertNil(service.lastSuccess)
        }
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
        service.connection = .connected
        service.helperReady = true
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
            service.host = "audit-\(UUID().uuidString).invalid"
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
}
