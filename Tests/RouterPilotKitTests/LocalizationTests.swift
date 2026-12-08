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

    func testAllSourceLocalizationKeysExistInCatalog() throws {
        let root = Self.repoRoot()
        let xcURL = root.appendingPathComponent("Sources/RouterPilotKit/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: xcURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let catalog = try XCTUnwrap(json["strings"] as? [String: Any])
        let catalogKeys = Set(catalog.keys)

        let kitRoot = root.appendingPathComponent("Sources/RouterPilotKit")
        let fm = FileManager.default
        let enumerator = fm.enumerator(at: kitRoot, includingPropertiesForKeys: nil)!
        var swiftFiles: [URL] = []
        for case let fileURL as URL in enumerator {
            if fileURL.pathExtension == "swift" {
                let name = fileURL.lastPathComponent
                if name != "RouterHelperScript.swift" && name != "Localization.swift" {
                    swiftFiles.append(fileURL)
                }
            }
        }

        let callRegex = try NSRegularExpression(pattern: #"\bL(?:R)?\(\s*""#)
        var missing: [String] = []

        for fileURL in swiftFiles {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            let nsText = text as NSString
            let matches = callRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            for m in matches {
                var j = m.range.upperBound
                var out = ""
                var hasInterp = false
                var closed = false
                while j < nsText.length {
                    let ch = nsText.character(at: j)
                    if ch == 0x5C /* \ */ && j + 1 < nsText.length {
                        let nxt = nsText.character(at: j + 1)
                        if nxt == 0x28 /* ( */ {
                            hasInterp = true
                            var k = j + 2
                            var depth = 1
                            while k < nsText.length && depth > 0 {
                                let c2 = nsText.character(at: k)
                                if c2 == 0x28 { depth += 1 }
                                else if c2 == 0x29 { depth -= 1 }
                                k += 1
                            }
                            out.append("__ARG__")
                            j = k
                            continue
                        } else if nxt == 0x6E /* n */ {
                            out.append("\n")
                            j += 2
                            continue
                        } else if nxt == 0x22 /* " */ {
                            out.append("\"")
                            j += 2
                            continue
                        } else if let scalar = UnicodeScalar(nxt) {
                            out.append(Character(scalar))
                            j += 2
                            continue
                        }
                    } else if ch == 0x22 /* " */ {
                        closed = true
                        break
                    } else if let scalar = UnicodeScalar(ch) {
                        out.append(Character(scalar))
                        j += 1
                    } else {
                        j += 1
                    }
                }
                guard closed else { continue }
                if !hasInterp {
                    if !catalogKeys.contains(out) {
                        missing.append("\(fileURL.lastPathComponent): \(out)")
                    }
                } else {
                    let escaped = out.replacingOccurrences(of: "%", with: "%%")
                    let parts = escaped.components(separatedBy: "__ARG__").map { NSRegularExpression.escapedPattern(for: $0) }
                    let pattern = "^" + parts.joined(separator: #"(?:%@|%lld|%d|%ld|%\.\d+f|%[0-9]+\$@|%[0-9]+\$lld)"#) + "$"
                    let rx = try NSRegularExpression(pattern: pattern)
                    let found = catalogKeys.contains { key in
                        let r = NSRange(key.startIndex..<key.endIndex, in: key)
                        return rx.firstMatch(in: key, range: r) != nil
                    }
                    if !found {
                        missing.append("\(fileURL.lastPathComponent): \(out)")
                    }
                }
            }
        }
        XCTAssertTrue(missing.isEmpty, "Missing Localizable.xcstrings keys: \(missing)")
    }
}
