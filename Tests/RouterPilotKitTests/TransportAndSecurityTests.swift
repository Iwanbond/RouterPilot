import XCTest
@testable import RouterPilotKit
@testable import RouterPilotSSH

final class TransportAndSecurityTests: XCTestCase {
    func testSSHClientQuoteHandlesTrailingNewline() {
        XCTAssertEqual(SSHClient.quote("plain-arg_1.2"), "plain-arg_1.2")
        XCTAssertEqual(SSHClient.quote("arg\n"), "'arg\n'")
        XCTAssertEqual(SSHClient.quote("a'b"), "'a'\\''b'")
        XCTAssertEqual(SSHClient.quote(""), "''")
    }

    func testSSHClientLaneAllowlistBlocksRedirectionsAndVariables() {
        let prefix = SSHClient.helperCommand
        XCTAssertTrue(SSHClient.isCommandAllowed("\(prefix) health", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) health > /tmp/x", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) health < /tmp/x", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) health $HOME", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) health\r", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) stats $FOO", lane: "stats"))
    }

    func testSSHClientShouldRetryBlocksMutatingSubcommandsAfterStart() {
        let startedTimeout = SSHResult(
            code: 255,
            out: "",
            err: "Connection timed out",
            transportKind: .timeout,
            commandMayHaveStarted: true
        )
        let prefix = SSHClient.helperCommand
        for sub in ["set-dns", "set-domains", "iface-set", "ctl-set", "delete-key", "restart-tunnel", "reboot", "safe-confirm", "safe-rollback", "update-zapret"] {
            XCTAssertFalse(
                SSHClient.shouldRetry(command: "\(prefix) \(sub)", result: startedTimeout, retry: true),
                "Expected \(sub) not to retry when commandMayHaveStarted is true"
            )
        }
        // 2-arg iface-state mutates `/tmp/pilot-ifaces`; 0-arg iface-state is read-only.
        XCTAssertFalse(SSHClient.shouldRetry(command: "\(prefix) iface-state 192.168.1.1 wan", result: startedTimeout, retry: true))
        XCTAssertTrue(SSHClient.shouldRetry(command: "\(prefix) iface-state", result: startedTimeout, retry: true))
    }

    func testSSHSessionPoolTimeoutPreservesActiveChannelWhenOthersInFlight() {
        let timeout = SSHSessionPool.execOutcome(SSHTransportError.timeout)
        XCTAssertTrue(timeout.timeout)
        XCTAssertFalse(SSHSessionPool.shouldCloseConnection(outcome: timeout, channelActive: true, othersInFlight: true))
        XCTAssertTrue(SSHSessionPool.shouldCloseConnection(outcome: timeout, channelActive: true, othersInFlight: false))
        XCTAssertTrue(SSHSessionPool.shouldCloseConnection(outcome: timeout, channelActive: false, othersInFlight: true))
    }

    func testErrorSanitizerHandlesQuotedSpacesURLUserinfoAndLongestFirst() {
        let sample = """
        uci set network.wan.password='my secret pass'
        option password plainsecret
        curl https://admin:topsecret@example.com/list.txt
        Authorization: Bearer abc123==
        passphrase="hello, world; 123"
        """
        let clean = ErrorSanitizer.sanitize(sample, knownSecrets: ["pass", "password123"])
        XCTAssertFalse(clean.contains("my secret pass"))
        XCTAssertFalse(clean.contains("plainsecret"))
        XCTAssertFalse(clean.contains("topsecret"))
        XCTAssertFalse(clean.contains("abc123=="))
        XCTAssertFalse(clean.contains("hello, world; 123"))
        XCTAssertTrue(clean.contains("https://admin:(hidden)@example.com/list.txt"))

        let ordered = ErrorSanitizer.sanitize("failed with password123", knownSecrets: ["pass", "password123"])
        XCTAssertEqual(ordered, "failed with (hidden)")
    }

    func testErrorSanitizerRedactsJSONKeyValuePairsAndLANDeviceLogIsSafe() {
        let jsonSample = #"{"password":"json-secret-1","auth_token": "tok \"esc\" 99",'secret':'sq-val',"pass":98765,"router_key":"rk-42"}"#
        let clean = ErrorSanitizer.sanitize(jsonSample)
        XCTAssertFalse(clean.contains("json-secret-1"))
        XCTAssertFalse(clean.contains("tok "))
        XCTAssertFalse(clean.contains("sq-val"))
        XCTAssertFalse(clean.contains("98765"))
        XCTAssertFalse(clean.contains("rk-42"))

        let malformed = "bad|line|password=RawSecret99"
        XCTAssertTrue(LANDevice.parse(malformed).isEmpty)
        let summary = LANDevice.malformedLineLogSummary(fieldCount: 3, lineLength: malformed.count)
        XCTAssertTrue(summary.contains("fields=3"))
        XCTAssertTrue(summary.contains("length=\(malformed.count)"))
        XCTAssertFalse(summary.contains("RawSecret99"))
    }

    func testRulesImporterRejectsSSRFAndUserinfoURLs() {
        let blocked = [
            "http://example.com/rules.txt",
            "https://user:pass@example.com/rules.txt",
            "https://localhost/rules.txt",
            "https://router.local/rules.txt",
            "https://127.0.0.1/rules.txt",
            "https://10.0.0.1/rules.txt",
            "https://172.16.5.1/rules.txt",
            "https://192.168.1.1/rules.txt",
            "https://169.254.169.254/latest/meta-data",
            "https://[::1]/rules.txt",
            "https://[fe80::1]/rules.txt",
            "https://[fc00::1]/rules.txt",
        ]
        for raw in blocked {
            let url = URL(string: raw)!
            XCTAssertFalse(RulesImporter.isAllowedRemoteURL(url), "Should block \(raw)")
        }
        XCTAssertTrue(RulesImporter.isAllowedRemoteURL(URL(string: "https://raw.githubusercontent.com/org/repo/main/list.txt")!))
    }

    @MainActor
    func testKnownSecretsRedactedFromActivityConnectionAndDiagnosticReport() async {
        let host = "redact-live-\(UUID().uuidString).invalid"
        let routerSecret = "RouterAdminSecret_9182"
        let pppoeSecret = "PPPoELinkSecret_7364"
        defer {
            Keychain.delete(for: host)
            Keychain.removeInterfacePassword(host: host, interface: "wan")
        }

        _ = Keychain.savePassword(routerSecret, for: host)
        _ = Keychain.saveInterfacePassword(pppoeSecret, host: host, interface: "wan")

        let service = RouterService()
        service.selectRouter(host)
        service.status = RouterStatus(
            interfaces: [NetworkInterfaceInfo(name: "wan", device: "eth0", isUp: true, proto: "pppoe")]
        )
        service.warmKnownSecrets()
        for _ in 0..<50 {
            let current = service.allKnownSecrets()
            if current.contains(routerSecret) && current.contains(pppoeSecret) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let secrets = service.allKnownSecrets()
        XCTAssertTrue(secrets.contains(routerSecret))
        XCTAssertTrue(secrets.contains(pppoeSecret))

        service.connection = .connected
        service.commandRunner = { _, _, _ in
            SSHResult(
                code: 255,
                out: "",
                err: "ssh failed for \(routerSecret) while configuring wan with \(pppoeSecret)"
            )
        }

        // pollHealth() reaches healthFailures >= 2
        await service.pollHealth()
        await service.pollHealth()

        if case .failed(let why) = service.connection {
            XCTAssertFalse(why.contains(routerSecret), "connection failed text leaked router secret")
            XCTAssertFalse(why.contains(pppoeSecret), "connection failed text leaked PPPoE secret")
        } else {
            XCTFail("Expected .failed connection")
        }

        for entry in service.activity {
            XCTAssertFalse(entry.title.contains(routerSecret), "activity title leaked router secret")
            XCTAssertFalse(entry.detail.contains(routerSecret), "activity detail leaked router secret")
            XCTAssertFalse(entry.title.contains(pppoeSecret), "activity title leaked PPPoE secret")
            XCTAssertFalse(entry.detail.contains(pppoeSecret), "activity detail leaked PPPoE secret")
        }

        let report = service.generateDiagnosticReport()
        XCTAssertFalse(report.connectionState.contains(routerSecret))
        XCTAssertFalse(report.connectionState.contains(pppoeSecret))
        XCTAssertFalse(report.exportableText.contains(routerSecret))
        XCTAssertFalse(report.exportableText.contains(pppoeSecret))
    }

    func testWidgetSnapshotStoreAvoidsUserDefaultsDuplicateWhenFileAvailable() throws {
        let suiteName = "widget-snapshot-test-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to allocate UserDefaults suite")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("widget-snap-\(UUID().uuidString)", isDirectory: true)
        let fileURL = tempDir.appendingPathComponent("widget-snapshot.json")
        defer {
            WidgetSnapshotStore.resetTestingState()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Seed stale duplicate in UserDefaults and verify save(to file) removes it.
        defaults.set(Data("stale-dup".utf8), forKey: "widgetSnapshot.v1")
        WidgetSnapshotStore.defaultsOverride = defaults
        WidgetSnapshotStore.fileURLOverride = fileURL

        let snap = WidgetSnapshot(
            updatedAt: Date(),
            hostname: "router.invalid",
            vpnHeadline: "туннель работает",
            model: "AX6000",
            firmware: "OpenWrt",
            country: "Нидерланды",
            onlineText: "3",
            busyWiFi: nil,
            fromCache: false,
            todayTraffic: "1.2 ГБ"
        )
        WidgetSnapshotStore.save(snap)

        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertNil(defaults.data(forKey: "widgetSnapshot.v1"), "When App Group file is written, no UserDefaults duplicate must remain")

        WidgetSnapshotStore.resetInMemoryCacheForTesting()
        let loaded = WidgetSnapshotStore.load()
        XCTAssertEqual(loaded.hostname, "router.invalid")
        XCTAssertEqual(loaded.todayTraffic, "1.2 ГБ")

        // When container fileURL is unavailable, UserDefaults fallback still works.
        WidgetSnapshotStore.resetInMemoryCacheForTesting()
        WidgetSnapshotStore.fileURLOverride = nil
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID) == nil {
            WidgetSnapshotStore.save(snap)
            XCTAssertNotNil(defaults.data(forKey: "widgetSnapshot.v1"))
        }
    }
}
