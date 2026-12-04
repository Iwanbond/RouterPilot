import XCTest
@testable import RouterPilotKit

final class TelemetryCoordinatorTests: XCTestCase {
    func testVisibleDirectMbpsThresholds() {
        // Less than 0.1 Mbps tunnel: returns raw residual
        XCTAssertEqual(TelemetryCoordinator.visibleDirectMbps(residual: 2.0, tunnel: 0.05), 2.0)
        // Residual within 5.5% of tunnel rate: treated as encapsulation overhead (0 Mbps)
        XCTAssertEqual(TelemetryCoordinator.visibleDirectMbps(residual: 0.05, tunnel: 1.0), 0.0)
        // Residual above 5.5% of tunnel rate: treated as real direct bypass
        XCTAssertEqual(TelemetryCoordinator.visibleDirectMbps(residual: 0.10, tunnel: 1.0), 0.10)
    }

    func testCounterDeltaNormalAndRollover() {
        // Normal progression
        XCTAssertEqual(TelemetryCoordinator.counterDelta(1500, 1000), 500)
        XCTAssertEqual(TelemetryCoordinator.counterDelta(1000, 1000), 0)

        // 32-bit integer rollover near 2^32 (4_294_967_296)
        let wrap32 = 4_294_967_296
        let beforeWrap = wrap32 - 1000
        let afterWrap = 500
        // Total delta should be 1500
        XCTAssertEqual(TelemetryCoordinator.counterDelta(afterWrap, beforeWrap), 1500)

        // Counter restart (e.g. interface reset from 2 GiB to 100 bytes) should be rejected (returns nil)
        XCTAssertNil(TelemetryCoordinator.counterDelta(100, 2_000_000_000))
    }

    func testDeviceRateHistoryCapAndSegmentBreaks() {
        let coordinator = TelemetryCoordinator(maxRatePoints: 10, maxDeviceRatePoints: 5)
        let now = Date()

        for i in 0..<10 {
            coordinator.appendDeviceRateHistory(
                id: "dev-1",
                rxRate: Double(i * 1000),
                txRate: Double(i * 500),
                at: now.addingTimeInterval(Double(i * 2))
            )
        }

        let history = coordinator.deviceRateHistory["dev-1"] ?? []
        // History should be capped at maxDeviceRatePoints (5)
        XCTAssertEqual(history.count, 5)
        XCTAssertEqual(history.last?.rxRate, 9000)

        // Gap greater than 15s starts a new segment
        coordinator.appendDeviceRateHistory(
            id: "dev-1",
            rxRate: 10000,
            txRate: 6000,
            at: now.addingTimeInterval(50)
        )
        let updatedHistory = coordinator.deviceRateHistory["dev-1"] ?? []
        XCTAssertNotEqual(updatedHistory.first?.segment, updatedHistory.last?.segment)
    }

    func testUpdateDeviceRatesHandles32BitCounterRolloverWithoutZeroDrop() {
        let coordinator = TelemetryCoordinator()
        let start = Date()
        let wrap32 = 4_294_967_296
        let dev = LANDevice(ip: "198.51.100.12", mac: "aa:bb:cc:dd:ee:01", bypass: false, blocked: false, online: true)

        let s1 = Self.sample(at: start, counters: ["aa:bb:cc:dd:ee:01": (wrap32 - 2000, 10_000)])
        let s2 = Self.sample(at: start.addingTimeInterval(2), counters: ["aa:bb:cc:dd:ee:01": (1000, 12_000)])
        coordinator.updateDeviceRates(sample: s2, previous: s1, dt: 2, devices: [dev], timestamp: s2.time)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate, 1500.0)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.txRate, 1000.0)
        XCTAssertEqual(coordinator.deviceRateHistory[dev.id]?.last?.segment, 0)

        // Real reset (not near 2^32) clamps rate to 0 and breaks segment
        let s3 = Self.sample(at: start.addingTimeInterval(4), counters: ["aa:bb:cc:dd:ee:01": (100, 50)])
        let mid = Self.sample(at: start.addingTimeInterval(2), counters: ["aa:bb:cc:dd:ee:01": (50_000_000, 50_000_000)])
        coordinator.updateDeviceRates(sample: s3, previous: mid, dt: 2, devices: [dev], timestamp: s3.time)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate, 0.0)
        XCTAssertEqual(coordinator.deviceRateHistory[dev.id]?.last?.segment, 1)
    }

    func testUpdateDeviceRatesSuppressesSpikeAndBreaksSegmentWhenSourceChanges() {
        let coordinator = TelemetryCoordinator()
        let start = Date()
        let dev = LANDevice(ip: "198.51.100.12", mac: "aa:bb:cc:dd:ee:01", bypass: false, blocked: false, online: true)

        let s1 = StatsSample.parse("""
        ts=1700000000
        cpu_busy=1
        cpu_idle=9
        dev_counter=aa:bb:cc:dd:ee:01|1000|500|W
        """)!
        let s2 = StatsSample.parse("""
        ts=1700000002
        cpu_busy=2
        cpu_idle=18
        dev_counter=aa:bb:cc:dd:ee:01|3000|900|W
        """)!
        coordinator.updateDeviceRates(sample: s2, previous: s1, dt: 2, devices: [dev], timestamp: start)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate, 1000.0)
        XCTAssertEqual(coordinator.deviceRateHistory[dev.id]?.last?.segment, 0)

        // Device switches from Wi-Fi ("W") to wired port ("E:lan2") with huge pre-existing port bytes -> MUST NOT spike!
        let s3 = StatsSample.parse("""
        ts=1700000004
        cpu_busy=3
        cpu_idle=27
        dev_counter=aa:bb:cc:dd:ee:01|900000000|200000000|E:lan2
        """)!
        coordinator.updateDeviceRates(sample: s3, previous: s2, dt: 2, devices: [dev], timestamp: start.addingTimeInterval(2))
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate, 0.0)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.txRate, 0.0)
        XCTAssertEqual(coordinator.deviceRateHistory[dev.id]?.last?.segment, 1)
    }

    func testReappearingCounterBreaksTheChartSegment() {
        let coordinator = TelemetryCoordinator()
        let start = Date()
        coordinator.appendDeviceRateHistory(id: "mac:aa", rxRate: 10, txRate: 1, at: start)
        let empty = Self.sample(at: start.addingTimeInterval(2), counters: [:])
        let back = Self.sample(at: start.addingTimeInterval(4), counters: ["aa": (100, 40)])
        coordinator.updateDeviceRates(sample: back, previous: empty, dt: 2, devices: [], timestamp: back.time)
        XCTAssertTrue(coordinator.pendingDeviceSegmentBreak.contains("mac:aa"))
        let laterPrev = Self.sample(at: start.addingTimeInterval(6), counters: ["aa": (100, 40)])
        let later = Self.sample(at: start.addingTimeInterval(8), counters: ["aa": (180, 60)])
        coordinator.updateDeviceRates(sample: later, previous: laterPrev, dt: 2, devices: [], timestamp: later.time)
        let history = coordinator.deviceRateHistory["mac:aa"] ?? []
        XCTAssertGreaterThan(history.count, 1)
        XCTAssertGreaterThan(history.last?.segment ?? 0, history.first?.segment ?? 0)
        XCTAssertFalse(coordinator.pendingDeviceSegmentBreak.contains("mac:aa"))
    }

    private static func sample(at time: Date, counters: [String: (rx: Int, tx: Int)]) -> StatsSample {
        StatsSample(
            time: time, load1: 0, cpuBusy: 0, cpuIdle: 1, memTotalKB: 1, memAvailKB: 1,
            tempC: nil, conns: 0, rx: [:], tx: [:], state: "", wanDevice: "wan",
            wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0, devCounters: counters, uptimeSeconds: nil
        )
    }

    func testResetClearsTelemetryState() {
        let coordinator = TelemetryCoordinator()
        coordinator.breakSegment()
        coordinator.appendDeviceRateHistory(id: "dev-1", rxRate: 100, txRate: 100, at: Date())

        XCTAssertEqual(coordinator.chartSegment, 1)
        XCTAssertFalse(coordinator.deviceRateHistory.isEmpty)

        coordinator.reset()
        XCTAssertEqual(coordinator.chartSegment, 0)
        XCTAssertTrue(coordinator.rates.isEmpty)
        XCTAssertTrue(coordinator.deviceRates.isEmpty)
        XCTAssertTrue(coordinator.deviceRateHistory.isEmpty)
    }

    func testDeviceRatesPropagateScopeAccuracyAndBreakSegmentOnSourceSwitch() {
        let coordinator = TelemetryCoordinator()
        let start = Date(timeIntervalSince1970: 1_796_159_000)
        let dev = LANDevice(ip: "198.51.100.30", mac: "aa:bb:cc:dd:ee:01", bypass: false, blocked: false, online: true)

        let s0 = StatsSample(
            time: start, load1: 0, cpuBusy: 0, cpuIdle: 1, memTotalKB: 1, memAvailKB: 1,
            tempC: nil, conns: 0, rx: [:], tx: [:], state: "", wanDevice: "wan",
            wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0,
            devCounters: ["aa:bb:cc:dd:ee:01": (1000, 200)],
            devCounterSources: ["aa:bb:cc:dd:ee:01": "W"],
            devCounterScopes: ["aa:bb:cc:dd:ee:01": "all"],
            devCounterPartial: ["aa:bb:cc:dd:ee:01": false],
            devCounterReasons: [:],
            uptimeSeconds: 100
        )
        let s1 = StatsSample(
            time: start.addingTimeInterval(2), load1: 0, cpuBusy: 0, cpuIdle: 1, memTotalKB: 1, memAvailKB: 1,
            tempC: nil, conns: 0, rx: [:], tx: [:], state: "", wanDevice: "wan",
            wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0,
            devCounters: ["aa:bb:cc:dd:ee:01": (3000, 600)],
            devCounterSources: ["aa:bb:cc:dd:ee:01": "W"],
            devCounterScopes: ["aa:bb:cc:dd:ee:01": "all"],
            devCounterPartial: ["aa:bb:cc:dd:ee:01": false],
            devCounterReasons: [:],
            uptimeSeconds: 102
        )
        coordinator.updateDeviceRates(sample: s1, previous: s0, dt: 2, devices: [dev], timestamp: s1.time)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate, 1000)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.scopeLabel, "Весь трафик")
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.isPartial, false)

        // Source escalates from W (all) to CT (internet) -> rate resets to 0, segment breaks, and partial reason surfaces
        let s2 = StatsSample(
            time: start.addingTimeInterval(4), load1: 0, cpuBusy: 0, cpuIdle: 1, memTotalKB: 1, memAvailKB: 1,
            tempC: nil, conns: 0, rx: [:], tx: [:], state: "", wanDevice: "wan",
            wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0,
            devCounters: ["aa:bb:cc:dd:ee:01": (500, 100)],
            devCounterSources: ["aa:bb:cc:dd:ee:01": "CT"],
            devCounterScopes: ["aa:bb:cc:dd:ee:01": "internet"],
            devCounterPartial: ["aa:bb:cc:dd:ee:01": true],
            devCounterReasons: ["aa:bb:cc:dd:ee:01": "wan_mismatch"],
            uptimeSeconds: 104
        )
        coordinator.updateDeviceRates(sample: s2, previous: s1, dt: 2, devices: [dev], timestamp: s2.time)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate, 0)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.scopeLabel, "Только интернет")
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.isPartial, true)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.accuracyNote, "Сумма по клиентам заметно ниже трафика WAN (менее 65%).")
        let segs = coordinator.deviceRateHistory[dev.id]?.map(\.segment) ?? []
        XCTAssertEqual(segs, [0, 1])

        // Next CT sample accumulates cleanly inside new segment
        let s3 = StatsSample(
            time: start.addingTimeInterval(6), load1: 0, cpuBusy: 0, cpuIdle: 1, memTotalKB: 1, memAvailKB: 1,
            tempC: nil, conns: 0, rx: [:], tx: [:], state: "", wanDevice: "wan",
            wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0,
            devCounters: ["aa:bb:cc:dd:ee:01": (4500, 900)],
            devCounterSources: ["aa:bb:cc:dd:ee:01": "CT"],
            devCounterScopes: ["aa:bb:cc:dd:ee:01": "internet"],
            devCounterPartial: ["aa:bb:cc:dd:ee:01": false],
            devCounterReasons: [:],
            uptimeSeconds: 106
        )
        coordinator.updateDeviceRates(sample: s3, previous: s2, dt: 2, devices: [dev], timestamp: s3.time)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate, 2000)
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.isPartial, false)
        XCTAssertEqual(coordinator.deviceRateHistory[dev.id]?.last?.segment, 1)
    }

    func testWide32BitWraparoundVsStationReconnectResetAndCachedLockFallback() {
        let coordinator = TelemetryCoordinator()
        let start = Date(timeIntervalSince1970: 1_796_160_000)
        let wrap32 = 4_294_967_296
        let dev = LANDevice(ip: "198.51.100.40", mac: "aa:bb:cc:dd:ee:09", bypass: false, blocked: false, online: true)

        // 1) Station stays continuously connected (conn_s 100 -> 103) and wraps 37.5 MB across 2^32 in 3 s.
        let s0 = StatsSample.parse("""
        ts=1796160000
        uptime_s=100.00
        dev_counter=aa:bb:cc:dd:ee:09|\(wrap32 - 20_000_000)|1000|W
        dev_meta=aa:bb:cc:dd:ee:09|all|0|none|100
        """)!
        let s1 = StatsSample.parse("""
        ts=1796160003
        uptime_s=103.00
        dev_counter=aa:bb:cc:dd:ee:09|17500000|2500|W
        dev_meta=aa:bb:cc:dd:ee:09|all|0|none|103
        """)!
        coordinator.updateDeviceRates(sample: s1, previous: s0, dt: 3, devices: [dev], timestamp: start.addingTimeInterval(3))
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate ?? 0, 12_500_000.0, accuracy: 1.0)
        XCTAssertEqual(coordinator.deviceRateHistory[dev.id]?.last?.segment, 0)

        // 2) Busy lock fallback (`dev_cached=1`) keeps live rate in RAM instead of zeroing, and does not advance client baseline.
        let sCached = StatsSample.parse("""
        ts=1796160006
        uptime_s=106.00
        dev_cached=1
        dev_counter=aa:bb:cc:dd:ee:09|17500000|2500|W
        dev_rate=aa:bb:cc:dd:ee:09|12500000.0|500.0|W
        dev_meta=aa:bb:cc:dd:ee:09|all|0|none|103
        """)!
        coordinator.updateDeviceRates(sample: sCached, previous: s1, dt: 3, devices: [dev], timestamp: start.addingTimeInterval(6))
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate ?? 0, 12_500_000.0, accuracy: 1.0)

        // 3) Unlocked tick at t=9s computes exact delta since s1 (dt_cli = 6s, +60 MB -> 10 MB/s), no 2x spike.
        let s2 = StatsSample.parse("""
        ts=1796160009
        uptime_s=109.00
        dev_counter=aa:bb:cc:dd:ee:09|77500000|5500|W
        dev_meta=aa:bb:cc:dd:ee:09|all|0|none|109
        """)!
        coordinator.updateDeviceRates(sample: s2, previous: sCached, dt: 3, devices: [dev], timestamp: start.addingTimeInterval(9))
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate ?? 0, 10_000_000.0, accuracy: 1.0)

        // 4) Station near 2^32 disconnects and reconnects (conn_s drops from 500 to 2) -> reset, NOT wrap!
        let sNear = StatsSample.parse("""
        ts=1796160400
        uptime_s=500.00
        dev_counter=aa:bb:cc:dd:ee:09|\(wrap32 - 5_000_000)|10000|W
        dev_meta=aa:bb:cc:dd:ee:09|all|0|none|500
        """)!
        let sReconn = StatsSample.parse("""
        ts=1796160403
        uptime_s=503.00
        dev_counter=aa:bb:cc:dd:ee:09|1000000|500|W
        dev_meta=aa:bb:cc:dd:ee:09|all|0|none|2
        """)!
        coordinator.updateDeviceRates(sample: sNear, previous: s2, dt: 3, devices: [dev], timestamp: start.addingTimeInterval(12))
        coordinator.updateDeviceRates(sample: sReconn, previous: sNear, dt: 3, devices: [dev], timestamp: start.addingTimeInterval(15))
        XCTAssertEqual(coordinator.deviceRates[dev.id]?.rxRate, 0.0)
        XCTAssertEqual(coordinator.deviceRateHistory[dev.id]?.last?.segment, 1)
    }
}
