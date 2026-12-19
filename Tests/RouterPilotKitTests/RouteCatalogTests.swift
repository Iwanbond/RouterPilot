import XCTest
@testable import RouterPilotKit

final class RouteCatalogTests: XCTestCase {
    func testSplitKeepsNamesAndPrefixesAndSkipsMatchers() {
        let split = RouteCatalog.split("""
        # comment
        telegram.org
        full:t.me
        domain:Example.COM @ads
        example.org # kept
        keyword:telegram
        regexp:^tg
        include:google
        203.0.113.0/24 @cn
        198.51.100.1
        geosite:ru
        not a domain
        """)
        XCTAssertEqual(split.names, ["telegram.org", "t.me", "example.com", "example.org"])
        XCTAssertEqual(split.prefixes, ["203.0.113.0/24", "198.51.100.1"])
        XCTAssertGreaterThanOrEqual(split.skipped, 4)
        XCTAssertEqual(RoutingRuleEntry.normalize("domain:Example.COM @ads # note"), "example.com")
        XCTAssertEqual(RoutingRuleEntry.normalize("203.0.113.0/24 @ads"), "203.0.113.0/24")
        XCTAssertNil(RoutingRuleEntry.normalize("keyword:telegram"))
        XCTAssertNil(RoutingRuleEntry.normalize("1.2.3.4 5.6.7.8"))
        XCTAssertNil(RoutingRuleEntry.normalize("example.com опечатка"))
    }

    func testSplitExpandsIncludesFromFetchOverride() async throws {
        let item = namesItem("x")
        let split = try await RouteCatalog.$fetchOverride.withValue({ fetched, _ in
            switch fetched.title {
            case "x":
                return "include:twitter\ninclude:xai\n"
            case "twitter":
                return "twitter.com\nx.com\nfull:t.co\n"
            case "xai":
                return "domain:x.ai @ads\nx.ai\n"
            default:
                throw RouteCatalog.CatalogError.badResponse
            }
        }) {
            try await RouteCatalog.split(item: item)
        }
        XCTAssertEqual(split.names, ["twitter.com", "x.com", "t.co", "x.ai"])
    }

    func testSplitIncludeCycleStops() async throws {
        final class Counter: @unchecked Sendable { var n = 0 }
        let counter = Counter()
        let item = namesItem("a")
        let split = try await RouteCatalog.$fetchOverride.withValue({ fetched, _ in
            counter.n += 1
            if counter.n > 8 { throw RouteCatalog.CatalogError.empty }
            switch fetched.title {
            case "a": return "include:b\na.example\n"
            case "b": return "include:a\nb.example\n"
            default: return ""
            }
        }) {
            try await RouteCatalog.split(item: item)
        }
        XCTAssertEqual(split.names, ["b.example", "a.example"])
        XCTAssertLessThanOrEqual(counter.n, 4)
    }

    func testSplitIncludeRespectsAdsAndBanFilters() async throws {
        let item = namesItem("parent")
        let split = try await RouteCatalog.$fetchOverride.withValue({ fetched, _ in
            switch fetched.title {
            case "parent":
                return """
                include:foo @ads
                include:bar @-!cn
                keep.example
                """
            case "foo":
                return """
                plain.example
                ads.example @ads
                other.example @cn
                include:nested
                """
            case "nested":
                return """
                nested.example @ads
                skip.example
                """
            case "bar":
                return """
                ok.example
                abroad.example @!cn
                """
            default:
                throw RouteCatalog.CatalogError.badResponse
            }
        }) {
            try await RouteCatalog.split(item: item)
        }
        XCTAssertEqual(split.names, ["ads.example", "nested.example", "ok.example", "keep.example"])
    }

    func testSplitIncludeDepthStopsAtTen() async throws {
        let item = namesItem("d0")
        let split = try await RouteCatalog.$fetchOverride.withValue({ fetched, _ in
            guard let n = Int(fetched.title.dropFirst()), fetched.title.hasPrefix("d") else { return "" }
            if n >= 11 { return "d11.example\n" }
            return "d\(n).example\ninclude:d\(n + 1)\n"
        }) {
            try await RouteCatalog.split(item: item)
        }
        var expected: [String] = []
        for n in 0...10 { expected.append("d\(n).example") }
        XCTAssertEqual(split.names, expected)
        XCTAssertFalse(split.names.contains("d11.example"))
    }

    @MainActor
    func testEmptyCatalogListFailsBeforeSafeArm() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        final class Log: @unchecked Sendable { var commands: [String] = [] }
        let log = Log()
        service.commandRunner = { _, command, _ in
            log.commands.append(command)
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let item = namesItem("empty")
        let ok = await RouteCatalog.$fetchOverride.withValue({ _, _ in
            "keyword:only\nregexp:^x\n"
        }) {
            await service.installCatalogList(item, target: "direct")
        }
        XCTAssertFalse(ok)
        XCTAssertFalse(log.commands.contains { $0.contains("safe-arm") })
        XCTAssertEqual(service.lastError, "В этом списке нет обычных имён и подсетей IPv4.")
        XCTAssertNotNil(service.pendingActionFailure)
        XCTAssertNil(service.commandDialog(), "the failure report is the only alert")
        service.dismissPendingFailure()
        XCTAssertNil(service.pendingActionFailure)
        XCTAssertNil(service.lastError)
        XCTAssertNil(service.commandDialog(), "dismissing the failure must not open lastError")
    }

    @MainActor
    func testMissingCatalogListFailsBeforeSafeArm() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        final class Log: @unchecked Sendable { var commands: [String] = [] }
        let log = Log()
        service.commandRunner = { _, command, _ in
            log.commands.append(command)
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let item = namesItem("gone")
        let ok = await RouteCatalog.$fetchOverride.withValue({ _, _ in
            throw RouteCatalog.CatalogError.badResponse
        }) {
            await service.installCatalogList(item, target: "vpn")
        }
        XCTAssertFalse(ok)
        XCTAssertFalse(log.commands.contains { $0.contains("safe-arm") })
        XCTAssertEqual(service.lastError, "Этого списка больше нет в каталоге.")
        XCTAssertNil(service.commandDialog())
    }

    private func namesItem(_ title: String) -> RouteCatalog.Item {
        RouteCatalog.Item(
            id: "names-\(title)",
            title: title,
            fileName: "names-\(title)",
            group: .names,
            resources: [URL(string: "https://example.com/\(title)")!]
        )
    }

    func testAllowDomainsIndexPairsServiceNamesWithPrefixes() {
        let json = """
        {"files":[
          {"name":"Services","type":"directory","files":[
            {"name":"telegram.lst","type":"file"},
            {"name":"Discord.lst","type":"file"}
          ]},
          {"name":"Subnets","type":"directory","files":[
            {"name":"IPv4","type":"directory","files":[
              {"name":"telegram.lst","type":"file"},
              {"name":"discord.lst","type":"file"}
            ]}
          ]}
        ]}
        """
        let items = RouteCatalog.items(fromAllowDomains: json)
        let telegram = items.first { $0.title == "telegram" }
        XCTAssertEqual(telegram?.fileName, "svc-telegram")
        XCTAssertEqual(telegram?.resources.count, 2)
        XCTAssertTrue(telegram?.resources.contains { $0.absoluteString.contains("/Services/telegram.lst") } == true)
        XCTAssertTrue(telegram?.resources.contains { $0.absoluteString.contains("/Subnets/IPv4/telegram.lst") } == true)
        let discord = items.first { $0.title == "discord" }
        XCTAssertEqual(discord?.resources.count, 2)
        XCTAssertTrue(discord?.resources.contains { $0.absoluteString.contains("/Services/discord.lst") } == false)
        XCTAssertTrue(discord?.resources.contains { $0.absoluteString.contains("/Services/Discord.lst") } == true)
    }

    func testV2FlyAndIpdenyIndexesUsePublishedNames() {
        let tree = """
        {"files":[
          {"name":"data","type":"directory","files":[
            {"name":"telegram","type":"file"},
            {"name":"README.md","type":"file"}
          ]}
        ]}
        """
        let names = RouteCatalog.items(fromV2Fly: tree)
        XCTAssertEqual(names.map(\.fileName), ["names-telegram"])
        let zones = RouteCatalog.items(fromIpdeny: """
        <a href="ru-aggregated.zone">ru-aggregated.zone</a>
        <a href="../">up</a>
        """)
        XCTAssertEqual(zones.map(\.fileName), ["ru-aggregated.zone"])
        XCTAssertEqual(zones.first?.displayTitle, "Россия")
        XCTAssertEqual(zones.first?.resources.first?.absoluteString, "https://www.ipdeny.com/ipblocks/data/aggregated/ru-aggregated.zone")
        XCTAssertEqual(RouteCatalogLabels.listTitle("re.zone"), "Реюньон")
        RouterPilotLocalization.withLocale(Locale(identifier: "en")) {
            XCTAssertEqual(RouteCatalogLabels.listTitle("ru-aggregated.zone"), "Russia")
            XCTAssertEqual(
                RouteCatalogLabels.sectionLetter(fileName: "ru-aggregated.zone", displayTitle: "Russia"),
                "R"
            )
            XCTAssertEqual(RouteCatalogLabels.listTitle("de.zone"), "Germany")
            XCTAssertFalse(RouteCatalogLabels.listTitle("jp.zone").contains(where: { "А"..."я" ~= $0 }))
            XCTAssertEqual(RouteCatalog.Group.services.sourceName, "Services")
            XCTAssertEqual(RouteCatalog.Group.names.sourceName, "Site names")
        }
        XCTAssertEqual(RouteCatalogLabels.listTitle("svc-telegram"), "Telegram")
        let groups = RouteCatalog.lineGroups(["5.1.0.0/16", "5.2.0.0/16", "9.0.0.0/8", "cdn.telegram.org", "telegram.org"])
        XCTAssertEqual(groups.first { $0.id == "p:5" }?.lines.count, 2)
        XCTAssertEqual(groups.first { $0.id == "n:telegram.org" }?.lines.count, 2)
    }

    func testPackageReportIgnoresUnknownLines() {
        let parsed = RouterPackageReport.parse("""
        manager=opkg
        pkg:amneziawg-tools|1|1.0.4
        pkg:kmod-amneziawg|0|-
        pkg:luci-proto-amneziawg|0|-
        pkg:../evil|1|1
        noise
        """)
        XCTAssertEqual(parsed.manager, "opkg")
        XCTAssertEqual(parsed.packages.map(\.name), ["amneziawg-tools", "kmod-amneziawg", "luci-proto-amneziawg"])
        let offer = RouterAppOffer.all.first { $0.id == "amneziawg" }
        XCTAssertEqual(offer?.installed(parsed.packages), false)
        let xray = RouterAppOffer.all.first { $0.id == "xray" }
        XCTAssertNil(xray?.installed(parsed.packages))
    }
}
