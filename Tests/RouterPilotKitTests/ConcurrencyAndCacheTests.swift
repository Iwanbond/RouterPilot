import XCTest
@testable import RouterPilotKit

final class ConcurrencyAndCacheTests: XCTestCase {

    func testRouterStatusEquality() {
        var status1 = RouterStatus()
        status1.activePath = "wan"
        status1.internetState = .ok
        status1.hostname = "Router1"

        var status2 = RouterStatus()
        status2.activePath = "wan"
        status2.internetState = .ok
        status2.hostname = "Router1"

        XCTAssertEqual(status1, status2)

        status2.internetState = .down
        XCTAssertNotEqual(status1, status2)

        status2.internetState = .ok
        status2.activePath = "awg0"
        XCTAssertNotEqual(status1, status2)
    }

    func testUsageReportEquality() {
        var report1 = UsageReport()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        report1.daily["wan"] = [UsagePeriod(date: date, rx: 100, tx: 80)]
        report1.totals["wan"] = (rx: 100, tx: 80)

        var report2 = UsageReport()
        report2.daily["wan"] = [UsagePeriod(date: date, rx: 100, tx: 80)]
        report2.totals["wan"] = (rx: 100, tx: 80)

        XCTAssertEqual(report1, report2)

        var report3 = UsageReport()
        report3.daily["wan"] = [UsagePeriod(date: date, rx: 200, tx: 80)]
        report3.totals["wan"] = (rx: 200, tx: 80)
        XCTAssertNotEqual(report1, report3)
    }

    func testAsyncRouterCachePersistence() async throws {
        let testHost = "127.0.0.99"
        var cache = RouterCache(helper: RouterHelperScript.version)
        cache.store("caps", "test-caps-data-42")

        cache.saveAsync(host: testHost)

        // Give the async task a moment to complete the background disk write
        try await Task.sleep(nanoseconds: 200_000_000)

        let reloaded = RouterCache.load(host: testHost)
        XCTAssertEqual(reloaded["caps"], "test-caps-data-42")

        RouterCache.remove(host: testHost)
    }

    func testPurgeWinsOverAQueuedCacheWrite() async throws {
        let testHost = "127.0.0.98"
        var cache = RouterCache(helper: RouterHelperScript.version)
        cache.store("caps", "should-not-survive")
        cache.saveAsync(host: testHost)
        RouterCache.remove(host: testHost)
        try await Task.sleep(nanoseconds: 300_000_000)
        let reloaded = RouterCache.load(host: testHost)
        XCTAssertNil(reloaded["caps"])
        RouterCache.remove(host: testHost)
    }

    func testWidgetSnapshotClearWinsOverQueuedPublish() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rp-widget-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            WidgetSnapshotStore.resetTestingState()
            try? FileManager.default.removeItem(at: tempDir)
        }
        WidgetSnapshotStore.fileURLOverride = tempDir.appendingPathComponent("widget-snapshot.json")

        let staleToken = WidgetSnapshotStore.bumpWriteToken()
        let staleSnapshot = WidgetSnapshot(
            updatedAt: Date(),
            hostname: "old-router",
            vpnHeadline: "туннель работает",
            model: "AX3000",
            firmware: "24.10",
            country: "Нидерланды",
            onlineText: "4",
            busyWiFi: nil,
            fromCache: false,
            todayTraffic: "1.0 ГБ"
        )
        WidgetSnapshotStore.clear()
        await CachePersistence.shared.writeWidgetSnapshot(staleSnapshot, token: staleToken)
        let loaded = WidgetSnapshotStore.load()
        XCTAssertEqual(loaded, .empty)
    }

    func testAsyncInterfaceCachePersistence() async throws {
        let testFP = "concurrency-test-fp-12345"
        let iface = NetworkInterfaceInfo(
            name: "test0",
            device: "eth0",
            isUp: true,
            proto: "static",
            ipAddress: "192.168.1.1",
            netmask: "255.255.255.0",
            gateway: "",
            dnsServers: [],
            zone: "lan",
            isVPN: false,
            rxBytes: 100,
            txBytes: 200,
            uptime: 300,
            protection: InterfaceProtection(),
            isStale: false,
            lastConfirmedAt: nil
        )

        InterfaceCache.saveAsync([iface], forFingerprint: testFP)

        // Give the async task a brief moment to complete the write
        try await Task.sleep(nanoseconds: 100_000_000)

        let loaded = InterfaceCache.load(fingerprint: testFP)
        XCTAssertEqual(loaded?.first?.name, "test0")
        XCTAssertEqual(loaded?.first?.ipAddress, "192.168.1.1")

        InterfaceCache.remove(fingerprint: testFP)
    }

    func testOUIWarmUpSafeConcurrency() async {
        // Calling warmUp concurrently should never crash
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    OUI.warmUp()
                }
            }
        }
    }
}
