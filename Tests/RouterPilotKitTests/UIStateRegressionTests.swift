import XCTest
@testable import RouterPilotKit

final class UIStateRegressionTests: XCTestCase {
    func testVPNPresenceStateDistinguishesUnknownNoneDownAndRaised() {
        XCTAssertEqual(RouterStatus.vpnPresenceState(for: nil), .unknown)

        var raisedStatus = RouterStatus()
        raisedStatus.vpns = [VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 5, probeOK: true, probeAnswered: true, pingMs: 20, rx: "0", tx: "0")]
        XCTAssertEqual(RouterStatus.vpnPresenceState(for: raisedStatus, fromCache: true), .unknown)
        XCTAssertEqual(RouterStatus.vpnPresenceState(for: raisedStatus, fromCache: false), .raised)

        var downStatus = RouterStatus()
        downStatus.vpns = [VPNStatus(id: "awg0", role: "Основной", present: false, endpoint: "", address: "", handshakeAge: nil, probeOK: false, probeAnswered: false, pingMs: nil, rx: "0", tx: "0")]
        XCTAssertEqual(RouterStatus.vpnPresenceState(for: downStatus), .configuredDown)

        var missingStatus = RouterStatus()
        missingStatus.vpnsMissing = true
        XCTAssertEqual(RouterStatus.vpnPresenceState(for: missingStatus), .noneConfigured)

        let unconfirmedStatus = RouterStatus()
        XCTAssertEqual(RouterStatus.vpnPresenceState(for: unconfirmedStatus), .unknown)
    }

    func testRouteFileSummariesOmitDirection() {
        let zone = RoutingZoneFile(name: "ru.zone", target: "direct", count: 10, active: true)
        XCTAssertFalse(zone.summary.contains("напрямую"), zone.summary)
        XCTAssertFalse(zone.summary.contains("через VPN"), zone.summary)

        let name = RoutingNameFile(name: "telegram", target: "vpn", count: 5, active: true)
        XCTAssertFalse(name.summary.contains("через VPN"), name.summary)
        XCTAssertFalse(name.summary.contains("напрямую"), name.summary)

        let merged = RouteListFile.merge(zones: [zone], names: [
            RoutingNameFile(name: "ru.zone", target: "direct", count: 3, active: true)
        ], target: "direct").first!
        XCTAssertFalse(merged.summary.contains("напрямую"), merged.summary)
        XCTAssertFalse(merged.summary.contains("через VPN"), merged.summary)
    }

    func testSavedKeyResolvedActiveInterfacesUniquelyClaimsInterface() {
        let k1 = SavedKey(
            file: "old.conf",
            endpoint: "198.51.100.1:51820",
            address: "10.0.0.2/32",
            activeOn: ["awg0"],
            modified: Date(timeIntervalSince1970: 100)
        )
        let k2 = SavedKey(
            file: "current.conf",
            endpoint: "203.0.113.5:51820",
            address: "10.0.0.3/32",
            activeOn: ["awg0"],
            modified: Date(timeIntervalSince1970: 200)
        )
        var status = RouterStatus()
        let vpn = VPNStatus(
            id: "awg0",
            role: "Основной",
            present: true,
            endpoint: "203.0.113.5:51820",
            address: "10.0.0.3/32",
            handshakeAge: 5,
            probeOK: true,
            probeAnswered: true,
            pingMs: 20,
            rx: "0",
            tx: "0"
        )
        status.vpns = [vpn]

        XCTAssertEqual(SavedKey.resolvedActiveInterfaces(for: k1, in: [k1, k2], status: status), [])
        XCTAssertEqual(SavedKey.resolvedActiveInterfaces(for: k2, in: [k1, k2], status: status), ["awg0"])
    }

    func testPathCheckMatchesSpecificListName() {
        let check = PathCheck.parse("active=awg0\nip=192.0.2.10|direct-list\nip=192.0.2.11|direct-list\n", host: "avito.ru")
        let listName = check.matchedListName(
            for: "direct-list",
            builtinDomains: ["avito.ru"],
            directDomains: [],
            vpnDomains: []
        )
        XCTAssertEqual(listName, "Исключения на роутере")
        let reason = check.hits[0].reason(listName: listName)
        XCTAssertTrue(reason.contains("Исключения на роутере"), reason)
        XCTAssertFalse(reason.contains("ваш или встроенный"), reason)
    }

    func testDNSCurrentPathBadgeUsesRoutingPolicyWhenModeEmpty() {
        let dns = DNSSettings(ru: ["1.1.1.1"], global: ["8.8.8.8"], mode: "", active: [], redirect53: false)
        XCTAssertEqual(dns.currentPathBadge(vpnUp: true, routingPolicy: .auto), "сейчас: раздельно")
        XCTAssertEqual(dns.currentPathBadge(vpnUp: true, routingPolicy: .full), "сейчас: всё через VPN")
        XCTAssertEqual(dns.currentPathBadge(vpnUp: true, routingPolicy: .direct), "сейчас: всё через провайдера")
        XCTAssertEqual(dns.currentPathBadge(vpnUp: false, routingPolicy: .auto), "сейчас: всё через провайдера")
        XCTAssertEqual(dns.currentPathBadge(vpnUp: nil, routingPolicy: .auto), "сейчас: неизвестно")
    }
}
