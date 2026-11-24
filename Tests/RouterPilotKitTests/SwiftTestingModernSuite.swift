import Testing
import Foundation
@testable import RouterPilotKit

@Suite("Modern Swift Testing Suite")
struct SwiftTestingModernSuite {
    @Test("IconURLPolicy accepts matching device HTTP URLs and rejects non-matching or loopback")
    func iconURLPolicyValidation() {
        let ip = "192.168.1.100"
        let validURL = "http://192.168.1.100:80/icon.png"
        let canonical = IconURLPolicy.canonical(validURL, deviceIP: ip)
        #expect(canonical == validURL)

        // Loopback must be rejected
        #expect(IconURLPolicy.canonical("http://127.0.0.1/icon.png", deviceIP: "127.0.0.1") == nil)

        // Mismatched IP must be rejected
        #expect(IconURLPolicy.canonical("http://192.168.1.101/icon.png", deviceIP: ip) == nil)

        // HTTPS or file schemes must be rejected
        #expect(IconURLPolicy.canonical("https://192.168.1.100/icon.png", deviceIP: ip) == nil)
        #expect(IconURLPolicy.canonical("file:///icon.png", deviceIP: ip) == nil)
    }

    @Test("ExitCountry.Info generates proper unicode flag emojis and localized names")
    func exitCountryFlagAndName() {
        let us = ExitCountry.Info(code: "US")
        #expect(us.flag == "🇺🇸")
        #expect(us.name == "США")

        let nl = ExitCountry.Info(code: "NL")
        #expect(nl.flag == "🇳🇱")
        #expect(nl.name == "Нидерланды")

        let gb = ExitCountry.Info(code: "GB")
        #expect(gb.flag == "🇬🇧")
        #expect(gb.name == "Великобритания")
    }

    @Test("WidgetSnapshot roundtrips through JSON serialization with todayTraffic")
    func widgetSnapshotSerialization() throws {
        let original = WidgetSnapshot(
            updatedAt: Date(timeIntervalSince1970: 1700000000),
            hostname: "openwrt-main",
            vpnHeadline: "туннель активен",
            model: "OpenWrt AX3000",
            firmware: "24.10",
            country: "Германия",
            onlineText: "7",
            busyWiFi: "iPad · приём 15 Мбит/с / отдача 1 Мбит/с",
            fromCache: false,
            todayTraffic: "5.2 ГБ"
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)

        #expect(decoded == original)
        #expect(decoded.hostname == "openwrt-main")
        #expect(decoded.todayTraffic == "5.2 ГБ")
        #expect(decoded.onlineText == "7")
    }

    @Test("TelemetryCoordinator counter delta and rollover computation")
    func telemetryCoordinatorCounterDelta() {
        // Simple forward progression
        #expect(TelemetryCoordinator.counterDelta(2000, 1000) == 1000)
        #expect(TelemetryCoordinator.counterDelta(500, 500) == 0)

        // 32-bit wrap detection
        let wrap = 4_294_967_296
        #expect(TelemetryCoordinator.counterDelta(200, wrap - 800) == 1000)

        // Huge backward jump without wrap window should be rejected
        #expect(TelemetryCoordinator.counterDelta(10, 2_000_000_000) == nil)
    }
}
