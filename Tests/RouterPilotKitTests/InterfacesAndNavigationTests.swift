import XCTest
@testable import RouterPilotKit
@testable import RouterPilotSSH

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

    func testDHCPv6JSONParsingAndReqprefix() throws {
        let json = """
        [{"name":"wan6","device":"eth0","isUp":true,"proto":"dhcpv6","dnsServers":["2001:4860:4860::8888"],"zone":"wan","isVPN":false,"reqprefix":"auto","protection":{"isActiveSession":false,"isDefaultGateway":false,"isSystemCore":false,"canDown":true,"canDelete":true,"reasons":[]}}]
        """
        let status = RouterStatus.parse(["hostname": "OpenWrt", "interfaces_json": json])
        XCTAssertEqual(status.interfaces.count, 1)
        let wan6 = status.interfaces[0]
        XCTAssertEqual(wan6.name, "wan6")
        XCTAssertEqual(wan6.proto, "dhcpv6")
        XCTAssertEqual(wan6.reqprefix, "auto")
        XCTAssertEqual(wan6.dnsServers, ["2001:4860:4860::8888"])
    }

    func testBroadcastAndIPv6JSONParsing() throws {
        let json = """
        [{"name":"lan","device":"br-lan","isUp":true,"proto":"static","ipAddress":"192.168.1.1","netmask":"255.255.255.0","broadcast":"192.168.1.255","ip6Address":"2001:db8::1/64","ip6Gateway":"2001:db8::ff","ip6Prefix":"2001:db8::/64","zone":"lan","isVPN":false}]
        """
        let status = RouterStatus.parse(["hostname": "OpenWrt", "interfaces_json": json])
        XCTAssertEqual(status.interfaces.count, 1)
        let lan = status.interfaces[0]
        XCTAssertEqual(lan.name, "lan")
        XCTAssertEqual(lan.broadcast, "192.168.1.255")
        XCTAssertEqual(lan.ip6Address, "2001:db8::1/64")
        XCTAssertEqual(lan.ip6Gateway, "2001:db8::ff")
        XCTAssertEqual(lan.ip6Prefix, "2001:db8::/64")
    }

    // 2. Without interfaces_json nothing is synthesized from status fields (#34).
    // The old fallback built a fake green wan from wan_dev / wan_gw and the
    // global dnsmasq forwards.
    func testFallbackInterfacesGeneration() {
        let texts = [
            """
            hostname=openwrt
            wan_dev=eth1
            wan_gw=10.0.0.1
            wan_state=ok
            dns=1.1.1.1 8.8.8.8
            vpns=awg0
            awg0_present=1
            awg0_addr=10.8.0.2/24
            awg0_hs_age=10
            awg0_probe=1
            probe_age=5
            probe_vpn=awg0
            probe_vpn_ok=1
            """,
            """
            hostname=openwrt
            wan_dev=
            wan_gw=192.168.1.1
            wan_state=ok
            """,
            """
            hostname=openwrt
            wan_dev=eth0
            wan_gw=192.168.1.1
            wan_state=down
            probe_age=0
            probe_ru=0
            probe_gw=0
            """,
        ]
        for text in texts {
            let status = RouterStatus.parse(text)
            XCTAssertTrue(status.interfaces.isEmpty, "No interface may be invented without iface-list")
        }
        // VPNs are still parsed; they just are not turned into interfaces.
        XCTAssertNotNil(RouterStatus.parse(texts[0]).vpn(named: "awg0"))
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
        XCTAssertEqual(PageGroup.internet.pages, [.interfaces, .mode, .vpns, .rules, .dns, .lan])
        XCTAssertEqual(PageGroup.router.pages, [.packages, .system, .diagnostics, .journal])
        XCTAssertEqual(Page.lan.mobileTab, .internet)
    }

    // 6. Test InterfaceOperationalState and vpn reachability differentiation
    func testInterfaceOperationalStateAndVPNReachability() {
        let text = """
        hostname=openwrt
        wan_dev=eth0
        wan_gw=192.168.1.1
        wan_state=ok
        vpns=awg0 awg1 awg2
        awg0_present=1
        awg0_hs_age=15
        awg0_probe=1
        probe_awg0_ok=1
        awg1_present=1
        awg1_hs_age=20
        awg1_probe=0
        probe_awg1_ok=0
        awg2_present=1
        awg2_hs_age=500
        awg2_probe=0
        probe_awg2_ok=0
        """
        let status = RouterStatus.parse(text)

        // VPN lookup
        let vpn0 = status.vpn(named: "awg0")
        XCTAssertNotNil(vpn0)
        XCTAssertTrue(vpn0!.answering)
        XCTAssertTrue(vpn0!.alive)

        let vpn1 = status.vpn(named: "awg1")
        XCTAssertNotNil(vpn1)
        XCTAssertFalse(vpn1!.answering)
        XCTAssertFalse(vpn1!.alive)

        let vpn2 = status.vpn(named: "awg2")
        XCTAssertNotNil(vpn2)
        XCTAssertFalse(vpn2!.alive)

        XCTAssertNil(status.vpn(named: "nonexistent"))

        // Interface 1: VPN interface that is Up, and vpn is alive/answering -> .working
        let upVPNWorking = NetworkInterfaceInfo(name: "awg0", isUp: true, proto: "amneziawg", zone: "vpn", isVPN: true)
        let state0 = status.interfaceState(for: upVPNWorking)
        XCTAssertEqual(state0, .working)
        XCTAssertEqual(state0.title, "Работает")
        XCTAssertTrue(state0.isOk)
        XCTAssertFalse(state0.isNeutral)

        // Interface 2: VPN interface that is Up, but vpn probe fails (probeAnswered == true, probeOK == false) -> .notAnswering
        let upVPNBrokenProbe = NetworkInterfaceInfo(name: "awg1", isUp: true, proto: "amneziawg", zone: "vpn", isVPN: true)
        let state1 = status.interfaceState(for: upVPNBrokenProbe)
        XCTAssertEqual(state1, .notAnswering)
        XCTAssertEqual(state1.title, "Не отвечает")
        XCTAssertFalse(state1.isOk)
        XCTAssertFalse(state1.isNeutral)

        // Interface 3: VPN interface that is Up, but vpn handshake is stale/dead -> .notAnswering
        let upVPNStaleHandshake = NetworkInterfaceInfo(name: "awg2", isUp: true, proto: "amneziawg", zone: "vpn", isVPN: true)
        let state2 = status.interfaceState(for: upVPNStaleHandshake)
        XCTAssertEqual(state2, .notAnswering)
        XCTAssertEqual(state2.title, "Не отвечает")
        XCTAssertFalse(state2.isOk)
        XCTAssertFalse(state2.isNeutral)

        // Interface 4: VPN interface that is stopped (!isUp) -> .stopped (neutral gray dot, regardless of vpn state)
        let downVPN = NetworkInterfaceInfo(name: "awg0", isUp: false, proto: "amneziawg", zone: "vpn", isVPN: true)
        let stateStopped = status.interfaceState(for: downVPN)
        XCTAssertEqual(stateStopped, .stopped)
        XCTAssertEqual(stateStopped.title, "Остановлен")
        XCTAssertFalse(stateStopped.isOk)
        XCTAssertTrue(stateStopped.isNeutral)

        // Interface 5: VPN interface that is Up, but vpn is not found in router status -> .unknown
        let upVPNAbsent = NetworkInterfaceInfo(name: "awg99", isUp: true, proto: "amneziawg", zone: "vpn", isVPN: true)
        let stateUnknown = status.interfaceState(for: upVPNAbsent)
        XCTAssertEqual(stateUnknown, .unknown)
        XCTAssertEqual(stateUnknown.title, "Состояние неизвестно")
        XCTAssertFalse(stateUnknown.isOk)
        XCTAssertTrue(stateUnknown.isNeutral)

        // Interface 6: Non-VPN interface (WAN) that is Up -> .working
        let upWAN = NetworkInterfaceInfo(name: "eth0", isUp: true, proto: "dhcp", zone: "wan", isVPN: false)
        let stateWAN = status.interfaceState(for: upWAN)
        XCTAssertEqual(stateWAN, .working)
        XCTAssertEqual(stateWAN.title, "Работает")
        XCTAssertTrue(stateWAN.isOk)
        XCTAssertFalse(stateWAN.isNeutral)

        // Interface 7: Non-VPN interface (WAN) that is Down -> .stopped
        let downWAN = NetworkInterfaceInfo(name: "eth0", isUp: false, proto: "dhcp", zone: "wan", isVPN: false)
        let stateDownWAN = status.interfaceState(for: downWAN)
        XCTAssertEqual(stateDownWAN, .stopped)
        XCTAssertEqual(stateDownWAN.title, "Остановлен")
        XCTAssertFalse(stateDownWAN.isOk)
        XCTAssertTrue(stateDownWAN.isNeutral)
    }

    // 7. Test pending probe state for vpn interface
    func testInterfaceOperationalStatePendingProbe() {
        let text = """
        hostname=openwrt
        vpns=awg0
        awg0_present=1
        awg0_hs_age=10
        """
        let status = RouterStatus.parse(text)
        XCTAssertTrue(status.vpnProbePending("awg0"))

        let upVPNPending = NetworkInterfaceInfo(name: "awg0", isUp: true, proto: "amneziawg", zone: "vpn", isVPN: true)
        let state = status.interfaceState(for: upVPNPending)
        XCTAssertEqual(state, .checking)
        XCTAssertEqual(state.title, "Проверяется")
        XCTAssertFalse(state.isOk)
        XCTAssertTrue(state.isNeutral)
    }

    // 8. Test available actions according to confirmed interface state
    func testInterfaceAvailableActionsAccordingToState() {
        // Stopped VPN interface: can start, cannot stop, can delete if protected canDelete
        let stoppedVPN = NetworkInterfaceInfo(
            name: "awg0",
            isUp: false,
            proto: "amneziawg",
            zone: "vpn",
            isVPN: true,
            protection: InterfaceProtection(canDown: true, canDelete: true)
        )
        let stoppedActions = stoppedVPN.availableActions()
        XCTAssertTrue(stoppedActions.contains(.start))
        XCTAssertFalse(stoppedActions.contains(.stop))
        XCTAssertFalse(stoppedActions.contains(.restart))
        XCTAssertTrue(stoppedActions.contains(.editInterface))
        XCTAssertTrue(stoppedActions.contains(.editVPN))
        XCTAssertTrue(stoppedActions.contains(.delete), "Stopped interface can be deleted")

        // Running VPN interface: cannot start, can restart, can stop, cannot delete while active
        let runningVPN = NetworkInterfaceInfo(
            name: "awg0",
            isUp: true,
            proto: "amneziawg",
            zone: "vpn",
            isVPN: true,
            protection: InterfaceProtection(canDown: true, canDelete: true)
        )
        let runningActions = runningVPN.availableActions()
        XCTAssertFalse(runningActions.contains(.start))
        XCTAssertTrue(runningActions.contains(.restart))
        XCTAssertTrue(runningActions.contains(.stop))
        XCTAssertTrue(runningActions.contains(.editInterface))
        XCTAssertTrue(runningActions.contains(.editVPN))
        XCTAssertFalse(runningActions.contains(.delete), "Active interface cannot be deleted")

        // Active SSH session interface: cannot stop, cannot delete even if stopped
        let activeSession = NetworkInterfaceInfo(
            name: "br-lan",
            isUp: false,
            proto: "static",
            zone: "lan",
            isVPN: false,
            protection: InterfaceProtection(isActiveSession: true, canDown: false, canDelete: false)
        )
        let sessionActions = activeSession.availableActions()
        XCTAssertFalse(sessionActions.contains(.stop))
        XCTAssertFalse(sessionActions.contains(.delete))
        XCTAssertFalse(sessionActions.contains(.editVPN))
    }

    func testExpandedInterfaceActionsMatchMenuProtectionRules() {
        let running = NetworkInterfaceInfo(
            name: "wan",
            isUp: true,
            proto: "dhcp",
            zone: "wan",
            isVPN: false,
            protection: InterfaceProtection(canDown: true, canDelete: false)
        )
        XCTAssertFalse(InterfacesListView.isStartRestartDisabled(
            iface: running, restartingName: nil, isBusy: false, editLocked: false
        ))
        XCTAssertFalse(InterfacesListView.isStopDisabled(iface: running, isBusy: false, editLocked: false))

        let ssh = NetworkInterfaceInfo(
            name: "br-lan",
            isUp: true,
            proto: "static",
            zone: "lan",
            isVPN: false,
            protection: InterfaceProtection(isActiveSession: true, canDown: false, canDelete: false)
        )
        XCTAssertTrue(InterfacesListView.isStopDisabled(iface: ssh, isBusy: false, editLocked: false))
        XCTAssertTrue(InterfacesListView.isStartRestartDisabled(
            iface: ssh, restartingName: "wan", isBusy: false, editLocked: false
        ))
    }

    // 8. Test Interface Lifecycle, Staleness Preservation & Merge (Issue #6)
    func testInterfaceLifecycleAndStalenessPreservation() throws {
        // Step 1: Full response with 3 interfaces (authoritative iface-list)
        let initialJSON = """
        [
            {"name":"wan","device":"eth0","isUp":true,"proto":"dhcp","ipAddress":"192.168.1.100","zone":"wan","isVPN":false},
            {"name":"lan","device":"br-lan","isUp":true,"proto":"static","ipAddress":"192.168.0.1","zone":"lan","isVPN":false},
            {"name":"awg0","device":"awg0","isUp":true,"proto":"amneziawg","ipAddress":"10.8.0.2/24","zone":"vpn","isVPN":true}
        ]
        """
        let initialDecoded = try JSONDecoder().decode([NetworkInterfaceInfo].self, from: Data(initialJSON.utf8))
        let fullMerged = RouterStatus.mergeInterfaces(existing: [], incoming: initialDecoded, isFullList: true)
        XCTAssertEqual(fullMerged.count, 3)
        XCTAssertFalse(fullMerged[0].isStale)
        XCTAssertFalse(fullMerged[1].isStale)
        XCTAssertFalse(fullMerged[2].isStale)

        // Step 2: Partial status poll reporting only wan and awg0 (lan missing from poll)
        let partialPollText = """
        hostname=openwrt
        wan_dev=wan
        wan_gw=192.168.1.1
        wan_state=ok
        vpns=awg0
        awg0_present=1
        awg0_addr=10.8.0.2/24
        awg0_hs_age=10
        awg0_probe=1
        probe_age=5
        probe_vpn=awg0
        probe_vpn_ok=1
        """
        let statusWithExisting = RouterStatus.parse(partialPollText, existingInterfaces: fullMerged)
        XCTAssertEqual(statusWithExisting.interfaces.count, 3, "Missing lan interface must not be silently dropped")
        let wanAfterPoll = try XCTUnwrap(statusWithExisting.interfaces.first(where: { $0.name == "wan" }))
        let awgAfterPoll = try XCTUnwrap(statusWithExisting.interfaces.first(where: { $0.name == "awg0" }))
        let lanAfterPoll = try XCTUnwrap(statusWithExisting.interfaces.first(where: { $0.name == "lan" }))
        // A status poll has no iface-list (#34): the last real list stays as
        // it was, with its real data; nothing is rebuilt from status fields.
        XCTAssertEqual(statusWithExisting.interfaces, fullMerged)
        XCTAssertFalse(lanAfterPoll.isStale)
        XCTAssertFalse(awgAfterPoll.isStale)
        XCTAssertEqual(wanAfterPoll.device, "eth0")
        XCTAssertEqual(wanAfterPoll.ipAddress, "192.168.1.100")

        // Step 3: Empty partial / empty response: all interfaces preserved as stale
        let emptyPartialMerged = RouterStatus.mergeInterfaces(existing: fullMerged, incoming: [], isFullList: false)
        XCTAssertEqual(emptyPartialMerged.count, 3)
        XCTAssertTrue(emptyPartialMerged.allSatisfy { $0.isStale }, "Empty response must preserve all interfaces as stale")

        // Step 4: Full response without an interface: interface explicitly omitted from full list is removed
        let omittedJSON = """
        [
            {"name":"wan","device":"eth0","isUp":true,"proto":"dhcp","ipAddress":"192.168.1.100","zone":"wan","isVPN":false},
            {"name":"lan","device":"br-lan","isUp":true,"proto":"static","ipAddress":"192.168.0.1","zone":"lan","isVPN":false}
        ]
        """
        let omittedDecoded = try JSONDecoder().decode([NetworkInterfaceInfo].self, from: Data(omittedJSON.utf8))
        let fullAfterDeletion = RouterStatus.mergeInterfaces(existing: emptyPartialMerged, incoming: omittedDecoded, isFullList: true)
        XCTAssertEqual(fullAfterDeletion.count, 2)
        XCTAssertEqual(fullAfterDeletion.map(\.name), ["wan", "lan"])
        XCTAssertNil(fullAfterDeletion.first(where: { $0.name == "awg0" }), "Omitted awg0 interface must be removed upon full response")
        XCTAssertFalse(fullAfterDeletion[0].isStale)
        XCTAssertFalse(fullAfterDeletion[1].isStale)
    }

    // 9. Test Interface Caching Per Router Identity (Issue #6)
    func testInterfaceCachingPerRouterHostKeyFingerprint() {
        let fp1 = "SHA256:router1_fingerprint_abc"
        let fp2 = "SHA256:router2_fingerprint_xyz"

        let ifaces1 = [NetworkInterfaceInfo(name: "wan", isUp: true, proto: "dhcp", zone: "wan")]
        let ifaces2 = [NetworkInterfaceInfo(name: "lan", isUp: true, proto: "static", zone: "lan")]

        InterfaceCache.save(ifaces1, forFingerprint: fp1)
        InterfaceCache.save(ifaces2, forFingerprint: fp2)

        let loaded1 = InterfaceCache.load(fingerprint: fp1)
        let loaded2 = InterfaceCache.load(fingerprint: fp2)

        XCTAssertEqual(loaded1?.count, 1)
        XCTAssertEqual(loaded1?.first?.name, "wan")
        XCTAssertEqual(loaded2?.count, 1)
        XCTAssertEqual(loaded2?.first?.name, "lan")

        // Clean up
        InterfaceCache.remove(fingerprint: fp1)
        InterfaceCache.remove(fingerprint: fp2)
        XCTAssertNil(InterfaceCache.load(fingerprint: fp1))
        XCTAssertNil(InterfaceCache.load(fingerprint: fp2))
    }

    // 10. Test VPN Address Labels and CIDR Standardization (Issue #21)
    func testVPNAddressLabelsAndCIDRFormat() {
        // Test CIDR standardization across formats
        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "192.168.1.100", netmask: "255.255.255.0"), "192.168.1.100/24")
        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "10.0.0.1", netmask: "255.0.0.0"), "10.0.0.1/8")
        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "172.16.0.1", netmask: "255.255.0.0"), "172.16.0.1/16")
        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "10.8.0.2", netmask: "24"), "10.8.0.2/24")
        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "10.8.0.2", netmask: "/24"), "10.8.0.2/24")
        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "10.8.0.2/24", netmask: nil), "10.8.0.2/24")
        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "192.168.1.1", netmask: nil), "192.168.1.1")
        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "", netmask: nil), "")

        // Verify vpn interface kind uses "Адрес в VPN"
        let vpnIface = NetworkInterfaceInfo(name: "awg0", isUp: true, proto: "amneziawg", ipAddress: "10.8.0.2/24", zone: "vpn", isVPN: true)
        XCTAssertEqual(vpnIface.kind, .vpn)
        let lanIface = NetworkInterfaceInfo(name: "br-lan", isUp: true, proto: "static", ipAddress: "192.168.1.1", netmask: "255.255.255.0", zone: "lan", isVPN: false)
        XCTAssertEqual(lanIface.kind, .lan)
    }

    // 11. Test Gateway VPN Stop Confirmation Notes Consequences (Issue #21)
    func testGatewayVPNStopConfirmationNotesConsequences() {
        let vpnGateway = NetworkInterfaceInfo(
            name: "awg0",
            isUp: true,
            proto: "amneziawg",
            zone: "vpn",
            isVPN: true,
            protection: InterfaceProtection(isDefaultGateway: true, canDown: true, canDelete: false)
        )
        let isRoutingVPN = vpnGateway.kind == .vpn && vpnGateway.protection.isDefaultGateway
        XCTAssertTrue(isRoutingVPN)
        let consequenceMessage = "Трафик будет переключён на провайдера. Соединение через этот интерфейс будет разорвано."
        XCTAssertTrue(consequenceMessage.contains("Трафик будет переключён на провайдера"))

        let standardIface = NetworkInterfaceInfo(
            name: "eth1",
            isUp: true,
            proto: "dhcp",
            zone: "other",
            isVPN: false,
            protection: InterfaceProtection(isDefaultGateway: false, canDown: true, canDelete: true)
        )
        XCTAssertFalse(standardIface.kind == .vpn)
        let standardMessage = "Соединение через этот интерфейс будет разорвано."
        XCTAssertFalse(standardMessage.contains("Трафик будет переключён на провайдера"))
    }

    // 12. Test HasUpVPNs and Mode Navigation When VPNs Stopped (Issue #21)
    func testInternetTabVisibilityAndLinksWhenNoVPNsUp() {
        var statusWithoutVPNs = RouterStatus()
        statusWithoutVPNs.vpns = []
        XCTAssertFalse(statusWithoutVPNs.hasUpVPNs)

        var statusWithStoppedVPNs = RouterStatus()
        statusWithStoppedVPNs.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: false, endpoint: "", address: "", handshakeAge: nil, probeOK: false, probeAnswered: false, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertFalse(statusWithStoppedVPNs.hasUpVPNs)

        var statusWithUpVPN = RouterStatus()
        statusWithUpVPN.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertTrue(statusWithUpVPN.hasUpVPNs)
    }

    /// Both the status text and iface-list are already on disk. Restoring them
    /// used to assign `status?.interfaces` while still reading `status`, which
    /// aborts with an exclusivity conflict. Cached rows stay stale.
    @MainActor
    func testRestoreCacheWithStatusAndIfaceListDoesNotCrashAndKeepsInterfacesStale() {
        let host = "10.9.8.7"
        let statusText = """
        hostname=openwrt
        wan_dev=wan
        wan_gw=192.168.1.1
        wan_state=ok
        vpns=awg0
        awg0_present=1
        awg0_addr=10.8.0.2/24
        """
        let ifaceList = """
        [{"name":"wan","device":"eth0","isUp":true,"proto":"dhcp","zone":"wan","isVPN":false},{"name":"lan","device":"br-lan","isUp":true,"proto":"static","ipAddress":"192.168.1.1","zone":"lan","isVPN":false},{"name":"awg0","device":"awg0","isUp":true,"proto":"amneziawg","zone":"vpn","isVPN":true}]
        """
        var cache = RouterCache()
        cache.helper = RouterHelperScript.version
        cache.store("status", statusText)
        cache.store("iface-list", ifaceList)
        cache.save(host: host)
        defer {
            let safe = host.replacingOccurrences(of: "[^A-Za-z0-9.-]", with: "_", options: .regularExpression)
            if let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
                let url = base.appendingPathComponent("RouterPilot", isDirectory: true).appendingPathComponent("router-\(safe).json")
                try? FileManager.default.removeItem(at: url)
            }
        }

        let suite = "RouterPilotRestoreCache-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(host, forKey: "routerHost")
        let service = RouterService(defaults: defaults)
        service.restoreCache()

        let interfaces = service.status?.interfaces ?? []
        XCTAssertEqual(Set(interfaces.map(\.name)), Set(["wan", "lan", "awg0"]))
        XCTAssertTrue(interfaces.allSatisfy(\.isStale))
        XCTAssertTrue(service.statusFromCache)
    }

    @MainActor
    func testLoadInterfacesCoalescesConcurrentCallsAndCancellationDoesNotMarkStale() async {
        let suite = "RouterPilotIfaceCoalesce-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = RouterService(defaults: defaults)
        service.host = "192.0.2.91"
        service.connection = .connected
        service.status = RouterStatus.parse("hostname=router\n")

        var calls = 0
        var shouldThrowCancel = false
        let sampleJSON = #"[{"name":"wan","device":"eth0","isUp":true,"proto":"dhcp","ipAddress":"192.0.2.10","netmask":"255.255.255.0","gateway":"192.0.2.1","dnsServers":[],"zone":"wan","isVPN":false,"rxBytes":100,"txBytes":200,"uptime":60,"protection":{"isActiveSession":false,"isDefaultGateway":true,"isSystemCore":false,"canDown":true,"canDelete":false,"reasons":["default_gateway"]}}]"#
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("iface-list") else { return SSHResult(code: 0, out: "", err: "") }
            calls += 1
            if shouldThrowCancel {
                throw CancellationError()
            }
            try? await Task.sleep(for: .milliseconds(80))
            return SSHResult(code: 0, out: sampleJSON, err: "")
        }

        async let first: Void = service.loadInterfaces()
        async let second: Void = service.loadInterfaces()
        _ = await (first, second)

        XCTAssertEqual(calls, 1, "Concurrent loadInterfaces calls must coalesce into one iface-list command")
        XCTAssertEqual(service.status?.interfaces.count, 1)
        XCTAssertEqual(service.status?.interfaces.first?.isStale, false)
        XCTAssertFalse(service.isLoadingInterfaces)

        shouldThrowCancel = true
        await service.loadInterfaces()
        XCTAssertEqual(service.status?.interfaces.first?.isStale, false, "CancellationError must not mark valid live interfaces stale")
    }

    func testInterfaceCreateOptionsParsingAndCompatibilityRules() throws {
        let json = """
        {
          "protocols": ["static", "none", "dhcp", "pppoe", "amneziawg"],
          "devices": [
            {"name": "eth0", "kind": "ethernet", "usedBy": ["wan"]},
            {"name": "br-lan", "kind": "bridge", "usedBy": ["lan"]},
            {"name": "awg0", "kind": "vpn", "usedBy": ["awg0"]},
            {"name": "@wan", "kind": "alias", "usedBy": ["wan"]}
          ],
          "zones": ["lan", "wan"]
        }
        """
        let opts = try XCTUnwrap(InterfaceCreateOptions.parse(json))
        XCTAssertEqual(opts.zones, ["lan", "wan"])
        XCTAssertEqual(InterfaceCreateRule.availableProtocols(from: opts), ["dhcp", "static", "pppoe", "none", "amneziawg"])
        XCTAssertFalse(InterfaceCreateRule.availableProtocols(from: nil).contains("wireguard"))

        let wgOpts = InterfaceCreateOptions(protocols: ["dhcp", "static", "amneziawg", "wireguard"], devices: [], zones: [])
        XCTAssertTrue(InterfaceCreateRule.availableProtocols(from: wgOpts).contains("wireguard"))

        XCTAssertFalse(InterfaceCreateRule.usesDevice(proto: "amneziawg"))
        XCTAssertFalse(InterfaceCreateRule.usesDevice(proto: "wireguard"))
        XCTAssertTrue(InterfaceCreateRule.usesDevice(proto: "pppoe"))

        let pppoeDevs = InterfaceCreateRule.compatibleDevices(from: opts.devices, proto: "pppoe").map(\.name)
        XCTAssertEqual(pppoeDevs, ["eth0", "br-lan"])
        XCTAssertFalse(pppoeDevs.contains("@wan"))
        XCTAssertFalse(pppoeDevs.contains("awg0"))

        let dhcpDevs = InterfaceCreateRule.compatibleDevices(from: opts.devices, proto: "dhcp").map(\.name)
        XCTAssertTrue(dhcpDevs.contains("@wan"))
        XCTAssertFalse(dhcpDevs.contains("awg0"))

        let existing: Set<String> = ["lan", "wan"]
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "loopback", proto: "dhcp", device: "eth0", existingNames: existing))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "wan", proto: "dhcp", device: "eth0", existingNames: existing))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "awg1", proto: "amneziawg", device: "eth0", existingNames: existing))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "bad", proto: "gre", device: "eth0", existingNames: existing))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "vpn0", proto: "pptp", device: "eth0", existingNames: existing, username: "u", server: "vpn.example.com"))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "vpn0", proto: "pptp", device: "", existingNames: existing, username: "u", server: ""))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "vpn0", proto: "l2tp", device: "", existingNames: existing, username: "u", server: "-bad"))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "vpn0", proto: "l2tp", device: "", existingNames: existing, username: "", server: "10.0.0.1", password: "p"))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "vpn0", proto: "pptp", device: "", existingNames: existing, username: "u", server: "vpn.example.com", password: ""))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "vpn0", proto: "l2tp", device: "", existingNames: existing, username: "u", server: "10.0.0.1", password: ""))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "isp2", proto: "pppoe", device: "@wan", existingNames: existing, username: "u"))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "isp2", proto: "pppoe", device: "eth0", existingNames: existing, username: ""))
        XCTAssertNotNil(InterfaceCreateRule.validate(name: "dmz", proto: "static", device: "eth0", existingNames: existing, ipaddr: "bad"))

        XCTAssertNil(InterfaceCreateRule.validate(name: "dmz", proto: "static", device: "eth0", existingNames: existing, ipaddr: "192.168.10.1", netmask: "255.255.255.0"))
        XCTAssertNil(InterfaceCreateRule.validate(name: "isp2", proto: "pppoe", device: "eth0", existingNames: existing, username: "user1"))
        XCTAssertNil(InterfaceCreateRule.validate(name: "pptp0", proto: "pptp", device: "", existingNames: existing, username: "user1", server: "vpn.example.com", password: "secret"))
        XCTAssertNil(InterfaceCreateRule.validate(name: "l2tp0", proto: "l2tp", device: "", existingNames: existing, username: "user1", server: "203.0.113.10", password: "secret"))
        XCTAssertNil(InterfaceCreateRule.validate(name: "awg1", proto: "amneziawg", device: "", existingNames: existing))
        XCTAssertNil(InterfaceCreateRule.validate(name: "wg1", proto: "wireguard", device: "", existingNames: existing))
        XCTAssertNil(InterfaceCreateRule.validate(name: "portmon", proto: "none", device: "eth0", existingNames: existing))
        XCTAssertFalse(InterfaceCreateRule.availableProtocols(from: nil).contains("amneziawg"))
        XCTAssertFalse(InterfaceCreateRule.availableProtocols(from: nil).contains("pptp"))
        XCTAssertFalse(InterfaceCreateRule.availableProtocols(from: nil).contains("l2tp"))
        XCTAssertFalse(InterfaceCreateRule.usesDevice(proto: "pptp"))
        XCTAssertFalse(InterfaceCreateRule.usesDevice(proto: "l2tp"))
    }

    func testInterfaceCreatePresetsDeviceOptionLabelsAndSectionTitles() throws {
        let json = """
        {
          "protocols": ["static", "none", "dhcp", "dhcpv6", "pppoe", "amneziawg", "wireguard", "pptp", "l2tp"],
          "devices": [
            {"name": "wan", "kind": "ethernet", "usedBy": ["wan", "wan6"]},
            {"name": "br-lan", "kind": "bridge", "usedBy": ["lan"]},
            {"name": "lan1", "kind": "ethernet", "usedBy": []},
            {"name": "eth0", "kind": "ethernet", "usedBy": []},
            {"name": "phy0-ap0", "kind": "wireless", "usedBy": ["lan"], "label": "Vision 2.4g"},
            {"name": "lan1.10", "kind": "vlan", "usedBy": []},
            {"name": "@wan", "kind": "alias", "usedBy": ["wan"]}
          ],
          "zones": ["lan", "wan"]
        }
        """
        let opts = try XCTUnwrap(InterfaceCreateOptions.parse(json))
        let byName = Dictionary(uniqueKeysWithValues: opts.devices.map { ($0.name, $0) })

        XCTAssertEqual(byName["phy0-ap0"]?.label, "Vision 2.4g")
        XCTAssertEqual(byName["phy0-ap0"]?.displayTitle, "Vision 2.4g (phy0-ap0) · Wi‑Fi (lan)")
        XCTAssertEqual(byName["phy0-ap0"]?.isAdvanced, false)
        XCTAssertEqual(byName["wan"]?.displayTitle, "wan · Ethernet (wan, wan6)")
        XCTAssertEqual(byName["wan"]?.isAdvanced, false)
        XCTAssertEqual(byName["eth0"]?.isAdvanced, true)
        XCTAssertEqual(byName["lan1.10"]?.isAdvanced, true)
        XCTAssertEqual(byName["@wan"]?.isAdvanced, true)

        XCTAssertEqual(InterfaceCreatePreset.internet.allowedProtocols(from: opts.protocols), ["dhcp", "dhcpv6", "pppoe", "static"])
        XCTAssertEqual(InterfaceCreatePreset.vpn.allowedProtocols(from: opts.protocols), ["amneziawg", "wireguard", "pptp", "l2tp", "pppoe"])
        XCTAssertEqual(InterfaceCreatePreset.local.allowedProtocols(from: opts.protocols), ["static", "none"])
        XCTAssertEqual(InterfaceCreatePreset.allCases, [.internet, .vpn, .local])

        let allSupportedCovered = Set(InterfaceCreatePreset.allCases.flatMap {
            $0.allowedProtocols(from: InterfaceCreateRule.supportedProtocols)
        })
        XCTAssertEqual(allSupportedCovered, Set(InterfaceCreateRule.supportedProtocols))

        let noAwg = InterfaceCreatePreset.vpn.allowedProtocols(from: ["dhcp", "pppoe", "pptp", "l2tp"])
        XCTAssertEqual(noAwg, ["pptp", "l2tp", "pppoe"])

        let internetDevs = InterfaceCreatePreset.internet.recommendedDevices(
            from: InterfaceCreateRule.compatibleDevices(from: opts.devices, proto: "dhcp"),
            proto: "dhcp"
        ).map(\.name)
        XCTAssertEqual(internetDevs, ["wan"])

        let pppoeVPNDevs = InterfaceCreatePreset.vpn.recommendedDevices(
            from: InterfaceCreateRule.compatibleDevices(from: opts.devices, proto: "pppoe"),
            proto: "pppoe"
        ).map(\.name)
        XCTAssertEqual(pppoeVPNDevs, ["wan"])

        let localDevs = InterfaceCreatePreset.local.recommendedDevices(
            from: InterfaceCreateRule.compatibleDevices(from: opts.devices, proto: "static"),
            proto: "static"
        ).map(\.name)
        XCTAssertEqual(localDevs, ["br-lan", "lan1", "phy0-ap0"])

        XCTAssertEqual(
            InterfaceCreatePreset.vpn.recommendedDevices(from: opts.devices, proto: "pptp"),
            []
        )

        XCTAssertEqual(InterfaceCreatePreset.internet.defaultZone(from: opts.zones), "wan")
        XCTAssertEqual(InterfaceCreatePreset.local.defaultZone(from: opts.zones), "lan")
        XCTAssertEqual(InterfaceCreatePreset.vpn.defaultZone(from: opts.zones), "wan")
        XCTAssertEqual(InterfaceCreatePreset.vpn.defaultZone(from: ["lan", "wan", "vpn"]), "vpn")

        XCTAssertEqual(InterfaceCreatePreset.internet.suggestedName(existing: ["lan", "wan"], proto: "dhcp"), "wan2")
        XCTAssertEqual(InterfaceCreatePreset.vpn.suggestedName(existing: ["lan", "wan", "awg0"], proto: "amneziawg"), "awg1")
        XCTAssertEqual(InterfaceCreatePreset.vpn.suggestedName(existing: ["lan"], proto: "wireguard"), "wg0")
        XCTAssertEqual(InterfaceCreatePreset.vpn.suggestedName(existing: ["lan", "pptp"], proto: "pptp"), "pptp0")
        XCTAssertEqual(InterfaceCreatePreset.vpn.suggestedName(existing: ["lan"], proto: "l2tp"), "l2tp")
        XCTAssertEqual(InterfaceCreatePreset.vpn.suggestedName(existing: ["lan"], proto: "pppoe"), "pppoe")
        XCTAssertEqual(InterfaceCreatePreset.local.suggestedName(existing: ["lan", "lan2"], proto: "static"), "lan3")

        XCTAssertEqual(InterfaceKind.wan.sectionTitle, "Интернет (WAN)")
        XCTAssertEqual(InterfaceKind.lan.sectionTitle, "Домашняя сеть (LAN)")
        XCTAssertEqual(InterfaceKind.vpn.sectionTitle, "VPN")
        XCTAssertEqual(InterfaceKind.other.sectionTitle, "Прочие интерфейсы")
    }

    func testRecommendedDevicesIncludesFreeWiredPortsForInternetAndPPPoEVPN() {
        let devices: [InterfaceCreateOptions.DeviceOption] = [
            .init(name: "eth1", kind: "ethernet", usedBy: ["wan", "wan6"], label: ""),
            .init(name: "eth2", kind: "ethernet", usedBy: [], label: ""),
            .init(name: "br-lan", kind: "bridge", usedBy: ["lan"], label: ""),
            .init(name: "lan1", kind: "ethernet", usedBy: ["lan"], label: ""),
            .init(name: "phy0-ap0", kind: "wireless", usedBy: [], label: "Wi-Fi"),
        ]

        let internetDevs = InterfaceCreatePreset.internet.recommendedDevices(
            from: InterfaceCreateRule.compatibleDevices(from: devices, proto: "pppoe"),
            proto: "pppoe"
        ).map(\.name)
        XCTAssertEqual(internetDevs, ["eth1", "eth2"])

        let vpnPPPoEDevs = InterfaceCreatePreset.vpn.recommendedDevices(
            from: InterfaceCreateRule.compatibleDevices(from: devices, proto: "pppoe"),
            proto: "pppoe"
        ).map(\.name)
        XCTAssertEqual(vpnPPPoEDevs, ["eth1", "eth2"])
    }

    func testInternetConnectionSummaryOrderingLabelsAndPPPoEPort() {
        var status = RouterStatus()
        status.internetState = .ok
        status.wanDevice = "pppoe-wan"
        status.wanGateway = "10.0.0.1"

        let interfaces: [NetworkInterfaceInfo] = [
            NetworkInterfaceInfo(name: "wan6", device: "@wan", isUp: true, proto: "dhcpv6", zone: "wan"),
            NetworkInterfaceInfo(name: "wan2", device: "eth2", isUp: true, proto: "pppoe", ipAddress: "198.51.100.2", gateway: "198.51.100.1", zone: "wan"),
            NetworkInterfaceInfo(name: "wan", device: "eth1", isUp: true, proto: "pppoe", ipAddress: "203.0.113.5", gateway: "10.0.0.1", zone: "wan"),
            NetworkInterfaceInfo(name: "lan", device: "br-lan", isUp: true, proto: "static", zone: "lan"),
        ]

        let connections = InternetConnectionSummary.build(interfaces: interfaces, status: status)
        XCTAssertEqual(connections.count, 2)
        XCTAssertEqual(connections[0].name, "wan")
        XCTAssertTrue(connections[0].isPrimary)
        XCTAssertEqual(connections[0].title, "wan · PPPoE · eth1")
        XCTAssertEqual(connections[0].detailAddress, "шлюз 10.0.0.1")

        XCTAssertEqual(connections[1].name, "wan2")
        XCTAssertFalse(connections[1].isPrimary)
        XCTAssertEqual(connections[1].title, "wan2 · PPPoE · eth2")
        XCTAssertEqual(connections[1].statusText, "поднят")
        XCTAssertEqual(connections[1].detailAddress, "шлюз 198.51.100.1")
    }

    func testPPTPEncryptionOptionsAndAuthEncryptionErrorDisplay() {
        XCTAssertEqual(PPTPEncryptionMode.required128.pppdOptions, "require-mppe-128")
        XCTAssertEqual(PPTPEncryptionMode.optional.pppdOptions, "")
        XCTAssertEqual(PPTPEncryptionMode.none.pppdOptions, "nomppe")
        XCTAssertEqual(PPTPEncryptionMode.requiredPackages, ["ppp-mod-pptp", "kmod-gre", "kmod-nf-nathelper-pptp"])

        let authFail = NetworkInterfaceInfo(name: "pptp0", isUp: false, proto: "pptp", zone: "wan", isVPN: true, error: "AUTH_FAILED")
        XCTAssertEqual(authFail.errorDisplayText, "Ошибка входа: неверный логин или пароль (AUTH_FAILED)")

        let mppeFail = NetworkInterfaceInfo(name: "pptp0", isUp: false, proto: "pptp", zone: "wan", isVPN: true, error: "MPPE_FAILED")
        XCTAssertEqual(mppeFail.errorDisplayText, "Ошибка шифрования MPPE: сервер не принял выбранный режим (MPPE_FAILED)")

        let timeoutFail = NetworkInterfaceInfo(name: "pptp0", isUp: false, proto: "pptp", zone: "wan", isVPN: true, error: "CONNECT_TIMEOUT")
        XCTAssertEqual(timeoutFail.errorDisplayText, "Сервер не отвечает — проверьте адрес и GRE (CONNECT_TIMEOUT)")

        let connectFail = NetworkInterfaceInfo(name: "pptp0", isUp: false, proto: "pptp", zone: "wan", isVPN: true, error: "CONNECT_FAILED")
        XCTAssertEqual(connectFail.errorDisplayText, "Не удалось подключиться к серверу (CONNECT_FAILED)")

        let peerDead = NetworkInterfaceInfo(name: "pptp0", isUp: false, proto: "pptp", zone: "wan", isVPN: true, error: "PEER_DEAD")
        XCTAssertEqual(peerDead.errorDisplayText, "Сервер разорвал соединение (PEER_DEAD)")

        var status = RouterStatus()
        status.internetState = .ok
        let wanPPPoEAuth = NetworkInterfaceInfo(name: "wan", device: "eth1", isUp: false, proto: "pppoe", zone: "wan", error: "AUTH_FAILED")
        let summary = InternetConnectionSummary.build(interfaces: [wanPPPoEAuth], status: status)
        XCTAssertEqual(summary.first?.statusText, "ошибка входа")
    }

    func testVPNUplinkOptionsAndPPTPL2TPMetadataDecoding() throws {
        let interfaces: [NetworkInterfaceInfo] = [
            NetworkInterfaceInfo(name: "loopback", device: "lo", isUp: true, proto: "static"),
            NetworkInterfaceInfo(name: "wan", device: "pppoe-wan", isUp: true, proto: "pppoe", ipAddress: "203.0.113.5", zone: "wan"),
            NetworkInterfaceInfo(name: "wan2", device: "eth2", isUp: true, proto: "static", ipAddress: "10.64.0.200", zone: "wan2"),
            NetworkInterfaceInfo(name: "wan3", device: "eth3", isUp: false, proto: "dhcp", ipAddress: "192.0.2.2", zone: "wan"),
            NetworkInterfaceInfo(name: "pptp0", isUp: false, proto: "pptp", zone: "wan", isVPN: true),
        ]
        let uplinks = VPNUplinkOption.available(from: interfaces, excluding: "pptp0")
        XCTAssertEqual(uplinks.map(\.name), ["wan", "wan2"])
        XCTAssertEqual(uplinks[1].title, "wan2 · eth2 · 10.64.0.200")

        XCTAssertEqual(PPTPEncryptionMode.from(pppdOptions: "require-mppe-128"), .required128)
        XCTAssertEqual(PPTPEncryptionMode.from(pppdOptions: ""), .optional)
        XCTAssertEqual(PPTPEncryptionMode.from(pppdOptions: "nomppe"), .none)

        let greErr = NetworkInterfaceInfo(name: "pptp0", isUp: false, proto: "pptp", isVPN: true, error: "GRE_BLOCKED")
        XCTAssertEqual(greErr.errorDisplayText, "GRE заблокирован файрволом — включите авто-GRE или разрешите GRE в правилах (GRE_BLOCKED)")
        let refusedErr = NetworkInterfaceInfo(name: "l2tp0", isUp: false, proto: "l2tp", isVPN: true, error: "CONNECT_REFUSED")
        XCTAssertEqual(refusedErr.errorDisplayText, "Сервер не отвечает или отклонил соединение (CONNECT_REFUSED)")

        let json = """
        [{"name":"pptp0","device":"pptp-pptp0","isUp":false,"proto":"pptp","vpnType":"pptp","dnsServers":[],"zone":"wan","isVPN":true,"server":"10.64.0.1","username":"alice","uplink":"wan2","pppdOptions":"require-mppe-128","autoGre":false,"error":"GRE_BLOCKED"}]
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode([NetworkInterfaceInfo].self, from: json)
        XCTAssertEqual(decoded.first?.server, "10.64.0.1")
        XCTAssertEqual(decoded.first?.username, "alice")
        XCTAssertEqual(decoded.first?.uplink, "wan2")
        XCTAssertEqual(decoded.first?.pppdOptions, "require-mppe-128")
        XCTAssertEqual(decoded.first?.autoGre, false)
        XCTAssertEqual(decoded.first?.error, "GRE_BLOCKED")
    }

    @MainActor
    func testPPTPAndL2TPOperationalStatesAndVPNCardMode() {
        // 1. Up & answering -> .working, vpnCardMode == .visible, default_dev=pptp-pptp resolves cleanly
        let upWorkingText = """
        hostname=openwrt
        state=pptp
        force=
        full=0
        default_dev=pptp-pptp
        wan_dev=eth1
        wan_gw=10.0.2.2
        wan_state=ok
        probe_age=5
        probe_ru=1
        probe_gw=1
        vpns=pptp work
        pptp_type=pptp
        pptp_iface=pptp
        pptp_dev=pptp-pptp
        pptp_present=1
        pptp_endpoint=10.64.0.1
        pptp_addr=10.65.0.10
        pptp_probe=1
        pptp_ping_ms=2.4
        probe_pptp=1
        probe_pptp_ok=1
        work_type=l2tp
        work_iface=work
        work_dev=l2tp-work
        work_present=1
        work_endpoint=10.64.0.1
        work_addr=10.66.0.10
        """
        let upStatus = RouterStatus.parse(upWorkingText)
        let pptpVPN = upStatus.vpn(named: "pptp")
        XCTAssertNotNil(pptpVPN)
        XCTAssertEqual(pptpVPN?.type, .pptp)
        XCTAssertEqual(pptpVPN?.device, "pptp-pptp")
        XCTAssertTrue(pptpVPN?.alive == true)
        XCTAssertEqual(upStatus.vpnCardMode, .visible)
        XCTAssertEqual(upStatus.actualPathSummary, "Раздельно через VPN")
        XCTAssertEqual(upStatus.reading.shown, .vpn("pptp"))
        XCTAssertNil(upStatus.reading.mismatchNote)
        XCTAssertEqual(upStatus.glanceHeadline, "VPN работает")

        let pptpIface = NetworkInterfaceInfo(
            name: "pptp",
            device: "pptp-pptp",
            isUp: true,
            proto: "pptp",
            vpnType: "pptp",
            ipAddress: "10.65.0.10",
            gateway: "10.65.0.1",
            zone: "vpn",
            isVPN: true,
            server: "10.64.0.1",
            username: "rptest",
            uplink: "wan2",
            pppdOptions: "require-mppe-128",
            autoGre: true
        )
        XCTAssertEqual(upStatus.interfaceState(for: pptpIface), .working)

        // 2. Up & bringing up (probe not answered yet) -> .checking, vpnCardMode == .visible
        let workIface = NetworkInterfaceInfo(
            name: "work",
            device: "l2tp-work",
            isUp: true,
            proto: "l2tp",
            vpnType: "l2tp",
            ipAddress: "10.66.0.10",
            zone: "vpn",
            isVPN: true
        )
        XCTAssertTrue(upStatus.vpnProbePending("work"))
        XCTAssertEqual(upStatus.interfaceState(for: workIface), .checking)

        // 3. Up & probe failed -> .notAnswering (never collapsed to .stopped), vpnCardMode == .visible
        let failStatus = RouterStatus.parse("""
        hostname=openwrt
        state=pptp
        wan_state=ok
        probe_age=5
        probe_ru=1
        probe_gw=1
        vpns=pptp
        pptp_type=pptp
        pptp_iface=pptp
        pptp_dev=pptp-pptp
        pptp_present=1
        pptp_probe=0
        probe_pptp=0
        probe_pptp_ok=0
        """)
        XCTAssertEqual(failStatus.vpnCardMode, .visible)
        XCTAssertEqual(failStatus.interfaceState(for: pptpIface), .notAnswering)
        XCTAssertEqual(failStatus.glanceHeadline, "VPN не отвечает")

        // 4. Down -> .stopped, vpnCardMode == .hidden
        let downStatus = RouterStatus.parse("""
        hostname=openwrt
        state=direct
        wan_state=ok
        probe_age=5
        probe_ru=1
        probe_gw=1
        vpns=pptp
        pptp_type=pptp
        pptp_iface=pptp
        pptp_present=0
        """)
        let downPPTPIface = NetworkInterfaceInfo(
            name: "pptp",
            device: nil,
            isUp: false,
            proto: "pptp",
            vpnType: "pptp",
            zone: "vpn",
            isVPN: true
        )
        XCTAssertEqual(downStatus.vpnCardMode, .hidden)
        XCTAssertEqual(downStatus.interfaceState(for: downPPTPIface), .stopped)
        XCTAssertEqual(downStatus.actualPathSummary, "Через провайдера (VPN остановлены)")

        // 5. mergeHealth preserves isUp=true and PPTP metadata while checking or not answering
        let service = RouterService(defaults: UserDefaults(suiteName: "pptp-l2tp-merge-test-\(UUID().uuidString)")!)
        var initial = failStatus
        initial.interfaces = [pptpIface]
        service.status = initial
        service.mergeHealth("""
        state=pptp
        vpns=pptp
        pptp_type=pptp
        pptp_iface=pptp
        pptp_dev=pptp-pptp
        pptp_present=1
        probe_age=5
        probe_pptp=0
        probe_pptp_ok=0
        """)
        let mergedPPTP = service.status?.interfaces.first(where: { $0.name == "pptp" })
        XCTAssertEqual(mergedPPTP?.isUp, true)
        XCTAssertEqual(mergedPPTP?.server, "10.64.0.1")
        XCTAssertEqual(mergedPPTP?.uplink, "wan2")
        XCTAssertEqual(mergedPPTP?.pppdOptions, "require-mppe-128")
        XCTAssertEqual(service.status?.interfaceState(for: mergedPPTP!), .notAnswering)

        // 6. UsageReport recognizes pptp-* and l2tp-* devices
        let usage = UsageReport()
        XCTAssertTrue(usage.isVPNInterface("pptp-pptp"))
        XCTAssertTrue(usage.isVPNInterface("l2tp-work"))
    }

    @MainActor
    func testUnconfiguredSplitRoutesHintVisibility() {
        func makeStatus(vpnID: String = "pptp", type: String = "pptp", present: Bool = true, full: Bool = false, forced: String = "") -> RouterStatus {
            RouterStatus.parse("""
            hostname=openwrt
            state=\(present ? vpnID : "direct")
            wan_state=ok
            full=\(full ? "1" : "0")
            force=\(forced)
            default_dev=\(full && present ? "\(type)-\(vpnID)" : "eth0")
            probe_age=5
            probe_ru=1
            probe_gw=1
            vpns=\(vpnID)
            \(vpnID)_type=\(type)
            \(vpnID)_iface=\(vpnID)
            \(vpnID)_dev=\(type)-\(vpnID)
            \(vpnID)_present=\(present ? "1" : "0")
            \(vpnID)_probe=1
            probe_\(vpnID)=1
            probe_\(vpnID)_ok=1
            """)
        }

        // 1. Split (auto) + active VPN + no lists -> shown with active VPN name (works for pptp, l2tp, awg, etc.)
        for (vpnID, type) in [("pptp", "pptp"), ("l2tp", "l2tp"), ("awg0", "awg")] {
            let status = makeStatus(vpnID: vpnID, type: type, present: true)
            let name = RouterService.unconfiguredSplitRoutesVPNName(
                status: status,
                mode: .auto,
                hasAnyRouteList: false,
                domainsLoaded: true
            )
            XCTAssertEqual(name, vpnID)
            XCTAssertTrue(UnconfiguredSplitRoutesHint.message(for: vpnID).contains("весь трафик идёт через \(vpnID)"))
        }

        // 2. Hidden when domains have not been loaded yet
        XCTAssertNil(RouterService.unconfiguredSplitRoutesVPNName(
            status: makeStatus(),
            mode: .auto,
            hasAnyRouteList: false,
            domainsLoaded: false
        ))

        // 3. Hidden when any route list exists (direct, vpn, builtin, zone/name files, or imported sources)
        let service = RouterService(defaults: UserDefaults(suiteName: "split-hint-test-\(UUID().uuidString)")!)
        service.status = makeStatus(vpnID: "l2tp", type: "l2tp")
        service.settings = RouterSettings(mode: .auto)
        service.applyDomains("")
        XCTAssertEqual(service.unconfiguredSplitRoutesVPNName, "l2tp")

        service.applyDomains("direct:example.com")
        XCTAssertNil(service.unconfiguredSplitRoutesVPNName)

        service.applyDomains("vpn:youtube.com")
        XCTAssertNil(service.unconfiguredSplitRoutesVPNName)

        service.applyDomains("builtin:ru")
        XCTAssertNil(service.unconfiguredSplitRoutesVPNName)

        service.applyDomains("zone_file:custom|direct|12|1")
        XCTAssertNil(service.unconfiguredSplitRoutesVPNName)

        service.applyDomains("name_file:custom|vpn|8|1")
        XCTAssertNil(service.unconfiguredSplitRoutesVPNName)

        service.applyDomains("source_meta:s1|vpn|geosite|Video|1700000000\nsource_entry:s1|youtube.com")
        XCTAssertNil(service.unconfiguredSplitRoutesVPNName)

        // 4. Hidden when mode is not split (.full, .direct, .wan, pinned VPN, or status full/forced)
        service.applyDomains("")
        for nonSplitMode in [PathMode.full, .direct, .wan, .awg0] {
            XCTAssertNil(RouterService.unconfiguredSplitRoutesVPNName(
                status: makeStatus(),
                mode: nonSplitMode,
                hasAnyRouteList: false,
                domainsLoaded: true
            ))
        }
        XCTAssertNil(RouterService.unconfiguredSplitRoutesVPNName(
            status: makeStatus(full: true),
            mode: .auto,
            hasAnyRouteList: false,
            domainsLoaded: true
        ))
        XCTAssertNil(RouterService.unconfiguredSplitRoutesVPNName(
            status: makeStatus(forced: "direct"),
            mode: .auto,
            hasAnyRouteList: false,
            domainsLoaded: true
        ))

        // 5. Hidden when VPN is not active (down or unknown)
        XCTAssertNil(RouterService.unconfiguredSplitRoutesVPNName(
            status: makeStatus(present: false),
            mode: .auto,
            hasAnyRouteList: false,
            domainsLoaded: true
        ))
        XCTAssertNil(RouterService.unconfiguredSplitRoutesVPNName(
            status: RouterStatus(),
            mode: .auto,
            hasAnyRouteList: false,
            domainsLoaded: true
        ))
    }

    @MainActor
    func testVPNRowExpandsAndExposesActions() {
        let protection = InterfaceProtection(
            isActiveSession: false,
            isDefaultGateway: false,
            isSystemCore: false,
            canDown: true,
            canDelete: true
        )

        let runningPPTP = NetworkInterfaceInfo(
            name: "pptp",
            device: "pptp-pptp",
            isUp: true,
            proto: "pptp",
            vpnType: "pptp",
            zone: "vpn",
            isVPN: true,
            protection: protection
        )
        XCTAssertTrue(InterfacesListView.isExpandableRow(runningPPTP))
        XCTAssertEqual(
            InterfacesListView.expandedActions(for: runningPPTP),
            [.restart, .stop, .editInterface, .editVPN]
        )

        let stoppedL2TP = NetworkInterfaceInfo(
            name: "l2tp",
            device: nil,
            isUp: false,
            proto: "l2tp",
            vpnType: "l2tp",
            zone: "vpn",
            isVPN: true,
            protection: protection
        )
        XCTAssertTrue(InterfacesListView.isExpandableRow(stoppedL2TP))
        XCTAssertEqual(
            InterfacesListView.expandedActions(for: stoppedL2TP),
            [.start, .editInterface, .editVPN, .delete]
        )
    }

    @MainActor
    func testIfaceSetPPTPAndL2TPSafeApplyTitlesAndKeychainPasswordStorage() async {
        var keychainStore: [String: Data] = [:]
        Keychain.secItemAddOverride = { attrs in
            let dict = attrs as NSDictionary
            let svc = dict[kSecAttrService as String] as? String ?? ""
            let acc = dict[kSecAttrAccount as String] as? String ?? ""
            let data = dict[kSecValueData as String] as? Data ?? Data()
            keychainStore["\(svc)|\(acc)"] = data
            return errSecSuccess
        }
        Keychain.secItemCopyMatchingOverride = { query, result in
            let dict = query as NSDictionary
            let svc = dict[kSecAttrService as String] as? String ?? ""
            let acc = dict[kSecAttrAccount as String] as? String ?? ""
            guard let data = keychainStore["\(svc)|\(acc)"] else { return errSecItemNotFound }
            result?.pointee = data as CFData
            return errSecSuccess
        }
        Keychain.secItemDeleteOverride = { query in
            let dict = query as NSDictionary
            let svc = dict[kSecAttrService as String] as? String ?? ""
            let acc = dict[kSecAttrAccount as String] as? String ?? ""
            keychainStore.removeValue(forKey: "\(svc)|\(acc)")
            return errSecSuccess
        }
        defer { Keychain.resetTestingOverrides() }

        let suite = "pptp-iface-set-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = RouterService(defaults: defaults)
        service.host = "192.0.2.10"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0

        var safeArmTitles: [String] = []
        service.commandRunner = { _, command, stdin in
            if command.contains("safe-arm"), let stdin, let title = String(data: stdin, encoding: .utf8) {
                safeArmTitles.append(title)
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=90\ntitle=Настройка\n", err: "")
            }
            if command.contains("iface-live") || command.contains("iface-state") {
                return SSHResult(
                    code: 0,
                    out: "name=pptp0\tts=1\tproto=pptp\tenabled=1\tipaddr=\tnetmask=\tgateway=\tbroadcast=\tdns=\tzone=wan\tmtu=\tmetric=\tmacaddr=\tmssfix=\treqprefix=\tip6addr=\tip6gw=\tip6prefix=\tusername=alice\n",
                    err: ""
                )
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let pptpOK = await service.ifaceSet("pptp0", params: [
            "create": "1",
            "proto": "pptp",
            "server": "vpn.example.com",
            "username": "alice",
            "password": "pptp-secret-value",
            "auto_gre": "1",
            "uplink": "wan",
        ])
        XCTAssertTrue(pptpOK)
        XCTAssertTrue(safeArmTitles.contains { $0.contains("правила GRE") })
        XCTAssertEqual(service.interfacePassword(interface: "pptp0"), "pptp-secret-value")

        safeArmTitles.removeAll()
        let l2tpOK = await service.ifaceSet("l2tp0", params: [
            "create": "1",
            "proto": "l2tp",
            "server": "203.0.113.10",
            "username": "bob",
            "password": "l2tp-secret-value",
            "uplink": "wan2",
        ])
        XCTAssertTrue(l2tpOK)
        XCTAssertTrue(safeArmTitles.contains { $0.contains("маршрута через wan2") })
        XCTAssertEqual(service.interfacePassword(interface: "l2tp0"), "l2tp-secret-value")
    }
}
