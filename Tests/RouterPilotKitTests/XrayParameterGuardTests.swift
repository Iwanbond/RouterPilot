import XCTest
@testable import RouterPilotKit

final class XrayParameterGuardTests: XCTestCase {

    func testCorrectXrayWithoutOverlapNeedsNoCorrection() {
        let lan = NetworkInterfaceInfo(name: "lan", device: "br-lan", proto: "static", ipAddress: "192.168.1.1", netmask: "255.255.255.0", zone: "lan")
        let audit = XrayParameterGuard.evaluate(
            interfaceName: "xray",
            proto: "static",
            device: "xray0",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.252",
            gateway: nil,
            defaultroute: "0",
            peerdns: "0",
            zone: "vpn",
            existingInterfaces: [lan]
        )

        XCTAssertFalse(audit.needsCorrection)
        XCTAssertTrue(audit.issues.isEmpty)
        XCTAssertNil(audit.overlap)
        XCTAssertEqual(audit.proposed.proto, "static")
        XCTAssertEqual(audit.proposed.ipaddr, "172.19.0.1")
        XCTAssertEqual(audit.proposed.netmask, "255.255.255.252")
        XCTAssertEqual(audit.proposed.zone, "vpn")
    }

    func testDHCPProtoTriggersCorrectionSheetWithStaticProposal() {
        let audit = XrayParameterGuard.evaluate(
            interfaceName: "xray",
            proto: "dhcp",
            device: "xray0",
            ipAddress: nil,
            netmask: nil,
            gateway: nil,
            zone: "vpn",
            existingInterfaces: []
        )

        XCTAssertTrue(audit.needsCorrection)
        XCTAssertTrue(audit.issues.contains(.invalidProto("dhcp")))
        XCTAssertEqual(audit.proposed.proto, "static")
        XCTAssertEqual(audit.proposed.ipaddr, "172.19.0.1")
        XCTAssertEqual(audit.proposed.netmask, "255.255.255.252")
        XCTAssertEqual(audit.proposed.zone, "vpn")
        XCTAssertEqual(audit.proposed.table, 100)
    }

    func testProtoXrayTriggersCorrectionSheet() {
        let audit = XrayParameterGuard.evaluate(
            interfaceName: "xray",
            proto: "xray",
            device: "xray0",
            ipAddress: "172.19.0.1/30",
            netmask: nil,
            gateway: nil,
            zone: "vpn",
            existingInterfaces: []
        )

        XCTAssertTrue(audit.needsCorrection)
        XCTAssertTrue(audit.issues.contains(.invalidProto("xray")))
        XCTAssertEqual(audit.proposed.proto, "static")
    }

    func testNonVPNZoneAndGatewayTriggerCorrectionSheet() {
        let audit = XrayParameterGuard.evaluate(
            interfaceName: "xray",
            proto: "static",
            device: "xray0",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.252",
            gateway: "172.19.0.2",
            zone: "wan",
            existingInterfaces: []
        )

        XCTAssertTrue(audit.needsCorrection)
        XCTAssertTrue(audit.issues.contains(.invalidZone("wan")))
        XCTAssertTrue(audit.issues.contains(.gatewayNotAllowed("172.19.0.2")))
        XCTAssertEqual(audit.proposed.zone, "vpn")
    }

    func testSlash30OverlapNamesBothInterfacesAndProposesFreeSubnet() {
        let conflicting = NetworkInterfaceInfo(
            name: "wg0",
            device: "wg0",
            proto: "wireguard",
            ipAddress: "172.19.0.2/30",
            netmask: nil,
            zone: "vpn"
        )
        let audit = XrayParameterGuard.evaluate(
            interfaceName: "xray",
            proto: "static",
            device: "xray0",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.252",
            gateway: nil,
            zone: "vpn",
            existingInterfaces: [conflicting]
        )

        XCTAssertTrue(audit.needsCorrection)
        XCTAssertEqual(audit.overlap?.xrayInterface, "xray")
        XCTAssertEqual(audit.overlap?.otherInterface, "wg0")
        XCTAssertNotEqual(audit.proposed.ipaddr, "172.19.0.1")
        XCTAssertEqual(audit.proposed.ipaddr, "172.19.0.5")
    }

    func testRouterDriftReasonsTriggerCorrectionSheet() {
        let audit = XrayParameterGuard.evaluate(
            interfaceName: "xray",
            proto: "static",
            device: "xray0",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.252",
            gateway: nil,
            zone: "vpn",
            existingInterfaces: [],
            routerDriftReasons: ["table100", "zone_masq", "forwarding"]
        )

        XCTAssertTrue(audit.needsCorrection)
        XCTAssertTrue(audit.issues.contains(.missingTable100))
        XCTAssertTrue(audit.issues.contains(.missingFirewallMasqOrMtuFix))
        XCTAssertTrue(audit.issues.contains(.missingLanToVpnForwarding))
    }

    @MainActor
    func testCreateXrayInterfaceWithoutProfileUsesXraySetupViaSafeApply() async {
        var commands: [String] = []
        let service = RouterService()
        service.host = "192.168.1.1"
        service.password = "test"
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            commands.append(cmd)
            if cmd.contains("safe-arm") {
                return SSHResult(code: 0, out: "ok\ntoken=abc\n", err: "")
            }
            if cmd.contains("xray-setup") {
                return SSHResult(code: 0, out: "ok\nmode=setup\niface=xray\ndevice=xray0\nipaddr=172.19.0.1\n", err: "")
            }
            if cmd.contains("iface-list") {
                return SSHResult(code: 0, out: "[]", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let ok = await service.createXrayInterface(name: "xray", zone: "wan", profile: nil)
        XCTAssertTrue(ok)
        XCTAssertTrue(commands.contains { $0.contains("safe-arm") })
        XCTAssertTrue(commands.contains { $0.contains("xray-setup") && $0.contains("xray") && $0.contains("xray0") && $0.contains("none") })
        XCTAssertFalse(commands.contains { $0.contains("172.19.0.1") })
        XCTAssertFalse(commands.contains { $0.contains("iface-set") })
    }
}
