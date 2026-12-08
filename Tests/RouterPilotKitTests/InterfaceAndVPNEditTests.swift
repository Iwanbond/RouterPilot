import XCTest
@testable import RouterPilotKit

final class InterfaceAndVPNEditTests: XCTestCase {

    // MARK: - InterfaceEditView Validations

    func testInterfaceEditViewValidationIPv4() {
        XCTAssertTrue(InterfaceEditView.isValidIPv4("192.168.1.1"))
        XCTAssertTrue(InterfaceEditView.isValidIPv4("10.0.0.1"))
        XCTAssertTrue(InterfaceEditView.isValidIPv4("255.255.255.0"))
        XCTAssertTrue(InterfaceEditView.isValidIPv4("0.0.0.0"))
        XCTAssertTrue(InterfaceEditView.isValidIPv4("127.0.0.1"))

        XCTAssertFalse(InterfaceEditView.isValidIPv4("256.0.0.1"))
        XCTAssertFalse(InterfaceEditView.isValidIPv4("192.168.1"))
        XCTAssertFalse(InterfaceEditView.isValidIPv4("192.168.1.1.1"))
        XCTAssertFalse(InterfaceEditView.isValidIPv4("192.168.01.1"))
        XCTAssertFalse(InterfaceEditView.isValidIPv4("abc"))
        XCTAssertFalse(InterfaceEditView.isValidIPv4(""))
        XCTAssertFalse(InterfaceEditView.isValidIPv4("192.168.1.-1"))
    }

    func testInterfaceEditViewValidationMAC() {
        XCTAssertTrue(InterfaceEditView.isValidMAC(""))
        XCTAssertTrue(InterfaceEditView.isValidMAC("00:11:22:33:44:55"))
        XCTAssertTrue(InterfaceEditView.isValidMAC("AA:BB:CC:DD:EE:FF"))
        XCTAssertTrue(InterfaceEditView.isValidMAC("00-11-22-33-44-55"))
        XCTAssertTrue(InterfaceEditView.isValidMAC("aa:bb:cc:dd:ee:ff"))

        XCTAssertFalse(InterfaceEditView.isValidMAC("00:11:22:33:44"))
        XCTAssertFalse(InterfaceEditView.isValidMAC("00:11:22:33:44:55:66"))
        XCTAssertFalse(InterfaceEditView.isValidMAC("GG:11:22:33:44:55"))
        XCTAssertFalse(InterfaceEditView.isValidMAC("random string"))
    }

    func testInterfaceEditViewValidationUsername() {
        XCTAssertTrue(InterfaceEditView.isValidUsername("user123"))
        XCTAssertTrue(InterfaceEditView.isValidUsername("client_01@isp.net"))
        XCTAssertTrue(InterfaceEditView.isValidUsername("my-login.test"))

        XCTAssertFalse(InterfaceEditView.isValidUsername(""))
        XCTAssertFalse(InterfaceEditView.isValidUsername("user name"))
        XCTAssertFalse(InterfaceEditView.isValidUsername("user#1"))
        XCTAssertFalse(InterfaceEditView.isValidUsername(String(repeating: "a", count: 65)))
    }

    func testInterfaceEditViewValidationMTU() {
        XCTAssertTrue(InterfaceEditView.isValidMTU("576"))
        XCTAssertTrue(InterfaceEditView.isValidMTU("1500"))
        XCTAssertTrue(InterfaceEditView.isValidMTU("9200"))
        XCTAssertTrue(InterfaceEditView.isValidMTU("1280"))

        XCTAssertFalse(InterfaceEditView.isValidMTU("575"))
        XCTAssertFalse(InterfaceEditView.isValidMTU("9201"))
        XCTAssertFalse(InterfaceEditView.isValidMTU("0"))
        XCTAssertFalse(InterfaceEditView.isValidMTU("-1500"))
        XCTAssertFalse(InterfaceEditView.isValidMTU("auto"))
    }

    func testInterfaceEditViewValidationMetric() {
        XCTAssertTrue(InterfaceEditView.isValidMetric(""))
        XCTAssertTrue(InterfaceEditView.isValidMetric("0"))
        XCTAssertTrue(InterfaceEditView.isValidMetric("10"))
        XCTAssertTrue(InterfaceEditView.isValidMetric("65535"))

        XCTAssertFalse(InterfaceEditView.isValidMetric("-1"))
        XCTAssertFalse(InterfaceEditView.isValidMetric("65536"))
        XCTAssertFalse(InterfaceEditView.isValidMetric("abc"))
    }

    func testInterfaceEditViewValidationDNSList() {
        XCTAssertTrue(InterfaceEditView.isValidDNSList(""))
        XCTAssertTrue(InterfaceEditView.isValidDNSList("8.8.8.8"))
        XCTAssertTrue(InterfaceEditView.isValidDNSList("1.1.1.1 8.8.4.4"))
        XCTAssertTrue(InterfaceEditView.isValidDNSList("77.88.8.8 77.88.8.1 1.0.0.1"))

        XCTAssertFalse(InterfaceEditView.isValidDNSList("8.8.8.8 bad_ip"))
        XCTAssertFalse(InterfaceEditView.isValidDNSList("256.0.0.1"))
    }

    func testInterfaceDNSAddressesAreOnePerPillAndKeepOrder() {
        let iface = NetworkInterfaceInfo(
            name: "wan",
            proto: "dhcp",
            dnsServers: ["1.1.1.1", "1.0.0.1", "8.8.8.8", "8.8.4.4"]
        )
        let view = InterfaceEditView(interface: iface)
        XCTAssertEqual(view.dnsAddressList, ["1.1.1.1", "1.0.0.1", "8.8.8.8", "8.8.4.4"])
        XCTAssertEqual(view.dns, "1.1.1.1 1.0.0.1 8.8.8.8 8.8.4.4")

        var list = view.dnsAddressList
        XCTAssertEqual(InterfaceEditView.addDNSAddress("9.9.9.9", to: &list, isIPv6: false), .added)
        XCTAssertEqual(list.last, "9.9.9.9")
        XCTAssertEqual(InterfaceEditView.addDNSAddress("1.1.1.1 8.8.8.8", to: &list, isIPv6: false), .invalid)
        XCTAssertEqual(InterfaceEditView.addDNSAddress("1.1.1.1,8.8.8.8", to: &list, isIPv6: false), .invalid)
        XCTAssertEqual(InterfaceEditView.addDNSAddress("1.1.1.1/32", to: &list, isIPv6: false), .invalid)
        XCTAssertEqual(InterfaceEditView.addDNSAddress("9.9.9.9", to: &list, isIPv6: false), .duplicate)
        XCTAssertEqual(list, ["1.1.1.1", "1.0.0.1", "8.8.8.8", "8.8.4.4", "9.9.9.9"])

        var full = (1...10).map { "1.1.1.\($0)" }
        XCTAssertEqual(InterfaceEditView.addDNSAddress("9.9.9.9", to: &full, isIPv6: false), .full)
        XCTAssertEqual(full.count, 10)

        var v6: [String] = []
        XCTAssertEqual(InterfaceEditView.addDNSAddress("2001:4860:4860::8888", to: &v6, isIPv6: true), .added)
        XCTAssertEqual(InterfaceEditView.addDNSAddress("1.1.1.1", to: &v6, isIPv6: true), .invalid)
        XCTAssertEqual(v6, ["2001:4860:4860::8888"])

        let saved = InterfaceEditView(interface: iface, dns: "8.8.8.8 1.1.1.1")
        XCTAssertEqual(saved.dnsAddressList, ["8.8.8.8", "1.1.1.1"])
        XCTAssertEqual(saved.buildChangedParams()["dns"], "8.8.8.8 1.1.1.1")
    }

    func testInterfaceEditViewBuildParamsAndValidation() {
        let iface = NetworkInterfaceInfo(
            name: "lan",
            device: "br-lan",
            isUp: true,
            proto: "static",
            ipAddress: "192.168.1.1",
            netmask: "255.255.255.0",
            gateway: "",
            dnsServers: ["1.1.1.1"],
            zone: "lan",
            protection: InterfaceProtection(isSystemCore: true, canDown: false, canDelete: false)
        )

        let view = InterfaceEditView(interface: iface)
        XCTAssertNil(view.validate())

        let params = view.buildParams()
        XCTAssertEqual(params["proto"], "static")
        XCTAssertEqual(params["ipaddr"], "192.168.1.1")
        XCTAssertEqual(params["netmask"], "255.255.255.0")
        XCTAssertEqual(params["enabled"], "1")
        XCTAssertEqual(params["zone"], "lan")

        // Invalidate IP
        let viewInvalid = InterfaceEditView(interface: iface, ipaddr: "999.999.999.999")
        XCTAssertNotNil(viewInvalid.validate())
        XCTAssertEqual(viewInvalid.validate(), "Некорректный IPv4-адрес")

        // PPPoE setup
        let pppoeIface = NetworkInterfaceInfo(
            name: "wan",
            device: "eth0",
            isUp: true,
            proto: "pppoe",
            zone: "wan",
            protection: InterfaceProtection(isDefaultGateway: true, canDelete: false)
        )
        let pppoeView = InterfaceEditView(
            interface: pppoeIface,
            proto: "pppoe",
            username: "test-client@isp",
            password: "secret123",
            mtu: "1492"
        )
        XCTAssertNil(pppoeView.validate())

        let pppoeParams = pppoeView.buildParams()
        XCTAssertEqual(pppoeParams["proto"], "pppoe")
        XCTAssertEqual(pppoeParams["username"], "test-client@isp")
        XCTAssertEqual(pppoeParams["password"], "secret123")
        XCTAssertEqual(pppoeParams["mtu"], "1492")
    }

    // MARK: - VPNEditView Tests

    func testVPNEditViewCurve25519DerivationAndCopy() {
        let privBase64 = "cFm2u39Lg2wyBSlFoj0Vxu1Ha+1K070N/S9KrbLpbXg="
        let expectedPubBase64 = "QcUxExQ8jRIHXFBYuU+5EUSOhZBrey1i3kZyn2C+gQs="

        let viewEmpty = VPNEditView(vpn: "awg0")
        XCTAssertNil(viewEmpty.derivedPublicKey)
        XCTAssertFalse(viewEmpty.copyDerivedPublicKey())

        let viewValid = VPNEditView(vpn: "awg0", privateKey: privBase64)
        XCTAssertEqual(viewValid.derivedPublicKey, expectedPubBase64)
        XCTAssertTrue(viewValid.copyDerivedPublicKey())

        // Test invalid base64 / length
        let viewInvalid = VPNEditView(vpn: "awg0", privateKey: "invalid-base-64")
        XCTAssertNil(viewInvalid.derivedPublicKey)
        XCTAssertFalse(viewInvalid.copyDerivedPublicKey())
    }

    func testVPNEditViewBuildConfigAndAWGParse() {
        let privBase64 = "cFm2u39Lg2wyBSlFoj0Vxu1Ha+1K070N/S9KrbLpbXg="
        let serverPubBase64 = "QcUxExQ8jRIHXFBYuU+5EUSOhZBrey1i3kZyn2C+gQs="

        let view = VPNEditView(
            vpn: "awg0",
            address: "10.0.0.2/32",
            endpoint: "198.51.100.1:51820",
            privateKey: privBase64,
            peerPublicKey: serverPubBase64,
            jc: "4",
            jmin: "40",
            jmax: "70",
            s1: "15",
            s2: "20",
            h1: "1",
            h2: "2",
            h3: "3",
            h4: "4"
        )

        XCTAssertNil(view.validate())

        let configText = view.buildConfigText()
        XCTAssertTrue(configText.contains("[Interface]"))
        XCTAssertTrue(configText.contains("[Peer]"))
        XCTAssertTrue(configText.contains("PrivateKey = \(privBase64)"))
        XCTAssertTrue(configText.contains("Address = 10.0.0.2/32"))
        XCTAssertTrue(configText.contains("PublicKey = \(serverPubBase64)"))
        XCTAssertTrue(configText.contains("Endpoint = 198.51.100.1:51820"))
        XCTAssertTrue(configText.contains("Jc = 4"))
        XCTAssertTrue(configText.contains("AllowedIPs = 0.0.0.0/0"))

        let parsed = AWGConfig.parse(configText)
        XCTAssertTrue(parsed.isComplete)
        XCTAssertEqual(parsed.problems, [])
        XCTAssertEqual(parsed.address, "10.0.0.2/32")
        XCTAssertEqual(parsed.endpoint, "198.51.100.1:51820")
        XCTAssertTrue(parsed.hasPrivateKey)
        XCTAssertTrue(parsed.hasPublicKey)
    }

    func testInterfaceEditViewIsLANStrictCheck() {
        // Interface with name "wlan0" and zone "wan" must NOT be LAN (PR4.md §3.1.1 name contains prohibition)
        let wlanWan = NetworkInterfaceInfo(
            name: "wlan0",
            device: "wlan0",
            isUp: true,
            proto: "dhcp",
            ipAddress: "192.168.1.50",
            zone: "wan",
            protection: InterfaceProtection()
        )
        let viewWlanWan = InterfaceEditView(interface: wlanWan)
        XCTAssertFalse(viewWlanWan.isLAN)

        // Interface with kind == .lan is LAN
        let lanKind = NetworkInterfaceInfo(
            name: "custom_net",
            device: "eth0",
            isUp: true,
            proto: "static",
            zone: "custom",
            protection: InterfaceProtection()
        )
        // zone set to "lan"
        let viewCustomLan = InterfaceEditView(interface: lanKind, zone: "lan")
        XCTAssertTrue(viewCustomLan.isLAN)
    }

    func testVPNEditViewPeerPublicKeyValidation() {
        let viewEmpty = VPNEditView(
            vpn: "awg0",
            address: "10.0.0.2/32",
            endpoint: "198.51.100.1:51820",
            privateKey: "cFm2u39Lg2wyBSlFoj0Vxu1Ha+1K070N/S9KrbLpbXg=",
            peerPublicKey: ""
        )
        XCTAssertEqual(viewEmpty.validate(), "Укажите публичный ключ сервера")

        let viewInvalid = VPNEditView(
            vpn: "awg0",
            address: "10.0.0.2/32",
            endpoint: "198.51.100.1:51820",
            privateKey: "cFm2u39Lg2wyBSlFoj0Vxu1Ha+1K070N/S9KrbLpbXg=",
            peerPublicKey: "invalid-base64"
        )
        XCTAssertEqual(viewInvalid.validate(), "Некорректный публичный ключ сервера (ожидается 32 байта Base64)")

        let viewValid = VPNEditView(
            vpn: "awg0",
            address: "10.0.0.2/32",
            endpoint: "198.51.100.1:51820",
            privateKey: "cFm2u39Lg2wyBSlFoj0Vxu1Ha+1K070N/S9KrbLpbXg=",
            peerPublicKey: "QcUxExQ8jRIHXFBYuU+5EUSOhZBrey1i3kZyn2C+gQs="
        )
        XCTAssertNil(viewValid.validate())
    }

    // MARK: - Terminology: No "VPN" in UI strings

    func testInterfaceAndVPNEditUIStringsUseVPN() throws {
        // Read the source of InterfaceEditView.swift and VPNEditView.swift
        let currentFile = URL(fileURLWithPath: #file)
        let viewsDir = currentFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/RouterPilotKit/Views")

        let interfaceEditPath = viewsDir.appendingPathComponent("InterfaceEditView.swift").path
        let vpnEditPath = viewsDir.appendingPathComponent("VPNEditView.swift").path

        let interfaceEditSrc = try String(contentsOfFile: interfaceEditPath, encoding: .utf8)
        let vpnEditSrc = try String(contentsOfFile: vpnEditPath, encoding: .utf8)

        // Find all string literals in both files
        func extractStringLiterals(from source: String) -> [String] {
            var literals: [String] = []
            let regex = try! NSRegularExpression(pattern: #""([^"\\]*(\\.[^"\\]*)*)""#)
            let nsSource = source as NSString
            let matches = regex.matches(in: source, range: NSRange(location: 0, length: nsSource.length))
            for m in matches {
                let str = nsSource.substring(with: m.range(at: 1))
                literals.append(str)
            }
            return literals
        }

        let interfaceLiterals = extractStringLiterals(from: interfaceEditSrc)
        let vpnLiterals = extractStringLiterals(from: vpnEditSrc)

        for lit in interfaceLiterals + vpnLiterals {
            XCTAssertFalse(lit.contains("туннел"), "UI string still says туннель: \"\(lit)\"")
        }
        XCTAssertTrue(vpnLiterals.contains("Адрес в VPN"))
    }

    func testSecretFieldAndAutoFillIntegrity() throws {
        let fieldsURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/RouterPilotKit/Views/Fields.swift")
        let fieldsSrc = try String(contentsOf: fieldsURL, encoding: .utf8)

        // Ensure neither InputField nor SecretField intercepts touches with onTapGesture,
        // which prevents UIKit from receiving direct touches and suppresses native AutoFill.
        XCTAssertFalse(
            fieldsSrc.contains(".onTapGesture"),
            "Fields.swift must not contain .onTapGesture which suppresses native iOS Password AutoFill"
        )
        XCTAssertFalse(
            fieldsSrc.contains("@FocusState private var focused: Bool"),
            "Fields.swift must not contain redundant @FocusState in SecretField"
        )

        let connectURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/RouterPilotKit/Views/ConnectView.swift")
        let connectSrc = try String(contentsOf: connectURL, encoding: .utf8)

        // Ensure password field lock is strictly maintained when host is not verified
        XCTAssertTrue(
            connectSrc.contains(".disabled(hostStatus != .verified)"),
            "ConnectView must preserve .disabled(hostStatus != .verified) lock on password field"
        )
    }

    func testInterfaceEditViewDHCPv6RecognitionAndBuildParams() {
        let wan6 = NetworkInterfaceInfo(
            name: "wan6",
            device: "eth0",
            isUp: true,
            proto: "dhcpv6",
            dnsServers: ["2001:4860:4860::8888", "2606:4700:4700::1111"],
            zone: "wan",
            protection: InterfaceProtection(canDown: true, canDelete: true),
            reqprefix: "auto"
        )

        let view = InterfaceEditView(interface: wan6)
        XCTAssertEqual(view.proto, "dhcpv6")
        XCTAssertTrue(view.isSupportedProto)
        XCTAssertEqual(view.reqprefix, "auto")
        XCTAssertNil(view.validate())

        let params = view.buildParams()
        XCTAssertEqual(params["proto"], "dhcpv6")
        XCTAssertEqual(params["reqprefix"], "auto")
        XCTAssertEqual(params["dns"], "2001:4860:4860::8888 2606:4700:4700::1111")
        XCTAssertEqual(params["enabled"], "1")
        XCTAssertNil(params["ipaddr"])
        XCTAssertNil(params["netmask"])
        XCTAssertNil(params["gateway"])
        XCTAssertNil(params["username"])
        XCTAssertNil(params["password"])
    }

    func testInterfaceEditViewDHCPv6Validation() {
        XCTAssertTrue(InterfaceEditView.isValidIPv6("2001:4860:4860::8888"))
        XCTAssertTrue(InterfaceEditView.isValidIPv6("::1"))
        XCTAssertTrue(InterfaceEditView.isValidIPv6("fe80::1"))
        XCTAssertFalse(InterfaceEditView.isValidIPv6("192.168.1.1"))
        XCTAssertFalse(InterfaceEditView.isValidIPv6("2001:::1"))
        XCTAssertFalse(InterfaceEditView.isValidIPv6(""))

        XCTAssertTrue(InterfaceEditView.isValidReqPrefix("auto"))
        XCTAssertTrue(InterfaceEditView.isValidReqPrefix("no"))
        XCTAssertTrue(InterfaceEditView.isValidReqPrefix("64"))
        XCTAssertTrue(InterfaceEditView.isValidReqPrefix("56"))
        XCTAssertFalse(InterfaceEditView.isValidReqPrefix("99"))
        XCTAssertFalse(InterfaceEditView.isValidReqPrefix("invalid"))

        XCTAssertTrue(InterfaceEditView.isValidDNSList("2001:4860:4860::8888 2606:4700:4700::1111", isIPv6: true))
        XCTAssertFalse(InterfaceEditView.isValidDNSList("2001:4860:4860::8888 1.1.1.1", isIPv6: true))
        XCTAssertFalse(InterfaceEditView.isValidDNSList("bad::address:::1", isIPv6: true))

        let iface = NetworkInterfaceInfo(name: "wan6", proto: "dhcpv6")
        let viewInvalidPrefix = InterfaceEditView(interface: iface, reqprefix: "99")
        XCTAssertEqual(viewInvalidPrefix.validate(), "Некорректный запрос IPv6-префикса (auto, no или 1–64)")

        let viewInvalidDNS = InterfaceEditView(interface: iface, dns: "not-an-ipv6")
        XCTAssertEqual(viewInvalidDNS.validate(), "Некорректный список DNS (нужны адреса IPv6)")
    }

    func testInterfaceEditViewUnsupportedProtocolPreserved() {
        let greIface = NetworkInterfaceInfo(name: "gre0", proto: "gre")
        let view = InterfaceEditView(interface: greIface)
        XCTAssertEqual(view.proto, "gre")
        XCTAssertFalse(view.isSupportedProto)
        let params = view.buildParams()
        XCTAssertEqual(params["proto"], "gre")
        XCTAssertNil(params["ipaddr"])
        XCTAssertNil(params["netmask"])
        XCTAssertNil(params["gateway"])
    }

    func testInterfaceEditViewCIDRInitializationAndNetmask() {
        XCTAssertEqual(InterfaceEditView.cidrToNetmask(24), "255.255.255.0")
        XCTAssertEqual(InterfaceEditView.cidrToNetmask(16), "255.255.0.0")
        XCTAssertEqual(InterfaceEditView.cidrToNetmask(8), "255.0.0.0")
        XCTAssertEqual(InterfaceEditView.cidrToNetmask(32), "255.255.255.255")
        XCTAssertEqual(InterfaceEditView.cidrToNetmask(0), "0.0.0.0")
        XCTAssertNil(InterfaceEditView.cidrToNetmask(33))
        XCTAssertNil(InterfaceEditView.cidrToNetmask(-1))

        // Initializing with CIDR string "192.168.1.1/24" must extract IP and Netmask
        let lanCIDR = NetworkInterfaceInfo(name: "lan", isUp: true, proto: "static", ipAddress: "192.168.1.1/24", netmask: nil)
        let view = InterfaceEditView(interface: lanCIDR)
        XCTAssertEqual(view.ipaddr, "192.168.1.1")
        XCTAssertEqual(view.netmask, "255.255.255.0")
    }

    func testInterfaceEditViewBroadcastAndIPv6StaticValidationsAndParams() {
        XCTAssertTrue(InterfaceEditView.isValidBroadcast("192.168.1.255"))
        XCTAssertTrue(InterfaceEditView.isValidBroadcast(""))
        XCTAssertFalse(InterfaceEditView.isValidBroadcast("192.168.1.256"))
        XCTAssertFalse(InterfaceEditView.isValidBroadcast("invalid"))

        XCTAssertTrue(InterfaceEditView.isValidIPv6CIDR("2001:db8::1/64"))
        XCTAssertTrue(InterfaceEditView.isValidIPv6CIDR("2001:db8::1"))
        XCTAssertTrue(InterfaceEditView.isValidIPv6CIDR(""))
        XCTAssertFalse(InterfaceEditView.isValidIPv6CIDR("2001:db8::1/129"))
        XCTAssertFalse(InterfaceEditView.isValidIPv6CIDR("not-ipv6"))

        XCTAssertTrue(InterfaceEditView.isValidIPv6Prefix("2001:db8::/64"))
        XCTAssertTrue(InterfaceEditView.isValidIPv6Prefix("2001:db8::"))
        XCTAssertTrue(InterfaceEditView.isValidIPv6Prefix(""))
        XCTAssertFalse(InterfaceEditView.isValidIPv6Prefix("2001:db8::/200"))

        let lan = NetworkInterfaceInfo(
            name: "lan",
            isUp: true,
            proto: "static",
            ipAddress: "192.168.1.1",
            netmask: "255.255.255.0",
            broadcast: "192.168.1.255",
            ip6Address: "2001:db8::1/64",
            ip6Gateway: "2001:db8::ff",
            ip6Prefix: "2001:db8::/64"
        )
        let view = InterfaceEditView(interface: lan)
        XCTAssertNil(view.validate())
        let params = view.buildParams()
        XCTAssertEqual(params["broadcast"], "192.168.1.255")
        XCTAssertEqual(params["ip6addr"], "2001:db8::1/64")
        XCTAssertEqual(params["ip6gw"], "2001:db8::ff")
        XCTAssertEqual(params["ip6prefix"], "2001:db8::/64")
    }

    func testInterfaceEditViewChangeTrackingAndChangedParamsOnly() {
        let wan = NetworkInterfaceInfo(
            name: "wan",
            isUp: true,
            proto: "static",
            ipAddress: "10.0.0.2",
            netmask: "255.255.255.0",
            gateway: "10.0.0.1",
            broadcast: "10.0.0.255",
            dnsServers: ["1.1.1.1"]
        )
        // Untouched view has no changes
        let untouchedView = InterfaceEditView(interface: wan)
        XCTAssertFalse(untouchedView.hasChanges)
        XCTAssertTrue(untouchedView.buildChangedParams().isEmpty)

        // Clear gateway override
        let clearedGwView = InterfaceEditView(interface: wan, gateway: "")
        XCTAssertTrue(clearedGwView.hasChanges)
        let changed = clearedGwView.buildChangedParams()
        XCTAssertEqual(changed["gateway"], "")
        XCTAssertNil(changed["ipaddr"])
        XCTAssertNil(changed["netmask"])
        XCTAssertNil(changed["broadcast"])

        // Modify broadcast
        let modBcastView = InterfaceEditView(interface: wan, broadcast: "10.0.0.254")
        XCTAssertTrue(modBcastView.hasChanges)
        let changedBcast = modBcastView.buildChangedParams()
        XCTAssertEqual(changedBcast["broadcast"], "10.0.0.254")
        XCTAssertNil(changedBcast["gateway"])
    }

    func testInterfaceEditorClosesAfterApplyAndAfterADroppedSession() {
        XCTAssertTrue(InterfaceEditView.shouldCloseEditor(applySucceeded: true, sessionConnected: true))
        XCTAssertTrue(InterfaceEditView.shouldCloseEditor(applySucceeded: false, sessionConnected: false))
        XCTAssertFalse(InterfaceEditView.shouldCloseEditor(applySucceeded: false, sessionConnected: true))
    }

    @MainActor
    func testUntouchedDHCPEditorDoesNotSwitchToStaticAndSendsNothing() async {
        let cachedWan = NetworkInterfaceInfo(
            name: "wan",
            isUp: true,
            proto: "static",
            ipAddress: "100.64.0.10",
            netmask: "255.255.255.0",
            gateway: "100.64.0.1",
            dnsServers: ["1.1.1.1"],
            zone: "wan"
        )
        let liveRow = InterfaceStateFile.parseLine(
            "name=wan\tts=0\tproto=dhcp\tenabled=1\tipaddr=\tnetmask=\tgateway=\tbroadcast=\tdns=\tzone=wan\tmtu=\tmetric=\tmacaddr=\tmssfix=\treqprefix=\tip6addr=\tip6gw=\tip6prefix=\tusername="
        )!
        let editor = InterfaceEditView(interface: cachedWan, liveSeed: InterfaceEditorSeed(live: liveRow))

        XCTAssertEqual(editor.proto, "dhcp", "Live UCI seed must keep dhcp instead of stale static")
        XCTAssertFalse(editor.hasChanges)
        XCTAssertFalse(InterfaceEditView.canSubmitChanges(isSaving: false, carriesSession: false, hasChanges: editor.hasChanges, liveLoaded: true))
        XCTAssertTrue(editor.buildChangedParams().isEmpty)
        XCTAssertNil(editor.buildChangedParams()["proto"])

        // When live data has not loaded yet, submit must stay disabled.
        XCTAssertFalse(InterfaceEditView.canSubmitChanges(isSaving: false, carriesSession: false, hasChanges: true, liveLoaded: false))

        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        var commands: [String] = []
        service.commandRunner = { _, cmd, _ in
            commands.append(cmd)
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let outcome = await InterfaceEditView.performSave(
            interfaceName: "wan",
            hasChanges: editor.hasChanges,
            liveLoaded: true,
            carriesSession: false,
            changedParams: editor.buildChangedParams(),
            withDHCP: false,
            dhcpStart: editor.dhcpStart,
            dhcpLimit: editor.dhcpLimit,
            dhcpLease: editor.dhcpLease,
            service: service
        )
        XCTAssertTrue(outcome.ok)
        XCTAssertTrue(commands.isEmpty, "Apply without edits must send nothing (including never proto=static)")
    }

    @MainActor
    func testRevertPendingUnlocksAllPortsAndAllowsLiveRead() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var status = RouterStatus()
        status.interfaces = [
            NetworkInterfaceInfo(name: "wan", isUp: true, proto: "dhcp", zone: "wan"),
            NetworkInterfaceInfo(name: "lan", isUp: true, proto: "static", ipAddress: "192.168.1.1", netmask: "255.255.255.0", zone: "lan"),
        ]
        service.status = status

        var armed = false
        var liveProtoForWAN = "dhcp"
        service.commandRunner = { _, command, _ in
            if command.contains("safe-arm") {
                armed = true
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("safe-rollback") {
                armed = false
                liveProtoForWAN = "dhcp"
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("safe-status") {
                if armed {
                    return SSHResult(code: 0, out: "armed=1\nremaining=85\ntitles=Настройка интерфейса wan\n", err: "")
                }
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            if command.contains("iface-set") {
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("iface-live wan") {
                return SSHResult(code: 0, out: "name=wan\tts=0\tproto=\(liveProtoForWAN)\tenabled=1\tzone=wan\n", err: "")
            }
            if command.contains("iface-live lan") {
                return SSHResult(code: 0, out: "name=lan\tts=0\tproto=static\tenabled=1\tipaddr=192.168.1.1\tnetmask=255.255.255.0\tzone=lan\n", err: "")
            }
            if command.contains("iface-state") {
                return SSHResult(code: 0, out: "name=wan\tts=1\tproto=dhcp\tenabled=1\tzone=wan\n", err: "")
            }
            if command.contains("iface-list") {
                return SSHResult(code: 0, out: "[]", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        // First ifaceSet leaves watch spinning (liveProtoForWAN still "dhcp" while sent "static")
        let setOK = await service.ifaceSet("wan", params: ["proto": "static"])
        XCTAssertTrue(setOK)
        XCTAssertTrue(service.interfaceEditIsLocked("wan"), "Port should be locked while apply watch is spinning")
        XCTAssertNotNil(service.pendingConfirm)

        // User taps «Отменить» (revertPending)
        await service.revertPending(id: service.pendingConfirm?.id)

        XCTAssertFalse(service.interfaceEditIsLocked("wan"))
        XCTAssertFalse(service.interfaceEditIsLocked("lan"))
        XCTAssertFalse(service.interfaceEditIsLocked("wan6"))
        XCTAssertFalse(service.isBusy)
        XCTAssertNil(service.pendingConfirm)
        XCTAssertTrue(service.alertScopes.isEmpty)

        // Reopening any interface must succeed via readLiveInterface
        let liveWAN = await service.readLiveInterface(router: "192.168.1.1", port: "wan")
        let liveLAN = await service.readLiveInterface(router: "192.168.1.1", port: "lan")
        XCTAssertEqual(liveWAN?.proto, "dhcp")
        XCTAssertEqual(liveLAN?.proto, "static")
    }

    @MainActor
    func testCreateInterfaceSendsCreateFlag() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var capturedStdin: String?
        service.commandRunner = { _, command, stdin in
            if command.contains("iface-set newlan") {
                capturedStdin = stdin.map { String(data: $0, encoding: .utf8) } ?? nil
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("iface-live newlan") {
                return SSHResult(code: 0, out: "name=newlan\tts=0\tproto=static\tenabled=0\tzone=lan\n", err: "")
            }
            if command.contains("safe-arm") || command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let ok = await service.createInterface(
            name: "newlan",
            params: ["proto": "static", "zone": "lan", "enabled": "0"]
        )
        XCTAssertTrue(ok)
        XCTAssertNotNil(capturedStdin)
        XCTAssertTrue(capturedStdin?.contains("create=1") == true)
        XCTAssertTrue(capturedStdin?.contains("proto=static") == true)
    }

    func testInterfaceEditTargetUsesFreshUUIDIdentity() {
        let iface = NetworkInterfaceInfo(name: "wan", isUp: true, proto: "dhcp", zone: "wan")
        let liveRow = InterfaceStateFile.parseLine(
            "name=wan\tts=0\tproto=dhcp\tenabled=1\tipaddr=\tnetmask=\tgateway=\tbroadcast=\tdns=\tzone=wan\tmtu=\tmetric=\tmacaddr=\tmssfix=\treqprefix=\tip6addr=\tip6gw=\tip6prefix=\tusername="
        )!
        let seed = InterfaceEditorSeed(live: liveRow)
        let first = InterfacesListView.InterfaceEditTarget(interface: iface, liveSeed: seed)
        let second = InterfacesListView.InterfaceEditTarget(interface: iface, liveSeed: seed)
        XCTAssertNotEqual(first.id, second.id, "Reopening the same interface must produce a distinct sheet identity")
    }

    func testInterfaceCreateValidationRejectsDuplicatesLeadingDashAndBadZones() {
        XCTAssertTrue(InterfaceCreateView.canCreate(name: "guest", proto: "static", zone: "lan", existingNames: ["wan", "lan"]))
        XCTAssertTrue(InterfaceCreateView.canCreate(name: "awg2", proto: "amneziawg", zone: "vpn", existingNames: ["wan", "lan"]))
        XCTAssertTrue(InterfaceCreateView.canCreate(name: "wg0", proto: "wireguard", zone: "", existingNames: ["wan", "lan"]))
        XCTAssertTrue(InterfaceCreateView.canCreate(name: "pptp0", proto: "pptp", zone: "wan", existingNames: ["wan", "lan"]))
        XCTAssertTrue(InterfaceCreateView.canCreate(name: "l2tp0", proto: "l2tp", zone: "wan", existingNames: ["wan", "lan"]))
        XCTAssertFalse(InterfaceCreateView.canCreate(name: "wan", proto: "static", zone: "lan", existingNames: ["wan", "lan"]))
        XCTAssertFalse(InterfaceCreateView.canCreate(name: "-bad", proto: "static", zone: "lan", existingNames: []))
        XCTAssertFalse(InterfaceCreateView.canCreate(name: "guest", proto: "static", zone: "bad-zone!", existingNames: []))
        XCTAssertFalse(InterfaceCreateView.canCreate(name: "guest", proto: "gre", zone: "lan", existingNames: []))
    }

    func testAWGConfigParsesAndValidatesMTUListenPortAndDNS() {
        let valid = AWGConfig.parse("""
        [Interface]
        PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=
        Address = 10.8.0.2/32
        MTU = 1380
        ListenPort = 51820
        DNS = 198.51.100.53
        Jc = 4
        [Peer]
        PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=
        Endpoint = 198.51.100.10:443
        """)
        XCTAssertTrue(valid.isComplete, "Unexpected errors: \(valid.problems)")
        XCTAssertEqual(valid.mtu, "1380")
        XCTAssertEqual(valid.listenPort, "51820")
        XCTAssertEqual(valid.dns, "198.51.100.53")

        let badMTU = AWGConfig.parse("""
        [Interface]
        PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=
        Address = 10.8.0.2/32
        MTU = 120
        Jc = 4
        [Peer]
        PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=
        Endpoint = 198.51.100.10:443
        """)
        XCTAssertFalse(badMTU.isComplete)
    }

    func testInterfaceCreateRuleZoneAndMTUValidation() {
        XCTAssertNil(InterfaceCreateRule.isValidMTU(""))
        XCTAssertNil(InterfaceCreateRule.isValidMTU("1280"))
        XCTAssertNotNil(InterfaceCreateRule.isValidMTU("100"))
        XCTAssertNotNil(InterfaceCreateRule.isValidMTU("abc"))

        // Missing selected zone on router is blocked once options are loaded
        XCTAssertNotNil(
            InterfaceCreateRule.zoneValidationError(
                zone: "vpn",
                proto: "amneziawg",
                availableZones: ["lan", "wan"],
                optionsLoaded: true
            )
        )
        XCTAssertNil(
            InterfaceCreateRule.zoneValidationError(
                zone: "wan",
                proto: "amneziawg",
                availableZones: ["lan", "wan"],
                optionsLoaded: true
            )
        )
        // Empty zone requires explicit opt-in for routed/VPN protocols, not for proto=none
        XCTAssertNotNil(
            InterfaceCreateRule.zoneValidationError(
                zone: "",
                proto: "amneziawg",
                availableZones: ["lan", "wan"],
                optionsLoaded: true,
                allowWithoutZone: false
            )
        )
        XCTAssertNil(
            InterfaceCreateRule.zoneValidationError(
                zone: "",
                proto: "amneziawg",
                availableZones: ["lan", "wan"],
                optionsLoaded: true,
                allowWithoutZone: true
            )
        )
        XCTAssertNil(
            InterfaceCreateRule.zoneValidationError(
                zone: "",
                proto: "none",
                availableZones: ["lan", "wan"],
                optionsLoaded: true
            )
        )
        XCTAssertNotNil(
            InterfaceCreateRule.zoneFallbackNotice(
                preset: .vpn,
                zone: "wan",
                availableZones: ["lan", "wan"],
                optionsLoaded: true
            )
        )
        XCTAssertNil(
            InterfaceCreateRule.zoneFallbackNotice(
                preset: .vpn,
                zone: "vpn",
                availableZones: ["lan", "wan", "vpn"],
                optionsLoaded: true
            )
        )
    }

    func testProtocolSwitchToDHCPRemovesStaticAndPPPoEFields() {
        let staticWan = NetworkInterfaceInfo(
            name: "wan",
            device: "eth1",
            isUp: true,
            proto: "static",
            ipAddress: "10.0.0.2",
            netmask: "255.255.255.0",
            gateway: "10.0.0.1",
            broadcast: "10.0.0.255",
            dnsServers: ["1.1.1.1"],
            zone: "wan"
        )
        let toDHCP = InterfaceEditView(interface: staticWan, proto: "dhcp")
        let changed = toDHCP.buildChangedParams()
        XCTAssertEqual(changed["proto"], "dhcp")
        XCTAssertEqual(changed["ipaddr"], "")
        XCTAssertEqual(changed["netmask"], "")
        XCTAssertEqual(changed["gateway"], "")
        XCTAssertEqual(changed["broadcast"], "")
        XCTAssertEqual(changed["dns"], "")

        // Explicit DNS supplied after switching to DHCP is preserved.
        let toDHCPCustomDNS = InterfaceEditView(interface: staticWan, proto: "dhcp", dns: "8.8.8.8")
        XCTAssertEqual(toDHCPCustomDNS.buildChangedParams()["dns"], "8.8.8.8")
        XCTAssertEqual(toDHCPCustomDNS.buildChangedParams()["ipaddr"], "")

        // Switching away from PPPoE clears username, password, and pppd_options.
        let pppoeWan = NetworkInterfaceInfo(
            name: "wan",
            device: "eth1",
            isUp: true,
            proto: "pppoe",
            dnsServers: ["9.9.9.9"],
            zone: "wan",
            username: "isp-user"
        )
        let fromPPPoE = InterfaceEditView(interface: pppoeWan, proto: "dhcp")
        let pppoeCleared = fromPPPoE.buildChangedParams()
        XCTAssertEqual(pppoeCleared["proto"], "dhcp")
        XCTAssertEqual(pppoeCleared["username"], "")
        XCTAssertEqual(pppoeCleared["password"], "")
        XCTAssertEqual(pppoeCleared["pppd_options"], "")
        XCTAssertEqual(pppoeCleared["dns"], "")

        // Switching static <-> dhcpv6 clears incompatible IPv6 / IPv4 / reqprefix fields.
        let staticWithV6 = NetworkInterfaceInfo(
            name: "wan",
            device: "eth1",
            isUp: true,
            proto: "static",
            ipAddress: "10.0.0.2",
            netmask: "255.255.255.0",
            zone: "wan",
            ip6Address: "2001:db8::2/64",
            ip6Gateway: "2001:db8::1",
            ip6Prefix: "2001:db8:1::/48"
        )
        let staticToV6 = InterfaceEditView(interface: staticWithV6, proto: "dhcpv6")
        let toV6Params = staticToV6.buildChangedParams()
        XCTAssertEqual(toV6Params["proto"], "dhcpv6")
        XCTAssertEqual(toV6Params["ipaddr"], "")
        XCTAssertEqual(toV6Params["netmask"], "")
        XCTAssertEqual(toV6Params["ip6addr"], "")
        XCTAssertEqual(toV6Params["ip6gw"], "")
        XCTAssertEqual(toV6Params["ip6prefix"], "")

        let dhcpv6Wan = NetworkInterfaceInfo(
            name: "wan6",
            device: "eth1",
            isUp: true,
            proto: "dhcpv6",
            zone: "wan",
            reqprefix: "56"
        )
        let v6ToStatic = InterfaceEditView(interface: dhcpv6Wan, proto: "static", ipaddr: "10.0.0.2", netmask: "255.255.255.0")
        let toStaticParams = v6ToStatic.buildChangedParams()
        XCTAssertEqual(toStaticParams["proto"], "static")
        XCTAssertEqual(toStaticParams["reqprefix"], "")

        // InterfaceProtocolFields.keysToClearOnSwitch for pptp, l2tp, and none.
        let pptpToStatic = Set(InterfaceProtocolFields.keysToClearOnSwitch(from: "pptp", to: "static"))
        XCTAssertTrue(["username", "password", "pppd_options", "server", "uplink", "dns"].allSatisfy { pptpToStatic.contains($0) })
        let l2tpToDHCP = Set(InterfaceProtocolFields.keysToClearOnSwitch(from: "l2tp", to: "dhcp"))
        XCTAssertTrue(["username", "password", "pppd_options", "server", "uplink", "dns"].allSatisfy { l2tpToDHCP.contains($0) })
        let staticToNone = Set(InterfaceProtocolFields.keysToClearOnSwitch(from: "static", to: "none"))
        XCTAssertEqual(staticToNone, Set(InterfaceProtocolFields.allProtocolSpecificKeys))
    }

    func testMissingRuntimeAddressWithStaleUCIIsFlagged() throws {
        let json = """
        [
          {
            "name": "wan",
            "device": "eth1",
            "isUp": true,
            "proto": "dhcp",
            "ipAddress": null,
            "uciIpAddress": "10.0.0.2",
            "netmask": null,
            "gateway": null,
            "dnsServers": [],
            "zone": "wan",
            "isVPN": false
          },
          {
            "name": "lan",
            "device": "br-lan",
            "isUp": true,
            "proto": "static",
            "ipAddress": "192.168.1.1",
            "uciIpAddress": "192.168.1.1",
            "netmask": "255.255.255.0",
            "gateway": null,
            "dnsServers": [],
            "zone": "lan",
            "isVPN": false
          }
        ]
        """
        let decoded = try JSONDecoder().decode([NetworkInterfaceInfo].self, from: Data(json.utf8))
        let wan = try XCTUnwrap(decoded.first { $0.name == "wan" })
        let lan = try XCTUnwrap(decoded.first { $0.name == "lan" })
        XCTAssertNil(wan.ipAddress)
        XCTAssertEqual(wan.uciIpAddress, "10.0.0.2")
        XCTAssertTrue(wan.hasMissingRuntimeAddress)
        XCTAssertFalse(lan.hasMissingRuntimeAddress)
    }
}
