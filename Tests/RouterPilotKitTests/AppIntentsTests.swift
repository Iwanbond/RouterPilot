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
        XCTAssertEqual(result.value, Optional(5))

        WidgetSnapshotStore.save(WidgetSnapshot(
            updatedAt: Date(),
            hostname: "test-router",
            vpnHeadline: "туннель работает",
            model: "AX6000",
            firmware: "OpenWrt 24.10",
            country: "Нидерланды",
            onlineText: "—",
            busyWiFi: nil,
            fromCache: true,
            todayTraffic: nil
        ))
        let unknown = try await GetConnectedDevicesCountIntent().perform()
        XCTAssertEqual(unknown.value, .some(nil))
    }

    func testGetTodayTrafficIntent() async throws {
        let intent = GetTodayTrafficIntent()
        let result = try await intent.perform()
        XCTAssertEqual(result.value, "2.1 ГБ")
    }

    @MainActor
    func testTodayTrafficTextPreservesConfirmedZeroAndReturnsNilWhenMissing() {
        let service = RouterService()
        service.providerInterface = "wan"

        var zeroReport = UsageReport()
        let today = Date()
        zeroReport.daily["wan"] = [UsagePeriod(date: today, rx: 0, tx: 0)]
        service.usage = zeroReport
        XCTAssertEqual(service.todayTrafficText, Format.bytes(0))

        var yesterdayReport = UsageReport()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        yesterdayReport.daily["wan"] = [UsagePeriod(date: yesterday, rx: 500, tx: 500)]
        service.usage = yesterdayReport
        XCTAssertNil(service.todayTrafficText)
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

    @MainActor
    func testRebootRouterIntentAwaitsExecutionAndFailsWhenDisconnectedOrCommandFails() async throws {
        // 1. Disconnected service without runner must fail instead of returning a fake success.
        let disconnected = RouterService()
        do {
            try await RebootRouterIntent.performReboot(using: { disconnected })
            XCTFail("Expected reboot intent to throw when disconnected")
        } catch let error as RouterIntentError {
            guard case .rebootFailed(let reason) = error else {
                return XCTFail("Unexpected error case: \(error)")
            }
            XCTAssertFalse(reason.isEmpty)
        }

        // 2. Helper failure must propagate as RouterIntentError.
        let failing = RouterService()
        failing.connection = .connected
        failing.commandRunner = { _, _, _ in SSHResult(code: 1, out: "", err: "reboot failed") }
        do {
            try await RebootRouterIntent.performReboot(using: { failing })
            XCTFail("Expected reboot intent to throw when reboot command fails")
        } catch is RouterIntentError {
            // expected
        }

        // 3. Successful execution must await completion of the `reboot` helper command before returning.
        @MainActor
        final class State {
            var finished = false
            var continuation: CheckedContinuation<SSHResult, Never>?
            var commands: [String] = []
        }
        let state = State()
        let service = RouterService()
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            await MainActor.run { state.commands.append(cmd) }
            return await withCheckedContinuation { cont in
                Task { @MainActor in state.continuation = cont }
            }
        }

        let intentTask = Task {
            try await RebootRouterIntent.performReboot(using: { service })
            await MainActor.run { state.finished = true }
        }

        for _ in 0..<50 {
            XCTAssertFalse(state.finished, "performReboot must wait for SSH command completion")
            if state.continuation != nil { break }
            try? await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertNotNil(state.continuation)
        state.continuation?.resume(returning: SSHResult(code: 0, out: "ok\n", err: ""))
        try await intentTask.value

        XCTAssertTrue(state.finished)
        XCTAssertTrue(state.commands.contains { $0.contains("reboot") })
    }
}
