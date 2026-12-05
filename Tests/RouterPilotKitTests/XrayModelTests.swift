import XCTest
@testable import RouterPilotKit

final class XrayModelTests: XCTestCase {
    func testParseXrayAndAWGStatus() {
        let raw = """
        vpns=xray0 awg0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=running
        xray0_present=1
        xray0_addr=172.19.0.1/30
        xray0_probe=1
        probe_xray0=1
        probe_xray0_ok=1
        awg0_type=awg
        awg0_present=1
        awg0_hs_age=12
        awg0_probe=1
        probe_awg0=1
        probe_awg0_ok=1
        state=xray0
        """
        let status = RouterStatus.parse(raw)
        XCTAssertEqual(status.vpns.count, 2)

        let xray = status.vpns[0]
        XCTAssertEqual(xray.id, "xray0")
        XCTAssertEqual(xray.type, .xray)
        XCTAssertEqual(xray.uciInterface, "xray")
        XCTAssertEqual(xray.serviceState, .running)
        XCTAssertTrue(xray.present)
        XCTAssertNil(xray.handshakeAge)
        XCTAssertTrue(xray.alive)
        XCTAssertEqual(xray.role, L("Основной"))

        // AWG and Xray cannot occupy Основной and Запасной simultaneously.
        let awg = status.vpns[1]
        XCTAssertEqual(awg.type, .awg)
        XCTAssertTrue(awg.alive)
        XCTAssertEqual(awg.role, L("VPN awg0"))
        XCTAssertEqual(status.slotVPNs.map(\.id), ["xray0"])

        // Lookup by UCI interface name resolves to xray0.
        XCTAssertEqual(status.vpn(named: "xray")?.id, "xray0")
    }

    func testXrayStatesNoneUnknownStoppedWorking() {
        let iface = NetworkInterfaceInfo(
            name: "xray",
            device: "xray0",
            isUp: true,
            proto: "static",
            vpnType: "xray",
            isVPN: true
        )
        XCTAssertEqual(iface.displayProtocolTitle, "XRAY")
        XCTAssertEqual(iface.resolvedVPNType, .xray)

        let stopped = RouterStatus.parse("""
        vpns=xray0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=stopped
        xray0_present=0
        xray0_probe=0
        """)
        XCTAssertEqual(stopped.interfaceState(for: iface), .stopped)
        XCTAssertFalse(stopped.vpns[0].alive)

        let unknown = RouterStatus.parse("""
        vpns=xray0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=unknown
        xray0_present=1
        xray0_probe=unknown
        """)
        XCTAssertEqual(unknown.interfaceState(for: iface), .unknown)

        let notAnswering = RouterStatus.parse("""
        vpns=xray0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=running
        xray0_present=1
        xray0_probe=0
        probe_xray0=0
        probe_xray0_ok=0
        """)
        XCTAssertEqual(notAnswering.interfaceState(for: iface), .notAnswering)

        let working = RouterStatus.parse("""
        vpns=xray0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=running
        xray0_present=1
        xray0_probe=1
        probe_xray0=1
        probe_xray0_ok=1
        """)
        XCTAssertEqual(working.interfaceState(for: iface), .working)
    }

    func testSameFamilySlotsForTwoXrays() {
        let status = RouterStatus.parse("""
        vpns=xray0 xray1
        xray0_type=xray
        xray0_svc=running
        xray0_present=1
        xray0_probe=1
        xray1_type=xray
        xray1_svc=running
        xray1_present=1
        xray1_probe=1
        """)
        XCTAssertEqual(status.slotVPNs.map(\.id), ["xray0", "xray1"])
        XCTAssertEqual(status.vpns[0].role, L("Основной"))
        XCTAssertEqual(status.vpns[1].role, L("Запасной"))
    }

    @MainActor
    func testMergeHealthPreservesXrayTypeAndInterfaceState() {
        let service = RouterService()
        service.status = RouterStatus.parse("""
        vpns=xray0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=running
        xray0_present=1
        xray0_addr=172.19.0.1/30
        xray0_probe=1
        probe_xray0=1
        probe_xray0_ok=1
        probe_age=0
        """)
        service.status?.interfaces = [
            NetworkInterfaceInfo(
                name: "xray",
                device: "xray0",
                isUp: true,
                proto: "static",
                vpnType: "xray",
                isVPN: true
            )
        ]

        // Simulate 10-second health poll merging into existing status
        service.mergeHealth("""
        vpns=xray0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=running
        xray0_present=1
        probe_age=5
        probe_xray0=1
        probe_xray0_ok=1
        """)

        let vpn = service.status?.vpns.first
        XCTAssertEqual(vpn?.type, .xray)
        XCTAssertEqual(vpn?.serviceState, .running)
        XCTAssertEqual(vpn?.uciInterface, "xray")
        XCTAssertEqual(vpn?.alive, true)

        let iface = service.status?.interfaces.first
        XCTAssertEqual(iface?.vpnType, "xray")
        XCTAssertEqual(iface?.resolvedVPNType, .xray)
        XCTAssertEqual(iface?.isUp, true)
    }

    func testVPNTabDisplayModeFollowsOperationalState() {
        // Xray stopped, AWG working -> AWG UI only
        let awgWorking = RouterStatus.parse("""
        vpns=xray0 awg0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=stopped
        xray0_present=0
        xray0_probe=0
        awg0_type=awg
        awg0_present=1
        awg0_hs_age=10
        awg0_probe=1
        probe_awg0=1
        probe_awg0_ok=1
        """)
        XCTAssertEqual(awgWorking.vpnTabDisplayMode, .awg)
        XCTAssertEqual(awgWorking.vpnTabCards.map(\.id), ["awg0"])

        // Xray stopped, AWG checking (young handshake, no probe yet) -> AWG UI only
        let awgChecking = RouterStatus.parse("""
        vpns=xray0 awg0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=stopped
        xray0_present=0
        awg0_type=awg
        awg0_present=1
        awg0_hs_age=5
        """)
        XCTAssertEqual(awgChecking.vpnTabDisplayMode, .awg)
        XCTAssertEqual(awgChecking.vpnTabCards.map(\.id), ["awg0"])

        // Xray working, AWG stopped -> Xray UI only
        let xrayWorking = RouterStatus.parse("""
        vpns=xray0 awg0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=running
        xray0_present=1
        xray0_probe=1
        probe_xray0=1
        probe_xray0_ok=1
        awg0_type=awg
        awg0_present=0
        """)
        XCTAssertEqual(xrayWorking.vpnTabDisplayMode, .xray)
        XCTAssertEqual(xrayWorking.vpnTabCards.map(\.id), ["xray0"])

        // Xray checking (service running, present, probe pending), AWG stopped -> Xray UI only
        let xrayChecking = RouterStatus.parse("""
        vpns=xray0 awg0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=running
        xray0_present=1
        awg0_type=awg
        awg0_present=0
        """)
        XCTAssertEqual(xrayChecking.vpnTabDisplayMode, .xray)
        XCTAssertEqual(xrayChecking.vpnTabCards.map(\.id), ["xray0"])

        // All stopped (Xray-only) -> Xray UI without mixing AWG savedCard
        let xrayOnlyStopped = RouterStatus.parse("""
        vpns=xray0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=stopped
        xray0_present=0
        """)
        XCTAssertEqual(xrayOnlyStopped.vpnTabDisplayMode, .xray)
        XCTAssertEqual(xrayOnlyStopped.vpnTabCards.map(\.id), ["xray0"])

        // All stopped (AWG-only) -> AWG UI
        let awgOnlyStopped = RouterStatus.parse("""
        vpns=awg0
        awg0_type=awg
        awg0_present=0
        """)
        XCTAssertEqual(awgOnlyStopped.vpnTabDisplayMode, .awg)
        XCTAssertEqual(awgOnlyStopped.vpnTabCards.map(\.id), ["awg0"])

        // All stopped (both configured) -> mixed stopped cards
        let allStoppedMixed = RouterStatus.parse("""
        vpns=xray0 awg0
        xray0_type=xray
        xray0_iface=xray
        xray0_svc=stopped
        xray0_present=0
        awg0_type=awg
        awg0_present=0
        """)
        XCTAssertEqual(allStoppedMixed.vpnTabDisplayMode, .mixed)
        XCTAssertEqual(allStoppedMixed.vpnTabCards.map(\.id), ["xray0", "awg0"])

        // No VPNs configured -> none
        let empty = RouterStatus.parse("vpns=")
        XCTAssertEqual(empty.vpnTabDisplayMode, .none)
        XCTAssertTrue(empty.vpnTabCards.isEmpty)
    }
}
