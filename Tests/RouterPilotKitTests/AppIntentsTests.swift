import XCTest
import AppIntents
@testable import RouterPilotKit

final class AppIntentsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // Save test snapshot
        let snap = WidgetSnapshot(
            updatedAt: Date(),
            hostname: "test-router",
            vpnHeadline: "туннель работает",
            model: "AX6000",
            firmware: "OpenWrt 24.10",
            country: "Нидерланды",
            onlineText: "5",
            busyWiFi: nil,
            fromCache: false,
            todayTraffic: "2.1 ГБ"
        )
        WidgetSnapshotStore.save(snap)
    }

    override func tearDown() {
        WidgetSnapshotStore.clear()
        super.tearDown()
    }

    func testGetConnectedDevicesCountIntent() async throws {
        let intent = GetConnectedDevicesCountIntent()
        let result = try await intent.perform()
        XCTAssertEqual(result.value, 5)
    }

    func testGetTodayTrafficIntent() async throws {
        let intent = GetTodayTrafficIntent()
        let result = try await intent.perform()
        XCTAssertEqual(result.value, "2.1 ГБ")
    }

    func testGetTunnelStatusIntent() async throws {
        let intent = GetTunnelStatusIntent()
        let result = try await intent.perform()
        XCTAssertTrue(result.value?.contains("туннель работает") == true)
        XCTAssertTrue(result.value?.contains("Нидерланды") == true)
    }

    func testGetRouterStatusIntent() async throws {
        let intent = GetRouterStatusIntent()
        let result = try await intent.perform()
        XCTAssertTrue(result.value?.contains("test-router") == true)
    }

    func testRouterPilotShortcutsConfiguration() {
        let shortcuts = RouterPilotShortcuts.appShortcuts
        XCTAssertEqual(shortcuts.count, 4)
    }

    func testRebootRouterIntentMetadata() {
        let title = RebootRouterIntent.title
        XCTAssertFalse(String(localized: title).isEmpty)
        XCTAssertEqual(RebootRouterIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
    }
}
