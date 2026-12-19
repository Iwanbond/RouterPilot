import XCTest
import UniformTypeIdentifiers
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

        let partial = RouteListFile(
            name: "svc-telegram",
            target: "vpn",
            prefixCount: 320,
            nameCount: 24,
            prefixActive: false,
            nameActive: true
        )
        XCTAssertTrue(partial.summary.contains("24"), partial.summary)
        XCTAssertTrue(partial.summary.contains("320"), partial.summary)
        XCTAssertTrue(partial.summary.contains("работает"), partial.summary)
        XCTAssertTrue(partial.summary.contains("не применено"), partial.summary)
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
            builtinDomains: ["avito.ru"]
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

    func testPathCheckPresentationReflectsActualPathAndHidesVPNWhenNoVPNExists() {
        let activeVPN = [
            VPNStatus(
                id: "awg0",
                role: "Основной",
                present: true,
                endpoint: "198.51.100.1:51820",
                address: "10.0.0.2/32",
                handshakeAge: 10,
                probeOK: true,
                probeAnswered: true,
                pingMs: 25,
                rx: "100",
                tx: "100"
            )
        ]

        // 1. VPN active, host routed via VPN
        let viaVPN = PathCheck.parse("active=awg0\nip=192.0.2.10|vpn\n", host: "example.com")
        let p1 = viaVPN.presentation(vpns: activeVPN)
        XCTAssertEqual(p1.title, "example.com идёт через VPN")
        XCTAssertEqual(p1.iconName, "lock.shield")
        XCTAssertFalse(p1.isDirect)
        XCTAssertEqual(p1.subtitle, "Сейчас работает основной VPN (awg0).")

        // 2. VPN exists, but active path is direct -> title & icon must show actual direct path, VPN rule as secondary line
        let directMode = PathCheck.parse("active=direct\nip=192.0.2.10|vpn\n", host: "example.com")
        let p2 = directMode.presentation(vpns: activeVPN)
        XCTAssertEqual(p2.title, "example.com идёт напрямую")
        XCTAssertEqual(p2.iconName, "arrow.up.right")
        XCTAssertTrue(p2.isDirect)
        XCTAssertEqual(p2.subtitle, "По правилам пошёл бы через VPN, но сейчас включён режим «Без VPN» — трафик идёт напрямую.")

        // 3. No VPN configured at all -> actual direct path, zero mentions of VPN anywhere
        let noVPN = PathCheck.parse("active=direct\nip=192.0.2.10|vpn\n", host: "example.com")
        let p3 = noVPN.presentation(vpns: [])
        XCTAssertEqual(p3.title, "example.com идёт напрямую")
        XCTAssertEqual(p3.iconName, "arrow.up.right")
        XCTAssertTrue(p3.isDirect)
        XCTAssertNil(p3.subtitle)
        XCTAssertFalse(p3.title.contains("VPN"))

        let noResolveNoVPN = PathCheck.parse("active=\nnoresolve=1\nnoresolve_reason=dns_error\n", host: "example.com")
        XCTAssertFalse(noResolveNoVPN.noResolveMessage(hasVPN: false).contains("VPN"))
    }

    func testDomainRulesDisabledParsedFromStatus() {
        let disabled = RouterStatus.parse("hostname=Router\nvpns=\nvpns_missing=1\ndomain_rules_disabled=1\n")
        XCTAssertTrue(disabled.domainRulesDisabled)

        let enabled = RouterStatus.parse("hostname=Router\nvpns=\nvpns_missing=1\ndomain_rules_disabled=0\n")
        XCTAssertFalse(enabled.domainRulesDisabled)

        let omitted = RouterStatus.parse("hostname=Router\nvpns=\nvpns_missing=1\n")
        XCTAssertFalse(omitted.domainRulesDisabled)
    }

    func testImportedFileCleanupIgnoresMacOSAndForeignInboxPaths() throws {
        let fm = FileManager.default
        let docsInbox = fm.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Inbox/test.conf")
            ?? URL(fileURLWithPath: "/Users/example/Documents/Inbox/test.conf")
        let foreignInbox = URL(fileURLWithPath: "/Volumes/Share/Inbox/router.conf")
        let tempCopy = fm.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString).conf")

        #if os(macOS)
        XCTAssertFalse(ImportedFileCleanup.isTemporaryCopy(docsInbox))
        XCTAssertFalse(ImportedFileCleanup.isTemporaryCopy(foreignInbox))
        XCTAssertFalse(ImportedFileCleanup.isTemporaryCopy(tempCopy))

        try Data("keep".utf8).write(to: tempCopy)
        defer { try? fm.removeItem(at: tempCopy) }
        ImportedFileCleanup.removeTemporaryCopy(at: tempCopy)
        XCTAssertTrue(fm.fileExists(atPath: tempCopy.path), "macOS cleanup must leave the original file")
        #else
        XCTAssertTrue(ImportedFileCleanup.isTemporaryCopy(tempCopy))
        XCTAssertTrue(ImportedFileCleanup.isTemporaryCopy(docsInbox))
        XCTAssertFalse(ImportedFileCleanup.isTemporaryCopy(foreignInbox))
        #endif
    }

    func testImportSheetHandoffStagesDeliversAndProtectsActiveSheet() {
        var handoff = ImportSheetHandoff<String>()

        // Pick started: result arrives before picker finishes dismissing -> staged.
        handoff.beginPick()
        XCTAssertNil(handoff.deliver("picked.conf", hasActiveSheet: false))
        XCTAssertEqual(handoff.staged, "picked.conf")

        // Picker dismisses while no other sheet is open -> delivers staged item and clears.
        XCTAssertEqual(handoff.pickerDidDismiss(hasActiveSheet: false), "picked.conf")
        XCTAssertNil(handoff.staged)
        XCTAssertFalse(handoff.pickerOpen)

        // If user opened another sheet while picker was dismissing -> never overwrites it.
        handoff.beginPick()
        XCTAssertNil(handoff.deliver("second.conf", hasActiveSheet: false))
        XCTAssertNil(handoff.pickerDidDismiss(hasActiveSheet: true))
        XCTAssertNil(handoff.staged)

        // Cancel clears staged state.
        handoff.beginPick()
        _ = handoff.deliver("cancelled.conf", hasActiveSheet: false)
        handoff.cancel()
        XCTAssertNil(handoff.staged)
        XCTAssertFalse(handoff.pickerOpen)

        // Result arriving after picker already dismissed -> immediate delivery if no sheet open.
        XCTAssertEqual(handoff.deliver("mac.conf", hasActiveSheet: false), "mac.conf")
        XCTAssertNil(handoff.deliver("blocked.conf", hasActiveSheet: true))
    }

    func testImportedFileReaderEnforcesSizeLimitAndReadsOffMainThread() async throws {
        let fm = FileManager.default
        let small = fm.temporaryDirectory.appendingPathComponent("rp-small-\(UUID().uuidString).conf")
        let large = fm.temporaryDirectory.appendingPathComponent("rp-large-\(UUID().uuidString).conf")
        defer {
            try? fm.removeItem(at: small)
            try? fm.removeItem(at: large)
        }
        try Data("[Interface]\nAddress = 10.0.0.2/32\n".utf8).write(to: small)
        try Data(repeating: 0x41, count: 1024).write(to: large)

        let data = try await ImportedFileReader.readData(from: small, maxBytes: 512)
        XCTAssertEqual(String(data: data, encoding: .utf8), "[Interface]\nAddress = 10.0.0.2/32\n")

        do {
            _ = try await ImportedFileReader.readData(from: large, maxBytes: 512)
            XCTFail("expected tooLarge error")
        } catch let err as ImportedFileReader.ReadError {
            XCTAssertEqual(err, .tooLarge(maxBytes: 512))
        }
    }

    func testFileImportContentTypesExcludeBroadItemAndAllowExpectedFormats() {
        XCTAssertFalse(FileImportContentTypes.awgConfig.contains(.item))
        XCTAssertTrue(FileImportContentTypes.awgConfig.contains(.plainText))
        XCTAssertTrue(FileImportContentTypes.awgConfig.contains(.data))
        XCTAssertFalse(FileImportContentTypes.backupArchive.contains(.item))
        XCTAssertTrue(FileImportContentTypes.backupArchive.contains(.gzip))
        XCTAssertTrue(FileImportContentTypes.backupArchive.contains(.data))
    }
}
