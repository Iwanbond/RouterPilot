import Foundation

/// Regulatory country used by the Wi‑Fi driver. Names stay in the catalog so
/// the picker can show a human region without adding a localization key per
/// country.
struct WiFiCountry: Identifiable, Hashable {
    let code: String
    let ru: String
    let en: String
    var id: String { code }

    var title: String {
        let name = RouterPilotLocalization.isEnglish ? en : ru
        return code.isEmpty ? name : "\(name) (\(code))"
    }

    static let driverDefault = WiFiCountry(code: "", ru: "Как задано драйвером", en: "Driver default")

    static let all: [WiFiCountry] = [
        driverDefault,
        .init(code: "00", ru: "Весь мир", en: "World"),
        .init(code: "AE", ru: "ОАЭ", en: "United Arab Emirates"),
        .init(code: "AM", ru: "Армения", en: "Armenia"),
        .init(code: "AR", ru: "Аргентина", en: "Argentina"),
        .init(code: "AT", ru: "Австрия", en: "Austria"),
        .init(code: "AU", ru: "Австралия", en: "Australia"),
        .init(code: "AZ", ru: "Азербайджан", en: "Azerbaijan"),
        .init(code: "BE", ru: "Бельгия", en: "Belgium"),
        .init(code: "BG", ru: "Болгария", en: "Bulgaria"),
        .init(code: "BR", ru: "Бразилия", en: "Brazil"),
        .init(code: "BY", ru: "Беларусь", en: "Belarus"),
        .init(code: "CA", ru: "Канада", en: "Canada"),
        .init(code: "CH", ru: "Швейцария", en: "Switzerland"),
        .init(code: "CL", ru: "Чили", en: "Chile"),
        .init(code: "CN", ru: "Китай", en: "China"),
        .init(code: "CO", ru: "Колумбия", en: "Colombia"),
        .init(code: "CY", ru: "Кипр", en: "Cyprus"),
        .init(code: "CZ", ru: "Чехия", en: "Czechia"),
        .init(code: "DE", ru: "Германия", en: "Germany"),
        .init(code: "DK", ru: "Дания", en: "Denmark"),
        .init(code: "EE", ru: "Эстония", en: "Estonia"),
        .init(code: "EG", ru: "Египет", en: "Egypt"),
        .init(code: "ES", ru: "Испания", en: "Spain"),
        .init(code: "FI", ru: "Финляндия", en: "Finland"),
        .init(code: "FR", ru: "Франция", en: "France"),
        .init(code: "GB", ru: "Великобритания", en: "United Kingdom"),
        .init(code: "GE", ru: "Грузия", en: "Georgia"),
        .init(code: "GR", ru: "Греция", en: "Greece"),
        .init(code: "HK", ru: "Гонконг", en: "Hong Kong"),
        .init(code: "HR", ru: "Хорватия", en: "Croatia"),
        .init(code: "HU", ru: "Венгрия", en: "Hungary"),
        .init(code: "ID", ru: "Индонезия", en: "Indonesia"),
        .init(code: "IE", ru: "Ирландия", en: "Ireland"),
        .init(code: "IL", ru: "Израиль", en: "Israel"),
        .init(code: "IN", ru: "Индия", en: "India"),
        .init(code: "IS", ru: "Исландия", en: "Iceland"),
        .init(code: "IT", ru: "Италия", en: "Italy"),
        .init(code: "JP", ru: "Япония", en: "Japan"),
        .init(code: "KG", ru: "Кыргызстан", en: "Kyrgyzstan"),
        .init(code: "KR", ru: "Республика Корея", en: "South Korea"),
        .init(code: "KZ", ru: "Казахстан", en: "Kazakhstan"),
        .init(code: "LT", ru: "Литва", en: "Lithuania"),
        .init(code: "LU", ru: "Люксембург", en: "Luxembourg"),
        .init(code: "LV", ru: "Латвия", en: "Latvia"),
        .init(code: "MD", ru: "Молдова", en: "Moldova"),
        .init(code: "MX", ru: "Мексика", en: "Mexico"),
        .init(code: "MY", ru: "Малайзия", en: "Malaysia"),
        .init(code: "NL", ru: "Нидерланды", en: "Netherlands"),
        .init(code: "NO", ru: "Норвегия", en: "Norway"),
        .init(code: "NZ", ru: "Новая Зеландия", en: "New Zealand"),
        .init(code: "PH", ru: "Филиппины", en: "Philippines"),
        .init(code: "PL", ru: "Польша", en: "Poland"),
        .init(code: "PT", ru: "Португалия", en: "Portugal"),
        .init(code: "RO", ru: "Румыния", en: "Romania"),
        .init(code: "RS", ru: "Сербия", en: "Serbia"),
        .init(code: "RU", ru: "Россия", en: "Russia"),
        .init(code: "SA", ru: "Саудовская Аравия", en: "Saudi Arabia"),
        .init(code: "SE", ru: "Швеция", en: "Sweden"),
        .init(code: "SG", ru: "Сингапур", en: "Singapore"),
        .init(code: "SI", ru: "Словения", en: "Slovenia"),
        .init(code: "SK", ru: "Словакия", en: "Slovakia"),
        .init(code: "TH", ru: "Таиланд", en: "Thailand"),
        .init(code: "TR", ru: "Турция", en: "Türkiye"),
        .init(code: "TW", ru: "Тайвань", en: "Taiwan"),
        .init(code: "UA", ru: "Украина", en: "Ukraine"),
        .init(code: "US", ru: "США", en: "United States"),
        .init(code: "UZ", ru: "Узбекистан", en: "Uzbekistan"),
        .init(code: "VN", ru: "Вьетнам", en: "Vietnam"),
        .init(code: "ZA", ru: "ЮАР", en: "South Africa"),
    ]

    static func named(_ code: String) -> WiFiCountry {
        let key = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return all.first { $0.code == key } ?? WiFiCountry(code: key, ru: key, en: key)
    }

    static func isValidCode(_ code: String) -> Bool {
        if code.isEmpty { return true }
        let key = code.uppercased()
        if key == "00" { return true }
        return key.count == 2 && key.unicodeScalars.allSatisfy { CharacterSet.uppercaseLetters.contains($0) }
    }
}

enum WiFiMAC {
    static func normalize(_ raw: String) -> String? {
        let hex = raw.lowercased().filter(\.isHexDigit)
        guard hex.count == 12 else { return nil }
        var parts: [String] = []
        var idx = hex.startIndex
        for _ in 0..<6 {
            let next = hex.index(idx, offsetBy: 2)
            parts.append(String(hex[idx..<next]))
            idx = next
        }
        return parts.joined(separator: ":")
    }

    static func parseList(_ raw: String) -> [String] {
        raw.split { $0.isWhitespace || $0 == "," || $0 == ";" }
            .compactMap { normalize(String($0)) }
    }
}

/// Channel, DFS and width rules used by the Wi‑Fi card and unit tests.
enum WiFiChannelPlan {
    static let dfs5: Set<Int> = [52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144]

    /// Regulatory region used to pick default channels before the driver
    /// reports the live list for a newly chosen country.
    enum Region: String {
        case world, fcc, etsi, russia, japan, china, india, israel, indonesia
    }

    static func region(for country: String) -> Region {
        switch country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "", "00": return .world
        case "US", "CA", "TW", "MX", "AU", "NZ", "KR", "BR", "AR", "CL", "CO",
             "HK", "MY", "SG", "PH", "TH", "SA", "AE":
            return .fcc
        case "JP": return .japan
        case "CN": return .china
        case "RU", "BY", "KZ", "UZ", "KG": return .russia
        case "IN": return .india
        case "IL": return .israel
        case "ID": return .indonesia
        default: return .etsi
        }
    }

    static func allows6GHz(country: String) -> Bool {
        sixGHzPSC(country: country).isEmpty == false
    }

    static func nonDFSChannels(country: String, band: String) -> [String] {
        channels(country: country, band: band).nonDFS.map(String.init)
    }

    static func dfsChannels(country: String, band: String) -> [String] {
        channels(country: country, band: band).dfs.map(String.init)
    }

    static func allowedChannels(country: String, band: String, includeDFS: Bool) -> [String] {
        let plan = channels(country: country, band: band)
        let list = includeDFS ? plan.nonDFS + plan.dfs : plan.nonDFS
        return list.map(String.init)
    }

    static func channels(country: String, band: String) -> (nonDFS: [Int], dfs: [Int]) {
        let region = region(for: country)
        switch band {
        case "2g":
            switch region {
            case .world, .fcc: return (Array(1...11), [])
            case .japan: return (Array(1...14), [])
            default: return (Array(1...13), [])
            }
        case "6g":
            return (sixGHzPSC(country: country), [])
        default:
            return fiveGHz(region)
        }
    }

    static func isDFS(channel: String, band: String) -> Bool {
        guard let n = Int(channel) else { return false }
        if band == "6g" { return false }
        return dfs5.contains(n)
    }

    static func isDFS(channel: String, band: String, country: String) -> Bool {
        dfsChannels(country: country, band: band).contains(channel)
    }

    static func widthMHz(_ htmode: String) -> Int? {
        let digits = htmode.drop { !$0.isNumber }
        return Int(digits)
    }

    /// Whether `htmode` can run on `channel` for this band. Auto channel is
    /// always accepted: the driver picks a legal combination.
    static func supports(channel: String, htmode: String, band: String) -> Bool {
        guard let width = widthMHz(htmode) else { return true }
        if channel.isEmpty || channel == "auto" { return true }
        guard let ch = Int(channel) else { return false }
        if band == "2g" {
            if width > 40 { return false }
            if width == 40 { return (1...13).contains(ch) }
            return (1...14).contains(ch)
        }
        if band == "6g" {
            return width <= 320
        }
        switch width {
        case 20:
            return true
        case 40:
            return fiveGHz40.contains(ch)
        case 80:
            return fiveGHz80.contains(ch)
        case 160:
            return fiveGHz160.contains(ch)
        default:
            return width <= 40
        }
    }

    static func warning(channel: String, htmode: String, band: String) -> String? {
        if supports(channel: channel, htmode: htmode, band: band) { return nil }
        let mhz = widthMHz(htmode).map(String.init) ?? htmode
        if band == "2g", (widthMHz(htmode) ?? 0) > 40 {
            return L("На 2,4 ГГц ширина \(mhz) МГц недоступна. Выберите 20 или 40 МГц.")
        }
        if (widthMHz(htmode) ?? 0) >= 160 {
            return L("Канал \(channel) не поддерживает ширину \(mhz) МГц. Для 160 МГц нужны каналы 36–64 или 100–128.")
        }
        return L("Канал \(channel) не сочетается с шириной \(mhz) МГц. Выберите другую ширину или канал.")
    }

    /// Formats a sorted list of channel numbers into compact ranges (e.g. `52–64, 100–144`)
    /// so DFS feedback stays short and scannable on narrow screens.
    static func formatChannelSummary(_ channels: [String]) -> String {
        let nums = Array(Set(channels.compactMap(Int.init))).sorted()
        guard !nums.isEmpty else { return channels.joined(separator: ", ") }
        var groups: [[Int]] = []
        for n in nums {
            if let last = groups.last?.last, n - last == 4 {
                groups[groups.count - 1].append(n)
            } else {
                groups.append([n])
            }
        }
        return groups.map { group in
            if group.count >= 3, let first = group.first, let last = group.last {
                return "\(first)–\(last)"
            }
            return group.map(String.init).joined(separator: ", ")
        }.joined(separator: ", ")
    }

    private static let fiveGHz40: Set<Int> = [
        36, 40, 44, 48, 52, 56, 60, 64,
        100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144,
        149, 153, 157, 161,
    ]
    private static let fiveGHz80: Set<Int> = [
        36, 40, 44, 48, 52, 56, 60, 64,
        100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144,
        149, 153, 157, 161,
    ]
    private static let fiveGHz160: Set<Int> = [
        36, 40, 44, 48, 52, 56, 60, 64,
        100, 104, 108, 112, 116, 120, 124, 128,
    ]

    private static let unii1 = [36, 40, 44, 48]
    private static let unii3 = [149, 153, 157, 161, 165]
    private static let dfsUNII2A = [52, 56, 60, 64]
    private static let dfsUNII2C = [100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144]
    private static let dfsUNII2CNo144 = [100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140]
    private static let dfsRussia = [132, 136, 140, 144]

    private static func fiveGHz(_ region: Region) -> (nonDFS: [Int], dfs: [Int]) {
        switch region {
        case .world:
            return (unii1, [])
        case .fcc:
            return (unii1 + unii3, dfsUNII2A + dfsUNII2C)
        case .etsi:
            return (unii1, dfsUNII2A + dfsUNII2CNo144)
        case .russia:
            return (unii1 + unii3, dfsUNII2A + dfsRussia)
        case .japan:
            return (unii1, dfsUNII2A + dfsUNII2C)
        case .china:
            return (unii1 + unii3, dfsUNII2A)
        case .india:
            return (unii1 + unii3, dfsUNII2A)
        case .israel:
            return (unii1 + unii3, dfsUNII2A)
        case .indonesia:
            return (unii1 + [149, 153, 157, 161], dfsUNII2A)
        }
    }

    /// Preferred Scanning Channels. Empty when the regulatory domain has not
    /// opened 6 GHz for Wi‑Fi.
    private static func sixGHzPSC(country: String) -> [Int] {
        let code = country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let full = [5, 21, 37, 53, 69, 85, 101, 117, 133, 149, 165, 181, 197, 213, 229]
        let lower = [5, 21, 37, 53, 69, 85]
        switch code {
        case "US", "CA", "KR", "BR", "AU", "NZ", "SA", "AE", "TW", "HK", "SG", "MY":
            return full
        case "JP":
            return lower
        case "AT", "BE", "BG", "CH", "CY", "CZ", "DE", "DK", "EE", "ES", "FI",
             "FR", "GB", "GR", "HR", "HU", "IE", "IS", "IT", "LT", "LU", "LV",
             "NL", "NO", "PL", "PT", "RO", "SE", "SI", "SK":
            return lower
        default:
            return []
        }
    }
}

extension WiFiRadio {
    static func uciFlag(_ value: String?, defaultOn: Bool) -> Bool {
        guard let value, !value.isEmpty else { return defaultOn }
        return value == "1"
    }

    static func parse(id: Int, kv: [String: String]) -> WiFiRadio {
        WiFiRadio(
            id: id,
            on: kv["wifi\(id)_on"] != "0",
            band: kv["wifi\(id)_band"] ?? "",
            channel: kv["wifi\(id)_channel"] ?? "",
            ssid: kv["wifi\(id)_ssid"] ?? "",
            key: kv["wifi\(id)_key"] ?? "",
            encryption: kv["wifi\(id)_enc"] ?? "",
            clients: Int(kv["wifi\(id)_clients"] ?? "") ?? 0,
            htmode: kv["wifi\(id)_htmode"] ?? "",
            hidden: kv["wifi\(id)_hidden"] == "1",
            txpower: kv["wifi\(id)_txpower"] ?? "",
            htmodes: (kv["wifi\(id)_htmodes"] ?? "").split(separator: " ").map(String.init),
            channels: (kv["wifi\(id)_channels"] ?? "").split(separator: " ").map(String.init),
            country: (kv["wifi\(id)_country"] ?? "").uppercased(),
            wmm: uciFlag(kv["wifi\(id)_wmm"], defaultOn: true),
            isolate: kv["wifi\(id)_isolate"] == "1",
            macfilter: {
                let raw = (kv["wifi\(id)_macfilter"] ?? "").lowercased()
                return (raw == "allow" || raw == "deny") ? raw : "disable"
            }(),
            maclist: WiFiMAC.parseList(kv["wifi\(id)_maclist"] ?? ""),
            ieee80211r: kv["wifi\(id)_ieee80211r"] == "1",
            ieee80211k: kv["wifi\(id)_ieee80211k"] == "1",
            bssTransition: kv["wifi\(id)_bss_transition"] == "1",
            mobilityDomain: (kv["wifi\(id)_mobility_domain"] ?? "").lowercased(),
            ftOverDS: kv["wifi\(id)_ft_over_ds"] == "1",
            ftPSKGenerateLocal: uciFlag(kv["wifi\(id)_ft_psk_generate_local"], defaultOn: true),
            ieee80211w: kv["wifi\(id)_ieee80211w"] ?? "",
            disassocLowAck: uciFlag(kv["wifi\(id)_disassoc_low_ack"], defaultOn: true),
            multicastToUnicast: kv["wifi\(id)_mcast_to_ucast"] == "1",
            noscan: kv["wifi\(id)_noscan"] == "1",
            dfsChannels: (kv["wifi\(id)_dfs_channels"] ?? "").split(separator: " ").map(String.init),
            liveTxPower: kv["wifi\(id)_live_txpower"] ?? "",
            liveMode: kv["wifi\(id)_live_mode"] ?? "",
            liveFreq: kv["wifi\(id)_live_freq"] ?? "",
            liveNoise: kv["wifi\(id)_live_noise"] ?? ""
        )
    }

    /// Channels shown in the picker. DFS stays hidden until the user asks,
    /// except when the radio is already sitting on a DFS channel.
    /// When `reportedCountry` matches `country` and the driver listed channels,
    /// those live lists win. After a country change the regulatory table for
    /// the newly chosen country is used immediately.
    func channelChoices(includeDFS: Bool, reportedCountry: String? = nil) -> [String] {
        let reported = (reportedCountry ?? country).uppercased()
        let selected = country.uppercased()
        let driverAvailable = !channels.isEmpty || !dfsChannels.isEmpty
        var list: [String]
        var dfs: [String]
        if selected == reported, driverAvailable {
            list = channels
            dfs = dfsChannels
            if list.isEmpty { list = WiFiChannelPlan.nonDFSChannels(country: selected, band: band) }
            if dfs.isEmpty { dfs = WiFiChannelPlan.dfsChannels(country: selected, band: band) }
        } else {
            list = WiFiChannelPlan.nonDFSChannels(country: selected, band: band)
            dfs = WiFiChannelPlan.dfsChannels(country: selected, band: band)
        }
        if includeDFS {
            for c in dfs where !list.contains(c) { list.append(c) }
        }
        list.sort { (Int($0) ?? 0) < (Int($1) ?? 0) }
        if selected == reported, channel != "auto", !channel.isEmpty, !list.contains(channel) {
            list.insert(channel, at: 0)
        }
        return list
    }

    /// DFS channels available for the current band and selected country.
    /// Empty for 2.4 GHz, 6 GHz, and regulatory domains without DFS channels.
    func availableDFSChannels(reportedCountry: String? = nil) -> [String] {
        guard band != "2g", band != "6g" else { return [] }
        let reported = (reportedCountry ?? country).uppercased()
        let selected = country.uppercased()
        let driverAvailable = !channels.isEmpty || !dfsChannels.isEmpty
        let dfs: [String]
        if selected == reported, driverAvailable {
            dfs = dfsChannels.isEmpty
                ? WiFiChannelPlan.dfsChannels(country: selected, band: band)
                : dfsChannels
        } else {
            dfs = WiFiChannelPlan.dfsChannels(country: selected, band: band)
        }
        return Array(Set(dfs)).sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
    }

    func hasDFSChannels(reportedCountry: String? = nil) -> Bool {
        !availableDFSChannels(reportedCountry: reportedCountry).isEmpty
    }

    func isDFSChannel(_ ch: String, reportedCountry: String? = nil) -> Bool {
        guard ch != "auto", !ch.isEmpty else { return false }
        if availableDFSChannels(reportedCountry: reportedCountry).contains(ch) {
            return true
        }
        return WiFiChannelPlan.isDFS(channel: ch, band: band, country: country)
            || WiFiChannelPlan.isDFS(channel: ch, band: band)
    }

    /// When DFS channels are hidden, reset a selected DFS channel safely to `auto`.
    @discardableResult
    mutating func resetChannelIfDFS(reportedCountry: String? = nil) -> Bool {
        guard isDFSChannel(channel, reportedCountry: reportedCountry) else { return false }
        channel = "auto"
        return true
    }

    /// After a country change, drop a fixed channel the new domain does not allow.
    @discardableResult
    mutating func resetChannelIfUnavailable(reportedCountry: String) -> Bool {
        guard channel != "auto", !channel.isEmpty else { return false }
        let allowed = channelChoices(includeDFS: true, reportedCountry: reportedCountry)
        guard !allowed.contains(channel) else { return false }
        channel = "auto"
        return true
    }

    var currentChannelIsDFS: Bool {
        WiFiChannelPlan.isDFS(channel: channel, band: band) || dfsChannels.contains(channel)
    }

    var liveStatusLine: String {
        var parts: [String] = []
        if !liveMode.isEmpty { parts.append(liveModeTitle) }
        if !liveFreq.isEmpty { parts.append(L("\(liveFreq) МГц")) }
        if !liveTxPower.isEmpty { parts.append(L("\(liveTxPower) дБм")) }
        if !liveNoise.isEmpty { parts.append(L("шум \(liveNoise) дБм")) }
        return parts.isEmpty ? L("нет данных") : parts.joined(separator: " · ")
    }

    var liveModeTitle: String {
        switch liveMode.uppercased() {
        case "BE": return L("Wi‑Fi 7 (BE)")
        case "AX": return L("Wi‑Fi 6 (AX)")
        case "AC": return L("Wi‑Fi 5 (AC)")
        case "N": return L("Wi‑Fi 4 (N)")
        case "G": return "802.11g"
        case "A": return "802.11a"
        default: return liveMode
        }
    }

    /// Stdin payload for `set-wifi`. Missing keys keep the current UCI value
    /// on older helpers; this app always sends the expanded set.
    func setWiFiBody() -> String {
        var body = "on=\(on ? 1 : 0)\n"
        body += "ssid=\(ssid)\n"
        if !key.isEmpty { body += "key=\(key)\n" }
        if !channel.isEmpty { body += "channel=\(channel)\n" }
        if !htmode.isEmpty { body += "htmode=\(htmode)\n" }
        if !encryption.isEmpty { body += "encryption=\(encryption)\n" }
        body += "hidden=\(hidden ? 1 : 0)\n"
        body += "txpower=\(txpower)\n"
        body += "country=\(country)\n"
        body += "wmm=\(wmm ? 1 : 0)\n"
        body += "isolate=\(isolate ? 1 : 0)\n"
        body += "macfilter=\(macfilter.isEmpty ? "disable" : macfilter)\n"
        body += "maclist=\(maclist.joined(separator: " "))\n"
        body += "ieee80211r=\(ieee80211r ? 1 : 0)\n"
        body += "ieee80211k=\(ieee80211k ? 1 : 0)\n"
        body += "bss_transition=\(bssTransition ? 1 : 0)\n"
        body += "mobility_domain=\(mobilityDomain)\n"
        body += "ft_over_ds=\(ftOverDS ? 1 : 0)\n"
        body += "ft_psk_generate_local=\(ftPSKGenerateLocal ? 1 : 0)\n"
        body += "ieee80211w=\(ieee80211w)\n"
        body += "disassoc_low_ack=\(disassocLowAck ? 1 : 0)\n"
        body += "multicast_to_unicast=\(multicastToUnicast ? 1 : 0)\n"
        body += "noscan=\(noscan ? 1 : 0)\n"
        return body
    }
}
