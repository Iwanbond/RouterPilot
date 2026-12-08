import Foundation
import CryptoKit
import XCTest
@testable import RouterPilotKit
@testable import RouterPilotSSH

final class ModelRegressionTests: XCTestCase {
    private let base = "PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\nPublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\nAddress = 10.0.0.2/32\nJc = 4\n"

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
        let cfg = AWGConfig.parse(base + "Endpoint=host:443\nI1 = <b 0x1234> <rd 4>\n# комментарий\n")
        XCTAssertTrue(cfg.isComplete)
        XCTAssertTrue(cfg.raw.contains("I1 = <b 0x1234> <rd 4>"))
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

    func testDeviceLimitsSummaryReflectsActiveRules() {
        let empty = DeviceLimits(mac: "aa")
        XCTAssertTrue(DeviceLimitsEditor.summary(empty).contains("Ограничений нет"))
        var full = DeviceLimits(mac: "aa", downKbit: 50_000, upKbit: 10_000, dailyMinutes: 90, cutoff: "22:00", schedule: [.init(days: [1], start: 0, end: 60)])
        let summary = DeviceLimitsEditor.summary(full)
        XCTAssertTrue(summary.contains("22:00"))
        XCTAssertTrue(summary.contains("50"))
        XCTAssertTrue(summary.contains("1"))
        full.offReason = .quota
        XCTAssertFalse(DeviceLimitsEditor.summary(full).isEmpty)
    }

    func testClockDifferenceNoteIsNeutralAndOnlyShownWhenClocksDiffer() throws {
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        let tzPlus3 = try XCTUnwrap(TimeZone(secondsFromGMT: 3 * 3600))
        let tzUTC = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        XCTAssertNil(DeviceLimitsEditor.clockDifferenceNote(phone: tzPlus3, router: tzPlus3, now: fixed))

        let note = DeviceLimitsEditor.clockDifferenceNote(phone: tzPlus3, router: tzUTC, now: fixed)
        let unwrapped = try XCTUnwrap(note)
        XCTAssertTrue(unwrapped.contains("+3 ч"))
        XCTAssertFalse(unwrapped.contains("Europe"))
        XCTAssertFalse(unwrapped.contains("Moscow"))
        XCTAssertFalse(unwrapped.contains("GMT"))
    }

    func testClientUsageResponseParsesDevicePayload() {
        let json = """
        {"day":"20251201","mac":"aa:bb:cc:dd:ee:ff","rx_total":100,"tx_total":50,"wired":false,"partial":false,"history":[{"day":"20251130","rx_total":10,"tx_total":5}]}
        """
        let parsed = ClientUsageResponse.parse(json)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.mac, "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(parsed?.rx_total, 100)
        XCTAssertEqual(parsed?.history.count, 1)

        let daily = parsed.map { DeviceUsageSeries.dailyItems(from: $0) } ?? []
        XCTAssertEqual(daily.count, 2)
        XCTAssertEqual(daily.first?.rxBytes, 10)
        XCTAssertEqual(daily.last?.rxBytes, 100)
        XCTAssertEqual(daily.last?.txBytes, 50)

        let monthly = parsed.map { DeviceUsageSeries.monthlyItems(from: $0) } ?? []
        XCTAssertEqual(monthly.count, 2)
        XCTAssertEqual(monthly.map(\.totalBytes), [15, 150])

        let bothCols = DeviceUsageSeries.columns(from: daily, direction: .both)
        XCTAssertEqual(bothCols.count, 4)
        let dlCols = DeviceUsageSeries.columns(from: daily, direction: .download)
        XCTAssertEqual(dlCols.map(\.bytes), [10, 100])
        XCTAssertTrue(dlCols.allSatisfy(\.isDownload))
        let ulCols = DeviceUsageSeries.columns(from: daily, direction: .upload)
        XCTAssertEqual(ulCols.map(\.bytes), [5, 50])
        XCTAssertTrue(ulCols.allSatisfy { !$0.isDownload })
        XCTAssertEqual(parsed?.monthly.count, 0)
    }

    func testClientUsageResponseAndMonthlyItemsUsePersistentMonthlyLedgerBeyond31Days() throws {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let json = """
        {
          "day": "20261201",
          "mac": "aa:bb:cc:dd:ee:ff",
          "updated_at": 1796159000,
          "rx_total": 4000,
          "tx_total": 1000,
          "wired": true,
          "partial": false,
          "history": [{"day": "20261201", "rx_total": 4000, "tx_total": 1000}],
          "monthly": [
            {"month": "202607", "ip": "198.51.100.10", "rx_total": 70000, "tx_total": 7000},
            {"month": "202612", "ip": "198.51.100.10", "rx_total": 4000, "tx_total": 1000}
          ]
        }
        """
        let parsed = try XCTUnwrap(ClientUsageResponse.parse(json))
        XCTAssertEqual(parsed.updated_at, 1_796_159_000)
        XCTAssertEqual(parsed.monthly.count, 2)
        XCTAssertEqual(parsed.monthly.first?.ip, "198.51.100.10")

        let today = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let items = DeviceUsageSeries.monthlyItems(from: parsed, limit: 12, today: today, calendar: utcCal)
        XCTAssertEqual(items.count, 12)
        let july = try XCTUnwrap(items.first { utcCal.dateComponents([.year, .month], from: $0.date).month == 7 })
        let dec = try XCTUnwrap(items.last)
        XCTAssertEqual(july.rxBytes, 70000)
        XCTAssertEqual(july.txBytes, 7000)
        // Current month comes from persistent monthly ledger without double-counting history day
        XCTAssertEqual(dec.rxBytes, 4000)
        XCTAssertEqual(dec.txBytes, 1000)
    }

    func testClientUsageAndStatsSampleParseScopeAndAccuracyMetadata() throws {
        let usageJSON = """
        {
          "day": "20261201",
          "mac": "aa:bb:cc:dd:ee:01",
          "updated_at": 1796159100,
          "rx_total": 120000,
          "tx_total": 15000,
          "wired": false,
          "partial": true,
          "source": "conntrack",
          "scope": "internet",
          "accuracy_reason": "wan_mismatch",
          "history": [{"day": "20261201", "rx_total": 120000, "tx_total": 15000}],
          "monthly": []
        }
        """
        let usage = try XCTUnwrap(ClientUsageResponse.parse(usageJSON))
        XCTAssertEqual(usage.source, "conntrack")
        XCTAssertEqual(usage.scope, "internet")
        XCTAssertEqual(usage.accuracy_reason, "wan_mismatch")
        XCTAssertEqual(usage.scopeLabel, "Только интернет")
        XCTAssertEqual(usage.accuracyNote, "Сумма по клиентам заметно ниже трафика WAN (менее 65%).")

        RouterPilotLocalization.withLocale(Locale(identifier: "en")) {
            XCTAssertEqual(usage.scopeLabel, "Internet only")
            XCTAssertEqual(usage.accuracyNote, "Client traffic sum is significantly below WAN traffic (under 65%).")
            XCTAssertEqual(ClientTrafficAccuracy.scopeLabel(scope: "all", source: "wifi"), "All traffic")
        }

        let statsText = """
        ts=1796159200
        uptime_s=1010.00
        dev_counter=aa:bb:cc:dd:ee:01|5000|1000|CT
        dev_meta=aa:bb:cc:dd:ee:01|internet|1|conntrack_acct_disabled
        dev_counter=aa:bb:cc:dd:ee:02|9000|2000|W
        dev_meta=aa:bb:cc:dd:ee:02|all|0|none
        """
        let sample = try XCTUnwrap(StatsSample.parse(statsText))
        XCTAssertEqual(sample.devCounterSources["aa:bb:cc:dd:ee:01"], "CT")
        XCTAssertEqual(sample.devCounterScopes["aa:bb:cc:dd:ee:01"], "internet")
        XCTAssertEqual(sample.devCounterPartial["aa:bb:cc:dd:ee:01"], true)
        XCTAssertEqual(sample.devCounterReasons["aa:bb:cc:dd:ee:01"], "conntrack_acct_disabled")
        XCTAssertEqual(sample.devCounterScopes["aa:bb:cc:dd:ee:02"], "all")
        XCTAssertEqual(sample.devCounterPartial["aa:bb:cc:dd:ee:02"], false)
        XCTAssertNil(sample.devCounterReasons["aa:bb:cc:dd:ee:02"])

        let ratesJSON = """
        {"timestamp":1796159200,"rates":[{"mac":"aa:bb:cc:dd:ee:01","ip":"198.51.100.30","rx_bytes":5000,"tx_bytes":1000,"rx_rate":2500.0,"tx_rate":500.0,"source":"conntrack","scope":"internet","partial":true,"accuracy_reason":"wan_mismatch"}]}
        """
        let rates = try XCTUnwrap(ClientRatesResponse.parse(ratesJSON))
        let first = try XCTUnwrap(rates.rates.first)
        XCTAssertEqual(first.source, "conntrack")
        XCTAssertEqual(first.scope, "internet")
        XCTAssertEqual(first.partial, true)
        XCTAssertEqual(first.accuracy_reason, "wan_mismatch")

        XCTAssertEqual(
            ClientTrafficAccuracy.speedFooter(scope: "all", source: "W"),
            "Скорость — по счётчикам Wi‑Fi (весь трафик, обновление ~3 с)."
        )
        XCTAssertEqual(
            ClientTrafficAccuracy.speedFooter(scope: "all", source: "E:lan2"),
            "Скорость — по счётчику LAN‑порта (весь трафик, обновление ~3 с)."
        )
        XCTAssertEqual(
            ClientTrafficAccuracy.speedFooter(scope: "all", source: "N"),
            "Скорость — по счётчикам сетевого интерфейса (весь трафик, обновление ~3 с)."
        )
        XCTAssertEqual(
            ClientTrafficAccuracy.speedFooter(scope: "internet", source: "CT"),
            "Скорость — по conntrack (только интернет, обновление ~3 с)."
        )
        XCTAssertEqual(
            ClientTrafficAccuracy.speedFooter(scope: nil, source: nil),
            "Скорость — по данным роутера (обновление ~3 с)."
        )
        RouterPilotLocalization.withLocale(Locale(identifier: "en")) {
            XCTAssertEqual(
                ClientTrafficAccuracy.speedFooter(scope: "all", source: "wifi"),
                "Live speed from Wi‑Fi counters (All traffic, ~3 s refresh)."
            )
            XCTAssertEqual(
                ClientTrafficAccuracy.speedFooter(scope: "internet", source: "conntrack"),
                "Live speed from conntrack (Internet only, ~3 s refresh)."
            )
            XCTAssertEqual(
                ClientTrafficAccuracy.speedFooter(scope: "all", source: "port"),
                "Live speed from LAN port counters (All traffic, ~3 s refresh)."
            )
            XCTAssertEqual(
                ClientTrafficAccuracy.speedFooter(scope: "all", source: "netdev"),
                "Live speed from network interface counters (All traffic, ~3 s refresh)."
            )
        }
    }

    func testEmptyWatchdogPathIsUnknown() {
        let status = RouterStatus.parse("state=\ndefault_dev=\n")
        XCTAssertEqual(status.activePath, "")
        XCTAssertEqual(status.pathTitle, "путь неизвестен")
        XCTAssertEqual(status.glanceHeadline, "путь неизвестен")
        if case .unknown = status.reading.shown {} else { XCTFail("empty watchdog became \(status.reading.shown)") }
        let device = LANDevice(ip: "192.0.2.8", mac: "aa:bb:cc:dd:ee:01", bypass: false, blocked: false, online: true)
        XCTAssertEqual(DevicePath.sentence(device: device, status: status, modeApply: .none), "путь неизвестен")
    }

    func testDevicePathRules() {
        var device = LANDevice(ip: "192.0.2.8", mac: "aa:bb:cc:dd:ee:01", bypass: false, blocked: true, online: true)
        let full = RouterStatus.parse("state=awg0\nfull=1\nawg0_present=1\nawg0_hs_age=10\nawg0_probe=1\nprobe_age=5\nprobe_vpn=awg0\nprobe_vpn_ok=1\n")
        XCTAssertEqual(DevicePath.sentence(device: device, status: full, modeApply: .none), "интернета нет")
        device = LANDevice(ip: device.ip, mac: device.mac, bypass: true, blocked: false, online: true)
        XCTAssertEqual(DevicePath.sentence(device: device, status: full, modeApply: .none), "напрямую, исключение устройства")
        device = LANDevice(ip: device.ip, mac: device.mac, bypass: false, blocked: false, online: true)
        XCTAssertEqual(
            DevicePath.sentence(device: device, status: full, modeApply: .none),
            "почти всё через VPN; список «Напрямую» не действует, напрямую почта и исключения устройств"
        )
        let direct = RouterStatus.parse("state=wan\n")
        XCTAssertEqual(DevicePath.sentence(device: device, status: direct, modeApply: .none), "напрямую, так настроен Wi‑Fi роутер")
        XCTAssertEqual(DevicePath.sentence(device: device, status: full, modeApply: .applying), "применяю режим")
        XCTAssertEqual(DevicePath.sentence(device: device, status: full, modeApply: .recordedVPNIdle), "режим записан, VPN не активен")
        let dead = RouterStatus.parse("state=awg0\nawg0_present=1\nawg0_hs_age=400\nawg0_probe=0\n")
        XCTAssertEqual(DevicePath.sentence(device: device, status: dead, modeApply: .none), "VPN не отвечает")
        let pending = RouterStatus.parse("state=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_age=400\n")
        XCTAssertEqual(DevicePath.sentence(device: device, status: pending, modeApply: .none), "VPN выбран, зонд ещё не обновлён")
        let staleAnswer = RouterStatus.parse("state=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_age=400\nprobe_mtime=10\nprobe_vpn=awg0\nprobe_vpn_ok=1\n")
        XCTAssertFalse(staleAnswer.vpns[0].alive)
        XCTAssertFalse(staleAnswer.vpnAlive("awg0"))
        XCTAssertTrue(staleAnswer.vpnProbePending("awg0"))
        let split = RouterStatus.parse("state=awg0\nawg0_present=1\nawg0_hs_age=10\nawg0_probe=1\nprobe_age=5\nprobe_vpn=awg0\nprobe_vpn_ok=1\n")
        XCTAssertEqual(
            DevicePath.sentence(device: device, status: split, modeApply: .none),
            "через VPN, кроме прямого доступа, почты и списка «Напрямую»"
        )
        let mismatch = RouterStatus.parse("state=awg0\ndefault_dev=wan\nfull=1\n")
        XCTAssertEqual(mismatch.reading.mismatchNote, "маршрут и VPN не совпали")
        XCTAssertEqual(mismatch.cardPathLine(modeApply: .none).contains("маршрут и VPN не совпали"), true)
        let autoSplit = RouterStatus.parse("state=awg0\ndefault_dev=wan\n")
        XCTAssertNil(autoSplit.reading.mismatchNote)

        let freshHandshakeOldFailedProbe = RouterStatus.parse("state=awg0\nawg0_present=1\nawg0_hs_age=5\nprobe_age=18\nprobe_vpn=awg0\nprobe_vpn_ok=0\n")
        XCTAssertFalse(freshHandshakeOldFailedProbe.vpnAlive("awg0"))
        XCTAssertTrue(freshHandshakeOldFailedProbe.vpnProbePending("awg0"))
        XCTAssertEqual(freshHandshakeOldFailedProbe.glanceHeadline, "зонд ещё не обновлён")

        let wanNoZapret = RouterStatus.parse("state=wan\nzapret=0\n")
        XCTAssertEqual(wanNoZapret.pathTitle, "Напрямую (zapret выключен)")
        let wanWithZapret = RouterStatus.parse("state=wan\nzapret=1\n")
        XCTAssertEqual(wanWithZapret.pathTitle, "Напрямую + zapret")
    }

    func testUsageWindowKeepsDirectUploadThatLifetimeClampDrops() {
        var report = UsageReport()
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let second = Date(timeIntervalSince1970: 1_700_086_400)
        report.daily["wan"] = [
            UsagePeriod(date: first, rx: 100, tx: 80),
            UsagePeriod(date: second, rx: 10, tx: 5)
        ]
        report.daily["awg0"] = [
            UsagePeriod(date: first, rx: 40, tx: 20),
            UsagePeriod(date: second, rx: 10, tx: 90)
        ]
        report.totals["wan"] = (rx: 110, tx: 85)
        report.totals["awg0"] = (rx: 50, tx: 110)
        let days = report.window(provider: "wan", byMonth: false)
        XCTAssertEqual(days.directTx, 60)
        XCTAssertEqual(days.directRx, 60)
        XCTAssertEqual(days.vpnTx, 110)
        XCTAssertEqual(days.wanTx, 85)
        report.monthly["wan"] = [UsagePeriod(date: first, rx: 1_000, tx: 400)]
        report.monthly["awg0"] = [UsagePeriod(date: first, rx: 700, tx: 100)]
        let months = report.window(provider: "wan", byMonth: true)
        XCTAssertEqual(months.directTx, 300)
        XCTAssertEqual(months.vpnRx, 700)
        XCTAssertNotEqual(days.wanRx, months.wanRx)
    }

    func testWidgetSnapshotKeepsTheStatusTime() {
        let then = Date(timeIntervalSince1970: 1_700_000_000)
        let status = RouterStatus.parse("hostname=home\nstate=awg0\n")
        let snap = WidgetSnapshot.make(
            status: status,
            updatedAt: then,
            model: "Router AX6000",
            firmware: "OpenWrt 24.10",
            country: "страна неизвестна",
            onlineText: "—",
            busyWiFi: nil,
            fromCache: true
        )
        XCTAssertEqual(snap.updatedAt, then)
        XCTAssertNotEqual(snap.updatedAt, Date())
        XCTAssertEqual(snap.vpnHeadline, status.glanceHeadline)
        XCTAssertNil(snap.busyWiFi)
        XCTAssertEqual(snap.onlineText, "—")
    }

    func testDeviceArtAndIdentityForNonAppleAndSmartHomeServices() {
        var androidPhone = DeviceIdentity()
        androidPhone.manufacturer = "Samsung"
        androidPhone.kind = .phone
        XCTAssertNil(DeviceArt.image(for: androidPhone))

        var unknownPhone = DeviceIdentity()
        unknownPhone.kind = .phone
        XCTAssertNil(DeviceArt.image(for: unknownPhone))

        var applePhone = DeviceIdentity()
        applePhone.manufacturer = "Apple"
        applePhone.kind = .phone
        XCTAssertNotNil(DeviceArt.image(for: applePhone))

        let dev = LANDevice(ip: "192.0.2.15", mac: "02:00:00:00:00:01", bypass: false, blocked: false, online: true)
        let miioLight = DeviceIdentity.resolve(dev, info: DeviceInfo(mac: dev.mac, model: "yeelink-light-color4", services: ["miio"]))
        XCTAssertEqual(miioLight.kind, .light)
        XCTAssertEqual(miioLight.manufacturer, "Xiaomi")

        let esphome = DeviceIdentity.resolve(dev, info: DeviceInfo(mac: dev.mac, model: "esp32", services: ["esphomelib"]))
        XCTAssertEqual(esphome.kind, .smartHome)
        XCTAssertEqual(esphome.manufacturer, "ESPHome")

        let matter = DeviceIdentity.resolve(dev, info: DeviceInfo(mac: dev.mac, services: ["matter"]))
        XCTAssertEqual(matter.kind, .smartHome)

        let staticIPhone = LANDevice(ip: "192.168.1.199", mac: "c8:1f:e8:55:55:d5", hostname: "", staticName: "iPhone", bypass: true, blocked: false, online: true)
        let resolvedStaticIPhone = DeviceIdentity.resolve(staticIPhone, info: DeviceInfo(mac: staticIPhone.mac, model: "Mac16,10"))
        XCTAssertEqual(resolvedStaticIPhone.kind, .phone)
        XCTAssertEqual(resolvedStaticIPhone.manufacturer, "Apple")
        XCTAssertEqual(resolvedStaticIPhone.model, "iPhone")
        XCTAssertNotNil(DeviceArt.image(for: resolvedStaticIPhone))

        let parsedInfo = DeviceInfo.parse("ae:a5:4b:84:54:94|iPhone17,1|||||||\nip:192.168.1.219||Samsung TV|||Samsung|QN90|MediaRenderer|\nvendor_hook=1\n")
        XCTAssertEqual(parsedInfo.devices["ae:a5:4b:84:54:94"]?.model, "iPhone17,1")
        XCTAssertEqual(parsedInfo.devices["ip:192.168.1.219"]?.upnpVendor, "Samsung")
        XCTAssertNotNil(DeviceArt.image(named: "iPhone17,1"))
    }

    func testSavedKeyRequiresDetachBeforeDeleteWhenAssigned() {
        let free = SavedKey(file: "free.conf", endpoint: "1.2.3.4:51820", address: "10.0.0.2/32", activeOn: [], modified: nil)
        XCTAssertFalse(free.requiresDetachBeforeDelete)
        XCTAssertFalse(free.isAssigned)

        // Deleting an assigned config (active or spare) is never blocked (#66);
        // slotAssignment distinguishes active vs spare slots for confirmation UI.
        let activeKey = SavedKey(file: "active.conf", endpoint: "1.2.3.4:51820", address: "10.0.0.2/32", activeOn: ["awg0"], modified: nil)
        let spareKey = SavedKey(file: "spare.conf", endpoint: "1.2.3.5:51820", address: "10.0.0.3/32", activeOn: ["awg1"], modified: nil)
        XCTAssertFalse(activeKey.requiresDetachBeforeDelete)
        XCTAssertFalse(spareKey.requiresDetachBeforeDelete)
        XCTAssertTrue(activeKey.isAssigned)
        XCTAssertTrue(spareKey.isAssigned)

        var status = RouterStatus()
        status.activePath = "awg0"
        status.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: ""),
            VPNStatus(id: "awg1", role: "Запасной", present: false, endpoint: "", address: "", handshakeAge: nil, probeOK: false, probeAnswered: false, pingMs: nil, rx: "", tx: ""),
        ]

        let activeAssign = activeKey.slotAssignment(in: status)
        XCTAssertTrue(activeAssign.hasActiveSlot)
        XCTAssertFalse(activeAssign.isSpareOnly)
        XCTAssertEqual(activeAssign.activeSlotIfaces, ["awg0"])

        let spareAssign = spareKey.slotAssignment(in: status)
        XCTAssertTrue(spareAssign.isAssigned)
        XCTAssertTrue(spareAssign.isSpareOnly)
        XCTAssertEqual(spareAssign.spareSlotIfaces, ["awg1"])

        XCTAssertEqual(
            spareKey.replacementCandidates(in: [free, activeKey, spareKey]).map(\.file),
            ["free.conf", "active.conf"]
        )
    }

    func testSavedKeyTitleHidesOnlyUniqueStorageSuffix() {
        let suffix = UUID().uuidString
        XCTAssertEqual(SavedKey(file: "my-vpn-\(suffix).conf", endpoint: "", address: "", activeOn: [], modified: nil).title, "my-vpn")
        XCTAssertEqual(SavedKey(file: "my-vpn.conf", endpoint: "", address: "", activeOn: [], modified: nil).title, "my-vpn")
    }

    func testSettledModeUsesReadingShownInsteadOfWatchdogState() {
        var status = RouterStatus()
        status.activePath = "awg0"
        status.defaultDevice = "wan" // Watchdog and default route disagree: route wins, reading.shown is .direct("wan")
        status.fullVPN = true
        status.forcedMode = ""

        // VPN is alive:
        status.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertTrue(status.anyVPNAlive)
        XCTAssertEqual(status.reading.shown, .direct("wan"))
        XCTAssertEqual(status.reading.mismatchNote, "маршрут и VPN не совпали")

        // While watchdog and default route disagree, settled(for: mode) is false for any mode:
        XCTAssertFalse(status.settled(for: .full))
        XCTAssertFalse(status.settled(for: .auto))
        XCTAssertFalse(status.settled(for: .awg0))
        XCTAssertFalse(status.settled(for: .awg1))
        status.zapretRunning = false
        XCTAssertFalse(status.settled(for: .wan))
        XCTAssertFalse(status.settled(for: .direct))
        status.zapretRunning = true
        XCTAssertFalse(status.settled(for: .wan))
        XCTAssertFalse(status.settled(for: .direct))

        // All vpns dead:
        status.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 300, probeOK: false, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertFalse(status.anyVPNAlive)
        XCTAssertTrue(status.isDirect)

        // Still disagreeing (watchdog awg0 vs route wan) -> settled remains false:
        XCTAssertFalse(status.settled(for: .auto))
        status.fullVPN = true
        XCTAssertFalse(status.settled(for: .full))

        // When watchdog is absent (activePath == ""), settled is determined by effective route:
        status.activePath = ""
        XCTAssertNil(status.reading.mismatchNote)
        status.fullVPN = false
        // For .auto with dead vpns and direct route, fellBack is true -> settled is true:
        XCTAssertTrue(status.settled(for: .auto))
        status.zapretRunning = false
        XCTAssertFalse(status.settled(for: .wan))
        XCTAssertTrue(status.settled(for: .direct))
        status.zapretRunning = true
        XCTAssertTrue(status.settled(for: .wan))
        XCTAssertFalse(status.settled(for: .direct))

        // When reading.shown and activePath both switch to awg0 (in agreement):
        status.activePath = "awg0"
        status.defaultDevice = "awg0"
        XCTAssertEqual(status.reading.shown, .vpn("awg0"))
        XCTAssertNil(status.reading.mismatchNote)
        status.fullVPN = true
        XCTAssertTrue(status.settled(for: .full))
        status.fullVPN = false
        XCTAssertTrue(status.settled(for: .auto))
        XCTAssertTrue(status.settled(for: .awg0))
        XCTAssertFalse(status.settled(for: .awg1))
        XCTAssertFalse(status.settled(for: .wan))
        XCTAssertFalse(status.settled(for: .direct))
    }

    func testSettledPointModesDependOnEffectiveRoute() {
        var status = RouterStatus()
        // When watchdog is absent, settled point modes depend on effective route:
        status.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: ""),
            VPNStatus(id: "awg1", role: "Запасной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        // Disagreement: watchdog says wan, but default route is awg1:
        status.activePath = "wan"
        status.defaultDevice = "awg1"
        XCTAssertEqual(status.reading.shown, .vpn("awg1"))
        XCTAssertEqual(status.reading.mismatchNote, "маршрут и VPN не совпали")
        // Mismatch refuses settled state:
        XCTAssertFalse(status.settled(for: .awg0))
        XCTAssertFalse(status.settled(for: .awg1))
        XCTAssertFalse(status.settled(for: .wan))
        XCTAssertFalse(status.settled(for: .direct))

        // Watchdog absent: route determines settled state:
        status.activePath = ""
        XCTAssertNil(status.reading.mismatchNote)
        XCTAssertFalse(status.settled(for: .awg0))
        XCTAssertTrue(status.settled(for: .awg1))
        XCTAssertFalse(status.settled(for: .wan))
        XCTAssertFalse(status.settled(for: .direct))

        // Disagreement: watchdog says awg0, but default route is direct:
        status.activePath = "awg0"
        status.defaultDevice = "direct"
        XCTAssertEqual(status.reading.shown, .direct("direct"))
        XCTAssertTrue(status.isDirect)
        XCTAssertEqual(status.reading.mismatchNote, "маршрут и VPN не совпали")
        XCTAssertFalse(status.settled(for: .awg0))
        XCTAssertFalse(status.settled(for: .awg1))
        XCTAssertFalse(status.settled(for: .wan))
        XCTAssertFalse(status.settled(for: .direct))

        // Watchdog absent: route determines settled state:
        status.activePath = ""
        XCTAssertNil(status.reading.mismatchNote)
        XCTAssertFalse(status.settled(for: .awg0))
        XCTAssertFalse(status.settled(for: .awg1))
        status.zapretRunning = false
        XCTAssertFalse(status.settled(for: .wan))
        XCTAssertTrue(status.settled(for: .direct))
        status.zapretRunning = true
        XCTAssertTrue(status.settled(for: .wan))
        XCTAssertFalse(status.settled(for: .direct))
    }

    func testPhysicalWANDeviceAsDirectRouteWithoutWatchdog() {
        // (а) сторожа нет (activePath = ""), default_dev = "pppoe-wan": ожидается «напрямую»
        // (reading.shown == .direct("wan"), isDirect == true, mismatchNote == nil);
        var status = RouterStatus()
        status.activePath = ""
        status.defaultDevice = "pppoe-wan"
        status.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertEqual(status.reading.shown, .direct("wan"))
        XCTAssertTrue(status.isDirect)
        XCTAssertNil(status.reading.mismatchNote)

        let parsed = RouterStatus.parse("state=\ndefault_dev=pppoe-wan\nvpns=awg0\nawg0_present=1\n")
        XCTAssertEqual(parsed.reading.shown, .direct("wan"))
        XCTAssertTrue(parsed.isDirect)
        XCTAssertNil(parsed.reading.mismatchNote)
    }

    func testPhysicalWANDeviceMismatchWithWatchdogRefusesSettled() {
        // В режиме full: сторож говорит awg0 (activePath = "awg0"), default_dev = "pppoe-wan": ожидается «напрямую»
        // (reading.shown == .direct("wan"), isDirect == true), mismatchNote == "маршрут и VPN не совпали",
        // и не «применено» (settled(for: .auto) == false, settled(for: .awg0) == false, settled(for: .direct) == false, modeApply != .none);
        var status = RouterStatus()
        status.activePath = "awg0"
        status.defaultDevice = "pppoe-wan"
        status.fullVPN = true
        status.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertEqual(status.reading.shown, .direct("wan"))
        XCTAssertTrue(status.isDirect)
        XCTAssertEqual(status.reading.mismatchNote, "маршрут и VPN не совпали")
        XCTAssertFalse(status.settled(for: .auto))
        XCTAssertFalse(status.settled(for: .awg0))
        XCTAssertFalse(status.settled(for: .direct))
        XCTAssertNotEqual(status.modeApply(for: .auto), .none)
        XCTAssertNotEqual(status.modeApply(for: .awg0), .none)
        XCTAssertNotEqual(status.modeApply(for: .direct), .none)

        let parsed = RouterStatus.parse("state=awg0\ndefault_dev=pppoe-wan\nfull=1\nvpns=awg0\nawg0_present=1\n")
        XCTAssertEqual(parsed.reading.shown, .direct("wan"))
        XCTAssertTrue(parsed.isDirect)
        XCTAssertEqual(parsed.reading.mismatchNote, "маршрут и VPN не совпали")
        XCTAssertFalse(parsed.settled(for: .auto))
        XCTAssertFalse(parsed.settled(for: .awg0))
        XCTAssertFalse(parsed.settled(for: .direct))
        XCTAssertNotEqual(parsed.modeApply(for: .auto), .none)
        XCTAssertNotEqual(parsed.modeApply(for: .awg0), .none)
        XCTAssertNotEqual(parsed.modeApply(for: .direct), .none)
    }

    func testPhysicalWANDeviceInAutoModeSettlesOnActiveVPN() {
        // В auto основной маршрут через WAN сам по себе нормален и не доказывает, что VPN выключен.
        // Не сравнивай его с именем VPN как обязательное условие совпадения.
        var status = RouterStatus()
        status.activePath = "awg0"
        status.defaultDevice = "pppoe-wan"
        status.fullVPN = false
        status.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertEqual(status.reading.shown, .vpn("awg0"))
        XCTAssertFalse(status.isDirect)
        XCTAssertNil(status.reading.mismatchNote)
        XCTAssertTrue(status.settled(for: .auto))
        XCTAssertTrue(status.settled(for: .awg0))
        XCTAssertEqual(status.modeApply(for: .auto), .none)

        let parsed = RouterStatus.parse("state=awg0\ndefault_dev=pppoe-wan\nvpns=awg0\nawg0_present=1\nawg0_hs_age=10\nprobe_awg0_ok=1\n")
        XCTAssertEqual(parsed.reading.shown, .vpn("awg0"))
        XCTAssertFalse(parsed.isDirect)
        XCTAssertNil(parsed.reading.mismatchNote)
        XCTAssertTrue(parsed.settled(for: .auto))
        XCTAssertTrue(parsed.settled(for: .awg0))
        XCTAssertEqual(parsed.modeApply(for: .auto), .none)
    }

    func testVPNDeviceAsRouteWithoutWatchdog() {
        // (в) сторожа нет (activePath = ""), default_dev = "awg0": ожидается «через VPN»
        // (reading.shown == .vpn("awg0"), isDirect == false, mismatchNote == nil).
        var status = RouterStatus()
        status.activePath = ""
        status.defaultDevice = "awg0"
        status.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertEqual(status.reading.shown, .vpn("awg0"))
        XCTAssertFalse(status.isDirect)
        XCTAssertNil(status.reading.mismatchNote)

        let parsed = RouterStatus.parse("state=\ndefault_dev=awg0\nvpns=awg0\nawg0_present=1\n")
        XCTAssertEqual(parsed.reading.shown, .vpn("awg0"))
        XCTAssertFalse(parsed.isDirect)
        XCTAssertNil(parsed.reading.mismatchNote)
    }

    func testAWGConfigRejectsCommandSubstitution() {
        let evilPk = base.replacingOccurrences(of: "PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=", with: "PrivateKey = $(reboot)") + "Endpoint=host:443\n"
        XCTAssertFalse(AWGConfig.parse(evilPk).isComplete)

        let evilI1 = base + "Endpoint=host:443\nI1 = $(reboot)\n"
        XCTAssertFalse(AWGConfig.parse(evilI1).isComplete)

        let evilHpk = base + "Endpoint=host:443\nHeaderProtectionKey = $(reboot)\n"
        XCTAssertFalse(AWGConfig.parse(evilHpk).isComplete)

        let evilJc = base.replacingOccurrences(of: "Jc = 4", with: "Jc = $(reboot)") + "Endpoint=host:443\n"
        XCTAssertFalse(AWGConfig.parse(evilJc).isComplete)

        let evilComment = base + "# $(reboot)\nEndpoint=host:443\n"
        XCTAssertFalse(AWGConfig.parse(evilComment).isComplete)

        let evilBacktick = base + "Endpoint=host:443\n# `reboot`\n"
        XCTAssertFalse(AWGConfig.parse(evilBacktick).isComplete)

        let evilPostUp = base + "Endpoint=host:443\nPostUp = iptables -I INPUT -p tcp --dport 22 -j ACCEPT\n"
        XCTAssertFalse(AWGConfig.parse(evilPostUp).isComplete)

        let evilPreUp = base + "Endpoint=host:443\nPreUp = /bin/sh -c 'reboot'\n"
        XCTAssertFalse(AWGConfig.parse(evilPreUp).isComplete)

        let evilExec = base + "Endpoint=host:443\nExec = /bin/sh\n"
        XCTAssertFalse(AWGConfig.parse(evilExec).isComplete)

        // Exact forbidden directive names (including underscore/hyphen variants) must be rejected
        let evilDirectives = ["PostUp", "PreUp", "PostDown", "PreDown", "post_up", "pre-down", "Exec", "Execute", "Command", "Script", "Hook"]
        for d in evilDirectives {
            let parsed = AWGConfig.parse(base + "Endpoint=host:443\n\(d) = /bin/sh\n")
            XCTAssertFalse(parsed.isComplete, "Directive \(d) should be rejected")
            XCTAssertTrue(parsed.problems.contains { $0.contains("запрещённая директива выполнения команд") })
        }

        // Benign keys that merely share a prefix with forbidden words must NOT be rejected
        let benignPrefixConfig = base + "Endpoint=host:443\nScriptTimeout = 30\nCommandOption = fast\nPostUpdate = off\n"
        let parsedBenign = AWGConfig.parse(benignPrefixConfig)
        XCTAssertTrue(parsedBenign.isComplete)
        XCTAssertFalse(parsedBenign.problems.contains { $0.contains("запрещённая директива выполнения команд") })

        // Single I1 test verifying rejection is strictly from ';' / invalid format, NOT from duplicate field
        let singleI1Injection = base + "Endpoint=host:443\nI1 = <r 2>; iptables -F\n"
        let parsedSingleI1 = AWGConfig.parse(singleI1Injection)
        XCTAssertFalse(parsedSingleI1.isComplete)
        XCTAssertTrue(parsedSingleI1.problems.contains("недопустимый формат I1"))
        XCTAssertFalse(parsedSingleI1.problems.contains("повторное поле I1"))

        // Single I2–I5 tests verifying each init packet format is validated and commands are rejected
        for idx in 2...5 {
            let singleIInjection = base + "Endpoint=host:443\nI\(idx) = <r 2>; iptables -F\n"
            let parsedI = AWGConfig.parse(singleIInjection)
            XCTAssertFalse(parsedI.isComplete, "I\(idx) injection should be rejected")
            XCTAssertTrue(parsedI.problems.contains("недопустимый формат I\(idx)"))
            XCTAssertFalse(parsedI.problems.contains("повторное поле I\(idx)"))
        }

        let evilI1Subst = base + "Endpoint=host:443\nI1 = <r 2>$(reboot)\n"
        XCTAssertFalse(AWGConfig.parse(evilI1Subst).isComplete)
    }

    func testAmneziaWG2InitPacketFormatsAccepted() {
        let awg2Config = """
        [Interface]
        PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=
        Address = 100.101.219.172/32
        Jc = 5
        Jmin = 10
        Jmax = 80
        S1 = 1131
        S2 = 1018
        S3 = 943
        S4 = 12
        H1 = 1
        H2 = 2
        H3 = 3
        H4 = 4
        HeaderProtectionKey = aGVsbG9oZWFkZXJwcm90ZWN0aW9ua2V5MTIzNDU2Nzg=
        RekeyAfterTime = 100-120
        RekeyTimeout = 3-8
        RejectAfterTime = 150-180
        KeepaliveTimeout = 7-13
        MaxHandshakeAttempts = 15-20
        ContentPaddingAddition = 10-100
        I1 = <r 2><b 0x818000010001000000000354526b044d61696c0272550000010001c00c000100010000001e00045fa32938>
        I2 = <rd 4>
        I3 = <rc 8>
        I4 = <t>
        I5 = <b 0xabcd>
        [Peer]
        PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=
        PresharedKey = aGVsbG9wcmVzaGFyZWRrZXkxMjM0NTY3ODkwMTIzNDU2Nzg=
        Endpoint = 153.76.213.249:1961
        PersistentKeepalive = 25-35
        """
        let parsed = AWGConfig.parse(awg2Config)
        XCTAssertTrue(parsed.isComplete)
        XCTAssertEqual(parsed.endpoint, "153.76.213.249:1961")
        XCTAssertEqual(parsed.jc, "5")
        XCTAssertTrue(parsed.hasHeaderKey)
        XCTAssertTrue(parsed.hasPresharedKey)

        // Multiple token types in I1: <r N>, <rd N>, <rc N>, <t>, <b 0xHEX>
        let multiToken = awg2Config.replacingOccurrences(
            of: "I1 = <r 2><b 0x818000010001000000000354526b044d61696c0272550000010001c00c000100010000001e00045fa32938>",
            with: "I1 = <r 2> <rd 4> <rc 8> <t> <b 0x1234>"
        )
        let parsedMulti = AWGConfig.parse(multiToken)
        XCTAssertTrue(parsedMulti.isComplete)
    }

    func testRealAmneziaWGConfigWithRangesAndBase64HPK() {
        let realConfig = """
        [Interface]
        PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=
        Address = 10.0.0.2/32
        Jc = 4
        Jmin = 40-50
        Jmax = 70-100
        S1 = 15-30
        S2 = 20-40
        H1 = 1-10
        HeaderProtectionKey = aGVsbG9oZWFkZXJwcm90ZWN0aW9ua2V5MTIzNDU2Nzg=
        I1 = <b 0x1234><rd 4><b 0xabcd>

        [Peer]
        PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=
        Endpoint = 192.0.2.1:51820
        AllowedIPs = 0.0.0.0/0
        PersistentKeepalive = 25
        """
        let parsed = AWGConfig.parse(realConfig)
        XCTAssertTrue(parsed.isComplete)
        XCTAssertEqual(parsed.endpoint, "192.0.2.1:51820")
        XCTAssertEqual(parsed.jc, "4")
        XCTAssertTrue(parsed.hasHeaderKey)

        // Also test with spaces in I1
        let spacedI1Config = realConfig.replacingOccurrences(of: "<b 0x1234><rd 4><b 0xabcd>", with: "<b 0x1234> <rd 4> <b 0xabcd>")
        let parsedSpaced = AWGConfig.parse(spacedI1Config)
        XCTAssertTrue(parsedSpaced.isComplete)
        XCTAssertEqual(parsed.paramsSummary, "Jc 4 · Jmin 40-50 · Jmax 70-100 · S1 15-30 · S2 20-40 · H1 1-10")
        XCTAssertEqual(parsed.keysSummary, "приватный и публичный есть")
    }

    func testAWGConfigExtendedFormatsUTF16BOMAndIPv6Endpoint() {
        let raw = "\u{feff}[Interface]\r\nPrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\r\nAddress = 10.0.0.2/32\r\nAddress = fd00::2/128\r\nJc = 4\r\nI1 =\r\nI2 = <c> <t>\r\n[Peer]\r\nPublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\r\nEndpoint = [2001:db8::1]:51820\r\n"

        // String parse with UTF-8 BOM, empty I1, <c> tag, multi-Address, global [IPv6]:port
        let parsed = AWGConfig.parse(raw)
        XCTAssertTrue(parsed.isComplete, parsed.problems.joined(separator: "; "))
        XCTAssertEqual(parsed.address, "10.0.0.2/32, fd00::2/128")
        XCTAssertEqual(parsed.endpoint, "[2001:db8::1]:51820")

        // UTF-8 with BOM bytes, UTF-16LE with BOM, UTF-16BE with BOM
        let utf8BOM = Data([0xEF, 0xBB, 0xBF]) + Data(raw.dropFirst().utf8)
        let utf16LE = Data([0xFF, 0xFE]) + String(raw.dropFirst()).data(using: .utf16LittleEndian)!
        let utf16BE = Data([0xFE, 0xFF]) + String(raw.dropFirst()).data(using: .utf16BigEndian)!
        for data in [utf8BOM, utf16LE, utf16BE] {
            let cfg = AWGConfig.parse(data: data)
            XCTAssertTrue(cfg.isComplete, cfg.problems.joined(separator: "; "))
            XCTAssertEqual(cfg.endpoint, "[2001:db8::1]:51820")
            XCTAssertEqual(cfg.address, "10.0.0.2/32, fd00::2/128")
        }

        // Loopback [::1]:443, PostUp, $(...), backticks stay rejected
        XCTAssertFalse(AWGConfig.parse(base + "Endpoint = [::1]:443\n").isComplete)
        XCTAssertFalse(AWGConfig.parse(base + "Endpoint = [2001:db8::1]:51820\nPostUp = echo hi\n").isComplete)
        XCTAssertFalse(AWGConfig.parse(base + "Endpoint = [2001:db8::1]:51820\nI2 = $(reboot)\n").isComplete)
    }

    func testAWGConfigParamsSummary() {
        let text1 = """
        [Interface]
        PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=
        Address = 10.10.0.2/32
        Jc = 4
        Jmin = 40
        Jmax = 70
        [Peer]
        PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=
        Endpoint = 203.0.113.41:51820
        """
        let cfg1 = AWGConfig.parse(text1)
        XCTAssertTrue(cfg1.isComplete)
        XCTAssertEqual(cfg1.paramsSummary, "Jc 4 · Jmin 40 · Jmax 70")
        XCTAssertEqual(cfg1.keysSummary, "приватный и публичный есть")

        let text2 = """
        [Interface]
        PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=
        Address = 10.10.0.2/32
        Jc = 4
        [Peer]
        PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=
        Endpoint = 203.0.113.41:51820
        """
        let cfg2 = AWGConfig.parse(text2)
        XCTAssertEqual(cfg2.paramsSummary, "Jc 4")

        let text3 = """
        [Interface]
        PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=
        Address = 10.10.0.2/32
        Jc = 4
        Jmin = 40
        Jmax = 71
        S1 = 15
        S2 = 20
        H1 = 1
        H2 = 2
        [Peer]
        PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=
        Endpoint = 203.0.113.41:51820
        """
        let cfg3 = AWGConfig.parse(text3)
        XCTAssertEqual(cfg3.paramsSummary, "Jc 4 · Jmin 40 · Jmax 71 · S1 15 · S2 20 · H1 1 · H2 2")

        let textWithPsk = text1 + "\nPresharedKey = aGVsbG9wcmVzaGFyZWRrZXkxMjM0NTY3ODkwMTIzNDU2Nzg=\n"
        let cfgPsk = AWGConfig.parse(textWithPsk)
        XCTAssertEqual(cfgPsk.keysSummary, "приватный, публичный и preshared есть")

        let emptyCfg = AWGConfig(
            address: "",
            endpoint: "",
            jc: "",
            hasPrivateKey: false,
            hasPublicKey: false,
            hasPresharedKey: false,
            hasHeaderKey: false,
            raw: "",
            parseProblems: []
        )
        XCTAssertEqual(emptyCfg.paramsSummary, "")
        XCTAssertEqual(emptyCfg.keysSummary, "нет ключей")
    }

    func testAWGConfigCurve25519PublicKeyDerivation() {
        let privBase64 = "cFm2u39Lg2wyBSlFoj0Vxu1Ha+1K070N/S9KrbLpbXg="
        let expectedPubBase64 = "QcUxExQ8jRIHXFBYuU+5EUSOhZBrey1i3kZyn2C+gQs="

        let derived = AWGConfig.derivePublicKey(fromPrivateKeyBase64: privBase64)
        XCTAssertEqual(derived, expectedPubBase64)

        // With leading/trailing whitespace and newlines
        let derivedSpaced = AWGConfig.derivePublicKey(fromPrivateKeyBase64: " \n\(privBase64)\r\n ")
        XCTAssertEqual(derivedSpaced, expectedPubBase64)

        // Dynamic key generation matches Curve25519.KeyAgreement.PrivateKey
        let key = Curve25519.KeyAgreement.PrivateKey()
        let dynPriv = key.rawRepresentation.base64EncodedString()
        let dynPub = key.publicKey.rawRepresentation.base64EncodedString()
        XCTAssertEqual(AWGConfig.derivePublicKey(fromPrivateKeyBase64: dynPriv), dynPub)

        // Invalid / non-32-byte keys return nil
        XCTAssertNil(AWGConfig.derivePublicKey(fromPrivateKeyBase64: ""))
        XCTAssertNil(AWGConfig.derivePublicKey(fromPrivateKeyBase64: "not-base64!"))
        // 16 bytes decoded
        XCTAssertNil(AWGConfig.derivePublicKey(fromPrivateKeyBase64: "AQIDBAUGBwgJCgsMDQ4PEA=="))
        // 31 bytes decoded
        let data31 = Data(repeating: 1, count: 31).base64EncodedString()
        XCTAssertNil(AWGConfig.derivePublicKey(fromPrivateKeyBase64: data31))
        // 33 bytes decoded
        let data33 = Data(repeating: 1, count: 33).base64EncodedString()
        XCTAssertNil(AWGConfig.derivePublicKey(fromPrivateKeyBase64: data33))
        // Non-base64 string
        XCTAssertNil(AWGConfig.derivePublicKey(fromPrivateKeyBase64: "$(reboot)"))
    }

    func testWiFiValidatorSpecialCharactersAndNewlines() {
        // Accepts $, ", and ' in SSID and password
        XCTAssertNil(WiFiValidator.problem(ssid: "My$Net'\"Work", key: "P@$$w0rd'\"123"))

        // Rejects newlines in SSID
        XCTAssertEqual(
            WiFiValidator.problem(ssid: "My\nNetwork", key: "validPass123"),
            "Название сети не может содержать управляющие символы и переводы строк."
        )
        XCTAssertEqual(
            WiFiValidator.problem(ssid: "My\rNetwork", key: "validPass123"),
            "Название сети не может содержать управляющие символы и переводы строк."
        )

        // Rejects ASCII control characters in SSID
        XCTAssertEqual(
            WiFiValidator.problem(ssid: "My\u{0007}Network", key: "validPass123"),
            "Название сети не может содержать управляющие символы и переводы строк."
        )
        XCTAssertEqual(
            WiFiValidator.problem(ssid: "My\u{007F}Network", key: "validPass123"),
            "Название сети не может содержать управляющие символы и переводы строк."
        )
    }

    func testLegacyURLTraversalProtection() {
        XCTAssertNil(Keychain.legacyURL(for: ".."))
        XCTAssertNil(Keychain.legacyURL(for: "."))
        XCTAssertNil(Keychain.legacyURL(for: "../etc/passwd"))
        XCTAssertNil(Keychain.legacyURL(for: "../../secret"))
        XCTAssertNotNil(Keychain.legacyURL(for: "192.168.1.1"))
        XCTAssertNotNil(Keychain.legacyURL(for: "router.lan"))
        XCTAssertNotNil(Keychain.legacyURL(for: "192.168.1.1:22"))
    }

    func testPinPresentedReturnsFalseWhenNoHostKeyPresented() {
        let host = "audit-unpresented-\(UUID().uuidString).invalid"
        UserDefaults.standard.removeObject(forKey: "sshPresentedHostKey.\(host)")
        Keychain.deletePinnedHostKey(for: host)
        XCTAssertFalse(SSHSessionPool.pinPresented(host: host))

        // Even if a host key is already pinned in Keychain, pinPresented must return false if no key was presented
        Keychain.savePinnedHostKey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPinnedKeyForTestOnlyAAAA", for: host)
        XCTAssertFalse(SSHSessionPool.pinPresented(host: host))
    }

    func testInternetStateGradationsAndStaleProbeUnknown() {
        // 1. Stale file (> 120s) -> .unknown ("неизвестно")
        let stale = RouterStatus.parse("hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=180\nprobe_ru=1\nwan_state=ok\n")
        XCTAssertEqual(stale.internetState, .unknown)
        XCTAssertEqual(stale.internetState.title, "неизвестно")
        XCTAssertFalse(stale.ruReachable)
        XCTAssertNil(stale.probeRUOK)

        // Missing probe file (probe_age=-1) -> .unknown ("неизвестно")
        let missing = RouterStatus.parse("hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=-1\n")
        XCTAssertEqual(missing.internetState, .unknown)
        XCTAssertEqual(missing.internetState.title, "неизвестно")
        XCTAssertFalse(missing.ruReachable)

        // 2. At least one target answered (wan_state=ok) -> .ok ("есть")
        let ok = RouterStatus.parse("hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=5\nprobe_ru=1\nprobe_gw=1\nwan_state=ok\nprobe_ru_addr=195.208.4.1\n")
        XCTAssertEqual(ok.internetState, .ok)
        XCTAssertEqual(ok.internetState.title, "есть")
        XCTAssertTrue(ok.ruReachable)
        XCTAssertEqual(ok.probeRUOK, true)
        XCTAssertEqual(ok.probeRUAddress, "195.208.4.1")

        // 3. Gateway answers, DNS silent (wan_state=isp_only) -> .ispOnly ("провайдер есть, внешка молчит")
        let ispOnly = RouterStatus.parse("hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=5\nprobe_ru=0\nprobe_gw=1\nwan_state=isp_only\nprobe_ru_addr=195.208.4.1\n")
        XCTAssertEqual(ispOnly.internetState, .ispOnly)
        XCTAssertEqual(ispOnly.internetState.title, "провайдер есть, внешка молчит")
        XCTAssertFalse(ispOnly.ruReachable)
        XCTAssertTrue(ispOnly.internetState.isDown)

        // 4. Gateway silent (wan_state=no_isp) -> .noISP ("нет связи с провайдером")
        let noISP = RouterStatus.parse("hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=5\nprobe_ru=0\nprobe_gw=0\nwan_state=no_isp\nprobe_ru_addr=100.64.0.1\n")
        XCTAssertEqual(noISP.internetState, .noISP)
        XCTAssertEqual(noISP.internetState.title, "нет связи с провайдером")
        XCTAssertFalse(noISP.ruReachable)
        XCTAssertTrue(noISP.internetState.isDown)

        // 5. WAN down (wan_state=down) -> .down ("нет интернета")
        let down = RouterStatus.parse("hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=0\nprobe_ru=0\nprobe_gw=0\nwan_state=down\n")
        XCTAssertEqual(down.internetState, .down)
        XCTAssertEqual(down.internetState.title, "нет интернета")
        XCTAssertFalse(down.ruReachable)
        XCTAssertTrue(down.internetState.isDown)

        // 6. WAN unknown (wan_state=unknown) -> .unknown ("неизвестно")
        let unknown = RouterStatus.parse("hostname=openwrt\nstate=awg0\ndefault_dev=awg0\nprobe_age=0\nprobe_ru=0\nprobe_gw=0\nwan_state=unknown\n")
        XCTAssertEqual(unknown.internetState, .unknown)
        XCTAssertEqual(unknown.internetState.title, "неизвестно")
        XCTAssertFalse(unknown.ruReachable)
        XCTAssertFalse(unknown.internetState.isDown)

        // 7. Dynamic vpn discovery in RouterStatus.parse
        let dyn = RouterStatus.parse("hostname=openwrt\nstate=wg0\ndefault_dev=wg0\nvpns=awg0 awg1 wg0\nwg0_present=1\nwg0_hs_age=15\nprobe_age=4\nprobe_wg0_ok=1\n")
        XCTAssertEqual(dyn.vpns.map(\.id), ["awg0", "awg1", "wg0"])
        let hostile = RouterStatus.parse("vpns=awg0 awg0;echo $(id) awg0) wg_ok\nawg0_present=1\n")
        XCTAssertEqual(hostile.vpns.map(\.id), ["awg0", "wg_ok"])
        XCTAssertFalse(RouterStatus.isValidVPNName("awg0;echo"))
        XCTAssertFalse(RouterStatus.isValidVPNName("$(id)"))
        XCTAssertFalse(RouterStatus.isValidVPNName("awg0)"))
        XCTAssertFalse(RouterStatus.isValidVPNName("awg 0"))
        XCTAssertTrue(RouterStatus.isValidVPNName("awg0"))
        XCTAssertTrue(RouterStatus.isValidVPNName("wg_ok"))
        XCTAssertTrue(RouterStatus.isValidVPNName("pppoe-wan"))
        XCTAssertTrue(RouterStatus.isValidVPNName("eth0.2"))
        XCTAssertFalse(RouterStatus.isValidVPNName("-a"))
        XCTAssertFalse(RouterStatus.isValidVPNName("-wan"))

        let vpnsMissing = RouterStatus.parse("vpns=\nvpns_missing=1\n")
        XCTAssertTrue(vpnsMissing.vpns.isEmpty)
        XCTAssertTrue(vpnsMissing.vpnsMissing)
        XCTAssertEqual(vpnsMissing.vpnsMissingTitle, "VPN не найдены")

        let onlyNamed = RouterStatus.parse("state=wg0\ndefault_dev=wg0\nwg0_present=1\n")
        XCTAssertEqual(onlyNamed.vpns.map(\.id), ["wg0"])
        XCTAssertEqual(onlyNamed.vpns.first?.role, "Основной")
        XCTAssertNotEqual(onlyNamed.vpns.map(\.id), ["awg0", "awg1"])

        let recovered = RouterStatus.parse("vpns=\nawg1_present=1\nawg0_present=1\n")
        XCTAssertEqual(recovered.vpns.map(\.id), ["awg0", "awg1"])
        XCTAssertFalse(recovered.vpnsMissing)
        XCTAssertEqual(dyn.reading.shown, .vpn("wg0"))
        XCTAssertTrue(dyn.vpnAlive("wg0"))
    }

    func testWidgetSnapshotDecodesLegacySchemasWithoutReturningEmpty() throws {
        // Legacy v1 JSON payload with vpnPath, downMbit, upMbit, watchdogRunning, zapretRunning, ruReachable, connected
        // and missing model, firmware, country, onlineText, fromCache
        let legacyV1JSON = """
        {
            "updatedAt": 1000000,
            "hostname": "legacy-router",
            "vpnPath": "Раздельно · основной",
            "downMbit": 42.5,
            "upMbit": 12.1,
            "watchdogRunning": true,
            "zapretRunning": false,
            "ruReachable": true,
            "connected": true
        }
        """.data(using: .utf8)!

        let decodedV1 = try JSONDecoder().decode(WidgetSnapshot.self, from: legacyV1JSON)
        XCTAssertNotEqual(decodedV1, .empty)
        XCTAssertEqual(decodedV1.hostname, "legacy-router")
        XCTAssertEqual(decodedV1.vpnHeadline, "Раздельно · основной")
        XCTAssertEqual(decodedV1.model, "")
        XCTAssertEqual(decodedV1.firmware, "")
        XCTAssertEqual(decodedV1.country, "страна неизвестна")
        XCTAssertEqual(decodedV1.onlineText, "—")
        XCTAssertFalse(decodedV1.fromCache)

        // Partial v2 JSON payload with vpnHeadline present and new optional fields missing
        let partialV2JSON = """
        {
            "updatedAt": 2000000,
            "hostname": "v2-router",
            "vpnHeadline": "VPN включён"
        }
        """.data(using: .utf8)!

        let decodedV2 = try JSONDecoder().decode(WidgetSnapshot.self, from: partialV2JSON)
        XCTAssertNotEqual(decodedV2, .empty)
        XCTAssertEqual(decodedV2.hostname, "v2-router")
        XCTAssertEqual(decodedV2.vpnHeadline, "VPN включён")
        XCTAssertEqual(decodedV2.country, "страна неизвестна")
        XCTAssertEqual(decodedV2.onlineText, "—")
    }

    func testDynamicVPNsIncludedInUsageWindow() {
        let dailyJSON = """
        {
            "interfaces": [
                {
                    "name": "wan",
                    "traffic": {
                        "total": { "rx": 1000, "tx": 500 },
                        "day": [
                            { "date": { "year": 2026, "month": 10, "day": 23 }, "rx": 1000, "tx": 500 }
                        ]
                    }
                },
                {
                    "name": "wg0",
                    "traffic": {
                        "total": { "rx": 600, "tx": 200 },
                        "day": [
                            { "date": { "year": 2026, "month": 10, "day": 23 }, "rx": 600, "tx": 200 }
                        ]
                    }
                },
                {
                    "name": "awg2",
                    "traffic": {
                        "total": { "rx": 150, "tx": 50 },
                        "day": [
                            { "date": { "year": 2026, "month": 10, "day": 23 }, "rx": 150, "tx": 50 }
                        ]
                    }
                }
            ]
        }
        """.data(using: .utf8)!
        let report = UsageReport.parse(daily: dailyJSON, monthly: Data("{}".utf8))
        let win = report.window(provider: "wan", byMonth: false)
        XCTAssertEqual(win.wanRx, 1000)
        XCTAssertEqual(win.wanTx, 500)
        XCTAssertEqual(win.vpnRx, 750)
        XCTAssertEqual(win.vpnTx, 250)
        XCTAssertEqual(win.directRx, 250)
        XCTAssertEqual(win.directTx, 250)
    }

    func testUsageReportExcludesWiFiAndNonVPNInterfaces() {
        let dailyJSON = """
        {
            "interfaces": [
                {
                    "name": "wan",
                    "traffic": {
                        "total": { "rx": 1000, "tx": 500 },
                        "day": [
                            { "date": { "year": 2026, "month": 10, "day": 23 }, "rx": 1000, "tx": 500 }
                        ]
                    }
                },
                {
                    "name": "phy0-ap0",
                    "traffic": {
                        "total": { "rx": 800, "tx": 400 },
                        "day": [
                            { "date": { "year": 2026, "month": 10, "day": 23 }, "rx": 800, "tx": 400 }
                        ]
                    }
                },
                {
                    "name": "wlan0",
                    "traffic": {
                        "total": { "rx": 300, "tx": 150 },
                        "day": [
                            { "date": { "year": 2026, "month": 10, "day": 23 }, "rx": 300, "tx": 150 }
                        ]
                    }
                },
                {
                    "name": "wg0",
                    "traffic": {
                        "total": { "rx": 400, "tx": 200 },
                        "day": [
                            { "date": { "year": 2026, "month": 10, "day": 23 }, "rx": 400, "tx": 200 }
                        ]
                    }
                },
                {
                    "name": "customvpn",
                    "traffic": {
                        "total": { "rx": 100, "tx": 50 },
                        "day": [
                            { "date": { "year": 2026, "month": 10, "day": 23 }, "rx": 100, "tx": 50 }
                        ]
                    }
                }
            ]
        }
        """.data(using: .utf8)!
        let report = UsageReport.parse(daily: dailyJSON, monthly: Data("{}".utf8))

        // Without knownVPNs, only wg0 (matching isVPNInterface) is included;
        // non-vpn interfaces like phy0-ap0 and wlan0 are excluded from VPN totals.
        let seriesDefault = report.vpnSeries(provider: "wan", byMonth: false)
        XCTAssertEqual(seriesDefault.count, 1)

        let winDefault = report.window(provider: "wan", byMonth: false)
        XCTAssertEqual(winDefault.wanRx, 1000)
        XCTAssertEqual(winDefault.wanTx, 500)
        XCTAssertEqual(winDefault.vpnRx, 400)
        XCTAssertEqual(winDefault.vpnTx, 200)
        XCTAssertEqual(winDefault.directRx, 600)
        XCTAssertEqual(winDefault.directTx, 300)

        // With knownVPNs, customvpn is included along with wg0;
        // phy0-ap0 and wlan0 still remain excluded.
        let seriesWithKnown = report.vpnSeries(provider: "wan", byMonth: false, knownVPNs: ["customvpn"])
        XCTAssertEqual(seriesWithKnown.count, 2)

        let winWithKnown = report.window(provider: "wan", byMonth: false, knownVPNs: ["customvpn"])
        XCTAssertEqual(winWithKnown.wanRx, 1000)
        XCTAssertEqual(winWithKnown.wanTx, 500)
        XCTAssertEqual(winWithKnown.vpnRx, 500)
        XCTAssertEqual(winWithKnown.vpnTx, 250)
        XCTAssertEqual(winWithKnown.directRx, 500)
        XCTAssertEqual(winWithKnown.directTx, 250)
    }

    func testRouteOutputParserReadsTheDefaultGateway() {
        let text = """
           route to: default
        destination: default
            gateway: 192.168.8.1
          interface: en0
        """
        XCTAssertEqual(RouterDiscovery.parseDefaultGateway(fromRouteOutput: text), "192.168.8.1")
        XCTAssertNil(RouterDiscovery.parseDefaultGateway(fromRouteOutput: "gateway: not-an-ip\n"))
        XCTAssertNil(RouterDiscovery.parseDefaultGateway(fromRouteOutput: "interface: en0\n"))
    }

    func testFullModeSettlementWhenNoVPNsExist() {
        var status = RouterStatus()
        status.vpns = []
        status.activePath = "wan"
        status.defaultDevice = "wan"
        status.fullVPN = false

        // When no vpns exist, full mode cannot be applied and reports noVPNs
        XCTAssertFalse(status.settled(for: .full))
        XCTAssertEqual(status.modeApply(for: .full), .noVPNs)
        XCTAssertEqual(status.cardHeadline(modeApply: .noVPNs), "режим не применён: VPN нет")

        // Point vpn modes when no vpns exist report recordedVPNIdle
        XCTAssertFalse(status.settled(for: .awg0))
        XCTAssertEqual(status.modeApply(for: .awg0), .recordedVPNIdle)

        // A full-VPN flag with an empty vpn list is still not applied.
        status.fullVPN = true
        XCTAssertFalse(status.settled(for: .full))
        XCTAssertEqual(status.modeApply(for: .full), .noVPNs)
        XCTAssertEqual(status.cardHeadline(modeApply: .noVPNs), "режим не применён: VPN нет")
    }

    func testDynamicPathModesSettledAndModeApply() {
        let wgMode = PathMode.vpn("wg-home")
        XCTAssertTrue(wgMode.isManual)
        XCTAssertTrue(wgMode.isVPN)
        XCTAssertEqual(wgMode.rawValue, "wg-home")
        XCTAssertEqual(wgMode.title, "Только VPN wg-home")

        // Standard modes
        XCTAssertFalse(PathMode.auto.isManual)
        XCTAssertFalse(PathMode.auto.isVPN)
        XCTAssertFalse(PathMode.full.isManual)
        XCTAssertFalse(PathMode.full.isVPN)
        XCTAssertTrue(PathMode.wan.isManual)
        XCTAssertFalse(PathMode.wan.isVPN)
        XCTAssertTrue(PathMode.direct.isManual)
        XCTAssertFalse(PathMode.direct.isVPN)

        // availableModes: base modes are auto, full, direct
        let vpns = [
            VPNStatus(id: "wg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: ""),
            VPNStatus(id: "wg-home", role: "Запасной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        // 1. By default (zapretInstalled: false / omitted): contains [.auto, .full, .direct]
        let defaultModes = PathMode.availableModes(vpns: vpns, current: .auto)
        XCTAssertEqual(defaultModes, [.auto, .full, .direct])

        // 2. With zapretInstalled: true: contains .wan
        let zapretModes = PathMode.availableModes(vpns: vpns, zapretInstalled: true, current: .auto)
        XCTAssertEqual(zapretModes, [.auto, .full, .direct, .wan])

        // 3. Does NOT contain awg0, awg1 or dynamic vpn names even if vpns exist or if passed as current
        for legacyCurrent: PathMode in [.awg0, .awg1, PathMode.vpn("wg0"), PathMode.vpn("wg-home"), PathMode.vpn("custom")] {
            let modesWithLegacy = PathMode.availableModes(vpns: vpns, zapretInstalled: false, current: legacyCurrent)
            XCTAssertFalse(modesWithLegacy.contains(legacyCurrent))
            XCTAssertFalse(modesWithLegacy.contains(.awg0))
            XCTAssertFalse(modesWithLegacy.contains(.awg1))
            XCTAssertFalse(modesWithLegacy.contains(PathMode.vpn("wg0")))
            XCTAssertFalse(modesWithLegacy.contains(PathMode.vpn("wg-home")))
            XCTAssertEqual(modesWithLegacy, [.auto, .full, .direct])
        }

        var status = RouterStatus()
        status.vpns = vpns
        status.activePath = "wg-home"
        status.defaultDevice = "wg-home"

        // settled for dynamic vpn
        XCTAssertTrue(status.settled(for: wgMode))
        XCTAssertFalse(status.settled(for: PathMode.vpn("wg0")))
        XCTAssertEqual(status.modeApply(for: wgMode), .none)

        // modeApply wantsVPN logic on dynamic vpn when dead
        status.activePath = "wan"
        status.defaultDevice = "wan"
        status.vpns = [
            VPNStatus(id: "wg-home", role: "VPN", present: true, endpoint: "", address: "", handshakeAge: 300, probeOK: false, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertFalse(status.settled(for: wgMode))
        // wantsVPN is true for dynamic vpn, and vpn is dead -> recordedVPNIdle
        XCTAssertEqual(status.modeApply(for: wgMode), .recordedVPNIdle)

        // when applying to a valid vpn
        status.vpns = [
            VPNStatus(id: "wg-home", role: "VPN", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertEqual(status.modeApply(for: wgMode), .applying)
    }

    func testDirectModeAgreementWithPhysicalWANRoute() {
        var status = RouterStatus()
        status.vpns = [
            VPNStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]

        // 1. When router is in "Без VPN" (activePath = "direct") and default route is on WAN (defaultDevice = "wan"):
        status.activePath = "direct"
        status.defaultDevice = "wan"
        status.zapretRunning = false

        // Both agree traffic is direct via WAN -> no mismatch note:
        XCTAssertEqual(status.reading.shown, .direct("direct"))
        XCTAssertTrue(status.isDirect)
        XCTAssertNil(status.reading.mismatchNote)
        XCTAssertTrue(status.settled(for: .direct))
        XCTAssertEqual(status.modeApply(for: .direct), .none)
        XCTAssertEqual(status.pathTitle, "Напрямую, без VPN")

        // 2. With physical WAN device (pppoe-wan):
        status.defaultDevice = "pppoe-wan"
        XCTAssertEqual(status.reading.shown, .direct("direct"))
        XCTAssertTrue(status.isDirect)
        XCTAssertNil(status.reading.mismatchNote)
        XCTAssertTrue(status.settled(for: .direct))
        XCTAssertEqual(status.modeApply(for: .direct), .none)

        // 3. When router is in "Только zapret" (activePath = "wan") and default route is pppoe-wan:
        status.activePath = "wan"
        status.zapretRunning = true
        XCTAssertEqual(status.reading.shown, .direct("wan"))
        XCTAssertTrue(status.isDirect)
        XCTAssertNil(status.reading.mismatchNote)
        XCTAssertTrue(status.settled(for: .wan))
        XCTAssertEqual(status.modeApply(for: .wan), .none)
        XCTAssertEqual(status.pathTitle, "Напрямую + zapret")

        // 4. If zapret is running in direct mode, direct is not yet settled:
        status.activePath = "direct"
        status.zapretRunning = true
        XCTAssertFalse(status.settled(for: .direct))
        XCTAssertEqual(status.modeApply(for: .direct), .applying)
    }

    func testRegressionScenariosAllNinePoints() {
        // 1. Интернет есть, VPN не отвечает (подтверждённый отказ зонда VPN)
        let s1 = RouterStatus.parse("""
        wan_state=ok
        probe_age=10
        vpns=awg0
        awg0_present=1
        awg0_hs_age=10
        probe_awg0_ok=0
        state=awg0
        default_dev=pppoe-wan
        """)
        XCTAssertEqual(s1.internetState, .ok)
        XCTAssertEqual(s1.internetState.title, "есть")
        XCTAssertEqual(s1.glanceHeadline, "VPN не отвечает")
        XCTAssertFalse(s1.vpnAlive("awg0"))
        XCTAssertTrue(s1.vpns[0].probeAnswered)
        XCTAssertFalse(s1.vpns[0].probeOK)

        // 2. Интернет есть, VPN отвечает, но правила через него не настроены (режим direct)
        let s2 = RouterStatus.parse("""
        wan_state=ok
        probe_age=10
        vpns=awg0
        awg0_present=1
        awg0_hs_age=10
        probe_awg0_ok=1
        state=direct
        default_dev=pppoe-wan
        """)
        XCTAssertEqual(s2.internetState, .ok)
        XCTAssertEqual(s2.reading.shown, .direct("direct"))
        // Не должен показывать ложное "VPN работает", так как маршрутизация не использует VPN:
        XCTAssertEqual(s2.glanceHeadline, "VPN отключён")
        XCTAssertTrue(s2.settled(for: .direct))

        // 3. Два живых VPN, используется только один (state=awg0)
        let s3 = RouterStatus.parse("""
        wan_state=ok
        probe_age=10
        vpns=awg0 awg1
        awg0_present=1
        awg0_hs_age=10
        probe_awg0_ok=1
        awg1_present=1
        awg1_hs_age=12
        probe_awg1_ok=1
        state=awg0
        default_dev=pppoe-wan
        """)
        XCTAssertTrue(s3.vpnAlive("awg0"))
        XCTAssertTrue(s3.vpnAlive("awg1"))
        // Не назначает случайный живой VPN: строго awg0 из активных правил
        XCTAssertEqual(s3.reading.shown, .vpn("awg0"))
        XCTAssertEqual(s3.shownVPN?.id, "awg0")
        XCTAssertTrue(s3.settled(for: .awg0))
        XCTAssertFalse(s3.settled(for: .awg1))
        XCTAssertEqual(s3.glanceHeadline, "VPN работает")

        // 4. Интернет через провайдера недоступен
        let s4 = RouterStatus.parse("""
        wan_state=no_isp
        probe_age=10
        vpns=awg0
        awg0_present=1
        awg0_hs_age=10
        probe_awg0_ok=1
        state=awg0
        default_dev=pppoe-wan
        """)
        XCTAssertEqual(s4.internetState, .noISP)
        XCTAssertEqual(s4.internetState.title, "нет связи с провайдером")
        XCTAssertEqual(s4.glanceHeadline, "VPN работает") // VPN сам по себе жив, независимость статусов

        // 5. Зонд ещё не выполнялся, результат устарел или некорректен
        let s5NotRun = RouterStatus.parse("""
        probe_age=-1
        vpns=awg0
        awg0_present=1
        state=awg0
        default_dev=pppoe-wan
        """)
        XCTAssertFalse(s5NotRun.isProbeFresh)
        XCTAssertEqual(s5NotRun.internetState, .unknown)
        XCTAssertEqual(s5NotRun.internetState.title, "неизвестно")

        let s5Stale = RouterStatus.parse("""
        wan_state=ok
        probe_age=500
        vpns=awg0
        awg0_present=1
        state=awg0
        default_dev=pppoe-wan
        """)
        XCTAssertFalse(s5Stale.isProbeFresh)
        XCTAssertEqual(s5Stale.internetState, .unknown)
        XCTAssertEqual(s5Stale.internetState.title, "неизвестно")

        // 6. Простаивающий VPN со старым handshake
        let s6Idle = RouterStatus.parse("""
        wan_state=ok
        probe_age=10
        vpns=awg0
        awg0_present=1
        awg0_hs_age=3600
        state=awg0
        default_dev=pppoe-wan
        """)
        XCTAssertFalse(s6Idle.vpnAlive("awg0"))
        // Старый handshake простаивающего VPN не доказывает отказ:
        XCTAssertEqual(s6Idle.glanceHeadline, "состояние неизвестно")

        // 7. Сторож отсутствует (watchdog=0, нет vpnfailover)
        let s7NoWatchdog = RouterStatus.parse("""
        watchdog=0
        wan_state=ok
        probe_age=10
        vpns=awg0
        awg0_present=1
        awg0_hs_age=10
        probe_awg0_ok=1
        state=awg0
        default_dev=pppoe-wan
        """)
        XCTAssertFalse(s7NoWatchdog.watchdogRunning)
        XCTAssertEqual(s7NoWatchdog.reading.shown, .vpn("awg0"))
        XCTAssertNil(s7NoWatchdog.reading.mismatchNote)
        XCTAssertTrue(s7NoWatchdog.settled(for: .auto))
        XCTAssertEqual(s7NoWatchdog.modeApply(for: .auto), .none)

        // 8. Интерфейсы awg (без цифры) и antizapret
        let s8CustomNames = RouterStatus.parse("""
        wan_state=ok
        probe_age=10
        vpns=awg antizapret
        awg_present=1
        awg_hs_age=10
        probe_awg_ok=1
        antizapret_present=1
        antizapret_hs_age=15
        probe_antizapret_ok=1
        state=antizapret
        default_dev=pppoe-wan
        """)
        XCTAssertEqual(s8CustomNames.vpns.count, 2)
        XCTAssertTrue(s8CustomNames.vpnAlive("awg"))
        XCTAssertTrue(s8CustomNames.vpnAlive("antizapret"))
        XCTAssertEqual(s8CustomNames.reading.shown, .vpn("antizapret"))
        XCTAssertEqual(s8CustomNames.glanceHeadline, "VPN работает")
        let antizapretMode = PathMode.vpn("antizapret")
        XCTAssertTrue(s8CustomNames.settled(for: antizapretMode))

        // 9. Режимы auto, direct и full
        // 9a. Auto: default_dev=wan нормален для раздельного VPN
        let s9Auto = RouterStatus.parse("""
        wan_state=ok
        probe_age=10
        vpns=awg0
        awg0_present=1
        awg0_hs_age=10
        probe_awg0_ok=1
        state=awg0
        default_dev=wan
        full=0
        """)
        XCTAssertEqual(s9Auto.reading.shown, .vpn("awg0"))
        XCTAssertNil(s9Auto.reading.mismatchNote)
        XCTAssertTrue(s9Auto.settled(for: .auto))

        // 9b. Direct: "Без VPN" согласовано с WAN маршрутом
        let s9Direct = RouterStatus.parse("""
        wan_state=ok
        probe_age=10
        vpns=awg0
        awg0_present=1
        state=direct
        default_dev=pppoe-wan
        zapret=0
        """)
        XCTAssertEqual(s9Direct.reading.shown, .direct("direct"))
        XCTAssertNil(s9Direct.reading.mismatchNote)
        XCTAssertTrue(s9Direct.settled(for: .direct))
        XCTAssertEqual(s9Direct.glanceHeadline, "VPN отключён")

        // 9c. Full: в режиме full default_dev=wan является несовпадением
        let s9FullMismatch = RouterStatus.parse("""
        wan_state=ok
        probe_age=10
        vpns=awg0
        awg0_present=1
        awg0_hs_age=10
        probe_awg0_ok=1
        state=awg0
        default_dev=pppoe-wan
        full=1
        """)
        XCTAssertEqual(s9FullMismatch.reading.mismatchNote, "маршрут и VPN не совпали")
        XCTAssertFalse(s9FullMismatch.settled(for: .full))

        // 9d. Full согласован: маршрут через awg0
        let s9FullSettled = RouterStatus.parse("""
        wan_state=ok
        probe_age=10
        vpns=awg0
        awg0_present=1
        awg0_hs_age=10
        probe_awg0_ok=1
        state=awg0
        default_dev=awg0
        full=1
        """)
        XCTAssertNil(s9FullSettled.reading.mismatchNote)
        XCTAssertEqual(s9FullSettled.reading.shown, .vpn("awg0"))
        XCTAssertTrue(s9FullSettled.settled(for: .full))
    }

    func testVPNSelectedButProbeFailedDoesNotContradictActiveState() {
        let text = """
        state=awg0
        default_dev=pppoe-wan
        vpns=awg0
        awg0_present=1
        awg0_hs_age=15
        probe_age=10
        probe_awg0_ok=0
        wan_state=ok
        """
        let status = RouterStatus.parse(text)
        guard let vpn = status.shownVPN else {
            XCTFail("Expected shown vpn awg0")
            return
        }
        XCTAssertEqual(vpn.id, "awg0")
        XCTAssertFalse(vpn.alive)
        XCTAssertTrue(vpn.probeAnswered)
        XCTAssertFalse(vpn.probeOK)

        // Status messages use "VPN" terminology without "VPN"
        XCTAssertEqual(status.glanceHeadline, "VPN не отвечает")
        XCTAssertEqual(status.cardHeadline(modeApply: .none), "VPN не отвечает")

        // UI Tag logic must NOT tag it "активен" when the probe failed
        let tagText: String = {
            if status.shownVPN?.id == vpn.id {
                if vpn.alive { return "активен" }
                if vpn.probeAnswered && !vpn.probeOK { return "не отвечает" }
                return "выбран"
            }
            return ""
        }()
        XCTAssertEqual(tagText, "не отвечает")
        XCTAssertNotEqual(tagText, "активен")
    }

    func testNetworkInterfaceClassificationAndProtection() {
        // 1. Classification by protocol (case insensitive, whitespace trimmed)
        let awgIface = NetworkInterfaceInfo(name: "awg0", proto: " amneziawg \n", zone: nil, isVPN: false)
        XCTAssertEqual(awgIface.kind, .vpn)
        XCTAssertEqual(awgIface.kind.title, "VPN")

        let wgIface = NetworkInterfaceInfo(name: "wg-home", proto: "WireGuard", zone: "wan", isVPN: false)
        XCTAssertEqual(wgIface.kind, .vpn)

        let ovpnIface = NetworkInterfaceInfo(name: "vpn0", proto: "openvpn", zone: "lan", isVPN: false)
        XCTAssertEqual(ovpnIface.kind, .vpn)

        // 2. Classification by isVPN flag (overrides non-VPN proto and zone)
        let vpnFlagged = NetworkInterfaceInfo(name: "custom_tun", proto: "static", zone: "lan", isVPN: true)
        XCTAssertEqual(vpnFlagged.kind, .vpn)

        // 3. Classification by firewall zone
        let wanIface = NetworkInterfaceInfo(name: "eth1", proto: "dhcp", zone: "wan", isVPN: false)
        XCTAssertEqual(wanIface.kind, .wan)
        XCTAssertEqual(wanIface.kind.title, "WAN")

        let wan6Iface = NetworkInterfaceInfo(name: "eth1_6", proto: "dhcpv6", zone: "WAN6", isVPN: false)
        XCTAssertEqual(wan6Iface.kind, .wan)

        let lanIface = NetworkInterfaceInfo(name: "br-lan", proto: "static", zone: "lan", isVPN: false)
        XCTAssertEqual(lanIface.kind, .lan)
        XCTAssertEqual(lanIface.kind.title, "LAN")

        let vpnZoneIface = NetworkInterfaceInfo(name: "anyif", proto: "none", zone: "vpn", isVPN: false)
        XCTAssertEqual(vpnZoneIface.kind, .vpn)

        let guestIface = NetworkInterfaceInfo(name: "guest_br", proto: "static", zone: "guest", isVPN: false)
        XCTAssertEqual(guestIface.kind, .other)
        XCTAssertEqual(guestIface.kind.title, "Другой")

        let noZoneIface = NetworkInterfaceInfo(name: "dummy0", proto: "none", zone: nil, isVPN: false)
        XCTAssertEqual(noZoneIface.kind, .other)

        let emptyZoneIface = NetworkInterfaceInfo(name: "dummy1", proto: "none", zone: "", isVPN: false)
        XCTAssertEqual(emptyZoneIface.kind, .other)

        // 4. Strict classification: names with substrings like "lan" or "wan" MUST NOT be heuristic-classified!
        let wlanIface = NetworkInterfaceInfo(name: "wlan0", proto: "none", zone: nil, isVPN: false)
        XCTAssertEqual(wlanIface.kind, .other) // NOT .lan, NOT .wan

        let wlanWanZone = NetworkInterfaceInfo(name: "wlan0-sta", proto: "dhcp", zone: "wan", isVPN: false)
        XCTAssertEqual(wlanWanZone.kind, .wan)

        let wanSubstrLanZone = NetworkInterfaceInfo(name: "wan_backup", proto: "static", zone: "lan", isVPN: false)
        XCTAssertEqual(wanSubstrLanZone.kind, .lan)

        let lanSubstrOther = NetworkInterfaceInfo(name: "lan_switch", proto: "none", zone: "custom_switch", isVPN: false)
        XCTAssertEqual(lanSubstrOther.kind, .other)

        // 5. InterfaceProtection defaults and custom values
        let defaultProt = InterfaceProtection()
        XCTAssertFalse(defaultProt.isActiveSession)
        XCTAssertFalse(defaultProt.isDefaultGateway)
        XCTAssertFalse(defaultProt.isSystemCore)
        XCTAssertTrue(defaultProt.canDown)
        XCTAssertTrue(defaultProt.canDelete)
        XCTAssertTrue(defaultProt.reasons.isEmpty)

        let protected = InterfaceProtection(
            isActiveSession: true,
            isDefaultGateway: true,
            isSystemCore: true,
            canDown: false,
            canDelete: false,
            reasons: [.activeSSHSession, .defaultGateway, .systemCore]
        )
        XCTAssertTrue(protected.isActiveSession)
        XCTAssertTrue(protected.isDefaultGateway)
        XCTAssertTrue(protected.isSystemCore)
        XCTAssertFalse(protected.canDown)
        XCTAssertFalse(protected.canDelete)
        XCTAssertEqual(protected.reasons, [.activeSSHSession, .defaultGateway, .systemCore])
        XCTAssertEqual(ProtectionReason.activeSSHSession.rawValue, "active_ssh_session")
        XCTAssertEqual(ProtectionReason.defaultGateway.rawValue, "default_gateway")
        XCTAssertEqual(ProtectionReason.systemCore.rawValue, "system_core")
        XCTAssertEqual(ProtectionReason.dhcpServer.rawValue, "dhcp_server")
    }

    func testLegacyModeMigrationInRouterStatus() {
        // 1. Router confirms migration: migrated_from=awg0 with empty force
        let sAwg0 = RouterStatus.parse("""
        migrated_from=awg0
        state=awg0
        force=
        default_dev=awg0
        vpns=awg0
        awg0_present=1
        awg0_hs_age=10
        probe_awg0_ok=1
        """)
        XCTAssertEqual(sAwg0.forcedMode, "")
        XCTAssertEqual(sAwg0.migratedFrom, "awg0")
        XCTAssertTrue(sAwg0.settled(for: .auto))

        // 2. Router confirms migration: migrated_from=awg1 with empty force
        let sAwg1 = RouterStatus.parse("""
        migrated_from=awg1
        state=awg1
        force=
        """)
        XCTAssertEqual(sAwg1.forcedMode, "")
        XCTAssertEqual(sAwg1.migratedFrom, "awg1")

        // 3. Unmigrated router reporting force=awg0 without migrated_from:
        // Client must NOT fake forcedMode="" or fabricate migratedFrom
        let sUnmigratedAwg0 = RouterStatus.parse("""
        state=awg0
        force=awg0
        """)
        XCTAssertEqual(sUnmigratedAwg0.forcedMode, "awg0")
        XCTAssertNil(sUnmigratedAwg0.migratedFrom)

        // 4. Unmigrated router reporting force=awg1 without migrated_from:
        let sUnmigratedAwg1 = RouterStatus.parse("""
        state=awg1
        force=awg1
        """)
        XCTAssertEqual(sUnmigratedAwg1.forcedMode, "awg1")
        XCTAssertNil(sUnmigratedAwg1.migratedFrom)

        // 5. force=direct -> remains direct, not migrated
        let sDirect = RouterStatus.parse("""
        state=direct
        force=direct
        """)
        XCTAssertEqual(sDirect.forcedMode, "direct")
        XCTAssertNil(sDirect.migratedFrom)

        // 6. force=wan -> remains wan, not migrated
        let sWan = RouterStatus.parse("""
        state=wan
        force=wan
        """)
        XCTAssertEqual(sWan.forcedMode, "wan")
        XCTAssertNil(sWan.migratedFrom)

        // 7. RouterSettings.parse parses migrated_from
        let settings = RouterSettings.parse("""
        mode=auto
        migrated_from=awg0
        """)
        XCTAssertEqual(settings.migratedFrom, "awg0")
        XCTAssertEqual(settings.mode, .auto)
    }

    func testWiFiAirRecommendationAndChannelCalculations() {
        // Frequency and channel calculations
        XCTAssertEqual(WiFiAir.frequency(1, band: "2g"), 2412)
        XCTAssertEqual(WiFiAir.frequency(6, band: "2g"), 2437)
        XCTAssertEqual(WiFiAir.frequency(11, band: "2g"), 2462)
        XCTAssertEqual(WiFiAir.frequency(14, band: "2g"), 2484)
        XCTAssertEqual(WiFiAir.frequency(36, band: "5g"), 5180)
        XCTAssertEqual(WiFiAir.frequency(40, band: "5g"), 5200)
        XCTAssertEqual(WiFiAir.frequency(52, band: "5g"), 5260)
        XCTAssertEqual(WiFiAir.frequency(149, band: "5g"), 5745)

        XCTAssertEqual(WiFiAir.channelNumber(2412), 1)
        XCTAssertEqual(WiFiAir.channelNumber(2437), 6)
        XCTAssertEqual(WiFiAir.channelNumber(2484), 14)
        XCTAssertEqual(WiFiAir.channelNumber(5180), 36)
        XCTAssertEqual(WiFiAir.channelNumber(5260), 52)
        XCTAssertEqual(WiFiAir.channelNumber(5745), 149)

        // Radio recommendation when current channel is clean
        let cleanChannels = [
            WiFiAir.Channel(number: 36, freq: 5180, maxPower: 20, disabled: false, noIR: false, dfs: false, dfsState: "", widths: [20]),
            WiFiAir.Channel(number: 40, freq: 5200, maxPower: 20, disabled: false, noIR: false, dfs: false, dfsState: "", widths: [20]),
            WiFiAir.Channel(number: 44, freq: 5220, maxPower: 20, disabled: false, noIR: false, dfs: false, dfsState: "", widths: [20]),
            WiFiAir.Channel(number: 48, freq: 5240, maxPower: 20, disabled: false, noIR: false, dfs: false, dfsState: "", widths: [20]),
            WiFiAir.Channel(number: 52, freq: 5260, maxPower: 20, disabled: false, noIR: false, dfs: false, dfsState: "", widths: [20]),
        ]
        let radioClean = WiFiAir.Radio(
            id: 1, iface: "wlan1", band: "5g", freq: 5180, channel: 36, width: 20,
            centerFreq: 5180, country: "US", noise: -95, load: nil,
            channels: cleanChannels, neighbours: [], survey: []
        )
        let recClean = radioClean.recommendation()
        XCTAssertNotNil(recClean)
        XCTAssertEqual(recClean?.channel, 36)
        XCTAssertTrue(recClean?.isCurrent == true)

        // Radio recommendation when current channel has heavy neighbor load
        let crowdedNeighbours = [
            WiFiAir.Neighbour(bssid: "aa:bb:cc:dd:ee:01", ssid: "Neighbor1", freq: 5180, signal: -45, primary: 36, width: 20, center: 36, seenMs: 100),
            WiFiAir.Neighbour(bssid: "aa:bb:cc:dd:ee:02", ssid: "Neighbor2", freq: 5180, signal: -50, primary: 36, width: 20, center: 36, seenMs: 100),
            WiFiAir.Neighbour(bssid: "aa:bb:cc:dd:ee:03", ssid: "Neighbor3", freq: 5200, signal: -55, primary: 40, width: 20, center: 40, seenMs: 100),
        ]
        let radioBusy = WiFiAir.Radio(
            id: 1, iface: "wlan1", band: "5g", freq: 5180, channel: 36, width: 20,
            centerFreq: 5180, country: "US", noise: -95,
            load: WiFiAir.Load(busy: 80, rx: 70, tx: 5, windowMs: 1000),
            channels: cleanChannels, neighbours: crowdedNeighbours, survey: []
        )
        let recBusy = radioBusy.recommendation()
        XCTAssertNotNil(recBusy)
        XCTAssertFalse(recBusy?.isCurrent == true)
        // Recommended channel should be one of the free channels (e.g. 44, 48, 52)
        XCTAssertTrue([44, 48, 52].contains(recBusy?.channel))

        // Chart bars verification
        let bars = radioBusy.chart()
        let bar36 = bars.first { $0.channel == 36 }
        let bar40 = bars.first { $0.channel == 40 }
        let barRec = bars.first { $0.channel == recBusy?.channel }

        XCTAssertNotNil(bar36)
        XCTAssertTrue(bar36?.isCurrent == true)
        XCTAssertFalse(bar36?.isRecommended == true)

        XCTAssertNotNil(bar40)
        XCTAssertFalse(bar40?.isCurrent == true)
        XCTAssertFalse(bar40?.isRecommended == true)
        XCTAssertTrue((bar40?.score ?? 0) > 0 || (bar40?.networks ?? 0) > 0)

        XCTAssertNotNil(barRec)
        XCTAssertFalse(barRec?.isCurrent == true)
        XCTAssertTrue(barRec?.isRecommended == true)
    }

    func testRoutingWithoutWatchdogFailoverToProviderAndSettledState() {
        // Issue #15: Routing works without external watchdog dependencies.
        // When all vpns fail or are stopped, failover to provider sets activePath = direct.
        let status = RouterStatus.parse("""
        state=direct
        default_dev=wan
        wan_dev=wan
        probe_age=10
        vpns=awg0
        awg0_present=0
        awg0_hs_age=-1
        awg0_probe=0
        probe_awg0_ok=0
        probe_ru=1
        wan_state=ok
        """)
        XCTAssertEqual(status.reading.shown, .direct("direct"))
        XCTAssertNil(status.reading.mismatchNote)
        XCTAssertTrue(status.isDirect)
        XCTAssertFalse(status.anyVPNAlive)
        // In auto mode, falling back to direct when no vpn is alive is considered settled:
        XCTAssertTrue(status.settled(for: .auto))
        XCTAssertEqual(status.glanceHeadline, "VPN отключён")
        XCTAssertEqual(status.pathTitle, "Напрямую, без VPN")
    }

    func testZapretCapabilityStatesAndAvailableModes() {
        // Issue #16: Disentangle capability (installed/notInstalled/unknown) from running state.
        // 1. CapabilityState enum properties
        XCTAssertTrue(CapabilityState.installed.isInstalled)
        XCTAssertFalse(CapabilityState.installed.isUnknown)
        XCTAssertEqual(CapabilityState.installed.boolValue, true)

        XCTAssertFalse(CapabilityState.notInstalled.isInstalled)
        XCTAssertFalse(CapabilityState.notInstalled.isUnknown)
        XCTAssertEqual(CapabilityState.notInstalled.boolValue, false)

        XCTAssertFalse(CapabilityState.unknown.isInstalled)
        XCTAssertTrue(CapabilityState.unknown.isUnknown)
        XCTAssertNil(CapabilityState.unknown.boolValue)

        // 2. RouterStatus.parse: all 5 states
        // Unknown / absent:
        let sUnknown = RouterStatus.parse("zapret=0")
        XCTAssertNil(sUnknown.zapretInstalled)
        XCTAssertEqual(sUnknown.zapretCapability, .unknown)
        XCTAssertFalse(sUnknown.zapretRunning)

        // Installed + stopped:
        let sStopped = RouterStatus.parse("zapret_installed=1\nzapret=0")
        XCTAssertEqual(sStopped.zapretInstalled, true)
        XCTAssertEqual(sStopped.zapretCapability, .installed)
        XCTAssertFalse(sStopped.zapretRunning)

        // Installed + running:
        let sRunning = RouterStatus.parse("zapret_installed=1\nzapret=1")
        XCTAssertEqual(sRunning.zapretInstalled, true)
        XCTAssertEqual(sRunning.zapretCapability, .installed)
        XCTAssertTrue(sRunning.zapretRunning)

        // Not installed:
        let sNotInstalled = RouterStatus.parse("zapret_installed=0\nzapret=0")
        XCTAssertEqual(sNotInstalled.zapretInstalled, false)
        XCTAssertEqual(sNotInstalled.zapretCapability, .notInstalled)
        XCTAssertFalse(sNotInstalled.zapretRunning)

        // Running without confirmed installation (must NOT infer installed from running):
        let sRogue = RouterStatus.parse("zapret=1")
        XCTAssertNil(sRogue.zapretInstalled)
        XCTAssertEqual(sRogue.zapretCapability, .unknown)
        XCTAssertTrue(sRogue.zapretRunning)

        // Explicitly not installed even if process is running:
        let sNotInstRunning = RouterStatus.parse("zapret_installed=0\nzapret=1")
        XCTAssertEqual(sNotInstRunning.zapretInstalled, false)
        XCTAssertEqual(sNotInstRunning.zapretCapability, .notInstalled)
        XCTAssertTrue(sNotInstRunning.zapretRunning)

        // 3. RouterSettings.parse: capability states
        let setUnknown = RouterSettings.parse("mode=auto")
        XCTAssertNil(setUnknown.zapretInstalled)
        XCTAssertEqual(setUnknown.zapretCapability, .unknown)

        let setInstalled = RouterSettings.parse("mode=auto\nzapret_installed=1")
        XCTAssertEqual(setInstalled.zapretInstalled, true)
        XCTAssertEqual(setInstalled.zapretCapability, .installed)

        let setNotInstalled = RouterSettings.parse("mode=auto\nzapret_installed=0")
        XCTAssertEqual(setNotInstalled.zapretInstalled, false)
        XCTAssertEqual(setNotInstalled.zapretCapability, .notInstalled)

        // 4. PathMode.availableModes
        // When unknown (nil): includes .wan so UI can show loading/disabled state without hiding
        XCTAssertEqual(PathMode.availableModes(zapretInstalled: nil), [.auto, .full, .direct, .wan])

        // When installed (true): includes .wan
        XCTAssertEqual(PathMode.availableModes(zapretInstalled: true), [.auto, .full, .direct, .wan])

        // When not installed (false): excludes .wan
        XCTAssertEqual(PathMode.availableModes(zapretInstalled: false), [.auto, .full, .direct])

        // When not installed (false) but current mode is .wan: preserves .wan
        XCTAssertEqual(PathMode.availableModes(zapretInstalled: false, current: .wan), [.auto, .full, .direct, .wan])

        // Default (omitted): preserves [.auto, .full, .direct]
        XCTAssertEqual(PathMode.availableModes(), [.auto, .full, .direct])
    }

    func testSavedKeyIsUnassignedReflectsActiveVPNs() {
        let unassigned = SavedKey(file: "a.conf", endpoint: "1.2.3.4:51820", address: "10.0.0.2/32", activeOn: [], modified: nil)
        let assigned = SavedKey(file: "b.conf", endpoint: "1.2.3.4:51820", address: "10.0.0.3/32", activeOn: ["awg0"], modified: nil)
        XCTAssertTrue(unassigned.isUnassigned)
        XCTAssertFalse(assigned.isUnassigned)
    }

    @MainActor
    func testDeleteKeyDetachesDirectlyOrAppliesReplacementBeforeDelete() async {
        let suite = "delete-key-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return XCTFail("Failed to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = RouterService(defaults: defaults)
        service.host = "delete-key-\(UUID().uuidString).invalid"
        service.connection = .connected

        var commands: [String] = []
        service.commandRunner = { _, command, _ in
            commands.append(command)
            if command.contains(" keys") { return SSHResult(code: 0, out: "", err: "") }
            if command.contains("iface-list") { return SSHResult(code: 0, out: "[]", err: "") }
            if command.contains("settings") { return SSHResult(code: 0, out: "mode=auto\n", err: "") }
            if command.contains("caps") { return SSHResult(code: 0, out: "", err: "") }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let spare = SavedKey(file: "spare.conf", endpoint: "198.51.100.2:443", address: "10.0.0.2/32", activeOn: ["awg1"], modified: nil)
        let replacement = SavedKey(file: "repl.conf", endpoint: "198.51.100.3:443", address: "10.0.0.3/32", activeOn: [], modified: nil)

        // 1) Delete without replacement -> calls delete-key directly and refreshes keys/interfaces/settings
        await service.deleteKey(spare)
        XCTAssertTrue(commands.contains { $0.contains("delete-key") && $0.contains("spare.conf") })
        XCTAssertFalse(commands.contains { $0.contains("apply-key") })
        XCTAssertTrue(commands.contains { $0.contains("iface-list") })

        // 2) Delete with replacement -> applies replacement first, then deletes old file
        commands.removeAll()
        await service.deleteKey(spare, replacement: replacement)
        guard let applyIdx = commands.firstIndex(where: { $0.contains("apply-key") && $0.contains("awg1") && $0.contains("repl.conf") }),
              let delIdx = commands.firstIndex(where: { $0.contains("delete-key") && $0.contains("spare.conf") }) else {
            return XCTFail("Expected apply-key followed by delete-key, got \(commands)")
        }
        XCTAssertLessThan(applyIdx, delIdx)
    }
}
