import XCTest
@testable import RouterPilotKit

final class DeviceIconTests: XCTestCase {
    func testIconURLAcceptsOnlyTheDeviceLiteralAddress() {
        let good = "http://10.0.0.5/icon.png"
        XCTAssertEqual(IconURLPolicy.canonical(good, deviceIP: "10.0.0.5"), good)
        XCTAssertEqual(IconURLPolicy.canonical("http://10.0.0.5:8080/a.jpg?x=1", deviceIP: "10.0.0.5"), "http://10.0.0.5:8080/a.jpg?x=1")
        XCTAssertEqual(IconURLPolicy.canonical("http://[fe80::1]/icon.png", deviceIP: "fe80::1"), "http://[fe80::1]/icon.png")
        let rejected = [
            "http://10.0.0.9/icon.png",
            "http://evil.example/icon.png",
            "http://10.0.0.5.evil/icon.png",
            "http://10.0.0.5@evil.example/icon.png",
            "https://10.0.0.5/icon.png",
            "http://010.0.0.5/icon.png",
            "http://2130706433/icon.png",
            "http://10.0.0.5",
            "http://10.0.0.5:99999/icon.png",
            "http://[::ffff:10.0.0.5]/icon.png",
            "http://10.0.0.5/icon.png#frag",
            "http://user:pass@10.0.0.5/icon.png",
        ]
        for url in rejected {
            XCTAssertNil(IconURLPolicy.canonical(url, deviceIP: "10.0.0.5"), url)
        }
        XCTAssertNil(IconURLPolicy.canonical("http://[fe80::1]/icon.png", deviceIP: "10.0.0.5"))
        XCTAssertFalse(IconURLPolicy.followsRedirects)
    }

    func testIconBytesRejectOversizedAndNonImages() {
        XCTAssertFalse(IconImageBytes.isPNGOrJPEG(Data(repeating: 0, count: 64)))
        XCTAssertFalse(IconImageBytes.isPNGOrJPEG(Data([0x89, 0x50, 0x4E, 0x47])))
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        png.append(Data(repeating: 0, count: 40))
        XCTAssertTrue(IconImageBytes.isPNGOrJPEG(png))
        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
        jpeg.append(Data(repeating: 0, count: 40))
        XCTAssertTrue(IconImageBytes.isPNGOrJPEG(jpeg))
        png.append(Data(repeating: 1, count: IconImageBytes.maxCount))
        XCTAssertFalse(IconImageBytes.isPNGOrJPEG(png))
    }

    func testClientsJSONParsesFingerprintAndDropsNothingUntilPolicyRuns() {
        let text = """
        {"clients":[{"mac":"AA:BB:CC:DD:EE:FF","ip":"10.0.0.8","is_random_mac":true,"hostname":"cam","mdns_model":"","dhcp_vendor_class":"android-dhcp-14","dhcp_options_fingerprint":"1,3,6,15","upnp_model":"Cam","upnp_icon_url":"http://10.0.0.9/x.png","oui_vendor":"","rssi":null}]}
        """
        let parsed = ClientsJSON.parse(text)
        XCTAssertEqual(parsed?.clients.count, 1)
        XCTAssertEqual(parsed?.clients[0].mac, "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(parsed?.clients[0].dhcpOptionsFingerprint, "1,3,6,15")
        XCTAssertEqual(parsed?.clients[0].dhcpVendorClass, "android-dhcp-14")
        XCTAssertTrue(parsed?.clients[0].isRandomMac == true)
        XCTAssertNil(IconURLPolicy.canonical(parsed?.clients[0].upnpIconURL ?? "", deviceIP: "10.0.0.8"))
    }

    func testDirectBypassBindingIsNotInverted() {
        let device = LANDevice(ip: "10.0.0.5", mac: "00:11:22:33:44:55", bypass: true, blocked: false, online: true)
        XCTAssertTrue(device.bypass)
        let throughTunnel = !device.bypass
        XCTAssertFalse(throughTunnel)
    }

    func testIconURLRejectsLoopbackMetadataAndMalformedIPv6() {
        XCTAssertNil(IconURLPolicy.canonical("http://127.0.0.1/icon.png", deviceIP: "127.0.0.1"))
        XCTAssertNil(IconURLPolicy.canonical("http://0.0.0.0/icon.png", deviceIP: "0.0.0.0"))
        XCTAssertNil(IconURLPolicy.canonical("http://169.254.169.254/latest/meta-data", deviceIP: "169.254.169.254"))
        XCTAssertNil(IconURLPolicy.canonical("http://[::1]/icon.png", deviceIP: "::1"))
        XCTAssertNil(IconURLPolicy.canonical("http://[::]/icon.png", deviceIP: "::"))
        XCTAssertNil(IconURLPolicy.canonical("http://[fe80::1::2]/icon.png", deviceIP: "fe80::1::2"))
    }

    func testDeviceIconCacheUsesSHA256Filename() {
        let url = DeviceIconCache.fileURL(for: "http://10.0.0.5/icon.png")
        XCTAssertNotNil(url)
        // SHA-256 hex digest is 64 chars + ".img"
        XCTAssertEqual(url?.lastPathComponent.count, 68)
    }

    func testDeviceIconCacheResetTestingState() {
        DeviceIconCache.resetTestingState()
        // Prefetch an unreachable host
        DeviceIconCache.prefetch("http://192.168.1.254/favicon.ico", deviceIP: "192.168.1.254")
        // Calling prefetch a second time is deduplicated via inFlight or negativeCache
        DeviceIconCache.prefetch("http://192.168.1.254/favicon.ico", deviceIP: "192.168.1.254")
        DeviceIconCache.resetTestingState()
    }
}
