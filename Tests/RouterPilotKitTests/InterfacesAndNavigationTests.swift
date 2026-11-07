import XCTest
@testable import RouterPilotKit

final class InterfacesAndNavigationTests: XCTestCase {
    // 1. Test JSON parsing of interfaces_json in RouterStatus.parse
    func testInterfacesJSONParsing() throws {
        let json = """
        [{"name":"wan","device":"eth0","isUp":true,"proto":"dhcp","ipAddress":"192.168.1.100","netmask":"255.255.255.0","gateway":"192.168.1.1","dnsServers":["1.1.1.1","1.0.0.1"],"zone":"wan","isVPN":false,"rxBytes":1048576,"txBytes":524288,"uptime":7200,"protection":{"isActiveSession":false,"isDefaultGateway":true,"isSystemCore":false,"canDown":true,"canDelete":false,"reasons":["default_gateway"]}},{"name":"br-lan","device":"br-lan","isUp":true,"proto":"static","ipAddress":"192.168.0.1","netmask":"255.255.255.0","dnsServers":[],"zone":"lan","isVPN":false,"protection":{"isActiveSession":true,"isDefaultGateway":false,"isSystemCore":true,"canDown":false,"canDelete":false,"reasons":["active_ssh_session","system_core"]}}]
        """
        // Test parsing via string line
        let status = RouterStatus.parse("hostname=OpenWrt\ninterfaces_json=\(json)\n")
        XCTAssertEqual(status.interfaces.count, 2)

        let wan = status.interfaces[0]
        XCTAssertEqual(wan.name, "wan")
        XCTAssertEqual(wan.device, "eth0")
        XCTAssertTrue(wan.isUp)
        XCTAssertEqual(wan.proto, "dhcp")
        XCTAssertEqual(wan.ipAddress, "192.168.1.100")
        XCTAssertEqual(wan.netmask, "255.255.255.0")
        XCTAssertEqual(wan.gateway, "192.168.1.1")
        XCTAssertEqual(wan.dnsServers, ["1.1.1.1", "1.0.0.1"])
        XCTAssertEqual(wan.zone, "wan")
        XCTAssertFalse(wan.isVPN)
        XCTAssertEqual(wan.kind, .wan)
        XCTAssertEqual(wan.rxBytes, 1048576)
        XCTAssertEqual(wan.txBytes, 524288)
        XCTAssertEqual(wan.uptime, 7200)
        XCTAssertTrue(wan.protection.isDefaultGateway)
        XCTAssertFalse(wan.protection.canDelete)

        let lan = status.interfaces[1]
        XCTAssertEqual(lan.name, "br-lan")
        XCTAssertEqual(lan.kind, .lan)
        XCTAssertTrue(lan.protection.isActiveSession)
        XCTAssertTrue(lan.protection.isSystemCore)
        XCTAssertFalse(lan.protection.canDown)
        XCTAssertFalse(lan.protection.canDelete)

        // Also test parsing via kv dictionary directly
        let statusFromKV = RouterStatus.parse(["hostname": "OpenWrt", "interfaces_json": json])
        XCTAssertEqual(statusFromKV.interfaces.count, 2)
        XCTAssertEqual(statusFromKV.interfaces[0].name, "wan")
        XCTAssertEqual(statusFromKV.interfaces[1].name, "br-lan")
    }

    // 2. Test fallback interface generation in RouterStatus.parse when interfaces_json is absent
    func testFallbackInterfacesGeneration() {
        // Case 1: WAN device, gateway, and tunnels present
        let text1 = """
        hostname=openwrt
        wan_dev=eth1
        wan_gw=10.0.0.1
        wan_state=ok
        dns=1.1.1.1 8.8.8.8
        tunnels=awg0
        awg0_present=1
        awg0_addr=10.8.0.2/24
        awg0_hs_age=10
        awg0_probe=1
        probe_age=5
        probe_tunnel=awg0
        probe_tunnel_ok=1
        """
        let status1 = RouterStatus.parse(text1)
        XCTAssertEqual(status1.interfaces.count, 2)

        let wan1 = status1.interfaces[0]
        XCTAssertEqual(wan1.name, "eth1")
        XCTAssertTrue(wan1.isUp)
        XCTAssertEqual(wan1.proto, "dhcp")
        XCTAssertEqual(wan1.gateway, "10.0.0.1")
        XCTAssertEqual(wan1.dnsServers, ["1.1.1.1", "8.8.8.8"])
        XCTAssertEqual(wan1.zone, "wan")
        XCTAssertEqual(wan1.kind, .wan)
        XCTAssertTrue(wan1.protection.isDefaultGateway)
        XCTAssertFalse(wan1.protection.canDelete)

        let tunnel1 = status1.interfaces[1]
        XCTAssertEqual(tunnel1.name, "awg0")
        XCTAssertTrue(tunnel1.isUp)
        XCTAssertEqual(tunnel1.proto, "amneziawg")
        XCTAssertEqual(tunnel1.ipAddress, "10.8.0.2/24")
        XCTAssertEqual(tunnel1.zone, "vpn")
        XCTAssertTrue(tunnel1.isVPN)
        XCTAssertEqual(tunnel1.kind, .vpn)
        XCTAssertTrue(tunnel1.protection.canDelete)

        // Case 2: Empty wan_dev, but wan_gw present -> falls back to "wan" name
        let text2 = """
        hostname=openwrt
        wan_dev=
        wan_gw=192.168.1.1
        wan_state=ok
        """
        let status2 = RouterStatus.parse(text2)
        XCTAssertEqual(status2.interfaces.count, 1)
        let wan2 = status2.interfaces[0]
        XCTAssertEqual(wan2.name, "wan")
        XCTAssertTrue(wan2.isUp)
        XCTAssertEqual(wan2.gateway, "192.168.1.1")

        // Case 3: WAN down state -> isUp is false
        let text3 = """
        hostname=openwrt
        wan_dev=eth0
        wan_gw=192.168.1.1
        wan_state=down
        probe_age=0
        probe_ru=0
        probe_gw=0
        """
        let status3 = RouterStatus.parse(text3)
        XCTAssertEqual(status3.interfaces.count, 1)
        let wan3 = status3.interfaces[0]
        XCTAssertEqual(wan3.name, "eth0")
        XCTAssertFalse(wan3.isUp)

        // Case 4: WAN noISP state -> isUp is false
        let text4 = """
        hostname=openwrt
        wan_dev=eth0
        wan_gw=192.168.1.1
        wan_state=no_isp
        probe_age=5
        probe_ru=0
        probe_gw=0
        """
        let status4 = RouterStatus.parse(text4)
        XCTAssertEqual(status4.interfaces.count, 1)
        let wan4 = status4.interfaces[0]
        XCTAssertFalse(wan4.isUp)
    }

    // 3. Test Page.interfaces properties (mobileTab == .internet, icon)
    func testPageInterfacesProperties() {
        XCTAssertEqual(Page.interfaces.rawValue, "Интерфейсы")
        XCTAssertEqual(Page.interfaces.icon, "rectangle.stack")
        XCTAssertEqual(Page.interfaces.mobileTitle, "Интерфейсы")
        XCTAssertEqual(Page.interfaces.mobileTab, .internet)
    }

    // 4. Test MobileTab.internet properties (title == "Интернет", icon == "globe")
    func testMobileTabInternetProperties() {
        XCTAssertEqual(MobileTab.internet.title, "Интернет")
        XCTAssertEqual(MobileTab.internet.icon, "globe")
        XCTAssertEqual(MobileTab.vpn, .internet)
    }

    // 5. Test PageGroup.internet contains .interfaces and .lan
    func testPageGroupInternetContainsInterfaces() {
        XCTAssertTrue(PageGroup.internet.pages.contains(.interfaces))
        XCTAssertTrue(PageGroup.internet.pages.contains(.lan))
        XCTAssertEqual(PageGroup.internet.pages, [.interfaces, .mode, .tunnels, .rules, .dns, .lan])
        XCTAssertEqual(Page.lan.mobileTab, .internet)
    }
}
