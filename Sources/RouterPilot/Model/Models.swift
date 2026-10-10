import Foundation

struct TunnelStatus: Identifiable {
    let id: String
    let role: String
    let present: Bool
    let endpoint: String
    let address: String
    let handshakeAge: Int?
    let probeOK: Bool
    let rx: String
    let tx: String

    /// Alive means a fresh handshake and an answering probe — the same test
    /// the watchdog on the router uses.
    var alive: Bool {
        guard let age = handshakeAge else { return false }
        return age < 180 && probeOK
    }

    var handshakeText: String {
        guard let age = handshakeAge else { return "рукопожатия не было" }
        return "рукопожатие \(Format.age(age)) назад"
    }
}

struct RouterStatus {
    var hostname = ""
    var uptimeSeconds = 0
    var memAvailKB = 0
    var tempC: Int?
    var activePath = "awg0"
    /// Non-empty when the user pinned the path by hand (awg0 | awg1 | wan).
    var forcedMode = ""
    var defaultDevice = ""
    var watchdogRunning = false
    var zapretRunning = false
    var dnsServers: [String] = []
    var exitIP = ""
    var ruReachable = false
    var tunnels: [TunnelStatus] = []

    var pathTitle: String {
        switch activePath {
        case "awg0": return "Основной туннель"
        case "awg1": return "Запасной туннель"
        case "wan": return "Напрямую, без VPN"
        default: return activePath
        }
    }

    static func parse(_ text: String) -> RouterStatus {
        var kv: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        var s = RouterStatus()
        s.hostname = kv["hostname"] ?? ""
        s.uptimeSeconds = Int(kv["uptime_s"] ?? "") ?? 0
        s.memAvailKB = Int(kv["mem_avail_kb"] ?? "") ?? 0
        if let mc = Int(kv["temp_mc"] ?? "") { s.tempC = mc / 1000 }
        s.activePath = kv["state"].flatMap { $0.isEmpty ? nil : $0 } ?? "awg0"
        s.forcedMode = kv["force"] ?? ""
        s.defaultDevice = kv["default_dev"] ?? ""
        s.watchdogRunning = (Int(kv["watchdog"] ?? "") ?? 0) > 0
        s.zapretRunning = (Int(kv["zapret"] ?? "") ?? 0) > 0
        s.dnsServers = (kv["dns"] ?? "").split(separator: " ").map(String.init)
        s.exitIP = kv["exit_ip"] ?? ""
        s.ruReachable = kv["ru_probe"] == "1"
        for (dev, role) in [("awg0", "Основной"), ("awg1", "Запасной")] {
            let present = kv["\(dev)_present"] == "1"
            let ageRaw = Int(kv["\(dev)_hs_age"] ?? "") ?? -1
            s.tunnels.append(TunnelStatus(
                id: dev,
                role: role,
                present: present,
                endpoint: kv["\(dev)_endpoint"] ?? "",
                address: kv["\(dev)_addr"] ?? "",
                handshakeAge: ageRaw >= 0 ? ageRaw : nil,
                probeOK: kv["\(dev)_probe"] == "1",
                rx: kv["\(dev)_rx"] ?? "",
                tx: kv["\(dev)_tx"] ?? ""
            ))
        }
        return s
    }
}

struct LANDevice: Identifiable, Hashable {
    var id: String { ip }
    let ip: String
    let mac: String
    var name: String
    var bypass: Bool

    var displayName: String { name.isEmpty || name == "*" ? "Без имени" : name }

    static func parse(_ text: String) -> [LANDevice] {
        var byIP: [String: LANDevice] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 4, !f[0].isEmpty else { continue }
            let d = LANDevice(ip: f[0], mac: f[1], name: f[2], bypass: f[3] == "1")
            if let existing = byIP[f[0]] {
                // Prefer the entry that carries a name.
                if existing.displayName == "Без имени", d.displayName != "Без имени" {
                    byIP[f[0]] = LANDevice(ip: d.ip, mac: d.mac.isEmpty ? existing.mac : d.mac, name: d.name, bypass: existing.bypass || d.bypass)
                }
            } else {
                byIP[f[0]] = d
            }
        }
        return byIP.values.sorted { lhs, rhs in
            lastOctet(lhs.ip) < lastOctet(rhs.ip)
        }
    }

    private static func lastOctet(_ ip: String) -> Int {
        Int(ip.split(separator: ".").last ?? "") ?? 0
    }
}

/// How the router chooses the path. `auto` = the watchdog decides.
enum PathMode: String, CaseIterable, Identifiable {
    case auto, awg0, awg1, wan
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Автоматически"
        case .awg0: return "Только основной туннель"
        case .awg1: return "Только запасной туннель"
        case .wan: return "Без VPN"
        }
    }

    var detail: String {
        switch self {
        case .auto: return "Сторож сам выбирает: основной, если жив; иначе запасной; если оба молчат — напрямую с zapret."
        case .awg0: return "Держать основной туннель, даже если он не отвечает. Сторож не переключает."
        case .awg1: return "Держать запасной туннель, даже если он не отвечает. Сторож не переключает."
        case .wan: return "Весь трафик напрямую через провайдера, zapret включён. Туннели не используются."
        }
    }
}

struct WiFiRadio: Identifiable, Equatable {
    let id: Int
    var on: Bool
    var band: String
    var channel: String
    var ssid: String
    var key: String
    var encryption: String
    var clients: Int

    var bandTitle: String {
        switch band {
        case "2g": return "2,4 ГГц"
        case "5g": return "5 ГГц"
        case "6g": return "6 ГГц"
        default: return band
        }
    }
}

struct TimeZoneChoice: Identifiable, Hashable {
    let zonename: String
    let tz: String
    let title: String
    var id: String { zonename }

    static let common: [TimeZoneChoice] = [
        .init(zonename: "Europe/Kaliningrad", tz: "EET-2", title: "Калининград (UTC+2)"),
        .init(zonename: "Europe/Moscow", tz: "MSK-3", title: "Москва (UTC+3)"),
        .init(zonename: "Europe/Samara", tz: "<+04>-4", title: "Самара (UTC+4)"),
        .init(zonename: "Asia/Yekaterinburg", tz: "<+05>-5", title: "Екатеринбург (UTC+5)"),
        .init(zonename: "Asia/Omsk", tz: "<+06>-6", title: "Омск (UTC+6)"),
        .init(zonename: "Asia/Krasnoyarsk", tz: "<+07>-7", title: "Красноярск (UTC+7)"),
        .init(zonename: "Asia/Irkutsk", tz: "<+08>-8", title: "Иркутск (UTC+8)"),
        .init(zonename: "Asia/Yakutsk", tz: "<+09>-9", title: "Якутск (UTC+9)"),
        .init(zonename: "Asia/Vladivostok", tz: "<+10>-10", title: "Владивосток (UTC+10)"),
        .init(zonename: "Asia/Magadan", tz: "<+11>-11", title: "Магадан (UTC+11)"),
        .init(zonename: "Asia/Kamchatka", tz: "<+12>-12", title: "Камчатка (UTC+12)"),
        .init(zonename: "Europe/Minsk", tz: "<+03>-3", title: "Минск (UTC+3)"),
        .init(zonename: "Asia/Almaty", tz: "<+05>-5", title: "Алматы (UTC+5)"),
        .init(zonename: "Europe/Berlin", tz: "CET-1CEST,M3.5.0,M10.5.0/3", title: "Берлин (UTC+1/+2)"),
        .init(zonename: "America/New_York", tz: "EST5EDT,M3.2.0,M11.1.0", title: "Нью‑Йорк (UTC−5/−4)"),
        .init(zonename: "UTC", tz: "UTC0", title: "UTC"),
    ]
}

struct RouterSettings {
    var mode: PathMode = .auto
    var hostname = ""
    var zonename = ""
    var timezone = ""
    var routerTime = ""
    var lanIP = ""
    var dhcpStart = ""
    var dhcpLimit = ""
    var dhcpLease = ""
    var watchdogEnabled = true
    var watchdogRunning = false
    var zapretInstalled = false
    var radios: [WiFiRadio] = []

    static func parse(_ text: String) -> RouterSettings {
        var kv: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        var s = RouterSettings()
        s.mode = PathMode(rawValue: kv["mode"] ?? "") ?? .auto
        s.hostname = kv["hostname"] ?? ""
        s.zonename = kv["zonename"] ?? ""
        s.timezone = kv["timezone"] ?? ""
        s.routerTime = kv["router_time"] ?? ""
        s.lanIP = kv["lan_ip"] ?? ""
        s.dhcpStart = kv["dhcp_start"] ?? ""
        s.dhcpLimit = kv["dhcp_limit"] ?? ""
        s.dhcpLease = kv["dhcp_lease"] ?? ""
        s.watchdogEnabled = kv["watchdog_enabled"] != "0"
        s.watchdogRunning = (Int(kv["watchdog_running"] ?? "") ?? 0) > 0
        s.zapretInstalled = kv["zapret_installed"] == "1"
        for r in 0...3 where kv["wifi\(r)_ssid"] != nil || kv["wifi\(r)_on"] != nil {
            s.radios.append(WiFiRadio(
                id: r,
                on: kv["wifi\(r)_on"] != "0",
                band: kv["wifi\(r)_band"] ?? "",
                channel: kv["wifi\(r)_channel"] ?? "",
                ssid: kv["wifi\(r)_ssid"] ?? "",
                key: kv["wifi\(r)_key"] ?? "",
                encryption: kv["wifi\(r)_enc"] ?? "",
                clients: Int(kv["wifi\(r)_clients"] ?? "") ?? 0
            ))
        }
        return s
    }
}

/// One line in the app's own activity log: what was sent to the router and
/// how it ended. Lets the user see that a click actually reached the router.
struct ActivityEntry: Identifiable {
    enum Kind { case ok, fail, info }
    let id = UUID()
    let time: Date
    let kind: Kind
    let title: String
    let detail: String
}

enum Format {
    static func age(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) с" }
        if seconds < 3600 { return "\(seconds / 60) мин" }
        if seconds < 86400 { return "\(seconds / 3600) ч \((seconds % 3600) / 60) мин" }
        return "\(seconds / 86400) д \((seconds % 86400) / 3600) ч"
    }

    static func megabytes(_ kb: Int) -> String {
        "\(kb / 1024) МБ"
    }
}
