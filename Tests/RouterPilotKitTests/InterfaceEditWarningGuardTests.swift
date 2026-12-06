import XCTest
@testable import RouterPilotKit

final class InterfaceEditWarningGuardTests: XCTestCase {
    private let lanInterface = NetworkInterfaceInfo(
        name: "lan",
        device: "br-lan",
        proto: "static",
        ipAddress: "192.168.1.1",
        netmask: "255.255.255.0",
        zone: "lan"
    )

    private let wanPrivateDHCP = NetworkInterfaceInfo(
        name: "wan",
        device: "eth0",
        proto: "dhcp",
        ipAddress: "192.168.0.10",
        netmask: "255.255.255.0",
        zone: "wan"
    )

    private let xrayInterface = NetworkInterfaceInfo(
        name: "xray0",
        device: "xray0",
        proto: "static",
        vpnType: "xray",
        ipAddress: "172.19.0.1",
        netmask: "255.255.255.252",
        zone: "vpn",
        isVPN: true
    )

    private let awgInterface = NetworkInterfaceInfo(
        name: "awg0",
        device: "awg0",
        proto: "amneziawg",
        vpnType: "amneziawg",
        ipAddress: "10.8.0.2",
        netmask: "255.255.255.255",
        zone: "vpn",
        isVPN: true
    )

    // MARK: - Dangerous combinations

    func testDHCPOnTunWarns() {
        let report = InterfaceEditWarningGuard.evaluate(
            interface: xrayInterface,
            originalProto: "static",
            newProto: "dhcp",
            originalZone: "vpn",
            newZone: "vpn",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.252",
            existingInterfaces: [lanInterface, wanPrivateDHCP, xrayInterface]
        )
        XCTAssertTrue(report.hasWarnings)
        XCTAssertTrue(report.warnings.contains(.vpnInvalidProto(interfaceName: "xray0", proto: "dhcp")))
        XCTAssertTrue(report.message.contains("xray0"))
    }

    func testUnknownProtoOnTunWarns() {
        let tun = NetworkInterfaceInfo(name: "tun0", device: "tun0", proto: "static", zone: "vpn", isVPN: true)
        let report = InterfaceEditWarningGuard.evaluate(
            interface: tun,
            originalProto: "static",
            newProto: "bogusproto",
            originalZone: "vpn",
            newZone: "vpn",
            ipAddress: nil,
            netmask: nil,
            existingInterfaces: [lanInterface, tun]
        )
        XCTAssertTrue(report.hasWarnings)
        XCTAssertTrue(report.warnings.contains(.vpnInvalidProto(interfaceName: "tun0", proto: "bogusproto")))
    }

    func testVPNInWanZoneWarns() {
        let report = InterfaceEditWarningGuard.evaluate(
            interface: awgInterface,
            originalProto: "amneziawg",
            newProto: "amneziawg",
            originalZone: "vpn",
            newZone: "wan",
            ipAddress: "10.8.0.2",
            netmask: "255.255.255.255",
            existingInterfaces: [lanInterface, wanPrivateDHCP, awgInterface]
        )
        XCTAssertTrue(report.hasWarnings)
        XCTAssertTrue(report.warnings.contains(.vpnInWanZone(interfaceName: "awg0")))
        XCTAssertTrue(report.message.contains("wan"))
    }

    func testVPNRemovedFromVpnZoneWarns() {
        let report = InterfaceEditWarningGuard.evaluate(
            interface: awgInterface,
            originalProto: "amneziawg",
            newProto: "amneziawg",
            originalZone: "vpn",
            newZone: "",
            ipAddress: "10.8.0.2",
            netmask: "255.255.255.255",
            existingInterfaces: [lanInterface, awgInterface]
        )
        XCTAssertTrue(report.hasWarnings)
        XCTAssertTrue(report.warnings.contains(.vpnRemovedFromVpnZone(interfaceName: "awg0", newZone: nil)))
    }

    func testLANWANSubnetOverlapWarnsNamingBothInterfaces() {
        let report = InterfaceEditWarningGuard.evaluate(
            interface: lanInterface,
            originalProto: "static",
            newProto: "static",
            originalZone: "lan",
            newZone: "lan",
            ipAddress: "192.168.0.1",
            netmask: "255.255.255.0",
            existingInterfaces: [lanInterface, wanPrivateDHCP]
        )
        XCTAssertTrue(report.hasWarnings)
        XCTAssertTrue(report.warnings.contains(.subnetOverlap(
            interfaceName: "lan",
            subnet: "192.168.0.1/24",
            otherInterface: "wan",
            otherSubnet: "192.168.0.10/24"
        )))
        XCTAssertTrue(report.message.contains("lan"))
        XCTAssertTrue(report.message.contains("wan"))
    }

    func testLANOverlapWithTunSlash30WarnsNamingBothInterfaces() {
        let report = InterfaceEditWarningGuard.evaluate(
            interface: lanInterface,
            originalProto: "static",
            newProto: "static",
            originalZone: "lan",
            newZone: "lan",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.0",
            existingInterfaces: [lanInterface, wanPrivateDHCP, xrayInterface]
        )
        XCTAssertTrue(report.hasWarnings)
        XCTAssertTrue(report.warnings.contains(.subnetOverlap(
            interfaceName: "lan",
            subnet: "172.19.0.1/24",
            otherInterface: "xray0",
            otherSubnet: "172.19.0.1/30"
        )))
        XCTAssertTrue(report.message.contains("lan"))
        XCTAssertTrue(report.message.contains("xray0"))
    }

    func testTunSlash30OverlapWithLANWarns() {
        let report = InterfaceEditWarningGuard.evaluate(
            interface: xrayInterface,
            originalProto: "static",
            newProto: "static",
            originalZone: "vpn",
            newZone: "vpn",
            ipAddress: "192.168.1.5",
            netmask: "255.255.255.252",
            existingInterfaces: [lanInterface, wanPrivateDHCP, xrayInterface]
        )
        XCTAssertTrue(report.hasWarnings)
        XCTAssertTrue(report.warnings.contains(.subnetOverlap(
            interfaceName: "xray0",
            subnet: "192.168.1.5/30",
            otherInterface: "lan",
            otherSubnet: "192.168.1.1/24"
        )))
    }

    // MARK: - Normal setups & corrections (zero false alarms)

    func testPrivateWANWithoutOverlapIsQuiet() {
        // Dual NAT: WAN is 192.168.0.10/24 via DHCP, LAN is 192.168.1.1/24 static.
        let lanEdit = InterfaceEditWarningGuard.evaluate(
            interface: lanInterface,
            originalProto: "static",
            newProto: "static",
            originalZone: "lan",
            newZone: "lan",
            ipAddress: "192.168.1.1",
            netmask: "255.255.255.0",
            existingInterfaces: [lanInterface, wanPrivateDHCP, xrayInterface]
        )
        XCTAssertFalse(lanEdit.hasWarnings)

        let wanEdit = InterfaceEditWarningGuard.evaluate(
            interface: wanPrivateDHCP,
            originalProto: "dhcp",
            newProto: "dhcp",
            originalZone: "wan",
            newZone: "wan",
            ipAddress: "192.168.0.10",
            netmask: "255.255.255.0",
            existingInterfaces: [lanInterface, wanPrivateDHCP, xrayInterface]
        )
        XCTAssertFalse(wanEdit.hasWarnings)
    }

    func testBridgeModeWithoutOverlapIsQuiet() {
        let bridgeLan = NetworkInterfaceInfo(
            name: "lan",
            device: "br-lan",
            proto: "static",
            ipAddress: "192.168.1.2",
            netmask: "255.255.255.0",
            gateway: "192.168.1.1",
            zone: "lan"
        )
        let unusedWan = NetworkInterfaceInfo(name: "wan", device: "eth0", isUp: false, proto: "none", zone: "wan")
        let report = InterfaceEditWarningGuard.evaluate(
            interface: bridgeLan,
            originalProto: "static",
            newProto: "static",
            originalZone: "lan",
            newZone: "lan",
            ipAddress: "192.168.1.2",
            netmask: "255.255.255.0",
            existingInterfaces: [bridgeLan, unusedWan]
        )
        XCTAssertFalse(report.hasWarnings)
    }

    func testCorrectXrayResaveIsQuiet() {
        let report = InterfaceEditWarningGuard.evaluate(
            interface: xrayInterface,
            originalProto: "static",
            newProto: "static",
            originalZone: "vpn",
            newZone: "vpn",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.252",
            existingInterfaces: [lanInterface, wanPrivateDHCP, xrayInterface]
        )
        XCTAssertFalse(report.hasWarnings)
    }

    func testFixingVPNZoneFromWanToVpnIsQuiet() {
        let brokenXray = NetworkInterfaceInfo(
            name: "xray0",
            device: "xray0",
            proto: "static",
            vpnType: "xray",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.252",
            zone: "wan",
            isVPN: true
        )
        let report = InterfaceEditWarningGuard.evaluate(
            interface: brokenXray,
            originalProto: "static",
            newProto: "static",
            originalZone: "wan",
            newZone: "vpn",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.252",
            existingInterfaces: [lanInterface, wanPrivateDHCP, brokenXray]
        )
        XCTAssertFalse(report.hasWarnings)
    }

    func testFixingTunProtoFromDHCPToStaticIsQuiet() {
        let brokenXray = NetworkInterfaceInfo(
            name: "xray0",
            device: "xray0",
            proto: "dhcp",
            vpnType: "xray",
            zone: "vpn",
            isVPN: true
        )
        let report = InterfaceEditWarningGuard.evaluate(
            interface: brokenXray,
            originalProto: "dhcp",
            newProto: "static",
            originalZone: "vpn",
            newZone: "vpn",
            ipAddress: "172.19.0.1",
            netmask: "255.255.255.252",
            existingInterfaces: [lanInterface, wanPrivateDHCP, brokenXray]
        )
        XCTAssertFalse(report.hasWarnings)
    }

    func testDuplicateDHCPv4OnSameDeviceWarns() {
        let wan6Wrong = NetworkInterfaceInfo(
            name: "wan6",
            device: "eth0",
            proto: "dhcp",
            zone: "wan"
        )
        let report = InterfaceEditWarningGuard.evaluate(
            interface: wanPrivateDHCP,
            originalProto: "static",
            newProto: "dhcp",
            originalZone: "wan",
            newZone: "wan",
            ipAddress: nil,
            netmask: nil,
            existingInterfaces: [lanInterface, wanPrivateDHCP, wan6Wrong],
            device: "eth0"
        )
        XCTAssertTrue(report.hasWarnings)
        XCTAssertTrue(report.warnings.contains(.duplicateDHCPv4(interfaceName: "wan", device: "eth0", otherInterface: "wan6")))
    }

    func testWan6WithDHCPProtoWarnsAndMarksConfigurationError() {
        let wan6Wrong = NetworkInterfaceInfo(
            name: "wan6",
            device: "eth1",
            proto: "dhcp",
            zone: "wan"
        )
        XCTAssertTrue(wan6Wrong.hasIPv6NameWithIPv4DHCP)
        XCTAssertNotNil(wan6Wrong.configurationError(among: [lanInterface, wan6Wrong]))

        let wan6Fixed = NetworkInterfaceInfo(
            name: "wan6",
            device: "eth1",
            proto: "dhcpv6",
            zone: "wan"
        )
        XCTAssertFalse(wan6Fixed.hasIPv6NameWithIPv4DHCP)
        XCTAssertNil(wan6Fixed.configurationError(among: [lanInterface, wan6Fixed]))

        let report = InterfaceEditWarningGuard.evaluate(
            interface: wan6Wrong,
            originalProto: "dhcpv6",
            newProto: "dhcp",
            originalZone: "wan",
            newZone: "wan",
            ipAddress: nil,
            netmask: nil,
            existingInterfaces: [lanInterface, wan6Wrong],
            device: "eth1"
        )
        XCTAssertTrue(report.warnings.contains(.ipv6InterfaceUsesDHCPv4(interfaceName: "wan6")))
    }

    func testWANDisruptiveChangeWarnsWhenRequested() {
        let report = InterfaceEditWarningGuard.evaluate(
            interface: wanPrivateDHCP,
            originalProto: "dhcp",
            newProto: "static",
            originalZone: "wan",
            newZone: "wan",
            ipAddress: "192.168.0.20",
            netmask: "255.255.255.0",
            existingInterfaces: [lanInterface, wanPrivateDHCP],
            device: "eth0",
            wanParametersChanged: true,
            warnOnWANDisruption: true
        )
        XCTAssertTrue(report.warnings.contains(.wanDisruptiveChange(interfaceName: "wan")))
    }

    func testSwitchingInterfaceWithWorkingIPv4ToDHCPv6Warns() {
        let wanWithLiveIPv4 = NetworkInterfaceInfo(
            name: "wan",
            device: "eth1",
            isUp: true,
            proto: "dhcp",
            ipAddress: "198.51.100.10",
            zone: "wan"
        )
        let report = InterfaceEditWarningGuard.evaluate(
            interface: wanWithLiveIPv4,
            originalProto: "dhcp",
            newProto: "dhcpv6",
            originalZone: "wan",
            newZone: "wan",
            ipAddress: nil,
            netmask: nil,
            existingInterfaces: [lanInterface, wanWithLiveIPv4],
            device: "eth1"
        )
        XCTAssertTrue(report.warnings.contains(.ipv6OnlyProtoDropsWorkingIPv4(interfaceName: "wan")))
        XCTAssertTrue(report.message.contains("потеряет IPv4-адрес"))
        XCTAssertTrue(report.message.contains("wan6"))

        // Also warns when IPv4 default gateway routes via this interface even if ipAddress was omitted.
        let wanDefaultRoute = NetworkInterfaceInfo(
            name: "wan",
            device: "eth1",
            isUp: true,
            proto: "dhcp",
            zone: "wan",
            protection: InterfaceProtection(isDefaultGateway: true)
        )
        let gwReport = InterfaceEditWarningGuard.evaluate(
            interface: wanDefaultRoute,
            originalProto: "dhcp",
            newProto: "dhcpv6",
            originalZone: "wan",
            newZone: "wan",
            ipAddress: nil,
            netmask: nil,
            existingInterfaces: [lanInterface, wanDefaultRoute],
            device: "eth1"
        )
        XCTAssertTrue(gwReport.warnings.contains(.ipv6OnlyProtoDropsWorkingIPv4(interfaceName: "wan")))
    }

    func testSwitchingWan6OrInterfaceWithoutIPv4ToDHCPv6DoesNotShowIPv4LossWarning() {
        let wan6WithIPv4 = NetworkInterfaceInfo(
            name: "wan6",
            device: "eth1",
            isUp: true,
            proto: "dhcp",
            ipAddress: "198.51.100.11",
            zone: "wan"
        )
        let wan6Report = InterfaceEditWarningGuard.evaluate(
            interface: wan6WithIPv4,
            originalProto: "dhcp",
            newProto: "dhcpv6",
            originalZone: "wan",
            newZone: "wan",
            ipAddress: nil,
            netmask: nil,
            existingInterfaces: [lanInterface, wan6WithIPv4],
            device: "eth1"
        )
        XCTAssertFalse(wan6Report.warnings.contains(.ipv6OnlyProtoDropsWorkingIPv4(interfaceName: "wan6")))

        let wanIPv6Only = NetworkInterfaceInfo(
            name: "wan",
            device: "eth1",
            isUp: true,
            proto: "dhcp",
            ipAddress: nil,
            zone: "wan",
            protection: InterfaceProtection(isDefaultGateway: false),
            ip6Address: "2001:db8::10/64"
        )
        let noIPv4Report = InterfaceEditWarningGuard.evaluate(
            interface: wanIPv6Only,
            originalProto: "dhcp",
            newProto: "dhcpv6",
            originalZone: "wan",
            newZone: "wan",
            ipAddress: nil,
            netmask: nil,
            existingInterfaces: [lanInterface, wanIPv6Only],
            device: "eth1"
        )
        XCTAssertFalse(noIPv4Report.warnings.contains(.ipv6OnlyProtoDropsWorkingIPv4(interfaceName: "wan")))
    }
}
