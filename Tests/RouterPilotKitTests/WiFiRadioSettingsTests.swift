import XCTest
@testable import RouterPilotKit

final class WiFiRadioSettingsTests: XCTestCase {
    func testParseReadsAdvancedUCIAndLiveStatus() {
        let text = """
        wifi0_on=1
        wifi0_band=5g
        wifi0_channel=36
        wifi0_ssid=Home
        wifi0_key=passphrase
        wifi0_enc=sae-mixed
        wifi0_clients=2
        wifi0_htmode=HE80
        wifi0_hidden=0
        wifi0_txpower=20
        wifi0_country=de
        wifi0_wmm=0
        wifi0_isolate=1
        wifi0_macfilter=allow
        wifi0_maclist=00:11:22:33:44:55 00-11-22-33-44-66
        wifi0_ieee80211r=1
        wifi0_ieee80211k=1
        wifi0_bss_transition=1
        wifi0_mobility_domain=4F57
        wifi0_ft_over_ds=1
        wifi0_ft_psk_generate_local=1
        wifi0_ieee80211w=2
        wifi0_disassoc_low_ack=0
        wifi0_mcast_to_ucast=1
        wifi0_noscan=1
        wifi0_htmodes=HE20 HE40 HE80 HE160
        wifi0_channels=36 40 44 48
        wifi0_dfs_channels=52 56
        wifi0_live_txpower=20
        wifi0_live_mode=AX
        wifi0_live_freq=5180
        wifi0_live_noise=-95
        """
        let radio = try! XCTUnwrap(RouterSettings.parse(text).radios.first)
        XCTAssertEqual(radio.country, "DE")
        XCTAssertFalse(radio.wmm)
        XCTAssertTrue(radio.isolate)
        XCTAssertEqual(radio.macfilter, "allow")
        XCTAssertEqual(radio.maclist, ["00:11:22:33:44:55", "00:11:22:33:44:66"])
        XCTAssertTrue(radio.ieee80211r)
        XCTAssertTrue(radio.ieee80211k)
        XCTAssertTrue(radio.bssTransition)
        XCTAssertEqual(radio.mobilityDomain, "4f57")
        XCTAssertEqual(radio.ieee80211w, "2")
        XCTAssertFalse(radio.disassocLowAck)
        XCTAssertTrue(radio.multicastToUnicast)
        XCTAssertTrue(radio.noscan)
        XCTAssertEqual(radio.dfsChannels, ["52", "56"])
        XCTAssertEqual(radio.liveTxPower, "20")
        XCTAssertEqual(radio.liveMode, "AX")
        XCTAssertEqual(radio.liveFreq, "5180")
        XCTAssertEqual(radio.liveNoise, "-95")
        XCTAssertTrue(radio.liveStatusLine.contains("5180"))
        XCTAssertTrue(radio.liveStatusLine.contains("20"))
    }

    func testMissingLiveReadingsStayUnknown() {
        let radio = WiFiRadio.parse(id: 0, kv: [
            "wifi0_on": "1",
            "wifi0_band": "2g",
            "wifi0_ssid": "Home",
        ])
        XCTAssertEqual(radio.liveStatusLine, "нет данных")
        XCTAssertTrue(radio.wmm)
        XCTAssertTrue(radio.disassocLowAck)
        XCTAssertEqual(radio.macfilter, "disable")
    }

    func testDFSChannelsStayHiddenUntilRequested() {
        var radio = WiFiRadio(
            id: 0, on: true, band: "5g", channel: "36", ssid: "Home",
            key: "passphrase", encryption: "psk2", clients: 0
        )
        radio.channels = ["36", "40", "44", "48"]
        radio.dfsChannels = ["52", "56"]
        XCTAssertFalse(radio.channelChoices(includeDFS: false).contains("52"))
        XCTAssertTrue(radio.channelChoices(includeDFS: true).contains("52"))
        radio.channel = "52"
        XCTAssertTrue(radio.channelChoices.contains("52"))
    }

    func testWidthCompatibilityRejects160OnHighChannels() {
        XCTAssertTrue(WiFiChannelPlan.supports(channel: "36", htmode: "HE160", band: "5g"))
        XCTAssertTrue(WiFiChannelPlan.supports(channel: "100", htmode: "HE160", band: "5g"))
        XCTAssertFalse(WiFiChannelPlan.supports(channel: "149", htmode: "HE160", band: "5g"))
        XCTAssertFalse(WiFiChannelPlan.supports(channel: "165", htmode: "HE80", band: "5g"))
        XCTAssertFalse(WiFiChannelPlan.supports(channel: "6", htmode: "HE80", band: "2g"))
        XCTAssertTrue(WiFiChannelPlan.supports(channel: "auto", htmode: "HE160", band: "5g"))
        XCTAssertNotNil(WiFiChannelPlan.warning(channel: "149", htmode: "HE160", band: "5g"))
        XCTAssertTrue(WiFiChannelPlan.isDFS(channel: "52", band: "5g"))
        XCTAssertFalse(WiFiChannelPlan.isDFS(channel: "36", band: "5g"))
    }

    func testMACAndCountryValidation() {
        XCTAssertEqual(WiFiMAC.normalize("00-11-22-33-44-55"), "00:11:22:33:44:55")
        XCTAssertNil(WiFiMAC.normalize("00:11:22"))
        XCTAssertTrue(WiFiCountry.isValidCode("RU"))
        XCTAssertTrue(WiFiCountry.isValidCode("00"))
        XCTAssertTrue(WiFiCountry.isValidCode(""))
        XCTAssertFalse(WiFiCountry.isValidCode("USA"))
        XCTAssertEqual(WiFiCountry.named("US").en, "United States")

        var radio = WiFiRadio(
            id: 0, on: true, band: "5g", channel: "149", ssid: "Home",
            key: "passphrase", encryption: "psk2", clients: 0, htmode: "HE160"
        )
        XCTAssertNotNil(WiFiValidator.problem(radio: radio))
        radio.htmode = "HE80"
        radio.country = "USA"
        XCTAssertEqual(WiFiValidator.problem(radio: radio), "Код страны должен состоять из двух латинских букв.")
        radio.country = "US"
        radio.ieee80211r = true
        radio.mobilityDomain = "xyz"
        XCTAssertEqual(WiFiValidator.problem(radio: radio), "Идентификатор группы роуминга — ровно 4 шестнадцатеричные цифры.")
        radio.mobilityDomain = "4f57"
        radio.macfilter = "allow"
        radio.maclist = ["not-a-mac"]
        XCTAssertEqual(WiFiValidator.problem(radio: radio), "В списке фильтра есть неверный MAC-адрес.")
        radio.maclist = ["00:11:22:33:44:55"]
        XCTAssertNil(WiFiValidator.problem(radio: radio))
    }

    func testChannelPlanFiltersByCountry() {
        XCTAssertEqual(WiFiChannelPlan.nonDFSChannels(country: "US", band: "2g"), (1...11).map(String.init))
        XCTAssertEqual(WiFiChannelPlan.nonDFSChannels(country: "CA", band: "2g").last, "11")
        XCTAssertEqual(WiFiChannelPlan.nonDFSChannels(country: "TW", band: "2g").last, "11")
        XCTAssertEqual(WiFiChannelPlan.nonDFSChannels(country: "DE", band: "2g").last, "13")
        XCTAssertEqual(WiFiChannelPlan.nonDFSChannels(country: "RU", band: "2g").last, "13")
        XCTAssertEqual(WiFiChannelPlan.nonDFSChannels(country: "JP", band: "2g").last, "14")
        XCTAssertEqual(WiFiChannelPlan.nonDFSChannels(country: "00", band: "2g").last, "11")

        let us5 = WiFiChannelPlan.nonDFSChannels(country: "US", band: "5g")
        XCTAssertTrue(us5.contains("36"))
        XCTAssertTrue(us5.contains("149"))
        XCTAssertTrue(us5.contains("165"))
        XCTAssertEqual(WiFiChannelPlan.dfsChannels(country: "US", band: "5g").last, "144")

        let eu5 = WiFiChannelPlan.nonDFSChannels(country: "DE", band: "5g")
        XCTAssertEqual(eu5, ["36", "40", "44", "48"])
        XCTAssertFalse(eu5.contains("149"))
        XCTAssertTrue(WiFiChannelPlan.dfsChannels(country: "DE", band: "5g").contains("140"))
        XCTAssertFalse(WiFiChannelPlan.dfsChannels(country: "DE", band: "5g").contains("144"))

        let ru5 = WiFiChannelPlan.nonDFSChannels(country: "RU", band: "5g")
        XCTAssertTrue(ru5.contains("149"))
        XCTAssertEqual(WiFiChannelPlan.dfsChannels(country: "RU", band: "5g"), ["52", "56", "60", "64", "132", "136", "140", "144"])
        XCTAssertFalse(WiFiChannelPlan.dfsChannels(country: "RU", band: "5g").contains("100"))

        XCTAssertTrue(WiFiChannelPlan.allows6GHz(country: "US"))
        XCTAssertFalse(WiFiChannelPlan.allows6GHz(country: "RU"))
        XCTAssertFalse(WiFiChannelPlan.nonDFSChannels(country: "US", band: "6g").isEmpty)
        XCTAssertTrue(WiFiChannelPlan.nonDFSChannels(country: "CN", band: "6g").isEmpty)

        for country in WiFiCountry.all {
            _ = WiFiChannelPlan.channels(country: country.code, band: "2g")
            _ = WiFiChannelPlan.channels(country: country.code, band: "5g")
            _ = WiFiChannelPlan.channels(country: country.code, band: "6g")
        }
    }

    func testChannelChoicesFollowDraftCountryBeforeApply() {
        var radio = WiFiRadio(
            id: 0, on: true, band: "5g", channel: "149", ssid: "Home",
            key: "passphrase", encryption: "psk2", clients: 0
        )
        radio.country = "US"
        radio.channels = ["36", "40", "44", "48", "149", "153", "157", "161", "165"]
        radio.dfsChannels = ["52", "56", "60", "64"]

        XCTAssertTrue(radio.channelChoices(includeDFS: false, reportedCountry: "US").contains("149"))
        XCTAssertFalse(radio.channelChoices(includeDFS: false, reportedCountry: "US").contains("52"))
        XCTAssertTrue(radio.channelChoices(includeDFS: true, reportedCountry: "US").contains("52"))

        radio.country = "DE"
        let euVisible = radio.channelChoices(includeDFS: false, reportedCountry: "US")
        XCTAssertFalse(euVisible.contains("149"))
        XCTAssertTrue(euVisible.contains("36"))
        XCTAssertFalse(radio.channelChoices(includeDFS: true, reportedCountry: "US").contains("149"))
        XCTAssertTrue(radio.channelChoices(includeDFS: true, reportedCountry: "US").contains("52"))
        XCTAssertTrue(radio.resetChannelIfUnavailable(reportedCountry: "US"))
        XCTAssertEqual(radio.channel, "auto")

        radio.country = "JP"
        radio.band = "2g"
        radio.channel = "14"
        radio.channels = []
        radio.dfsChannels = []
        XCTAssertTrue(radio.channelChoices(includeDFS: false, reportedCountry: "US").contains("14"))
        radio.country = "US"
        XCTAssertFalse(radio.channelChoices(includeDFS: false, reportedCountry: "JP").contains("14"))
        XCTAssertTrue(radio.resetChannelIfUnavailable(reportedCountry: "JP"))
        XCTAssertEqual(radio.channel, "auto")
    }

    func testSetWiFiBodyIncludesAdvancedKeysAndOmitsEmptyPassword() {
        var radio = WiFiRadio(
            id: 1, on: true, band: "5g", channel: "36", ssid: "Home",
            key: "", encryption: "psk2", clients: 0, htmode: "HE80", hidden: false, txpower: "20"
        )
        radio.country = "US"
        radio.wmm = false
        radio.isolate = true
        radio.macfilter = "deny"
        radio.maclist = ["00:11:22:33:44:55"]
        radio.ieee80211r = true
        radio.mobilityDomain = "4f57"
        radio.ieee80211w = "1"
        let body = radio.setWiFiBody()
        XCTAssertFalse(body.contains("key="))
        XCTAssertTrue(body.contains("country=US\n"))
        XCTAssertTrue(body.contains("wmm=0\n"))
        XCTAssertTrue(body.contains("isolate=1\n"))
        XCTAssertTrue(body.contains("macfilter=deny\n"))
        XCTAssertTrue(body.contains("maclist=00:11:22:33:44:55\n"))
        XCTAssertTrue(body.contains("ieee80211r=1\n"))
        XCTAssertTrue(body.contains("mobility_domain=4f57\n"))
        XCTAssertTrue(body.contains("ieee80211w=1\n"))
    }

    func testDFSAvailabilityAndSafeResetToAuto() {
        var radio2g = WiFiRadio(
            id: 0, on: true, band: "2g", channel: "6", ssid: "Home",
            key: "passphrase", encryption: "psk2", clients: 0
        )
        radio2g.country = "US"
        XCTAssertFalse(radio2g.hasDFSChannels(reportedCountry: "US"))
        XCTAssertTrue(radio2g.availableDFSChannels(reportedCountry: "US").isEmpty)

        var radio6g = WiFiRadio(
            id: 2, on: true, band: "6g", channel: "37", ssid: "Home6",
            key: "passphrase", encryption: "sae", clients: 0
        )
        radio6g.country = "US"
        XCTAssertFalse(radio6g.hasDFSChannels(reportedCountry: "US"))

        var radio5g = WiFiRadio(
            id: 1, on: true, band: "5g", channel: "52", ssid: "Home5",
            key: "passphrase", encryption: "sae-mixed", clients: 0
        )
        radio5g.country = "00"
        XCTAssertFalse(radio5g.hasDFSChannels(reportedCountry: "00"))

        radio5g.country = "RU"
        XCTAssertTrue(radio5g.hasDFSChannels(reportedCountry: "00"))
        XCTAssertEqual(
            WiFiChannelPlan.formatChannelSummary(radio5g.availableDFSChannels(reportedCountry: "00")),
            "52–64, 132–144"
        )
        XCTAssertEqual(WiFiChannelPlan.formatChannelSummary(["52", "56"]), "52, 56")

        XCTAssertTrue(radio5g.isDFSChannel("52", reportedCountry: "00"))
        XCTAssertTrue(radio5g.resetChannelIfDFS(reportedCountry: "00"))
        XCTAssertEqual(radio5g.channel, "auto")
        XCTAssertFalse(radio5g.resetChannelIfDFS(reportedCountry: "00"))

        radio5g.channel = "36"
        XCTAssertFalse(radio5g.resetChannelIfDFS(reportedCountry: "00"))
        XCTAssertEqual(radio5g.channel, "36")
    }

    func testNewWiFiGroupFootersAndDFSCopyHaveEnglishTranslations() {
        RouterPilotLocalization.withLocale(Locale(identifier: "en")) {
            XCTAssertEqual(L("Канал (включая DFS)"), "Channel (including DFS)")
            XCTAssertEqual(L("DFS-канал сброшен на «Автоматически»."), "DFS channel reset to Automatic.")
            XCTAssertEqual(L("Клиенты и совместимость"), "Clients and compatibility")
            XCTAssertEqual(L("Безопасность и доступ"), "Security and access")
            XCTAssertEqual(L("Защита служебных кадров (802.11w)"), "Management frame protection (802.11w)")
            let summary = "52–64"
            let dfsAdded = L("В список «Канал» добавлены DFS (\(4)): \(summary). После выбора такого канала роутер около минуты слушает радары.")
            XCTAssertTrue(dfsAdded.contains("Added 4 DFS channels"), "Got: \(dfsAdded)")
        }
    }

    func testMobileScreenBottomScrollClearanceIsComfortable() {
        XCTAssertGreaterThanOrEqual(MobileScreenMetrics.bottomScrollClearance, 44)
    }

    func testEmptyCachedPasswordDoesNotBlockNonPasswordEditsAndExplicitPasswordChangeValidates() {
        var radio = WiFiRadio(
            id: 1, on: true, band: "5g", channel: "36", ssid: "Home5",
            key: "", encryption: "sae-mixed", clients: 0, htmode: "HE80"
        )
        // Cached or hidden password stays empty: saving other settings must succeed without forcing a new password.
        XCTAssertNil(WiFiValidator.problem(radio: radio, newPassword: nil))
        XCTAssertFalse(radio.setWiFiBody().contains("key="))

        // Explicit password change requires a valid password.
        XCTAssertEqual(WiFiValidator.problem(radio: radio, newPassword: ""), "Пароль короче 8 символов.")
        XCTAssertEqual(WiFiValidator.problem(radio: radio, newPassword: "short"), "Пароль короче 8 символов.")
        XCTAssertNil(WiFiValidator.problem(radio: radio, newPassword: "newPass123"))

        radio.key = "newPass123"
        XCTAssertTrue(radio.setWiFiBody().contains("key=newPass123\n"))

        RouterPilotLocalization.withLocale(Locale(identifier: "en")) {
            XCTAssertEqual(L("Изменить пароль"), "Change password")
            XCTAssertEqual(L("Не менять"), "Keep current")
        }
    }
}
