import XCTest
@testable import RouterPilotKit
@testable import RouterPilotSSH

final class XraySecurityTests: XCTestCase {
    override func tearDown() {
        Keychain.resetTestingOverrides()
        super.tearDown()
    }

    func testSanitizeRedactsURIsUUIDsRealityAndSubscriptionURL() {
        let subURL = "https://sub.example.invalid/token/abc123def456"
        let text = """
        Failed fetching \(subURL) with x-hwid: 0123456789abcdef0123456789abcdef
        URI: vless://00000000-0000-4000-8000-000000000001@node.example.invalid:443?pbk=abc#DE
        URI2: hysteria2://pass123@hy.example.invalid:443#US
        "publicKey":"realityPubKeyVal", "shortId":"12ab", "privateKey":"privKeyVal"
        uuid=00000000-0000-4000-8000-000000000001
        """
        let clean = ErrorSanitizer.sanitize(text, knownSecrets: [subURL])
        XCTAssertFalse(clean.contains("sub.example.invalid"))
        XCTAssertFalse(clean.contains("0123456789abcdef"))
        XCTAssertFalse(clean.contains("00000000-0000-4000-8000-000000000001"))
        XCTAssertFalse(clean.contains("node.example.invalid"))
        XCTAssertFalse(clean.contains("hy.example.invalid"))
        XCTAssertFalse(clean.contains("realityPubKeyVal"))
        XCTAssertFalse(clean.contains("12ab"))
        XCTAssertFalse(clean.contains("privKeyVal"))
        XCTAssertTrue(clean.contains("(hidden)"))
    }

    func testKeychainXraySubscriptionSaveReadAndPurge() {
        var store: [String: Data] = [:]
        Keychain.secItemAddOverride = { attrs in
            let dict = attrs as NSDictionary
            let svc = dict[kSecAttrService as String] as? String ?? ""
            let acc = dict[kSecAttrAccount as String] as? String ?? ""
            let data = dict[kSecValueData as String] as? Data ?? Data()
            store["\(svc)|\(acc)"] = data
            return errSecSuccess
        }
        Keychain.secItemCopyMatchingOverride = { query, result in
            let dict = query as NSDictionary
            let svc = dict[kSecAttrService as String] as? String ?? ""
            let acc = dict[kSecAttrAccount as String] as? String ?? ""
            guard let data = store["\(svc)|\(acc)"] else { return errSecItemNotFound }
            result?.pointee = data as CFData
            return errSecSuccess
        }
        Keychain.secItemDeleteOverride = { query in
            let dict = query as NSDictionary
            let svc = dict[kSecAttrService as String] as? String ?? ""
            let acc = dict[kSecAttrAccount as String] as? String ?? ""
            store.removeValue(forKey: "\(svc)|\(acc)")
            return errSecSuccess
        }

        let host = "192.0.2.1"
        let subURL = "https://sub.example.invalid/my-sub"
        XCTAssertTrue(Keychain.saveXraySubscriptionURL(subURL, host: host, interface: "xray"))
        XCTAssertEqual(Keychain.xraySubscriptionURL(host: host, interface: "xray"), subURL)
        XCTAssertEqual(Keychain.xraySubscriptionAccounts(for: host), ["xray"])

        Keychain.deleteAllXraySubscriptions(for: host)
        XCTAssertNil(Keychain.xraySubscriptionURL(host: host, interface: "xray"))
        XCTAssertTrue(Keychain.xraySubscriptionAccounts(for: host).isEmpty)
    }
}
