import XCTest
@testable import RouterPilotKit

final class RouteCatalogTests: XCTestCase {
    func testSplitKeepsNamesAndPrefixesAndSkipsMatchers() {
        let split = RouteCatalog.split("""
        # comment
        telegram.org
        full:t.me
        keyword:telegram
        regexp:^tg
        include:google
        91.108.4.0/22
        5.28.192.1
        geosite:ru
        not a domain
        """)
        XCTAssertEqual(split.names, ["telegram.org", "t.me"])
        XCTAssertEqual(split.prefixes, ["91.108.4.0/22", "5.28.192.1"])
        XCTAssertGreaterThanOrEqual(split.skipped, 4)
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
