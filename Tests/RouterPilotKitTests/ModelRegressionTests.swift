import Foundation
import XCTest
@testable import RouterPilotKit

final class ModelRegressionTests: XCTestCase {
    private let base = "PrivateKey = test-private\nPublicKey = test-public\nAddress = 10.0.0.2/32\nJc = 4\n"

    func testEndpointValidationAndParserAgreement() {
        for endpoint in ["192.0.2.1:51820", "vpn.example.com:443", "vpn.example.:443", "localhost:1", "vpn-1.example:65535"] {
            let cfg = AWGConfig.parse(base + " \tEndpoint\t=\t\(endpoint)\r\n")
            XCTAssertTrue(cfg.isComplete, endpoint)
            XCTAssertEqual(AWGConfig.parse(cfg.raw).endpoint, endpoint)
        }
        for endpoint in ["192.0.2.1;echo PWN:51820", "$(id):443", "a&b:443", "a/b:443", "-host:443", "a..b:443", "999.0.0.1:443", "host:0", "host:65536", "host:1e3", "[::1]:443", "host:443\u{2028}Endpoint=x:1"] {
            XCTAssertFalse(AWGConfig.parse(base + "Endpoint=\(endpoint)\n").isComplete, endpoint)
        }
        XCTAssertFalse(AWGConfig.parse(base + "Endpoint=good.example:443\nEndpoint = other.example:443\n").isComplete)
        XCTAssertFalse(AWGConfig.parse(base + #"Endpoint=\166pn.example:443"# + "\n").isComplete)
        XCTAssertFalse(AWGConfig.parse(base + "Endpoint=host:443\r\r\n").isComplete)
        XCTAssertEqual(AWGConfig.parse(base + "EndpointExtra = hidden.example:1\nEndpoint = actual.example:443\n").endpoint, "actual.example:443")
        XCTAssertFalse(AWGConfig.parse(base.replacingOccurrences(of: "Jc = 4\n", with: "") + "Endpoint=host:1\n").isComplete)
    }

    func testOpaqueOptionalValuesRoundTrip() {
        let cfg = AWGConfig.parse(base + "Endpoint=host:443\nI1 = <b 0x1234> = opaque\n# комментарий\n")
        XCTAssertTrue(cfg.isComplete)
        XCTAssertTrue(cfg.raw.contains("I1 = <b 0x1234> = opaque"))
        XCTAssertEqual(AWGConfig.parse(cfg.raw).raw, cfg.raw)
        let portable = "[Interface]\n" + base + "MTU=1280\n# комментарий\n[Peer]\nEndpoint=host:443\nAllowedIPs=0.0.0.0/0\n"
        XCTAssertEqual(AWGConfig.parse(portable).raw, portable)
    }

    func testScheduleCrossingMidnightAndWeekBoundary() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let moscow = TimeZone(identifier: "Europe/Moscow")!
        let source = DeviceLimits.Window(days: [7], start: 1200, end: 1380)
        let converted = ScheduleClock.convert(source, from: utc, to: moscow)
        XCTAssertTrue(converted.contains(.init(days: [7], start: 1380, end: 1440)))
        XCTAssertTrue(converted.contains(.init(days: [1], start: 0, end: 120)))
        XCTAssertEqual(converted.reduce(0) { $0 + ($1.end - $1.start) * $1.days.count }, 180)
        let midnight = ScheduleClock.convert(.init(days: [1], start: 480, end: 1440), from: moscow, to: utc)
        XCTAssertEqual(midnight, [.init(days: [1], start: 300, end: 1260)])
    }

    func testSpeedInputCannotOverflow() {
        XCTAssertEqual(DeviceLimits.parseMbit("1e100"), 1_000_000)
        XCTAssertEqual(DeviceLimits.parseMbit("inf"), 0)
        XCTAssertEqual(DeviceLimits.parseMbit("nan"), 0)
        XCTAssertEqual(DeviceLimits.parseMbit("-2"), 0)
        XCTAssertEqual(DeviceLimits.parseMbit("1,5"), 1500)
    }

    func testRuleRetainsTimezoneAndPortableData() {
        let rule = DeviceLimits(mac: "aa:bb:cc:dd:ee:ff", dailyMinutes: 30, cutoff: "22:00", timeZoneID: "Europe/Berlin")
        XCTAssertTrue(rule.body.contains("timezone=Europe/Berlin\n"))
        let encoded = rule.body.split(separator: "\n").first { $0.hasPrefix("tzdata=") }!.dropFirst(7)
        XCTAssertEqual(Data(base64Encoded: String(encoded))!.prefix(4), Data("TZif".utf8))
        let parsed = DeviceLimitsState.parse("rule=aa:bb:cc:dd:ee:ff|0|0|30|22:00|-|5||Europe/Berlin|:/etc/vpnsplit/timezones/aa\n")
        XCTAssertEqual(parsed.limits[rule.mac]?.timeZoneID, "Europe/Berlin")
        XCTAssertEqual(parsed.limits[rule.mac]?.usedMinutes, 5)
    }

    func testSavedKeyTitleHidesOnlyUniqueStorageSuffix() {
        let suffix = UUID().uuidString
        XCTAssertEqual(SavedKey(file: "my-vpn-\(suffix).conf", endpoint: "", address: "", activeOn: [], modified: nil).title, "my-vpn")
        XCTAssertEqual(SavedKey(file: "my-vpn.conf", endpoint: "", address: "", activeOn: [], modified: nil).title, "my-vpn")
    }

    func testWANEditorRejectsMalformedAddressesAndMultilineCredentials() {
        let wan = WANConnection.parse("[wan]\nproto=dhcp\nup=true\ncurrent_ip=192.0.2.5\n[wan6]\nproto=dhcpv6\nup=false\n")
        XCTAssertEqual(wan.count, 2)
        XCTAssertEqual(wan[0].currentAddress, "192.0.2.5")
        XCTAssertFalse(wan[1].editable)
        var change = WANChange(wan[0])
        change.proto = "static"
        change.ip = "192.0.2.10"
        change.mask = "255.255.255.0"
        change.gateway = "192.0.2.1"
        XCTAssertTrue(change.isValid)
        change.gateway = "999.0.0.1"
        XCTAssertFalse(change.isValid)
        change.gateway = "192.0.2.1"
        change.mask = "255.0.255.0"
        XCTAssertFalse(change.isValid)
        change.mask = "255.255.255.0"
        change.username = "name\nuci commit network"
        XCTAssertFalse(change.isValid)
        change.username = ""
        change.proto = "pppoe"
        XCTAssertFalse(change.isValid)
        change.username = "subscriber"
        change.password = "secret"
        XCTAssertTrue(change.isValid)
    }

    func testPortInventoryIncludesEmptyPortsAndRejectsVirtualInterfaces() {
        let ports = NetworkPort.parse("lan3|1|1000\nlan1|0|\nbr-lan|1|1000\nwan|1|2500\nlan3|0|\n")
        XCTAssertEqual(ports.map(\.name), ["lan1", "lan3", "wan"])
        XCTAssertEqual(ports[0].link, .down)
        XCTAssertEqual(ports[1].speedMbps, 1000)
    }

    func testDeviceTrafficDoesNotMistakeMonthlyCountersForDailyHistory() {
        let csv = "mac conns rx_bytes rx_pkts tx_bytes tx_pkts\naa:bb:cc:dd:ee:ff 2 120 1 30 1\n"
        let monthly = DeviceTraffic.parse("available=1\ninterval=1\n[current]\n" + csv)!
        XCTAssertFalse(monthly.hasDailyPeriods)
        XCTAssertEqual(monthly.volume(for: "AA:BB:CC:DD:EE:FF")?.total, 150)
        XCTAssertTrue(monthly.days(for: "aa:bb:cc:dd:ee:ff").isEmpty)

        let daily = DeviceTraffic.parse("available=1\ninterval=2026-10-01/1\n[current]\n" + csv + "[2026-10-23]\n" + csv)!
        XCTAssertTrue(daily.hasDailyPeriods)
        XCTAssertEqual(daily.days(for: "aa:bb:cc:dd:ee:ff").map(\.date), ["2026-10-23"])
        XCTAssertNil(DeviceTraffic.parse("available=0\n"))
    }
}
