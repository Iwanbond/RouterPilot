import XCTest
@testable import RouterPilotKit
@testable import RouterPilotSSH

final class DemoModeTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "RouterPilot.DemoModeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        DemoMode.isOfflineActive = false
        Keychain.resetTestingOverrides()
        Keychain.resetSessionCache()
    }

    override func tearDown() {
        DemoMode.isOfflineActive = false
        Keychain.resetTestingOverrides()
        Keychain.resetSessionCache()
        if !suiteName.isEmpty {
            defaults.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        super.tearDown()
    }

    @MainActor
    private func makeService() -> RouterService {
        let s = RouterService(defaults: defaults)
        s.interfaceApplyProgressHold = 0
        return s
    }

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = 0
        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        func increment() {
            lock.lock()
            _value += 1
            lock.unlock()
        }
    }

    // MARK: - 1. Address Validation & Localization

    func testAddressValidationAllowsDemoTriggerAndRejectsInvalidIPs() {
        XCTAssertTrue(DemoMode.isValidRouterAddress("10.1.1.300"))
        XCTAssertTrue(DemoMode.isValidRouterAddress("  10.1.1.300  "))
        XCTAssertTrue(DemoMode.isDemoHost("10.1.1.300"))

        // Other invalid IPv4 strings must remain rejected.
        for invalid in [
            "",
            "   ",
            "10.1.1.301",
            "10.1.1.256",
            "192.168.1.999",
            "999.999.999.999",
            "10.1.1",
            "10.1.1.1.1",
            "192.168..1",
            "http://192.168.1.1",
            "192.168.1.1/admin",
            "root@192.168.1.1",
            "192.168.1.1 22",
        ] {
            XCTAssertFalse(DemoMode.isValidRouterAddress(invalid), "Expected '\(invalid)' to be rejected")
        }

        // Real IPv4, IPv6, and RFC hostnames remain accepted.
        for valid in [
            "192.168.1.1",
            "192.168.8.1",
            "10.0.0.1",
            "openwrt.lan",
            "flint2.local",
            "router-home",
            "fe80::1",
            "[2001:db8::1]",
        ] {
            XCTAssertTrue(DemoMode.isValidRouterAddress(valid), "Expected '\(valid)' to be accepted")
        }
    }

    func testDemoBadgeLocalizesRUAndEN() {
        XCTAssertEqual(L("Демо"), "Демо")
        XCTAssertEqual(L("Демо-режим"), "Демо-режим")
        XCTAssertEqual(L("Выйти из демо"), "Выйти из демо")

        RouterPilotLocalization.withLocale(Locale(identifier: "en")) {
            XCTAssertEqual(L("Демо"), "Demo")
            XCTAssertEqual(L("Демо-режим"), "Demo Mode")
            XCTAssertEqual(L("Выйти из демо"), "Exit Demo")
        }
    }

    // MARK: - 2. Login, Wrong Password Rejection & Realistic Router Profile

    @MainActor
    func testDemoLoginSuccessAndWrongPasswordRejection() async {
        let service = makeService()
        service.selectRouter(DemoMode.host)
        XCTAssertEqual(service.hostStatus(for: DemoMode.host), .verified)

        // Wrong passwords must be rejected cleanly.
        for badPassword in ["wrong", "trevor", "TREVOR", "123456", ""] {
            await service.connect(with: badPassword)
            XCTAssertFalse(service.isDemoMode, "Wrong password '\(badPassword)' must not start Demo Mode")
            XCTAssertFalse(DemoMode.isOfflineActive)
            if case .failed = service.connection {
                // expected
            } else {
                XCTFail("Expected .failed for wrong password '\(badPassword)', got \(service.connection)")
            }
        }

        // Exact demo credentials start Demo Mode.
        await service.connect(with: DemoMode.password)
        defer { service.exitDemoMode() }

        XCTAssertTrue(service.isDemoMode)
        XCTAssertTrue(DemoMode.isOfflineActive)
        XCTAssertEqual(service.connection, .connected)
        XCTAssertNil(service.password, "Demo password must not be retained")

        // Verify GL.iNet Flint 2 (GL-MT6000) on OpenWrt 25.12.
        let settings = try? XCTUnwrap(service.settings)
        XCTAssertEqual(settings?.model, "GL.iNet GL-MT6000")
        XCTAssertTrue(settings?.firmware.contains("OpenWrt 25.12") == true)
        XCTAssertEqual(settings?.radios.count, 2)
        XCTAssertEqual(settings?.radios.first(where: { $0.band == "2g" })?.ssid, "HomeNet")
        XCTAssertEqual(settings?.radios.first(where: { $0.band == "5g" })?.ssid, "HomeNet_5G")

        // Verify wired LAN and both Wi-Fi bands have realistic synthetic devices.
        let names = Set(service.devices.map(\.displayName))
        for expected in [
            "Apple TV", "PlayStation 5", "Home NAS", "Desktop PC",
            "MacBook Air", "iPhone", "iPad Air",
            "Smart Lamp", "Robot Vacuum", "Printer",
        ] {
            XCTAssertTrue(names.contains(expected), "Missing demo device '\(expected)' in \(names)")
        }
        XCTAssertTrue(service.devices.allSatisfy { $0.mac.lowercased().hasPrefix("02:") })
        XCTAssertTrue(service.devices.contains { $0.isWired && $0.online })
        XCTAssertTrue(service.devices.contains { $0.link == "wifi0" && $0.online })
        XCTAssertTrue(service.devices.contains { $0.link == "wifi1" && $0.online })

        // Verify VPNs & interfaces exist with synthetic RFC 5737 documentation addresses.
        let status = try? XCTUnwrap(service.status)
        XCTAssertEqual(status?.vpns.count, 2)
        XCTAssertTrue(status?.vpns.contains(where: { $0.id == "awg_eu" && $0.alive }) == true)
        XCTAssertTrue(status?.vpns.contains(where: { $0.id == "wg_backup" && $0.alive }) == true)
        XCTAssertTrue(status?.interfaces.contains(where: { $0.name == "wan" && $0.ipAddress == "203.0.113.10" }) == true)
        XCTAssertTrue(status?.interfaces.contains(where: { $0.name == "lan" && $0.protection.isActiveSession }) == true)
        let cmdCount = await service.demoExecutedCommandsCount
        XCTAssertGreaterThan(cmdCount, 0)
    }

    // MARK: - 3. Zero Network, Keychain & Real Profile Isolation

    @MainActor
    func testDemoModeIsolationFromNetworkKeychainAndRealProfiles() async throws {
        // Seed a pre-existing real router profile in UserDefaults.
        defaults.set("192.168.1.1", forKey: "routerHost")
        defaults.set(["192.168.1.1"], forKey: "knownRouterHosts")
        defaults.set(true, forKey: "authorizedHost.192.168.1.1")
        defaults.set(true, forKey: "rememberPassword")

        let service = makeService()
        XCTAssertEqual(service.host, "192.168.1.1")
        XCTAssertEqual(service.knownHosts, ["192.168.1.1"])

        let keychainReads = AtomicCounter()
        let keychainWrites = AtomicCounter()
        let keychainUpdates = AtomicCounter()
        let keychainDeletes = AtomicCounter()
        var probeNetworkCalls = 0

        Keychain.secItemCopyMatchingOverride = { _, _ in
            keychainReads.increment()
            return errSecItemNotFound
        }
        Keychain.secItemAddOverride = { _ in
            keychainWrites.increment()
            return errSecSuccess
        }
        Keychain.secItemUpdateOverride = { _, _ in
            keychainUpdates.increment()
            return errSecSuccess
        }
        Keychain.secItemDeleteOverride = { _ in
            keychainDeletes.increment()
            return errSecSuccess
        }
        service.probeHostKeyRunner = { _ in
            probeNetworkCalls += 1
            return nil
        }

        // Probe + bad password + good password + offline lookups + exit.
        service.selectRouter(DemoMode.host)
        await service.probeHostKey(for: DemoMode.host, force: true)
        await service.connect(with: "wrong-pass")
        await service.connect(with: DemoMode.password)

        XCTAssertTrue(service.isDemoMode)
        XCTAssertEqual(probeNetworkCalls, 0, "Demo Mode must never probe SSH over the network")
        XCTAssertEqual(keychainReads.value, 0, "Demo Mode must never read Keychain")
        XCTAssertEqual(keychainWrites.value, 0, "Demo Mode must never write Keychain")
        XCTAssertEqual(keychainUpdates.value, 0, "Demo Mode must never update Keychain")
        XCTAssertEqual(keychainDeletes.value, 0, "Demo Mode must never delete Keychain")

        // Verify offline geo-IP, offline route catalog, and blocked URL downloads.
        let country = await ExitCountry.lookup("198.51.100.42")
        XCTAssertEqual(country?.code, "NL")
        let catalog = try await RouteCatalog.loadIndex()
        XCTAssertFalse(catalog.isEmpty)
        do {
            _ = try await RulesImporter.download(from: "https://example.com/rules.txt")
            XCTFail("RulesImporter must block outbound HTTP in Demo Mode")
        } catch let err as RulesImportError {
            if case .downloadFailed = err {
                // expected offline block
            } else {
                XCTFail("Unexpected RulesImportError: \(err)")
            }
        }

        // Verify UserDefaults and knownHosts remain completely clean of 10.1.1.300 / Trevor.
        XCTAssertEqual(defaults.string(forKey: "routerHost"), "192.168.1.1")
        XCTAssertEqual(service.knownHosts, ["192.168.1.1"])
        XCTAssertFalse(defaults.bool(forKey: "authorizedHost.\(DemoMode.host)"))
        XCTAssertNil(defaults.object(forKey: "rememberPassword.\(DemoMode.host)"))
        XCTAssertNil(defaults.object(forKey: "routerName.\(DemoMode.host)"))
        XCTAssertNil(defaults.object(forKey: "explicitlyDisconnected.\(DemoMode.host)"))

        // Mutate hostname in demo, then exit and verify real profile restoration + clean restart.
        await service.setHostname("DemoEdited")
        await service.confirmPending()
        XCTAssertEqual(service.settings?.hostname, "DemoEdited")

        service.exitDemoMode()
        XCTAssertFalse(service.isDemoMode)
        XCTAssertFalse(DemoMode.isOfflineActive)
        XCTAssertEqual(service.connection, .disconnected)
        XCTAssertEqual(service.host, "192.168.1.1")
        XCTAssertEqual(service.knownHosts, ["192.168.1.1"])
        XCTAssertFalse(service.canAutoConnect, "Exiting Demo Mode must return to router selection")

        // Re-entering Demo Mode must start completely clean.
        service.selectRouter(DemoMode.host)
        await service.connect(with: DemoMode.password)
        defer { service.exitDemoMode() }
        XCTAssertEqual(service.settings?.hostname, DemoMode.defaultHostname)
        XCTAssertEqual(keychainWrites.value + keychainUpdates.value + keychainDeletes.value, 0)
    }

    // MARK: - 4. Six-Month History & Live Growth

    @MainActor
    func testSixMonthTrafficHistoryAndLiveCounterGrowth() async throws {
        let service = makeService()
        service.selectRouter(DemoMode.host)
        await service.connect(with: DemoMode.password)
        defer { service.exitDemoMode() }

        let usage = try XCTUnwrap(service.usage)
        let wanDaily = try XCTUnwrap(usage.daily["wan"])
        let wanMonthly = try XCTUnwrap(usage.monthly["wan"])

        // At least 6 months of daily & monthly history.
        XCTAssertGreaterThanOrEqual(wanDaily.count, 180, "Expected >= 180 days of history")
        XCTAssertGreaterThanOrEqual(wanMonthly.count, 6, "Expected >= 6 months of history")

        // Completed past months should match a realistic home profile (~700–1000 GB/month).
        let giB = 1_073_741_824.0
        let completedMonths = wanMonthly.dropLast()
        XCTAssertGreaterThanOrEqual(completedMonths.count, 5)
        for month in completedMonths {
            let gb = Double(month.total) / giB
            XCTAssertGreaterThanOrEqual(gb, 700.0, "Month total \(gb) GB too low for 700–1000 GB home profile")
            XCTAssertLessThanOrEqual(gb, 1000.0, "Month total \(gb) GB too high for 700–1000 GB home profile")
        }

        // Check per-device 6-month history & logical volume ranking.
        let appleTV = try XCTUnwrap(service.devices.first { $0.displayName == "Apple TV" })
        let macBook = try XCTUnwrap(service.devices.first { $0.displayName == "MacBook Air" })
        let smartLamp = try XCTUnwrap(service.devices.first { $0.displayName == "Smart Lamp" })

        await service.loadClientUsage(for: appleTV)
        await service.loadClientUsage(for: macBook)
        await service.loadClientUsage(for: smartLamp)

        let tvUsage = try XCTUnwrap(service.clientUsage(for: appleTV))
        let macUsage = try XCTUnwrap(service.clientUsage(for: macBook))
        let lampUsage = try XCTUnwrap(service.clientUsage(for: smartLamp))

        XCTAssertGreaterThanOrEqual(tvUsage.history.count, 180)
        XCTAssertGreaterThanOrEqual(tvUsage.monthly.count, 6)
        XCTAssertGreaterThanOrEqual(macUsage.monthly.count, 6)
        XCTAssertGreaterThanOrEqual(lampUsage.monthly.count, 6)

        let tvTotal = tvUsage.monthly.reduce(UInt64(0)) { $0 + $1.rx_total + $1.tx_total }
        let macTotal = macUsage.monthly.reduce(UInt64(0)) { $0 + $1.rx_total + $1.tx_total }
        let lampTotal = lampUsage.monthly.reduce(UInt64(0)) { $0 + $1.rx_total + $1.tx_total }
        XCTAssertGreaterThan(tvTotal, macTotal, "Apple TV should consume more traffic than MacBook Air")
        XCTAssertGreaterThan(macTotal, lampTotal, "MacBook Air should consume more traffic than Smart Lamp")

        // Verify live speed/load charts are pre-populated and counters strictly grow on stats ticks.
        let initialRatesCount = service.rates.count
        XCTAssertGreaterThanOrEqual(initialRatesCount, 20)
        let todayBefore = try XCTUnwrap(usage.daily["wan"]?.last?.total)
        let tvTodayBefore = (tvUsage.rx_total ?? 0) + (tvUsage.tx_total ?? 0)

        await service.sampleStats(at: Date().addingTimeInterval(3))

        XCTAssertGreaterThan(service.rates.count, initialRatesCount)
        let todayAfter = try XCTUnwrap(service.usage?.daily["wan"]?.last?.total)
        XCTAssertGreaterThan(todayAfter, todayBefore, "Today's WAN consumption must grow live")
        let tvAfterUsage = try XCTUnwrap(service.clientUsage(for: appleTV))
        let tvTodayAfter = (tvAfterUsage.rx_total ?? 0) + (tvAfterUsage.tx_total ?? 0)
        XCTAssertGreaterThan(tvTodayAfter, tvTodayBefore, "Loaded device consumption must grow live")
    }

    // MARK: - 5. End-to-End Interactive In-Memory Mutations

    @MainActor
    func testEndToEndInteractiveMutationsInDemoMode() async throws {
        let service = makeService()
        service.selectRouter(DemoMode.host)
        await service.connect(with: DemoMode.password)
        defer { service.exitDemoMode() }

        // 1. Toggle VPN down and back up, plus add and delete a VPN config.
        let downOK = await service.ifaceDown("awg_eu")
        XCTAssertTrue(downOK)
        XCTAssertEqual(service.status?.vpns.first(where: { $0.id == "awg_eu" })?.present, false)
        let upOK = await service.ifaceUp("awg_eu")
        XCTAssertTrue(upOK)
        XCTAssertEqual(service.status?.vpns.first(where: { $0.id == "awg_eu" })?.present, true)

        let demoConfRaw = """
        [Interface]
        PrivateKey = kP2vR5mN8xL1qT4wY7zB0dF3hJ6kM9nP2rS5uV8xY0A=
        Address = 10.66.77.2/32
        DNS = 1.1.1.1
        MTU = 1280
        Jc = 4
        Jmin = 40
        Jmax = 70
        S1 = 24
        S2 = 40
        H1 = 111222333
        H2 = 222333444
        H3 = 333444555
        H4 = 444555666

        [Peer]
        PublicKey = mQ4wS6pN9yM2rU5xZ8aC1eG4iK7lN0oQ3sT6vW9yA1B=
        AllowedIPs = 0.0.0.0/0
        Endpoint = 198.51.100.88:51820
        PersistentKeepalive = 25
        """
        let parsedConf = AWGConfig.parse(demoConfRaw)
        XCTAssertTrue(parsedConf.isComplete, "Demo AWG config must parse cleanly: \(parsedConf.problems)")
        let initialKeyCount = service.savedKeys.count
        await service.saveKeyOnly(parsedConf, originalName: "demo-test.conf")
        XCTAssertEqual(service.savedKeys.count, initialKeyCount + 1)
        let addedKey = try XCTUnwrap(service.savedKeys.first { $0.file.hasPrefix("demo-test-") })
        await service.deleteKey(addedKey)
        XCTAssertEqual(service.savedKeys.count, initialKeyCount)

        // 2. Switch routing modes: full -> direct -> auto.
        await service.setMode(.full)
        XCTAssertEqual(service.status?.fullVPN, true)
        await service.setMode(.direct)
        XCTAssertEqual(service.status?.activePath, "direct")
        await service.setMode(.auto)
        XCTAssertEqual(service.status?.fullVPN, false)
        XCTAssertEqual(service.status?.activePath, "awg_eu")

        // 3. Create and delete a network interface (with Safe Apply confirm).
        let created = await service.createInterface(name: "guest0", params: [
            "proto": "static",
            "device": "lan4",
            "ipaddr": "192.168.20.1",
            "netmask": "255.255.255.0",
            "zone": "guest",
            "enabled": "1",
        ])
        XCTAssertTrue(created)
        // Wait briefly for the interface apply-watch to settle to .ready.
        for _ in 0..<20 {
            if case .ready = service.interfaceApplyWatch?.mark { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await service.confirmPending()
        XCTAssertTrue(service.status?.interfaces.contains(where: { $0.name == "guest0" }) == true)

        let deleted = await service.ifaceDelete("guest0")
        XCTAssertTrue(deleted)
        await service.confirmPending()
        XCTAssertFalse(service.status?.interfaces.contains(where: { $0.name == "guest0" }) == true)

        // 4. Wi-Fi edit + Safe Apply confirm + Safe Apply rollback + air scan.
        var radio5G = try XCTUnwrap(service.settings?.radios.first(where: { $0.band == "5g" }))
        radio5G.ssid = "HomeNet_5G_Pro"
        radio5G.channel = "44"
        await service.saveWiFi(radio5G)
        await service.confirmPending()
        XCTAssertEqual(service.settings?.radios.first(where: { $0.band == "5g" })?.ssid, "HomeNet_5G_Pro")
        XCTAssertEqual(service.settings?.radios.first(where: { $0.band == "5g" })?.channel, "44")

        // Test rollback restores previous Wi-Fi SSID.
        var revertedRadio = try XCTUnwrap(service.settings?.radios.first(where: { $0.band == "5g" }))
        revertedRadio.ssid = "ShouldRollback"
        await service.saveWiFi(revertedRadio)
        XCTAssertEqual(service.settings?.radios.first(where: { $0.band == "5g" })?.ssid, "ShouldRollback")
        await service.revertPending()
        XCTAssertEqual(service.settings?.radios.first(where: { $0.band == "5g" })?.ssid, "HomeNet_5G_Pro")

        await service.scanAir(radio: 1)
        let air5G = try XCTUnwrap(service.air?.radios.first(where: { $0.id == 1 }))
        XCTAssertGreaterThanOrEqual(air5G.neighbours.count, 3)

        // 5. Routing rules & DNS & system settings.
        let rulesSaved = await service.saveDomainLists(
            direct: ["bank.example", "my-direct.example"],
            vpn: ["streaming.example", "my-vpn.example"]
        )
        XCTAssertTrue(rulesSaved)
        await service.confirmPending()
        XCTAssertTrue(service.domains.contains("my-direct.example"))
        XCTAssertTrue(service.vpnDomains.contains("my-vpn.example"))

        await service.saveDNS(ru: ["77.88.8.8"], global: ["9.9.9.9"], redirect53: false)
        await service.confirmPending()
        XCTAssertEqual(service.dns?.global, ["9.9.9.9"])
        XCTAssertEqual(service.dns?.redirect53, false)

        await service.setLEDs(false)
        XCTAssertEqual(service.settings?.ledsOn, false)

        await service.setRebootSchedule(RebootSchedule(enabled: true, hour: 3, minute: 15, weekday: 1))
        XCTAssertEqual(service.settings?.reboot.hour, 3)
        XCTAssertEqual(service.settings?.reboot.minute, 15)

        // 6. Diagnostics reflect live rules and return realistic output.
        let rawVPNCheck = await service.checkPath("my-vpn.example")
        let vpnCheck = try XCTUnwrap(rawVPNCheck)
        XCTAssertTrue(vpnCheck.resolved)
        XCTAssertEqual(vpnCheck.hits.first?.verdict, "vpn-list")

        let rawDirectCheck = await service.checkPath("my-direct.example")
        let directCheck = try XCTUnwrap(rawDirectCheck)
        XCTAssertTrue(directCheck.resolved)
        XCTAssertEqual(directCheck.hits.first?.verdict, "direct-list")

        let rawPingOut = await service.diagnose("ping", host: "streaming.example", via: "")
        let pingOut = try XCTUnwrap(rawPingOut)
        XCTAssertTrue(pingOut.contains("0% packet loss"))

        let rawTraceOut = await service.diagnose("trace", host: "streaming.example", via: "")
        let traceOut = try XCTUnwrap(rawTraceOut)
        XCTAssertTrue(traceOut.contains("traceroute to streaming.example"))

        // 7. Simulated backup & reboot keep session alive, and journal records actions.
        let backup = await service.downloadBackup()
        XCTAssertNotNil(backup)
        XCTAssertGreaterThan(backup?.count ?? 0, 20)

        await service.rebootRouter()
        XCTAssertEqual(service.connection, .connected)
        XCTAssertTrue(service.isDemoMode)
        XCTAssertLessThan(service.status?.uptimeSeconds ?? 9999, 120)

        await service.loadJournal()
        XCTAssertTrue(service.journal.contains("set-mode"))
        XCTAssertTrue(service.journal.contains("set-wifi"))
        XCTAssertTrue(service.journal.contains("reboot"))
    }
}
