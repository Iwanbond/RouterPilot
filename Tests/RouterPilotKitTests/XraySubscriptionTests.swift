import XCTest
@testable import RouterPilotKit

final class XraySubscriptionTests: XCTestCase {
    func testParseHappJSONArrayAndBuildRouterConfig() throws {
        let titleB64 = Data("Test Sub".utf8).base64EncodedString()
        let json = """
        [
          {
            "remarks": "🇩🇪 Германия",
            "inbounds": [{"tag": "socks", "protocol": "socks", "port": 1080}],
            "outbounds": [
              {
                "tag": "proxy-1",
                "protocol": "vless",
                "settings": {"vnext": [{"address": "node1.example.invalid", "port": 443, "users": [{"id": "00000000-0000-4000-8000-000000000001", "encryption": "none"}]}]},
                "streamSettings": {"network": "tcp", "security": "reality", "realitySettings": {"serverName": "cdn.example.invalid", "publicKey": "pubKeyExample000", "shortId": "abcd"}}
              },
              {"tag": "direct", "protocol": "freedom"},
              {"tag": "block", "protocol": "blackhole"}
            ],
            "routing": {
              "balancers": [{"tag": "bal", "selector": ["proxy-"]}],
              "rules": [
                {"inboundTag": ["L-1"], "outboundTag": "proxy-1", "type": "field"},
                {"domain": ["geosite:category-ads-all"], "outboundTag": "block", "type": "field"},
                {"ip": ["geoip:private"], "outboundTag": "direct", "type": "field"}
              ]
            },
            "dns": {"servers": ["192.0.2.53"]},
            "burstObservatory": {"subjectSelector": ["proxy-"]}
          },
          {
            "remarks": "🇺🇸 США",
            "outbounds": [
              {
                "tag": "hy2",
                "protocol": "hysteria",
                "settings": {"version": 2, "servers": [{"address": "node2.example.invalid", "port": 443, "password": "pass-example"}]}
              }
            ]
          }
        ]
        """
        let sub = try XraySubscription.parse(
            data: Data(json.utf8),
            headers: [
                "Profile-Title": "base64:\(titleB64)",
                "Profile-Update-Interval": "1",
                "Announce": "Promo text ignored",
                "Subscription-Userinfo": "upload=1; download=2; total=100"
            ]
        )
        XCTAssertEqual(sub.title, "Test Sub")
        XCTAssertEqual(sub.updateIntervalHours, 1)
        XCTAssertEqual(sub.profiles.count, 2)

        let p0 = sub.profiles[0]
        XCTAssertEqual(p0.flag, "🇩🇪")
        XCTAssertEqual(p0.displayName, "Германия")
        XCTAssertEqual(p0.protocolSummary, "VLESS | TCP | Reality")

        let p1 = sub.profiles[1]
        XCTAssertEqual(p1.flag, "🇺🇸")
        XCTAssertEqual(p1.protocolSummary, "Hysteria2")

        let builtData = try XrayRouterConfig.build(profile: p0)
        let built = try JSONDecoder().decode(JSONValue.self, from: builtData).objectValue!
        XCTAssertNil(built["dns"])
        XCTAssertNotNil(built["burstObservatory"])
        let inbounds = built["inbounds"]?.arrayValue ?? []
        XCTAssertEqual(inbounds.count, 1)
        XCTAssertEqual(inbounds[0].objectValue?["protocol"]?.stringValue, "tun")
        XCTAssertEqual(inbounds[0].objectValue?["settings"]?.objectValue?["name"]?.stringValue, "xray0")
        let rules = built["routing"]?.objectValue?["rules"]?.arrayValue ?? []
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules[0].objectValue?["inboundTag"]?.arrayValue?.first?.stringValue, "L-1")
    }

    func testParseShortBundleJSON() throws {
        let json = """
        {
          "outbounds": [
            {
              "tag": "proxy",
              "protocol": "vless",
              "settings": {"vnext": [{"address": "bundle.example.invalid", "port": 443, "users": [{"id": "00000000-0000-4000-8000-000000000002"}]}]},
              "streamSettings": {"network": "ws", "security": "tls"}
            }
          ]
        }
        """
        let sub = try XraySubscription.parse(data: Data(json.utf8), headers: ["profile-title": "Bundle"])
        XCTAssertEqual(sub.profiles.count, 1)
        XCTAssertEqual(sub.profiles[0].displayName, "Bundle")
        XCTAssertEqual(sub.profiles[0].protocolSummary, "VLESS | WS | TLS")
    }

    func testParseSingBoxJSON() throws {
        let json = """
        {
          "outbounds": [
            {"type": "selector", "tag": "select", "outbounds": ["n1", "n2"]},
            {"type": "vless", "tag": "🇫🇮 Финляндия", "server": "sb1.example.invalid", "server_port": 443, "uuid": "00000000-0000-4000-8000-000000000003", "tls": {"enabled": true, "server_name": "cdn.example.invalid", "reality": {"enabled": true, "public_key": "pbkExample", "short_id": "12"}}},
            {"type": "hysteria2", "tag": "🇳🇱 Нидерланды", "server": "sb2.example.invalid", "server_port": 8443, "password": "pw-example"}
          ]
        }
        """
        let sub = try XraySubscription.parse(data: Data(json.utf8))
        XCTAssertEqual(sub.profiles.count, 2)
        XCTAssertEqual(sub.profiles[0].protocolSummary, "VLESS | TCP | Reality")
        XCTAssertEqual(sub.profiles[1].protocolSummary, "Hysteria2")
    }

    func testParseClashYAML() throws {
        let yaml = """
        port: 7890
        proxies:
          - { name: "🇩🇪 DE-1", type: vless, server: c1.example.invalid, port: 443, uuid: 00000000-0000-4000-8000-000000000004, tls: true, network: ws, servername: cdn.example.invalid }
          - name: "🇵🇱 PL-1"
            type: hysteria2
            server: c2.example.invalid
            port: 443
            password: pw-example
        proxy-groups:
          - name: Auto
        """
        let sub = try XraySubscription.parse(data: Data(yaml.utf8))
        XCTAssertEqual(sub.profiles.count, 2)
        XCTAssertEqual(sub.profiles[0].displayName, "DE-1")
        XCTAssertEqual(sub.profiles[0].protocolSummary, "VLESS | WS | TLS")
        XCTAssertEqual(sub.profiles[1].displayName, "PL-1")
        XCTAssertEqual(sub.profiles[1].protocolSummary, "Hysteria2")
    }

    func testParseBase64URIList() throws {
        let raw = """
        vless://00000000-0000-4000-8000-000000000005@u1.example.invalid:443?type=tcp&security=reality&sni=cdn.example.invalid&pbk=pbk123&sid=aa#%F0%9F%87%A9%F0%9F%87%AA%20Node1
        hysteria2://pw-example@u2.example.invalid:443?sni=hy.example.invalid#Node2
        trojan://pw-example@u3.example.invalid:443?sni=tr.example.invalid#Node3
        """
        let b64 = Data(raw.utf8).base64EncodedString()
        let sub = try XraySubscription.parse(data: Data(b64.utf8))
        XCTAssertEqual(sub.profiles.count, 3)
        XCTAssertEqual(sub.profiles[0].flag, "🇩🇪")
        XCTAssertEqual(sub.profiles[0].displayName, "Node1")
        XCTAssertEqual(sub.profiles[0].protocolSummary, "VLESS | TCP | Reality")
        XCTAssertEqual(sub.profiles[1].protocolSummary, "Hysteria2")
        XCTAssertEqual(sub.profiles[2].protocolSummary, "Trojan | TCP | TLS")
    }

    func testHWIDPromptThrowsSpecificError() {
        let json = #"{"message":"Please enable HWID in your client and update subscription"}"#
        XCTAssertThrowsError(try XraySubscription.parse(data: Data(json.utf8))) { error in
            guard case XraySubscriptionError.hwidRequired = error else {
                XCTFail("Expected hwidRequired, got \(error)")
                return
            }
        }
    }

    func testHTMLResponseRejected() {
        let html = "<!DOCTYPE html><html><body>Login</body></html>"
        XCTAssertThrowsError(try XraySubscription.parse(data: Data(html.utf8))) { error in
            XCTAssertEqual(error as? XraySubscriptionError, .unsupportedFormat)
        }
    }
}
