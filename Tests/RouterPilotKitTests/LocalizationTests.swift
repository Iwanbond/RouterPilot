import XCTest
@testable import RouterPilotKit

final class LocalizationTests: XCTestCase {
    private static func repoRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return url
    }

    func testBundleModuleResolvesRussianByDefaultAndEnglishOnOverride() {
        XCTAssertEqual(L("Статус"), "Статус")
        XCTAssertEqual(L("Подключение к \("192.168.1.1")…"), "Подключение к 192.168.1.1…")
        XCTAssertEqual(L("\(1) устройств"), "1 устройство")
        XCTAssertEqual(L("\(2) устройств"), "2 устройства")
        XCTAssertEqual(L("\(5) устройств"), "5 устройств")
        XCTAssertEqual(L("\(1) сетей"), "1 сеть")
        XCTAssertEqual(L("\(2) сетей"), "2 сети")
        XCTAssertEqual(L("\(5) сетей"), "5 сетей")
        XCTAssertEqual(L("эфир занят другими на \(42)%"), "эфир занят другими на 42%")

        RouterPilotLocalization.withLocale(Locale(identifier: "en")) {
            XCTAssertEqual(L("Статус"), "Status")
            XCTAssertEqual(L("Подключение к \("192.168.1.1")…"), "Connecting to 192.168.1.1…")
            XCTAssertEqual(L("\(1) устройств"), "1 device")
            XCTAssertEqual(L("\(2) устройств"), "2 devices")
            XCTAssertEqual(L("\(5) устройств"), "5 devices")
            XCTAssertEqual(L("\(1) сетей"), "1 network")
            XCTAssertEqual(L("\(2) сетей"), "2 networks")
            XCTAssertEqual(L("\(5) сетей"), "5 networks")
            XCTAssertEqual(L("К сети Wi‑Fi роутера подключено \(1) устройств."), "1 device is connected to your Wi‑Fi router.")
            XCTAssertEqual(L("К сети Wi‑Fi роутера подключено \(5) устройств."), "5 devices are connected to your Wi‑Fi router.")
            XCTAssertEqual(L("Блокировка рекламы: включена, списков \(1)"), "Ad blocking: enabled (1 list)")
            XCTAssertEqual(L("Блокировка рекламы: включена, списков \(3)"), "Ad blocking: enabled (3 lists)")
            XCTAssertEqual(L("эфир занят другими на \(42)%"), "channel airtime occupied by others: 42%")
            XCTAssertEqual(L("Ключ неверный"), "Key does not match")
            XCTAssertEqual(L("Показать SSH‑ключ"), "Show SSH key")
            XCTAssertEqual(L("Сохранить новый ключ?"), "Save the new key?")
            XCTAssertEqual(L("SSH ключ обновлён"), "SSH key updated")
            XCTAssertEqual(L("Ключ на устройстве"), "Key on this device")
            XCTAssertEqual(L("Оставить"), "Keep")
            XCTAssertEqual(L("Удалить Wi‑Fi роутер \("192.168.1.1")?"), "Remove Wi‑Fi router 192.168.1.1?")

            // Device presence notifications (#40)
            XCTAssertEqual(L("Без имени"), "Unnamed")
            XCTAssertEqual(L("Подключилось устройство: \("iPhone") (\("192.168.1.42"))"), "Device connected: iPhone (192.168.1.42)")
            XCTAssertEqual(L("Подключилось устройство: \("iPhone")"), "Device connected: iPhone")
            XCTAssertEqual(L("Отключилось устройство: \("iPhone") (\("192.168.1.42"))"), "Device disconnected: iPhone (192.168.1.42)")
            XCTAssertEqual(L("Отключилось устройство: \("iPhone")"), "Device disconnected: iPhone")
            XCTAssertEqual(L("Сообщать о подключении и отключении устройств"), "Notify when devices join or leave")
            XCTAssertEqual(
                L("Уведомление придёт, когда устройство подключится или пропадёт из сети на несколько проверок подряд."),
                "You'll receive a notification when a device joins or leaves the network for several consecutive checks."
            )
            XCTAssertEqual(L("Уведомления выключены для \(1) устр."), "Notifications disabled for 1 device")
            XCTAssertEqual(L("Уведомления выключены для \(3) устр."), "Notifications disabled for 3 devices")
            XCTAssertEqual(L("Включить для всех"), "Enable for all")
            XCTAssertEqual(L("Сообщать о подключении и отключении"), "Notify on join and leave")
            XCTAssertEqual(
                L("Если выключить, уведомления для этого устройства не будут приходить."),
                "When off, notifications for this device will not be sent."
            )
        }
    }

    @MainActor
    func testCoreModelsFormatsAndErrorTitlesLocalize() {
        XCTAssertEqual(MobileTab.internet.title, "Интернет")
        XCTAssertEqual(Page.rules.title, "Сайты и правила")
        XCTAssertEqual(ErrorCategory.interfaces.localizedTitle, "Интерфейсы")
        XCTAssertEqual(ErrorCategory.interfaces.rawValue, "Интерфейсы")
        XCTAssertEqual(Format.age(45), "45 с")
        XCTAssertEqual(Format.bytes(UInt64(512)), "512 Б")
        XCTAssertEqual(Format.bytes(2048), "2 КБ")
        XCTAssertEqual(ExitCountry.Info(code: "US").name, "США")

        RouterPilotLocalization.withLocale(Locale(identifier: "en")) {
            XCTAssertEqual(MobileTab.overview.title, "Wi‑Fi Router")
            XCTAssertEqual(MobileTab.internet.title, "Internet")
            XCTAssertEqual(MobileTab.network.title, "Network")
            XCTAssertEqual(MobileTab.router.title, "Settings")

            XCTAssertEqual(Page.status.title, "Status")
            XCTAssertEqual(Page.vpns.title, "VPNs")
            XCTAssertEqual(Page.rules.title, "Sites & Rules")
            XCTAssertEqual(Page.dns.title, "DNS & Ad Blocking")

            XCTAssertEqual(ErrorCategory.interfaces.rawValue, "Интерфейсы")
            XCTAssertEqual(ErrorCategory.interfaces.localizedTitle, "Interfaces")
            XCTAssertEqual(ErrorCategory.mode.localizedTitle, "Routing Mode")

            XCTAssertEqual(InternetState.ok.title, "available")
            XCTAssertEqual(InternetState.down.title, "no internet")
            XCTAssertEqual(ConnectionState.connected.title, "Connected")
            XCTAssertEqual(ConnectionState.failed("timeout").title, "Unreachable")

            XCTAssertEqual(PathMode.auto.title, "Automatic")
            XCTAssertEqual(PathMode.full.title, "All via VPN")
            XCTAssertEqual(PathMode.direct.title, "No VPN")

            XCTAssertEqual(Format.age(45), "45 s")
            XCTAssertEqual(Format.age(120), "2 min")
            XCTAssertEqual(Format.megabytes(2048), "2 MB")
            XCTAssertEqual(Format.bytes(UInt64(512)), "512 B")
            XCTAssertEqual(Format.bytes(512), "512 B")
            XCTAssertEqual(Format.rate(0), "0 B/s")
            XCTAssertEqual(Format.mbit(12.5), "12.5 Mbps")

            XCTAssertEqual(ExitCountry.Info(code: "US").name, "USA")
            XCTAssertEqual(ExitCountry.Info(code: "NL").name, "Netherlands")
            XCTAssertEqual(BackupCryptoError.emptyPassword.errorDescription, "Password cannot be empty")
            XCTAssertEqual(RulesImportError.invalidProtocol.errorDescription, "Only HTTPS protocol is allowed")

            // AGENTS.md DNS labels in English
            XCTAssertEqual(L("DNS-серверы"), "DNS Servers")
            XCTAssertEqual(L("Провайдерские / Локальные DNS"), "ISP / Local DNS")
            XCTAssertEqual(L("Резолверы через VPN"), "VPN Resolvers")
            XCTAssertEqual(L("Перехват DNS-запросов (Port 53 redirect)"), "Intercept DNS Requests (Port 53 Redirect)")

            // App Intents LocalizedStringResource via Bundle.module
            let res = LR("Сколько устройств подключено")
            XCTAssertEqual(String(localized: res), "Connected Devices Count")

            // Unconfigured split routes hint and VPN row actions (#62)
            XCTAssertEqual(
                L("Списки маршрутов не настроены — весь трафик идёт через \("pptp"). Добавьте списки, чтобы часть сайтов шла напрямую через провайдера."),
                "No route lists are configured — all traffic goes through pptp. Add lists to route selected sites directly through your ISP."
            )
            XCTAssertEqual(L("Настроить маршруты"), "Configure Routes")
            XCTAssertEqual(L("Изменить VPN"), "Edit VPN")
            XCTAssertEqual(L("VPN поднят"), "VPN is up")
        }
    }

    func testInfoPlistsContainRuAndEnLocalizations() throws {
        let root = Self.repoRoot()
        for rel in ["iOS/RouterPilot/Info.plist", "iOS/RouterPilotWidget/Info.plist"] {
            let url = root.appendingPathComponent(rel)
            let data = try Data(contentsOf: url)
            let plist = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                "Failed to parse \(rel)"
            )
            let locs = try XCTUnwrap(plist["CFBundleLocalizations"] as? [String], "Missing CFBundleLocalizations in \(rel)")
            XCTAssertTrue(locs.contains("ru"), "\(rel) must include ru")
            XCTAssertTrue(locs.contains("en"), "\(rel) must include en")
        }
    }

    func testStringCatalogsValidAndCompleteForEnglish() throws {
        let root = Self.repoRoot()
        let cyrillic = try NSRegularExpression(pattern: "[А-Яа-яЁё]")

        for rel in [
            "Sources/RouterPilotKit/Resources/Localizable.xcstrings",
            "iOS/RouterPilot/Localizable.xcstrings",
            "iOS/RouterPilot/InfoPlist.xcstrings",
            "iOS/RouterPilot/AppShortcuts.xcstrings",
            "iOS/RouterPilotWidget/Localizable.xcstrings",
        ] {
            let url = root.appendingPathComponent(rel)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing \(rel)")
            let data = try Data(contentsOf: url)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["sourceLanguage"] as? String, "ru", "\(rel) sourceLanguage must be ru")
            let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])
            XCTAssertFalse(strings.isEmpty, "\(rel) must not be empty")

            for (key, entry) in strings {
                let locs = try XCTUnwrap(entry["localizations"] as? [String: Any], "Missing localizations for \(key) in \(rel)")
                let en = try XCTUnwrap(locs["en"] as? [String: Any], "Missing en localization for \(key) in \(rel)")
                var values: [String] = []
                if let unit = en["stringUnit"] as? [String: Any], let v = unit["value"] as? String {
                    values.append(v)
                } else if let vars = en["variations"] as? [String: Any],
                          let plural = vars["plural"] as? [String: [String: Any]] {
                    for (_, form) in plural {
                        if let unit = form["stringUnit"] as? [String: Any], let v = unit["value"] as? String {
                            values.append(v)
                        }
                    }
                }
                XCTAssertFalse(values.isEmpty, "Empty en value for \(key) in \(rel)")
                for v in values {
                    XCTAssertFalse(v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Blank en translation for \(key)")
                    let range = NSRange(v.startIndex..<v.endIndex, in: v)
                    XCTAssertNil(cyrillic.firstMatch(in: v, range: range), "Untranslated Cyrillic in en for \(key): \(v)")
                }
            }
        }
    }
}
