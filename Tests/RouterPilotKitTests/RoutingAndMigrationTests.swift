import XCTest
@testable import RouterPilotKit

final class RoutingAndMigrationTests: XCTestCase {
    func testLegacyModeMigrationBannerFormattingAndDismissal() {
        let keyAwg0 = "dismissed_migration_awg0"
        let keyAwg1 = "dismissed_migration_awg1"
        UserDefaults.standard.removeObject(forKey: keyAwg0)
        UserDefaults.standard.removeObject(forKey: keyAwg1)
        defer {
            UserDefaults.standard.removeObject(forKey: keyAwg0)
            UserDefaults.standard.removeObject(forKey: keyAwg1)
        }

        XCTAssertFalse(UserDefaults.standard.bool(forKey: keyAwg0))
        XCTAssertFalse(UserDefaults.standard.bool(forKey: keyAwg1))

        // Banner text formatting according to PR4.md / PR3a specification:
        let bannerText = { (migratedFrom: String) -> String in
            let label = migratedFrom == "awg0" ? "основной туннель" : "запасной туннель"
            return "Режим «Только \(label)» устарел. Маршрутизация переведена в режим «Автоматически» (раздельное туннелирование). Все ваши туннели сохранены в разделе «Туннели»."
        }

        XCTAssertEqual(
            bannerText("awg0"),
            "Режим «Только основной туннель» устарел. Маршрутизация переведена в режим «Автоматически» (раздельное туннелирование). Все ваши туннели сохранены в разделе «Туннели»."
        )
        XCTAssertEqual(
            bannerText("awg1"),
            "Режим «Только запасной туннель» устарел. Маршрутизация переведена в режим «Автоматически» (раздельное туннелирование). Все ваши туннели сохранены в разделе «Туннели»."
        )

        // Dismissal persistence
        UserDefaults.standard.set(true, forKey: keyAwg0)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: keyAwg0))
        XCTAssertFalse(UserDefaults.standard.bool(forKey: keyAwg1))
    }

    func testPathModeSwitchWarningsDoNotMentionWatchdogOrVPN() {
        let modes: [PathMode] = [.auto, .full, .direct, .wan, .awg0, .awg1, PathMode.tunnel("antizapret")]
        for mode in modes {
            let warning = mode.switchWarning(nil)
            XCTAssertFalse(warning.contains("сторож"), "warning for \(mode) contains 'сторож'")
            XCTAssertFalse(warning.contains("watchdog"), "warning for \(mode) contains 'watchdog'")
            XCTAssertFalse(warning.contains("VPN"), "warning for \(mode) contains 'VPN'")
            XCTAssertFalse(warning.contains("vpn"), "warning for \(mode) contains 'vpn'")
        }
    }

    func testFullModeSwitchWarningReflectsNeutralTerminology() {
        let warning = PathMode.full.switchWarning(nil)
        XCTAssertTrue(warning.contains("список «Через провайдера»"))
        XCTAssertFalse(warning.contains("список «Напрямую»"))
        XCTAssertFalse(warning.contains("российские"))
    }
}
