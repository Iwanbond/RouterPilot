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
}
