import XCTest
@testable import RouterPilotKit

/// #34: stale interface data must not invent a green wan, duplicate wan6,
/// or show dnsmasq forwards as an interface's DNS.
final class InterfaceStaleDataTests: XCTestCase {
    private let statusWithoutIfaceList = """
    wan_dev=eth1
    wan_gw=100.64.0.1
    dns=/ru/77.88.8.8 /su/77.88.8.8 /xn--p1ai/77.88.8.8 1.1.1.1
    """

    /// Like `restoreCache`: the cached list comes in marked stale.
    private func cachedList() -> [NetworkInterfaceInfo] {
        let list: [NetworkInterfaceInfo] = [
            NetworkInterfaceInfo(name: "lan", device: "br-lan", isUp: true, proto: "static", ipAddress: "192.168.1.1", zone: "lan"),
            NetworkInterfaceInfo(name: "wan6", device: "eth1", isUp: false, proto: "dhcpv6", zone: "wan"),
        ]
        return list.map { var c = $0; c.isStale = true; return c }
    }

    func testStaleCacheWithPartialStatusHasNoDuplicateAndNoSynthesizedInterface() {
        let s = RouterStatus.parse(statusWithoutIfaceList, existingInterfaces: cachedList())

        XCTAssertEqual(s.interfaces.map(\.name), ["lan", "wan6"], "Only the last real list; nothing synthesized")
        XCTAssertEqual(s.interfaces.filter { $0.name == "wan6" }.count, 1)
        XCTAssertFalse(s.interfaces.contains { $0.name == "wan" || $0.name == "eth1" })
        XCTAssertTrue(s.interfaces.allSatisfy(\.isStale))
        let wan6 = s.interfaces.first { $0.name == "wan6" }
        XCTAssertEqual(wan6?.upState, false, "wan6 keeps its real disabled state")
        XCTAssertFalse(s.interfaces.contains { s.interfaceState(for: $0) == .working }, "Stale rows are never green")
    }

    func testNoCacheAndNoIfaceListGivesNoInterfaces() {
        let s = RouterStatus.parse(statusWithoutIfaceList)
        XCTAssertTrue(s.interfaces.isEmpty, "No interface is built from status fields")
    }

    func testWanAndWan6StaySeparateInPartialMerge() {
        let existing = [
            NetworkInterfaceInfo(name: "wan", device: "eth1", isUp: true, zone: "wan"),
            NetworkInterfaceInfo(name: "wan6", device: "eth1", isUp: false, proto: "dhcpv6", zone: "wan"),
        ]
        let incoming = [NetworkInterfaceInfo(name: "wan", device: "eth1", isUp: true, gateway: "100.64.0.1", zone: "wan")]

        let merged = RouterStatus.mergeInterfaces(existing: existing, incoming: incoming, isFullList: false)

        XCTAssertEqual(merged.map(\.name), ["wan", "wan6"])
        let wan6 = merged.first { $0.name == "wan6" }
        XCTAssertEqual(wan6?.upState, false)
        XCTAssertEqual(wan6?.proto, "dhcpv6")
        XCTAssertNil(wan6?.gateway, "wan data never lands on wan6")
        XCTAssertEqual(wan6?.isStale, true)
        XCTAssertEqual(merged.first { $0.name == "wan" }?.gateway, "100.64.0.1")
    }

    func testIncomingWanDoesNotMatchWan6ByDevice() {
        let existing = [NetworkInterfaceInfo(name: "wan6", device: "eth1", isUp: false, proto: "dhcpv6", zone: "wan")]
        let incoming = [NetworkInterfaceInfo(name: "eth1", isUp: true, zone: "wan")]

        let merged = RouterStatus.mergeInterfaces(existing: existing, incoming: incoming, isFullList: false)

        XCTAssertEqual(merged.filter { $0.name == "wan6" }.count, 1)
        XCTAssertEqual(merged.first { $0.name == "wan6" }?.upState, false)
    }

    func testUnknownUpStateIsNotShownAsUp() throws {
        let json = #"[{"name":"wan","proto":"dhcp","zone":"wan"}]"#
        let decoded = try JSONDecoder().decode([NetworkInterfaceInfo].self, from: Data(json.utf8))
        let wan = try XCTUnwrap(decoded.first)

        XCTAssertNil(wan.upState)
        XCTAssertFalse(wan.isUp)
        XCTAssertFalse(wan.isUpKnown)
        XCTAssertEqual(wan.offlineState, .unknown)
        XCTAssertEqual(RouterStatus().interfaceState(for: wan), .unknown)
        XCTAssertFalse(wan.availableActions().contains(.delete), "Unknown state is not treated as stopped either")

        let editor = InterfaceEditView(interface: wan)
        XCTAssertFalse(editor.enabled, "Editor toggle is not seeded as enabled from an unknown state")
        XCTAssertTrue(editor.buildChangedParams()["enabled"] == nil, "Untouched toggle sends nothing")
    }

    func testUnknownUpStateSurvivesTheCache() throws {
        let original = [NetworkInterfaceInfo(name: "wan", isUp: nil, zone: "wan")]
        let data = try JSONEncoder().encode(original)
        let back = try JSONDecoder().decode([NetworkInterfaceInfo].self, from: data)
        XCTAssertNil(back.first?.upState)

        let known = try JSONDecoder().decode(
            [NetworkInterfaceInfo].self,
            from: JSONEncoder().encode([NetworkInterfaceInfo(name: "wan6", isUp: false, zone: "wan")])
        )
        XCTAssertEqual(known.first?.upState, false)
    }

    func testSlashForwardsNeverLandInInterfaceDNS() throws {
        let json = #"[{"name":"wan","isUp":true,"proto":"dhcp","zone":"wan","dnsServers":["/ru/77.88.8.8","8.8.8.8","/xn--p1ai/77.88.8.8"]}]"#
        let decoded = try JSONDecoder().decode([NetworkInterfaceInfo].self, from: Data(json.utf8))
        XCTAssertEqual(decoded.first?.dnsServers, ["8.8.8.8"])

        let built = NetworkInterfaceInfo(name: "lan", dnsServers: ["/su/77.88.8.8", "1.1.1.1"], zone: "lan")
        XCTAssertEqual(built.dnsServers, ["1.1.1.1"])

        let s = RouterStatus.parse(statusWithoutIfaceList, existingInterfaces: cachedList())
        XCTAssertTrue(s.interfaces.allSatisfy { $0.dnsServers.allSatisfy { !$0.contains("/") } })

        XCTAssertEqual(InterfaceEditView.splitDNSList("/ru/77.88.8.8 8.8.4.4"), ["8.8.4.4"])
        XCTAssertEqual(InterfaceEditView.joinedDNSList(["/ru/77.88.8.8", "8.8.4.4"]), "8.8.4.4")

        let editor = InterfaceEditView(interface: NetworkInterfaceInfo(name: "wan", isUp: true, dnsServers: ["8.8.8.8"], zone: "wan"), dns: "/ru/77.88.8.8 9.9.9.9")
        XCTAssertEqual(editor.buildChangedParams()["dns"], "9.9.9.9", "A slash forward is never saved as interface DNS")
    }

    @MainActor
    func testFailedIfaceListMarksShownListStaleAndFreshListClearsIt() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        var s = RouterStatus()
        s.interfaces = [NetworkInterfaceInfo(name: "wan6", isUp: false, proto: "dhcpv6", zone: "wan")]
        service.status = s

        service.commandRunner = { _, _, _ in SSHResult(code: 1, out: "", err: "boom") }
        await service.loadInterfaces()
        XCTAssertEqual(service.status?.interfaces.map(\.name), ["wan6"])
        XCTAssertEqual(service.status?.interfaces.first?.isStale, true)

        service.commandRunner = { _, _, _ in
            SSHResult(code: 0, out: #"[{"name":"wan6","isUp":false,"proto":"dhcpv6","zone":"wan","dnsServers":[]}]"#, err: "")
        }
        await service.loadInterfaces()
        XCTAssertEqual(service.status?.interfaces.first?.isStale, false)
        XCTAssertEqual(service.status?.interfaces.first?.upState, false)
    }
}
