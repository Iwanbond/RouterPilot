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
}
