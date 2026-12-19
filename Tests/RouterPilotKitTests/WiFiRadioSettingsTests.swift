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
}
