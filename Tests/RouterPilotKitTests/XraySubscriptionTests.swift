import XCTest
@testable import RouterPilotKit

final class XraySubscriptionTests: XCTestCase {
    func testParseJSONArrayAndBuildRouterConfig() throws {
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

    func testParsePlainURIList() throws {
        let raw = """
        vless://00000000-0000-4000-8000-000000000006@plain.example.invalid:443?type=tcp&security=tls#Plain
        hy2://pw-example@hy.example.invalid:443#Hy
        """
        let sub = try XraySubscription.parse(data: Data(raw.utf8))
        XCTAssertEqual(sub.profiles.count, 2)
        XCTAssertEqual(sub.profiles[0].protocolSummary, "VLESS | TCP | TLS")
        XCTAssertEqual(sub.profiles[1].protocolSummary, "Hysteria2")
    }

    func testHTMLResponseRejected() {
        let html = "<!DOCTYPE html><html><body>Login</body></html>"
        XCTAssertThrowsError(try XraySubscription.parse(data: Data(html.utf8))) { error in
            XCTAssertEqual(error as? XraySubscriptionError, .unsupportedFormat)
            XCTAssertEqual(
                (error as? LocalizedError)?.errorDescription,
                "Формат подписки не поддерживается."
            )
        }
    }

    func testVMessAndShadowsocksListsAreUnsupported() {
        for body in [
            "vmess://eyJ2IjoiMiIsImFkZCI6Im5vZGUuZXhhbXBsZS5pbnZhbGlkIn0=",
            "ss://YWVzLTI1Ni1nY206cGFzcw==@node.example.invalid:8388#ss",
            "not a subscription",
        ] {
            XCTAssertThrowsError(try XraySubscription.parse(data: Data(body.utf8))) { error in
                XCTAssertEqual(error as? XraySubscriptionError, .unsupportedFormat, body)
            }
        }
    }

    func testFetchCommandUserAgentIsThisApp() {
        XCTAssertEqual(AppBuildInfo.userAgentVersionToken(from: "0.1"), "0.1")
        XCTAssertEqual(AppBuildInfo.userAgentVersionToken(from: "1.2.3-beta"), "1.2.3-beta")
        XCTAssertEqual(AppBuildInfo.userAgentVersionToken(from: "—"), "unknown")
        XCTAssertEqual(AppBuildInfo.userAgent, "RouterPilot/\(AppBuildInfo.userAgentVersionToken)")
        XCTAssertEqual(XraySubscriptionFetch.defaultUserAgent, "\(AppBuildInfo.userAgent) (OpenWrt; Linux)")
        let command = XraySubscriptionFetch.commandLine()
        XCTAssertTrue(command.contains("xray-fetch"))
        XCTAssertTrue(command.contains("RouterPilot/\(AppBuildInfo.userAgentVersionToken)"))
        XCTAssertEqual(XraySubscriptionFetch.validateUserAgent("  CustomClient/2.0 (Linux)  "), "CustomClient/2.0 (Linux)")
        XCTAssertNil(XraySubscriptionFetch.validateUserAgent(""))
        XCTAssertNil(XraySubscriptionFetch.validateUserAgent("Bad\"Quote/1.0"))
        XCTAssertNil(XraySubscriptionFetch.validateUserAgent("Bad'Quote/1.0"))
        XCTAssertNil(XraySubscriptionFetch.validateUserAgent("Bad\nLine/1.0"))
        XCTAssertNil(XraySubscriptionFetch.validateUserAgent("НеASCII/1.0"))
        XCTAssertNil(XraySubscriptionFetch.validateUserAgent(String(repeating: "a", count: 161)))
    }

    @MainActor
    func testUnsupportedSubscriptionIsNotWritten() async {
        let suite = "xray-ua-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let service = RouterService(defaults: defaults)
        var commands: [String] = []
        service.commandRunner = { _, command, _ in
            commands.append(command)
            return SSHResult(
                code: 0,
                out: "header_profile_title=\nheader_profile_update_interval=\n---BODY---\nnot a subscription\n",
                err: ""
            )
        }
        do {
            _ = try await service.fetchXraySubscription(url: "https://sub.example.invalid/token", for: "xray")
            XCTFail("expected an unsupported subscription")
        } catch let error as XraySubscriptionError {
            XCTAssertEqual(error, .unsupportedFormat)
            XCTAssertEqual(error.errorDescription, "Формат подписки не поддерживается.")
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertTrue(commands.contains { $0.contains("xray-fetch") && $0.contains(XraySubscriptionFetch.defaultUserAgent) })
        XCTAssertFalse(commands.contains { $0.contains("xray-apply") })
        defaults.removePersistentDomain(forName: suite)
    }

    @MainActor
    func testHTTP403AndJSONHintSurfaceClearServerMessage() {
        let raw403 = """
        http_status=403
        header_profile_title=
        header_profile_update_interval=
        ---BODY---
        {"message":"Device limit reached"}
        """
        XCTAssertThrowsError(try RouterService.parseXrayFetchOutput(raw403)) { error in
            XCTAssertEqual(
                error as? XraySubscriptionError,
                .serverMessage("Сервер подписки (HTTP 403): Device limit reached")
            )
        }

        let rawHint = """
        http_status=200
        header_profile_title=
        header_profile_update_interval=
        ---BODY---
        {"error":"Subscription expired"}
        """
        XCTAssertThrowsError(try RouterService.parseXrayFetchOutput(rawHint)) { error in
            XCTAssertEqual(
                error as? XraySubscriptionError,
                .serverMessage("Subscription expired")
            )
        }
    }

    func testLeastLoadBalancerInjectsBurstObservatoryWhenMissing() throws {
        let json = """
        [
          {
            "remarks": "VPN",
            "outbounds": [
              { "tag": "NODE-1", "protocol": "vless", "settings": {} },
              { "tag": "direct", "protocol": "freedom" }
            ],
            "routing": {
              "balancers": [
                {
                  "tag": "main",
                  "selector": ["NODE-1"],
                  "strategy": { "type": "leastLoad" }
                }
              ],
              "rules": [
                { "type": "field", "network": "tcp,udp", "balancerTag": "main" }
              ]
            }
          }
        ]
        """
        let sub = try XraySubscription.parse(data: Data(json.utf8))
        let builtData = try XrayRouterConfig.build(profile: sub.profiles[0])
        let built = try JSONDecoder().decode(JSONValue.self, from: builtData).objectValue
        XCTAssertNotNil(built?["burstObservatory"]?.objectValue)
        let selector = built?["burstObservatory"]?.objectValue?["subjectSelector"]?.arrayValue?.compactMap(\.stringValue)
        XCTAssertEqual(selector, ["NODE-1"])
    }

    func testMultiOutboundJSONExpandsIntoAutoAndIndividualProfiles() throws {
        let json = """
        [
          {
            "remarks": "VPN",
            "outbounds": [
              {
                "tag": "NODE-A",
                "protocol": "vless",
                "settings": {"vnext": [{"address": "198.51.100.1", "port": 443, "users": [{"id": "00000000-0000-4000-8000-000000000001"}]}]},
                "streamSettings": {"network": "tcp", "security": "reality"}
              },
              {
                "tag": "NODE-B",
                "protocol": "vless",
                "settings": {"vnext": [{"address": "198.51.100.2", "port": 443, "users": [{"id": "00000000-0000-4000-8000-000000000001"}]}]},
                "streamSettings": {"network": "tcp", "security": "reality"}
              },
              { "tag": "direct", "protocol": "freedom" },
              { "tag": "block", "protocol": "blackhole" }
            ],
            "routing": {
              "balancers": [
                { "tag": "main", "selector": ["NODE-A", "NODE-B"], "strategy": { "type": "leastLoad" } }
              ],
              "rules": [
                { "type": "field", "network": "tcp,udp", "balancerTag": "main" }
              ]
            }
          }
        ]
        """
        let sub = try XraySubscription.parse(data: Data(json.utf8))
        XCTAssertEqual(sub.profiles.count, 3)
        XCTAssertEqual(sub.profiles[0].displayName, "VPN · Автовыбор")
        XCTAssertEqual(sub.profiles[1].displayName, "NODE-A")
        XCTAssertEqual(sub.profiles[2].displayName, "NODE-B")

        let nodeAConfig = try JSONDecoder().decode(
            JSONValue.self,
            from: XrayRouterConfig.build(profile: sub.profiles[1])
        ).objectValue
        let nodeAOutbounds = nodeAConfig?["outbounds"]?.arrayValue?.compactMap { $0.objectValue?["tag"]?.stringValue }
        XCTAssertEqual(nodeAOutbounds, ["NODE-A", "direct", "block"])
        XCTAssertNil(nodeAConfig?["burstObservatory"])
        XCTAssertNil(nodeAConfig?["routing"]?.objectValue?["balancers"])
        XCTAssertEqual(nodeAConfig?["routing"]?.objectValue?["rules"]?.arrayValue?.count, 0)
    }

    func testParseClashYAML35NodesExpandsIntoSeparateProfiles() throws {
        var yaml = "mixed-port: 7890\nproxies:\n"
        for i in 1...35 {
            if i % 3 == 0 {
                yaml += """
                - name: NODE-\(i) HY2
                  type: hysteria2
                  server: 198.51.100.\(i)
                  port: 443
                  password: pass-\(i)
                  sni: hy\(i).example.invalid
                  alpn:
                  - h3

                """
            } else {
                yaml += """
                - name: NODE-\(i) WS
                  type: vless
                  server: 198.51.100.\(i)
                  port: 443
                  uuid: 00000000-0000-4000-8000-\(String(format: "%012d", i))
                  tls: true
                  network: ws
                  servername: ws\(i).example.invalid
                  alpn:
                  - h2
                  ws-opts:
                    path: /ws
                    headers:
                      Host: ws\(i).example.invalid

                """
            }
        }
        let sub = try XraySubscription.parse(data: Data(yaml.utf8))
        XCTAssertEqual(sub.profiles.count, 35)
        XCTAssertEqual(sub.profiles.first?.displayName, "NODE-1 WS")
        XCTAssertEqual(sub.profiles.last?.displayName, "NODE-35 WS")
        XCTAssertEqual(sub.profiles[2].protocolSummary, "Hysteria2")
    }
}
