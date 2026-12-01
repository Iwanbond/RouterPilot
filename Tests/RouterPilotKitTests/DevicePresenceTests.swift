import XCTest
@testable import RouterPilotKit
import RouterPilotSSH

@MainActor
final class DevicePresenceTests: XCTestCase {
    private var previousCopyMatching: (@Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus)?

    override func setUp() {
        super.setUp()
        previousCopyMatching = Keychain.secItemCopyMatchingOverride
        Keychain.secItemCopyMatchingOverride = { _, _ in errSecItemNotFound }
        LocalAlerts.resetTestingState()
    }

    override func tearDown() {
        LocalAlerts.resetTestingState()
        Keychain.secItemCopyMatchingOverride = previousCopyMatching
        previousCopyMatching = nil
        super.tearDown()
    }

    private func makeDevice(
        ip: String = "192.168.1.10",
        mac: String,
        hostname: String = "Phone",
        alias: String = "",
        online: Bool = true
    ) -> LANDevice {
        LANDevice(
            ip: ip,
            mac: mac,
            hostname: hostname,
            alias: alias,
            bypass: false,
            blocked: false,
            online: online
        )
    }

    func testBaselineEstablishesSilentlyAndIgnoresInvalidMACs() {
        let tracker = DevicePresenceTracker()
        let initial = [
            makeDevice(ip: "192.168.1.10", mac: "AA:BB:CC:DD:EE:01", hostname: "MacBook"),
            makeDevice(ip: "192.168.1.11", mac: "", hostname: "NoMAC"),
            makeDevice(ip: "192.168.1.12", mac: "not-a-mac", hostname: "BadMAC"),
        ]

        let events = tracker.process(scope: "host:r1", devices: initial)
        XCTAssertTrue(events.isEmpty, "Initial baseline snapshot must not emit join/leave notifications")
        XCTAssertEqual(tracker.trackedDevices(scope: "host:r1").count, 1)
        XCTAssertNotNil(tracker.trackedDevices(scope: "host:r1")["aa:bb:cc:dd:ee:01"])
    }

    func testJoinAndDebouncedLeaveAfterThreePolls() {
        let alerts = LocalAlerts.shared
        alerts.devicePresenceEnabled = true
        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        let d1 = makeDevice(ip: "192.168.1.10", mac: "AA:BB:CC:DD:EE:01", hostname: "MacBook")
        let d2 = makeDevice(ip: "192.168.1.20", mac: "aa:bb:cc:dd:ee:02", hostname: "iPhone")
        let dNoIP = makeDevice(ip: "", mac: "aa:bb:cc:dd:ee:03", hostname: "BridgeClient")

        // Poll 1: baseline
        alerts.considerDevices(host: "192.168.1.1", devices: [d1], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty)

        // Poll 2: d2 and dNoIP join
        alerts.considerDevices(host: "192.168.1.1", devices: [d1, d2, dNoIP], fromCache: false, confirmed: true)
        XCTAssertEqual(posted, [
            "Подключилось устройство: iPhone (192.168.1.20)",
            "Подключилось устройство: BridgeClient",
        ])
        posted.removeAll()

        // Polls 3 & 4: d2 goes offline (missing 1 and 2 polls -> still debounced)
        let d2Offline = makeDevice(ip: "192.168.1.20", mac: "aa:bb:cc:dd:ee:02", hostname: "iPhone", online: false)
        alerts.considerDevices(host: "192.168.1.1", devices: [d1, d2Offline, dNoIP], fromCache: false, confirmed: true)
        alerts.considerDevices(host: "192.168.1.1", devices: [d1, dNoIP], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty, "Departure must wait for 3 consecutive missing polls")

        // Poll 5: 3rd consecutive missing poll -> leave notification fires
        alerts.considerDevices(host: "192.168.1.1", devices: [d1, dNoIP], fromCache: false, confirmed: true)
        XCTAssertEqual(posted, ["Отключилось устройство: iPhone (192.168.1.20)"])
    }

    func testRenameAndIPChangeUpdateWithoutFalseEvents() {
        let alerts = LocalAlerts.shared
        alerts.devicePresenceEnabled = true
        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        let initial = makeDevice(ip: "192.168.1.20", mac: "aa:bb:cc:dd:ee:02", hostname: "OldName")
        alerts.considerDevices(host: "192.168.1.1", devices: [initial], fromCache: false, confirmed: true)

        // Same MAC, renamed and new DHCP IP
        let updated = makeDevice(ip: "192.168.1.55", mac: "AA-BB-CC-DD-EE-02", hostname: "OldName", alias: "LivingRoomTV")
        alerts.considerDevices(host: "192.168.1.1", devices: [updated], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty, "Rename or IP change on same MAC must not emit join/leave")

        // Leave after 3 polls uses the updated name and IP
        for _ in 0..<3 {
            alerts.considerDevices(host: "192.168.1.1", devices: [], fromCache: false, confirmed: true)
        }
        XCTAssertEqual(posted, ["Отключилось устройство: LivingRoomTV (192.168.1.55)"])
    }

    func testFlappingCancelsPendingDepartureAndDoesNotDuplicateJoin() {
        let alerts = LocalAlerts.shared
        alerts.devicePresenceEnabled = true
        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        let dev = makeDevice(ip: "192.168.1.30", mac: "aa:bb:cc:dd:ee:04", hostname: "Laptop")
        alerts.considerDevices(host: "192.168.1.1", devices: [dev], fromCache: false, confirmed: true)

        // Missing for 2 polls
        alerts.considerDevices(host: "192.168.1.1", devices: [], fromCache: false, confirmed: true)
        alerts.considerDevices(host: "192.168.1.1", devices: [], fromCache: false, confirmed: true)
        // Reappears on 3rd poll
        alerts.considerDevices(host: "192.168.1.1", devices: [dev], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty)

        // Must require another full 3 missing polls to fire leave
        alerts.considerDevices(host: "192.168.1.1", devices: [], fromCache: false, confirmed: true)
        alerts.considerDevices(host: "192.168.1.1", devices: [], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty)
        alerts.considerDevices(host: "192.168.1.1", devices: [], fromCache: false, confirmed: true)
        XCTAssertEqual(posted, ["Отключилось устройство: Laptop (192.168.1.30)"])
    }

    func testMutedMACsAndDisabledToggle() {
        let alerts = LocalAlerts.shared
        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        let d1 = makeDevice(ip: "192.168.1.10", mac: "aa:bb:cc:dd:ee:01", hostname: "MacBook")
        let dMuted = makeDevice(ip: "192.168.1.25", mac: "aa:bb:cc:dd:ee:99", hostname: "NoisyTV")

        // Disabled by default: emits nothing
        XCTAssertFalse(alerts.devicePresenceEnabled)
        alerts.considerDevices(host: "192.168.1.1", devices: [d1], fromCache: false, confirmed: true)
        alerts.considerDevices(host: "192.168.1.1", devices: [d1, dMuted], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty)

        // Enable + mute dMuted
        alerts.devicePresenceEnabled = true
        alerts.setDeviceMuted("AA:BB:CC:DD:EE:99", muted: true)
        XCTAssertTrue(alerts.isDeviceMuted("aa-bb-cc-dd-ee-99"))

        alerts.considerDevices(host: "192.168.1.1", devices: [d1], fromCache: false, confirmed: true)
        alerts.considerDevices(host: "192.168.1.1", devices: [d1, dMuted], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty, "Muted MAC must not emit join")

        for _ in 0..<3 {
            alerts.considerDevices(host: "192.168.1.1", devices: [d1], fromCache: false, confirmed: true)
        }
        XCTAssertTrue(posted.isEmpty, "Muted MAC must not emit leave")

        alerts.clearMutedDevices()
        XCTAssertTrue(alerts.mutedDeviceMACs.isEmpty)
    }

    func testRouterScopeIsolationAndCacheGuards() {
        let alerts = LocalAlerts.shared
        alerts.devicePresenceEnabled = true
        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        let r1Dev = makeDevice(ip: "192.168.1.10", mac: "aa:bb:cc:dd:ee:01", hostname: "HomeMac")
        let r2Dev = makeDevice(ip: "10.0.0.10", mac: "aa:bb:cc:dd:ee:55", hostname: "OfficeMac")

        // Cached or unconfirmed snapshots must be ignored
        alerts.considerDevices(host: "192.168.1.1", devices: [r1Dev], fromCache: true, confirmed: true)
        alerts.considerDevices(host: "192.168.1.1", devices: [r1Dev], fromCache: false, confirmed: false)

        // Establish baseline on router 1
        alerts.considerDevices(host: "192.168.1.1", devices: [r1Dev], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty)

        // Establish baseline on router 2 — separate scope, silent baseline
        alerts.considerDevices(host: "10.0.0.1", devices: [r2Dev], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty)

        // Reconnect / repeat snapshot on router 1 does not burst
        alerts.considerDevices(host: "192.168.1.1", devices: [r1Dev], fromCache: false, confirmed: true)
        XCTAssertTrue(posted.isEmpty)

        // New device on router 2 fires only for router 2
        let r2Extra = makeDevice(ip: "10.0.0.11", mac: "aa:bb:cc:dd:ee:66", hostname: "Printer")
        alerts.considerDevices(host: "10.0.0.1", devices: [r2Dev, r2Extra], fromCache: false, confirmed: true)
        XCTAssertEqual(posted, ["Подключилось устройство: Printer (10.0.0.11)"])
    }

    func testRouterServiceFetchSplitForwardsConfirmedLiveDevices() async {
        LocalAlerts.shared.devicePresenceEnabled = true
        var posted: [String] = []
        LocalAlerts.onPost = { posted.append($0) }

        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.statusFromCache = false

        var devicesResponse = "192.168.1.10|aa:bb:cc:dd:ee:01|MacBook|0|0|1|||\n"
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("devices") {
                return SSHResult(code: 0, out: devicesResponse, err: "")
            }
            if cmd.contains("domains") {
                return SSHResult(code: 0, out: "", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        // First confirmed loadSplit sets baseline silently
        await service.loadSplit(force: true)
        XCTAssertTrue(service.devicesConfirmed)
        XCTAssertTrue(posted.isEmpty)

        // Second confirmed loadSplit detects newly joined device
        devicesResponse += "192.168.1.22|aa:bb:cc:dd:ee:09|iPad|0|0|1|||\n"
        await service.loadSplit(force: true)
        XCTAssertEqual(posted, ["Подключилось устройство: iPad (192.168.1.22)"])
    }
}
