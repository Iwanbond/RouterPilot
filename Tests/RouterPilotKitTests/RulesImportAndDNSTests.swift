import XCTest
@testable import RouterPilotKit

final class RulesImportAndDNSTests: XCTestCase {
    // MARK: - 1. Protocol check: strictly HTTPS

    func testRejectionOfNonHTTPSUrls() async {
        do {
            _ = try await RulesImporter.download(from: "http://example.com/list.txt")
            XCTFail("Expected invalidProtocol error for http://")
        } catch let error as RulesImportError {
            XCTAssertEqual(error, .invalidProtocol)
            XCTAssertEqual(error.localizedDescription, "Разрешён только протокол HTTPS")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await RulesImporter.download(from: "ftp://example.com/list.txt")
            XCTFail("Expected invalidProtocol error for ftp://")
        } catch let error as RulesImportError {
            XCTAssertEqual(error, .invalidProtocol)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await RulesImporter.download(from: "file:///etc/passwd")
            XCTFail("Expected invalidProtocol error for file://")
        } catch let error as RulesImportError {
            XCTAssertEqual(error, .invalidProtocol)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - 2. Size limit enforcement (> 1 MB)

    func testSizeLimitEnforcement() {
        let maxAllowed = 1_048_576
        let smallText = String(repeating: "a.com\n", count: 100)
        XCTAssertNoThrow(try RulesImporter.parse(text: smallText))

        let oversizedData = Data(repeating: 0x61, count: maxAllowed + 1)
        let oversizedText = String(decoding: oversizedData, as: UTF8.self)

        XCTAssertThrowsError(try RulesImporter.parse(text: oversizedText)) { error in
            guard let importError = error as? RulesImportError else {
                return XCTFail("Expected RulesImportError")
            }
            XCTAssertEqual(importError, .fileTooLarge)
            XCTAssertEqual(importError.localizedDescription, "Файл превышает лимит 1 МБ")
        }
    }

    // MARK: - 3. Line count limit enforcement (> 50,000 lines)

    func testLineCountLimitEnforcement() {
        var lines = [String]()
        lines.reserveCapacity(50_002)
        for i in 1...50_001 {
            lines.append("domain\(i).com")
        }
        let text50001 = lines.joined(separator: "\n")

        XCTAssertThrowsError(try RulesImporter.parse(text: text50001)) { error in
            guard let importError = error as? RulesImportError else {
                return XCTFail("Expected RulesImportError")
            }
            XCTAssertEqual(importError, .tooManyLines)
            XCTAssertEqual(importError.localizedDescription, "Превышен лимит 50 000 строк")
        }

        // Test <= 50,000 lines does not throw tooManyLines
        let text50 = (1...50).map { "site\($0).org" }.joined(separator: "\n")
        XCTAssertNoThrow(try RulesImporter.parse(text: text50))
    }

    // MARK: - 4. Line length limit enforcement (> 253 characters)

    func testLineLengthLimitEnforcement() {
        // 253 characters valid domain: 3 parts (60 + 60 + 60 + 60 + ... or 63-char labels)
        let label60 = String(repeating: "a", count: 60)
        let domain253 = "\(label60).\(label60).\(label60).\(String(repeating: "b", count: 60)).com" // 60+1+60+1+60+1+60+1+3 = 247 chars
        XCTAssertTrue(RulesImporter.isValidDomainOrIP(domain253))

        // Single label or string > 253 characters must be rejected
        let line254 = String(repeating: "a", count: 250) + ".com" // 254 chars
        XCTAssertFalse(RulesImporter.isValidDomainOrIP(line254))

        let parsed = try? RulesImporter.parse(text: "valid.com\n\(line254)\nanother.org")
        XCTAssertEqual(parsed?.valid, ["valid.com", "another.org"])
        XCTAssertEqual(parsed?.rejected, [line254])
    }

    // MARK: - 5. Comment stripping (#, ;, //)

    func testCommentStripping() throws {
        let input = """
        # This is a hash comment
        ; This is a semicolon comment
        // This is a slash-slash comment
          # Indented hash comment
          ; Indented semicolon comment
          // Indented slash comment

        example.com
          sub.example.com  

        # Another comment
        192.168.1.100
        """

        let result = try RulesImporter.parse(text: input)
        XCTAssertEqual(result.valid, ["example.com", "sub.example.com", "192.168.1.100"])
        XCTAssertEqual(result.rejected, [])
    }

    // MARK: - 6. Domain regex sanitization & metacharacter rejection

    func testDomainSanitizationAndMetacharacterRejection() throws {
        let input = """
        good-site.com
        GOOD-SITE.COM
        api.service.io
        1.1.1.1
        100.64.0.1
        middle;semicolon.com
        site.com;rm -rf /
        evil&command.com
        pipe|here.org
        http://withslash.com
        with/slash.com
        with spaces.com
        evil$variable.com
        "quoted".com
        'singlequoted'.com
        `backticks`.com
        bad\\backslash.com
        ..double-dot.com
        -leading-hyphen.com
        trailing-hyphen-.com
        no-tld
        256.0.0.1
        """

        let result = try RulesImporter.parse(text: input)

        // Lowercased, duplicates deduplicated
        XCTAssertEqual(result.valid, [
            "good-site.com",
            "api.service.io",
            "1.1.1.1",
            "100.64.0.1"
        ])

        // All malicious and malformed entries rejected
        XCTAssertTrue(result.rejected.contains("middle;semicolon.com"))
        XCTAssertTrue(result.rejected.contains("site.com;rm -rf /"))
        XCTAssertTrue(result.rejected.contains("evil&command.com"))
        XCTAssertTrue(result.rejected.contains("pipe|here.org"))
        XCTAssertTrue(result.rejected.contains("http://withslash.com"))
        XCTAssertTrue(result.rejected.contains("with/slash.com"))
        XCTAssertTrue(result.rejected.contains("with spaces.com"))
        XCTAssertTrue(result.rejected.contains("evil$variable.com"))
        XCTAssertTrue(result.rejected.contains("\"quoted\".com"))
        XCTAssertTrue(result.rejected.contains("'singlequoted'.com"))
        XCTAssertTrue(result.rejected.contains("`backticks`.com"))
        XCTAssertTrue(result.rejected.contains("bad\\backslash.com"))
        XCTAssertTrue(result.rejected.contains("..double-dot.com"))
        XCTAssertTrue(result.rejected.contains("-leading-hyphen.com"))
        XCTAssertTrue(result.rejected.contains("trailing-hyphen-.com"))
        XCTAssertTrue(result.rejected.contains("no-tld"))
        XCTAssertTrue(result.rejected.contains("256.0.0.1"))
    }

    // MARK: - 6b. CIDR notation and IPv6 validation

    func testCIDRAndIPv6RulesValidation() throws {
        // Valid IPv4 CIDRs
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("192.168.1.0/24"))
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("10.0.0.0/8"))
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("0.0.0.0/0"))
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("172.16.0.0/12"))

        // Invalid IPv4 CIDRs
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("192.168.1.0/33"))
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("192.168.1.0/-1"))
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("256.0.0.1/24"))
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("192.168.1.0/"))
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("/24"))

        // Valid IPv6 and IPv6 CIDRs
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("2001:db8::1"))
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("::1"))
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("2001:db8::/32"))
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("fe80::/64"))
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("::/0"))

        // Invalid IPv6 and IPv6 CIDRs
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("2001:db8::/129"))
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("2001:db8:::1"))
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("invalid::ipv6::address"))

        // Parse list with CIDRs and IPv6
        let input = """
        192.168.1.0/24
        10.0.0.0/8
        2001:db8::/32
        2001:db8::1
        ::1
        192.168.1.0/33
        2001:db8::/129
        """
        let result = try RulesImporter.parse(text: input)
        XCTAssertEqual(result.valid, [
            "192.168.1.0/24",
            "10.0.0.0/8",
            "2001:db8::/32",
            "2001:db8::1",
            "::1"
        ])
        XCTAssertEqual(result.rejected, [
            "192.168.1.0/33",
            "2001:db8::/129"
        ])
    }

    // MARK: - 7. Diff calculation for Merge and Replace modes

    func testDiffCalculationMergeMode() {
        let current = ["alpha.com", "beta.com", "shared.com"]
        let imported = ["shared.com", "gamma.com", "delta.com"]
        let rejected = ["bad;one.com", "bad|two.com"]

        let diff = RulesImporter.calculateDiff(
            current: current,
            imported: imported,
            rejected: rejected,
            mode: .merge
        )

        // In Merge mode:
        // added: items in imported not in current -> gamma.com, delta.com
        // removed: 0 (all current rules remain)
        // unchanged: shared.com
        // rejected: 2
        XCTAssertEqual(diff.added, ["gamma.com", "delta.com"])
        XCTAssertEqual(diff.removed, [])
        XCTAssertEqual(diff.unchanged, ["shared.com"])
        XCTAssertEqual(diff.rejected, rejected)

        XCTAssertEqual(diff.addedCount, 2)
        XCTAssertEqual(diff.removedCount, 0)
        XCTAssertEqual(diff.unchangedCount, 1)
        XCTAssertEqual(diff.rejectedCount, 2)

        let resolved = RulesImporter.resolveRules(current: current, imported: imported, mode: .merge)
        XCTAssertEqual(resolved, ["alpha.com", "beta.com", "shared.com", "gamma.com", "delta.com"])
    }

    func testDiffCalculationReplaceMode() {
        let current = ["alpha.com", "beta.com", "shared.com"]
        let imported = ["shared.com", "gamma.com", "delta.com"]
        let rejected = ["bad;one.com"]

        let diff = RulesImporter.calculateDiff(
            current: current,
            imported: imported,
            rejected: rejected,
            mode: .replace
        )

        // In Replace mode:
        // added: items in imported not in current -> gamma.com, delta.com
        // removed: items in current not in imported -> alpha.com, beta.com
        // unchanged: shared.com
        // rejected: 1
        XCTAssertEqual(diff.added, ["gamma.com", "delta.com"])
        XCTAssertEqual(diff.removed, ["alpha.com", "beta.com"])
        XCTAssertEqual(diff.unchanged, ["shared.com"])
        XCTAssertEqual(diff.rejected, rejected)

        XCTAssertEqual(diff.addedCount, 2)
        XCTAssertEqual(diff.removedCount, 2)
        XCTAssertEqual(diff.unchangedCount, 1)
        XCTAssertEqual(diff.rejectedCount, 1)

        let resolved = RulesImporter.resolveRules(current: current, imported: imported, mode: .replace)
        XCTAssertEqual(resolved, ["shared.com", "gamma.com", "delta.com"])
    }

    // MARK: - 7b. JSON lists

    func testJSONArrayOfStringsImportsEntries() throws {
        let input = """
        [
          "Example.COM",
          "example.com",
          "  api.service.io  ",
          "1.1.1.1",
          "not a domain",
          ""
        ]
        """
        let result = try RulesImporter.parse(text: input)
        XCTAssertEqual(result.valid, ["example.com", "api.service.io", "1.1.1.1"])
        XCTAssertEqual(result.rejected, ["not a domain"])
        XCTAssertFalse(result.rejected.contains { $0.contains("{") || $0.contains("\"") })

        let diff = RulesImporter.calculateDiff(
            current: ["1.1.1.1"],
            imported: result.valid,
            rejected: result.rejected,
            mode: .merge
        )
        XCTAssertEqual(diff.added, ["example.com", "api.service.io"])
        XCTAssertEqual(diff.unchanged, ["1.1.1.1"])
        XCTAssertEqual(diff.rejectedCount, 1)
    }

    func testJSONArrayOfObjectsImportsHostnameDomainAndIP() throws {
        let input = """
        [
          {"hostname": "New.Example", "include_subdomains": true, "ips": ["203.0.113.5", "203.0.113.6"]},
          {"Hostname": "kept.example", "domain": "extra.org", "ip": "10.1.0.0/16", "ips": ["10.1.0.1"]},
          {"domain": "2001:DB8::1"},
          {"hostname": "107.100.in-addr.arpa", "ips": ["100.107.0.1"]},
          {"ip": "192.168.0.0/33"}
        ]
        """
        // Default: extract only hostname/domain, ignore ip/ips[], and drop .arpa
        let defaultResult = try RulesImporter.parse(text: input)
        XCTAssertEqual(defaultResult.valid, [
            "new.example",
            "kept.example",
            "extra.org",
            "2001:db8::1"
        ])
        XCTAssertEqual(defaultResult.rejected, ["107.100.in-addr.arpa — обратная зона DNS"])
        XCTAssertFalse(defaultResult.valid.contains("10.1.0.0/16"))
        XCTAssertFalse(defaultResult.valid.contains("203.0.113.5"))
        XCTAssertFalse(defaultResult.rejected.contains { $0.contains("hostname") || $0.contains("{") })

        // Explicit opt-in: includeObjectIPs = true extracts ip and ips[] as well (still dropping .arpa)
        let withIPs = try RulesImporter.parse(text: input, includeObjectIPs: true)
        XCTAssertEqual(withIPs.valid, [
            "new.example",
            "203.0.113.5",
            "203.0.113.6",
            "kept.example",
            "extra.org",
            "10.1.0.0/16",
            "10.1.0.1",
            "2001:db8::1",
            "100.107.0.1"
        ])
        XCTAssertEqual(withIPs.rejected, [
            "107.100.in-addr.arpa — обратная зона DNS",
            "192.168.0.0/33"
        ])

        let diff = RulesImporter.calculateDiff(
            current: ["kept.example"],
            imported: defaultResult.valid,
            rejected: defaultResult.rejected,
            mode: .merge
        )
        XCTAssertEqual(diff.added, ["new.example", "extra.org", "2001:db8::1"])
    }

    func testLargeListWarningThresholdIs500() {
        XCTAssertEqual(RulesImporter.largeListWarningThreshold, 500)
    }

    func testJSONMixedArrayKeepsKnownEntries() throws {
        let input = """
        ["ok.com", 1, {"nope": true}, {"hostname": "also.ok"}]
        """
        let result = try RulesImporter.parse(text: input)
        XCTAssertEqual(result.valid, ["ok.com", "also.ok"])
        XCTAssertEqual(result.rejected, [
            "неподдерживаемый элемент JSON",
            "неподдерживаемый элемент JSON"
        ])
    }

    func testEmptyJSONArrayIsRecognized() throws {
        let result = try RulesImporter.parse(text: "[]")
        XCTAssertEqual(result.valid, [])
        XCTAssertEqual(result.rejected, [])
    }

    func testUnrecognizedJSONDoesNotRejectSyntaxLines() {
        let samples = [
            "{\"rules\":[\"example.com\"]}",
            "[1, 2, 3]",
            "[{\"foo\": \"bar\"}]",
            "{",
            "[\"example.com\","
        ]
        for sample in samples {
            XCTAssertThrowsError(try RulesImporter.parse(text: sample), "expected format error for \(sample)") { error in
                guard let importError = error as? RulesImportError else {
                    return XCTFail("Expected RulesImportError")
                }
                XCTAssertEqual(importError, .unrecognizedFormat)
                XCTAssertEqual(
                    importError.localizedDescription,
                    "Формат не распознан. Нужен текстовый список или JSON-массив строк и объектов с полями hostname, domain или ip."
                )
            }
        }
    }

    func testJSONByteLimitStillFailsBeforeParsing() {
        var oversized = "["
        oversized.append(String(repeating: " ", count: 1_048_576))
        XCTAssertThrowsError(try RulesImporter.parse(text: oversized)) { error in
            XCTAssertEqual(error as? RulesImportError, .fileTooLarge)
        }
    }

    func testJSONEntryLimitIgnoresPhysicalLineCount() throws {
        let padding = String(repeating: "\n", count: 60_000)
        let text = "[\(padding)\"example.com\", \"other.org\"]"
        let result = try RulesImporter.parse(text: text)
        XCTAssertEqual(result.valid, ["example.com", "other.org"])

        let tooMany = "[" + (1...50_001).map { "\"a\($0).co\"" }.joined(separator: ",") + "]"
        XCTAssertThrowsError(try RulesImporter.parse(text: tooMany)) { error in
            XCTAssertEqual(error as? RulesImportError, .tooManyLines)
        }
    }

    func testBOMPrefixedJSONAndText() throws {
        let json = try RulesImporter.parse(text: "\u{feff}[\"Example.COM\"]")
        XCTAssertEqual(json.valid, ["example.com"])

        let lines = try RulesImporter.parse(text: "\u{feff}example.com\n")
        XCTAssertEqual(lines.valid, ["example.com"])
        XCTAssertEqual(lines.rejected, [])
    }

    // MARK: - 7c. Reverse DNS zones

    func testReverseDNSZonesAreRejectedWithReason() throws {
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("107.100.in-addr.arpa"))
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("1.0.0.0.ip6.arpa"))
        XCTAssertFalse(RulesImporter.isValidDomainOrIP("IN-ADDR.ARPA"))
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("example.arpa"))
        XCTAssertTrue(RulesImporter.isValidDomainOrIP("in-addr.arpa.example.com"))

        let text = """
        example.com
        107.100.in-addr.arpa
        1.0.0.0.ip6.arpa
        example.arpa
        """
        let parsed = try RulesImporter.parse(text: text)
        XCTAssertEqual(parsed.valid, ["example.com", "example.arpa"])
        XCTAssertEqual(parsed.rejected, [
            "107.100.in-addr.arpa — обратная зона DNS",
            "1.0.0.0.ip6.arpa — обратная зона DNS"
        ])

        let json = """
        [
          {"hostname": "107.100.IN-ADDR.ARPA"},
          {"hostname": "kept.example"},
          "0.8.e.f.ip6.arpa"
        ]
        """
        let fromJSON = try RulesImporter.parse(text: json)
        XCTAssertEqual(fromJSON.valid, ["kept.example"])
        XCTAssertEqual(fromJSON.rejected, [
            "107.100.in-addr.arpa — обратная зона DNS",
            "0.8.e.f.ip6.arpa — обратная зона DNS"
        ])
        XCTAssertFalse(fromJSON.rejected.contains { $0.contains("hostname") || $0.contains("{") })
    }

    // MARK: - 8. DHCP Navigation Mapping

    func testDHCPNavigationMapping() {
        XCTAssertEqual(Page.lan.mobileTab, .internet)
        XCTAssertEqual(Page.lan.mobileTitle, "DHCP")

        XCTAssertTrue(PageGroup.internet.pages.contains(.lan))
        XCTAssertEqual(PageGroup.internet.pages, [.interfaces, .mode, .vpns, .rules, .dns, .lan])
        XCTAssertEqual(Page.packages.mobileTab, .router)

        XCTAssertFalse(PageGroup.home.pages.contains(.lan))
        XCTAssertEqual(PageGroup.home.pages, [.devices, .wifi])
    }

    // MARK: - 9. DNS Port 53 Redirect parsing

    func testDNSPort53RedirectParsing() {
        let textEnabled = """
        ru=77.88.8.8 77.88.8.1
        global=1.1.1.1 1.0.0.1
        mode=vpn
        redirect53=1
        """
        let dns1 = DNSSettings.parse(textEnabled)
        XCTAssertEqual(dns1.ru, ["77.88.8.8", "77.88.8.1"])
        XCTAssertEqual(dns1.global, ["1.1.1.1", "1.0.0.1"])
        XCTAssertEqual(dns1.mode, "vpn")
        XCTAssertTrue(dns1.redirect53)

        let textDisabled = """
        ru=77.88.8.8
        global=1.1.1.1
        redirect53=0
        """
        let dns2 = DNSSettings.parse(textDisabled)
        XCTAssertFalse(dns2.redirect53)

        let textDefault = """
        ru=77.88.8.8
        global=1.1.1.1
        """
        let dns3 = DNSSettings.parse(textDefault)
        XCTAssertFalse(dns3.redirect53)
    }

    func testDNSScreenBadgeMatchesThePathActuallyInUse() {
        var split = DNSSettings()
        split.ru = ["77.88.8.8"]
        split.global = ["1.1.1.1"]
        split.mode = "vpn"
        XCTAssertEqual(
            split.currentPathBadge(vpnUp: true),
            "сейчас: раздельно"
        )
        XCTAssertEqual(split.currentPathBadge(vpnUp: false), "сейчас: всё через провайдера")
        XCTAssertEqual(split.currentPathBadge(vpnUp: nil), "сейчас: неизвестно")

        split.mode = "direct"
        XCTAssertEqual(split.currentPathBadge(vpnUp: true), "сейчас: всё через провайдера")

        split.mode = "vpn"
        split.global = []
        XCTAssertEqual(split.currentPathBadge(vpnUp: true), "сейчас: всё через провайдера")

        split.global = ["1.1.1.1"]
        split.mode = "full"
        XCTAssertEqual(split.currentPathBadge(vpnUp: true), "сейчас: всё через VPN")

        XCTAssertNotNil(DNSSettings.applyUnavailableReason(provider: [], vpn: ["1.1.1.1"]))
        XCTAssertNotNil(DNSSettings.applyUnavailableReason(provider: ["77.88.8.8"], vpn: []))
        XCTAssertNil(DNSSettings.applyUnavailableReason(provider: ["77.88.8.8"], vpn: ["1.1.1.1"]))

        let src = try! String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/RouterPilotKit/Views/DNSView.swift"), encoding: .utf8)
        XCTAssertFalse(src.localizedCaseInsensitiveContains("российск"))

        XCTAssertTrue(DNSSettings.shouldReplaceEditor(
            localProvider: ["1.1.1.1"], localVPN: ["8.8.8.8"], localRedirect: false,
            adoptedProvider: ["1.1.1.1"], adoptedVPN: ["8.8.8.8"], adoptedRedirect: false,
            hasAdopted: true
        ))
        XCTAssertFalse(DNSSettings.shouldReplaceEditor(
            localProvider: ["1.1.1.1", "9.9.9.9"], localVPN: ["8.8.8.8"], localRedirect: false,
            adoptedProvider: ["1.1.1.1"], adoptedVPN: ["8.8.8.8"], adoptedRedirect: false,
            hasAdopted: true
        ))
        XCTAssertTrue(DNSSettings.shouldReplaceEditor(
            localProvider: [], localVPN: [], localRedirect: false,
            adoptedProvider: [], adoptedVPN: [], adoptedRedirect: false,
            hasAdopted: false
        ))
    }

    @MainActor
    func testLoadDNSReplacesTheCachedListInTheSameSession() async {
        let suite = "dns-reload-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = RouterService(defaults: defaults)
        service.host = "dns-\(UUID().uuidString).invalid"
        var cached = DNSSettings()
        cached.ru = ["1.1.1.1"]
        cached.global = ["8.8.8.8"]
        service.dns = cached
        service.commandRunner = { _, command, _ in
            if command.split(separator: " ").last == "dns" {
                return SSHResult(code: 0, out: "ru=9.9.9.9 1.1.1.1\nglobal=8.8.8.8\nmode=vpn\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        await service.loadDNS()
        XCTAssertEqual(service.dns?.ru, ["9.9.9.9", "1.1.1.1"])
    }

    @MainActor
    func testSafeApplyRollbackReloadsDNSWithoutReconnect() async {
        let suite = "dns-rollback-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Failed to create isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = RouterService(defaults: defaults)
        service.host = "dns-rollback-\(UUID().uuidString).invalid"
        service.connection = .connected
        var cached = DNSSettings()
        cached.ru = ["1.1.1.1"]
        cached.global = ["8.8.8.8"]
        service.dns = cached
        service.pendingConfirm = PendingChange(titles: ["DNS"], deadline: Date().addingTimeInterval(60))
        service.commandRunner = { _, command, _ in
            if command.split(separator: " ").last == "dns" {
                return SSHResult(code: 0, out: "ru=9.9.9.9\nglobal=8.8.8.8\nmode=direct\n", err: "")
            }
            if command.contains("safe-confirm") {
                return SSHResult(code: 1, out: "", err: "nothing pending")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        await service.confirmPending()
        XCTAssertNil(service.pendingConfirm)
        XCTAssertEqual(service.dns?.ru, ["9.9.9.9"], "Rollback must publish the router's DNS list without a new session")
        XCTAssertEqual(service.dns?.mode, "direct")
    }

    @MainActor
    func testSaveDNSStopsProgressWithErrorWhenSetDNSFailsAndRouterDidNotApply() async {
        let suite = "dns-fail-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return XCTFail("Failed to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = RouterService(defaults: defaults)
        service.host = "dns-fail-\(UUID().uuidString).invalid"
        service.connection = .connected
        service.dns = DNSSettings(ru: ["77.88.8.8"], global: ["1.1.1.1"], mode: "vpn", active: [], redirect53: false)
        service.commandRunner = { _, command, _ in
            if command.contains("set-dns") {
                return SSHResult(code: 255, out: "", err: "Connection timed out", transportKind: .timeout)
            }
            if command.split(separator: " ").last == "dns" {
                return SSHResult(code: 0, out: "ru=77.88.8.8\nglobal=1.1.1.1\nmode=vpn\nredirect53=0\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        await service.saveDNS(ru: ["77.88.8.8"], global: ["1.1.1.1"], redirect53: true)
        XCTAssertFalse(service.isBusy)
        XCTAssertEqual(service.dns?.redirect53, false)
        if case .error = service.commandStage {
            // expected
        } else {
            XCTFail("Expected .error commandStage, got \(service.commandStage)")
        }
        XCTAssertNotNil(service.lastError)
    }

    @MainActor
    func testSaveDNSRecoversWhenSetDNSDropsSSHAfterRouterApplied() async {
        let suite = "dns-recover-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return XCTFail("Failed to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = RouterService(defaults: defaults)
        service.host = "dns-recover-\(UUID().uuidString).invalid"
        service.connection = .connected
        service.dns = DNSSettings(ru: ["77.88.8.8"], global: ["1.1.1.1"], mode: "vpn", active: [], redirect53: false)
        service.commandRunner = { _, command, _ in
            if command.contains("set-dns") {
                return SSHResult(code: 255, out: "", err: "Connection reset by peer", transportKind: .closed)
            }
            if command.split(separator: " ").last == "dns" {
                return SSHResult(code: 0, out: "ru=77.88.8.8\nglobal=1.1.1.1\nmode=vpn\nredirect53=1\n", err: "")
            }
            if command.split(separator: " ").last == "status" {
                return SSHResult(code: 0, out: "state=auto\nmode=auto\nwan_up=1\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        await service.saveDNS(ru: ["77.88.8.8"], global: ["1.1.1.1"], redirect53: true)
        XCTAssertFalse(service.isBusy)
        XCTAssertEqual(service.dns?.redirect53, true)
        if case .success = service.commandStage {
            // expected
        } else {
            XCTFail("Expected .success commandStage after confirmed re-read, got \(service.commandStage)")
        }
        XCTAssertNil(service.lastError)
    }

    // MARK: - Routing rule entry normalization (#56)

    func testRoutingRuleEntryAcceptsDomainAndIPv4() {
        XCTAssertEqual(RoutingRuleEntry.normalize("Example.COM"), "example.com")
        XCTAssertEqual(RoutingRuleEntry.normalize("www.bank.ru"), "bank.ru")
        XCTAssertEqual(RoutingRuleEntry.normalize("203.0.113.10"), "203.0.113.10")
        XCTAssertEqual(RoutingRuleEntry.normalize("192.0.2.0/24"), "192.0.2.0/24")
        XCTAssertEqual(RoutingRuleEntry.normalize("10.0.0.0/8"), "10.0.0.0/8")
    }

    func testRoutingRuleEntryRejectsURLAndInvalidCIDR() {
        XCTAssertNil(RoutingRuleEntry.normalize("https://example.com/list.json"))
        XCTAssertNotNil(RoutingRuleEntry.validationError(for: "https://example.com/x"))
        XCTAssertNil(RoutingRuleEntry.normalize("192.0.2.0/33"))
        XCTAssertNotNil(RoutingRuleEntry.validationError(for: "192.0.2.0/33"))
        XCTAssertNil(RoutingRuleEntry.normalize("1.2.3/24"))
    }

    func testRoutingRuleEntryRejectsExtraNonAttributeTokens() {
        XCTAssertEqual(RoutingRuleEntry.normalize("example.com @ads"), "example.com")
        XCTAssertEqual(RoutingRuleEntry.normalize("203.0.113.10 @cn @ads"), "203.0.113.10")
        XCTAssertNil(RoutingRuleEntry.normalize("1.2.3.4 5.6.7.8"))
        XCTAssertNil(RoutingRuleEntry.normalize("example.com опечатка"))
        XCTAssertNil(RoutingRuleEntry.normalize("example.com @"))
        XCTAssertNotNil(RoutingRuleEntry.validationError(for: "1.2.3.4 5.6.7.8"))
        XCTAssertNotNil(RoutingRuleEntry.validationError(for: "example.com опечатка"))
    }

    // MARK: - 10. Unified terminology: the product name is VPN

    func testUnifiedTerminologyInNewViews() {
        XCTAssertEqual(TargetList.direct.title, "Список: Через провайдера")
        XCTAssertEqual(TargetList.vpn.title, "Список: Через VPN")
        XCTAssertFalse(TargetList.direct.title.contains("VPN"))
        XCTAssertTrue(TargetList.vpn.title.contains("VPN"))
        XCTAssertFalse(TargetList.direct.title.contains("туннел"))
        XCTAssertFalse(TargetList.vpn.title.contains("туннел"))

        XCTAssertEqual(ImportMode.merge.title, "Дополнить список (Merge)")
        XCTAssertEqual(ImportMode.replace.title, "Заменить целиком (Replace)")
        XCTAssertFalse(ImportMode.merge.title.contains("туннел"))
        XCTAssertFalse(ImportMode.replace.title.contains("туннел"))
    }

    func testImportedRuleSourceRemovePreservesSharedEntries() {
        let srcA = ImportedRuleSource(
            id: "vpn_a",
            target: "vpn",
            kind: "file",
            name: "youtube.json",
            entries: ["youtube.com", "googlevideo.com", "shared.example"]
        )
        let srcB = ImportedRuleSource(
            id: "vpn_b",
            target: "vpn",
            kind: "url",
            name: "extra.json",
            entries: ["shared.example", "extra.org"]
        )
        let combined = ["manual.net", "youtube.com", "googlevideo.com", "shared.example", "extra.org"]

        let res = ImportedRuleSource.removeSource("vpn_a", from: [srcA, srcB], list: combined, target: "vpn")
        XCTAssertEqual(res.sources.map(\.id), ["vpn_b"])
        XCTAssertEqual(res.list, ["manual.net", "shared.example", "extra.org"])
    }

    func testImportedRuleSourceMergeReimportPreservesPriorRules() {
        let initial = ImportedRuleSource(
            id: "dir_1",
            target: "direct",
            kind: "file",
            name: "domains.json",
            importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            entries: ["a.example", "b.example"]
        )
        let diff = RulesImporter.calculateDiff(
            current: ["preexisting.example", "a.example", "b.example"],
            imported: ["preexisting.example", "a.example", "c.example"],
            rejected: [],
            mode: .merge
        )
        // A source owns only diff.added (preexisting.example stays unowned).
        let addedSource = ImportedRuleSource(
            id: "dir_2",
            target: "direct",
            kind: "file",
            name: "domains.json",
            importedAt: Date(timeIntervalSince1970: 1_700_000_100),
            entries: diff.added
        )
        XCTAssertEqual(addedSource.entries, ["c.example"])

        let merged = ImportedRuleSource.applyImport(addedSource, into: [initial], replaceTarget: false)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].id, "dir_1")
        XCTAssertEqual(merged[0].entries, ["a.example", "b.example", "c.example"])
    }

    // MARK: - Canonical DNS tunnel mode and non-transient error surfacing (#68)

    func testDNSSettingsCurrentPathBadgeTreatsTunnelSameAsVPN() {
        var tunnelDNS = DNSSettings()
        tunnelDNS.ru = ["192.0.2.53"]
        tunnelDNS.global = ["198.51.100.53"]
        tunnelDNS.mode = "tunnel"
        XCTAssertEqual(tunnelDNS.currentPathBadge(vpnUp: true), "сейчас: раздельно")
        XCTAssertEqual(tunnelDNS.currentPathBadge(vpnUp: false), "сейчас: всё через провайдера")
    }

    @MainActor
    func testSaveDNSFailsLoudlyOnNonTransientHelperErrorEvenIfReadMatches() async {
        let suite = "dns-nontransient-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return XCTFail("Failed to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = RouterService(defaults: defaults)
        service.host = "dns-nontransient-\(UUID().uuidString).invalid"
        service.connection = .connected
        var initial = DNSSettings()
        initial.ru = ["192.0.2.53"]
        initial.global = ["198.51.100.53"]
        initial.mode = "tunnel"
        initial.redirect53 = false
        service.dns = initial

        service.commandRunner = { _, command, _ in
            if command.contains("set-dns") {
                return SSHResult(code: 1, out: "", err: "dns-mode.sh failed", transportKind: .none)
            }
            if command.split(separator: " ").last == "dns" {
                return SSHResult(code: 0, out: "ru=192.0.2.53\nglobal=198.51.100.53\nmode=tunnel\nredirect53=1\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        await service.saveDNS(ru: ["192.0.2.53"], global: ["198.51.100.53"], redirect53: true)
        XCTAssertFalse(service.isBusy)
        if case .error = service.commandStage {
            // expected
        } else {
            XCTFail("Expected .error commandStage for non-transient failure, got \(service.commandStage)")
        }
        XCTAssertNotNil(service.lastError)
    }

    @MainActor
    func testSetModeFailsLoudlyWhenHelperExitsNonZero() async {
        let suite = "mode-fail-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return XCTFail("Failed to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = RouterService(defaults: defaults)
        service.host = "mode-fail-\(UUID().uuidString).invalid"
        service.connection = .connected

        service.commandRunner = { _, command, _ in
            if command.contains("set-mode") {
                return SSHResult(code: 1, out: "", err: "tunnel-routes.sh failed", transportKind: .none)
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        await service.setMode(.auto)
        XCTAssertFalse(service.isBusy)
        if case .error = service.commandStage {
            // expected
        } else {
            XCTFail("Expected .error commandStage when set-mode fails, got \(service.commandStage)")
        }
        XCTAssertNotNil(service.lastError)
    }

    // MARK: - Safe Apply rule list counters & Rules screen mode badge (#64)

    @MainActor
    func testSafeApplyRulesSummaryCountsMergedListFilesAndManualEntries() {
        let zones = [
            RoutingZoneFile(name: "russia", target: "direct", count: 8664, active: true),
            RoutingZoneFile(name: "telegram", target: "vpn", count: 320, active: true),
            RoutingZoneFile(name: "youtube", target: "vpn", count: 150, active: true),
        ]
        let names = [
            RoutingNameFile(name: "telegram", target: "vpn", count: 24, active: true),
            RoutingNameFile(name: "youtube", target: "vpn", count: 18, active: true),
        ]

        XCTAssertEqual(
            RouterService.safeApplyRulesSummary(
                directManualCount: 0,
                vpnManualCount: 0,
                builtinCount: 8,
                zoneFiles: zones,
                nameFiles: names
            ),
            "Правила: напрямую 1, через VPN 2, исключения 8"
        )

        XCTAssertEqual(
            RouterService.safeApplyRulesSummary(
                directManualCount: 3,
                vpnManualCount: 4,
                builtinCount: nil,
                zoneFiles: zones,
                nameFiles: names
            ),
            "Домены: напрямую 4, через VPN 6"
        )
    }

    func testRulesModeDisplayDistinguishesLoadedAutoMissingStatusAndCorruptForce() {
        // 1) Status missing -> notLoaded
        XCTAssertEqual(RouterStatus.rulesModeDisplay(for: nil), .notLoaded)

        // 2) Loaded status with full=false and empty force -> auto (while routingPolicy stays nil for charts)
        var autoStatus = RouterStatus()
        autoStatus.fullVPN = false
        autoStatus.forcedMode = ""
        XCTAssertNil(autoStatus.routingPolicy)
        XCTAssertEqual(RouterStatus.rulesModeDisplay(for: autoStatus), .mode(.auto))

        // 3) Loaded status with full=true -> full
        var fullStatus = RouterStatus()
        fullStatus.fullVPN = true
        fullStatus.forcedMode = ""
        XCTAssertEqual(RouterStatus.rulesModeDisplay(for: fullStatus), .mode(.full))

        // 4) Loaded status with corrupt force -> unknown
        var badStatus = RouterStatus()
        badStatus.fullVPN = false
        badStatus.forcedMode = "bad;name"
        XCTAssertEqual(RouterStatus.rulesModeDisplay(for: badStatus), .unknown)

        // 5) Loaded status with direct / wan / pinned vpn -> matching PathMode
        var directStatus = RouterStatus()
        directStatus.forcedMode = "direct"
        XCTAssertEqual(RouterStatus.rulesModeDisplay(for: directStatus), .mode(.direct))

        var vpnStatus = RouterStatus()
        vpnStatus.forcedMode = "awg0"
        XCTAssertEqual(RouterStatus.rulesModeDisplay(for: vpnStatus), PathMode(rawValue: "awg0").map { .mode($0) })
    }
}
