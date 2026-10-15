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
    /// Non-empty when the user pinned the path by hand (awg0 | awg1 | wan | direct).
    var forcedMode = ""
    /// Mode «Всё через VPN»: Russian sites take the tunnel too.
    var fullTunnel = false
    var defaultDevice = ""
    var watchdogRunning = false
    var zapretRunning = false
    var dnsServers: [String] = []
    var exitIP = ""
    var ruReachable = false
    var tunnels: [TunnelStatus] = []

    var pathTitle: String {
        switch activePath {
        case "awg0": return fullTunnel ? "Всё через VPN, основной туннель" : "Основной туннель"
        case "awg1": return fullTunnel ? "Всё через VPN, запасной туннель" : "Запасной туннель"
        case "wan": return "Напрямую + zapret"
        case "direct": return "Напрямую, без VPN"
        default: return activePath
        }
    }

    var isDirect: Bool { activePath == "wan" || activePath == "direct" }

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
        s.fullTunnel = kv["full"] == "1"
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
    var mac: String
    /// Name the device sent with its DHCP request.
    var hostname = ""
    /// Name given in the app; kept on the router by MAC.
    var alias = ""
    /// Name of the DHCP reservation.
    var staticName = ""
    /// Name the device announces over mDNS (Bonjour).
    var mdnsName = ""
    var bypass: Bool
    var blocked: Bool
    /// "mac" or "ip": what the internet block is keyed on.
    var blockedBy = ""
    var online: Bool
    /// wifi2 | wifi5 | wifi6 | lan port name | "" when unknown.
    var link = ""
    /// Seconds associated to Wi‑Fi as of `seenAt`; nil for cable and offline.
    var connectedSeconds: Int?
    var signal: Int?
    /// Router interface it is attached to: phyN-ap0 for Wi‑Fi radio N, or a
    /// LAN port such as lan3.
    var iface = ""
    /// Mbit/s: current Wi‑Fi transmit rate, or the LAN port's link speed.
    var rateMbps: Int?
    var seenAt = Date()

    /// `WiFiRadio.id` of the radio it is associated to.
    var radioID: Int? {
        guard iface.hasPrefix("phy"), let dash = iface.firstIndex(of: "-") else { return nil }
        return Int(iface[iface.index(iface.startIndex, offsetBy: 3)..<dash])
    }

    enum NameSource { case alias, reservation, dhcp, mdns }

    var name: String { nameWithSource?.0 ?? "" }

    var nameWithSource: (String, NameSource)? {
        if !alias.isEmpty { return (alias, .alias) }
        if !staticName.isEmpty { return (staticName, .reservation) }
        if !hostname.isEmpty, hostname != "*" { return (hostname, .dhcp) }
        if !mdnsName.isEmpty { return (mdnsName, .mdns) }
        return nil
    }

    var displayName: String { name.isEmpty ? "Без имени" : name }

    /// Where the shown name comes from, for anything but the app's own name.
    var nameOrigin: String? {
        switch nameWithSource?.1 {
        case .reservation: return "имя из закрепления адреса"
        case .dhcp: return "имя, которое сообщило устройство"
        case .mdns: return "имя из Bonjour"
        default: return nil
        }
    }

    /// Phones and laptops make up a "private" address per network. The
    /// locally administered bit is set in such addresses.
    var randomMAC: Bool {
        let hex = mac.replacingOccurrences(of: ":", with: "")
        guard hex.count == 12, let first = UInt8(hex.prefix(2), radix: 16) else { return false }
        return first & 0x02 != 0
    }

    var linkTitle: String? {
        switch link {
        case "": return nil
        case "wifi2": return "Wi‑Fi 2,4 ГГц"
        case "wifi5": return "Wi‑Fi 5 ГГц"
        case "wifi6": return "Wi‑Fi 6 ГГц"
        default:
            let port = link.uppercased().replacingOccurrences(of: "LAN", with: "LAN ")
            return "кабель, порт \(port)"
        }
    }

    var isWired: Bool { !link.isEmpty && !link.hasPrefix("wifi") }

    var connectedSince: Date? {
        connectedSeconds.map { seenAt.addingTimeInterval(-TimeInterval($0)) }
    }

    static func parse(_ text: String, at now: Date = Date()) -> [LANDevice] {
        var byIP: [String: LANDevice] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            var f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 6, !f[0].isEmpty, byIP[f[0]] == nil else { continue }
            if f.count < 15 { f += Array(repeating: "", count: 15 - f.count) }
            byIP[f[0]] = LANDevice(
                ip: f[0], mac: f[1], hostname: f[2],
                alias: f[6], staticName: f[7], mdnsName: f[8],
                bypass: f[3] == "1",
                blocked: f[4] == "1",
                blockedBy: f[12],
                online: f[5] == "1",
                link: f[9],
                connectedSeconds: Int(f[10]),
                signal: Int(f[11]),
                iface: f[13],
                rateMbps: Int(f[14]),
                seenAt: now
            )
        }
        return byIP.values.sorted { lhs, rhs in
            lastOctet(lhs.ip) < lastOctet(rhs.ip)
        }
    }

    private static func lastOctet(_ ip: String) -> Int {
        Int(ip.split(separator: ".").last ?? "") ?? 0
    }
}

/// Wire token for `set-mode` / settings `mode=`. This is a **routing policy**,
/// orthogonal to «Сторож» (`WatchdogCapability` / failover.sh).
/// «Автоматически» (`.auto`) = split tunnel. Semantic view: `RoutingPolicy`.
enum PathMode: String, CaseIterable, Identifiable {
    /// Split-tunnel policy («Автоматически»). Not a watchdog mode.
    case auto
    /// Full-tunnel policy («Всё через VPN»). Watchdog remains orthogonal.
    case full
    case awg0, wan, direct
    /// Pinned backup tunnel. No longer offered; shown only if the router was
    /// left in it by an older version of the app.
    case awg1
    var id: String { rawValue }

    static var allCases: [PathMode] { [.auto, .full, .awg0, .wan, .direct] }

    /// Semantic routing policy (Auto ≠ Сторож).
    var routingPolicy: RoutingPolicy { RoutingPolicy(pathMode: self) }

    /// Manual / pinned path; Сторож does not switch tunnels in these modes.
    var isManual: Bool { self != .auto && self != .full }

    var title: String {
        switch self {
        case .auto: return "Автоматически"
        case .full: return "Всё через VPN"
        case .awg0: return "Только основной туннель"
        case .awg1: return "Только запасной туннель (старый режим)"
        case .direct: return "Без VPN"
        case .wan: return "Только zapret"
        }
    }

    var detail: String {
        switch self {
        case .auto:
            return "Раздельное туннелирование: российские сайты напрямую, остальное через основной туннель. Если на роутере есть Сторож и основной молчит — запасной; если молчат оба — напрямую с zapret. Без Сторожа политика split всё равно действует. Это не режим Сторожа."
        case .full:
            return "Полный туннель: как «Автоматически», но российские сайты тоже через VPN. Напрямую остаются почта, сайты из списка «Напрямую» и устройства с переключателем «Напрямую». Сторож не обязателен."
        case .awg0:
            return "Держать основной туннель, даже если он не отвечает. Российские сайты напрямую. Сторож (если есть) путь не переключает."
        case .awg1:
            return "Этот ручной режим убран: при Стороже запасной включается сам в политике «Автоматически». Выберите другой режим."
        case .direct:
            return "Весь трафик напрямую через провайдера, как будто VPN нет вовсе. Заблокированные сайты не откроются."
        case .wan:
            return "Напрямую через провайдера, но заблокированные сайты пробивает zapret. Туннели не используются."
        }
    }
}

/// A tunnel config saved on the router under the active VPN layout secrets dir.
struct SavedKey: Identifiable, Hashable {
    let file: String
    let endpoint: String
    let address: String
    let activeOn: [String]
    let modified: Date?
    var id: String { file }
    var title: String { file.hasSuffix(".conf") ? String(file.dropLast(5)) : file }

    static func parse(_ text: String) -> [SavedKey] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 4, !f[0].isEmpty else { return nil }
            let ts = f.count > 4 ? TimeInterval(f[4]) : nil
            return SavedKey(
                file: f[0], endpoint: f[1], address: f[2],
                activeOn: f[3].split(separator: ",").map(String.init),
                modified: ts.map { Date(timeIntervalSince1970: $0) }
            )
        }
        .sorted { ($0.activeOn.isEmpty ? 1 : 0, $0.title) < ($1.activeOn.isEmpty ? 1 : 0, $1.title) }
    }
}

/// One `stats` reading from the router. Rates are derived from two samples.
struct StatsSample {
    let time: Date
    let load1: Double
    let cpuBusy: Int
    let cpuIdle: Int
    let memTotalKB: Int
    let memAvailKB: Int
    let tempC: Int?
    let conns: Int
    let rx: [String: Int]   // interface -> bytes
    let tx: [String: Int]
    let state: String
    let clients: Int
    let wifiClients: Int

    static func parse(_ text: String) -> StatsSample? {
        var kv: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        guard kv["ts"] != nil else { return nil }
        var rx: [String: Int] = [:], tx: [String: Int] = [:]
        for (k, v) in kv where k.hasPrefix("if_") {
            let name = String(k.dropFirst(3).dropLast(3))
            if k.hasSuffix("_rx") { rx[name] = Int(v) ?? 0 } else if k.hasSuffix("_tx") { tx[name] = Int(v) ?? 0 }
        }
        let load = (kv["load"] ?? "").split(separator: " ").first.flatMap { Double($0) } ?? 0
        return StatsSample(
            time: Date(),
            load1: load,
            cpuBusy: Int(kv["cpu_busy"] ?? "") ?? 0,
            cpuIdle: Int(kv["cpu_idle"] ?? "") ?? 0,
            memTotalKB: Int(kv["mem_total_kb"] ?? "") ?? 0,
            memAvailKB: Int(kv["mem_avail_kb"] ?? "") ?? 0,
            tempC: Int(kv["temp_mc"] ?? "").map { $0 / 1000 },
            conns: Int(kv["conns"] ?? "") ?? 0,
            rx: rx, tx: tx,
            state: kv["state"] ?? "",
            clients: Int(kv["clients"] ?? "") ?? 0,
            wifiClients: Int(kv["wifi_clients"] ?? "") ?? 0
        )
    }
}

/// A point on the live charts, computed from two consecutive samples.
struct RatePoint: Identifiable {
    let id = UUID()
    let time: Date
    let vpnDown: Double      // Mbit/s through tunnels (awg0 + awg1)
    let vpnUp: Double
    let directDown: Double   // Mbit/s on WAN that was not tunnel traffic
    let directUp: Double
    let cpuPercent: Double
    let memUsedPercent: Double
    let load1: Double
    let tempC: Int?
    let conns: Int
}

/// Per-interface traffic for a calendar period, from vnstat on the router.
struct UsagePeriod: Identifiable {
    let date: Date
    let rx: Int
    let tx: Int
    var id: Date { date }
    var total: Int { rx + tx }
}

struct UsageReport {
    var daily: [String: [UsagePeriod]] = [:]    // interface -> last days
    var monthly: [String: [UsagePeriod]] = [:]
    var totals: [String: (rx: Int, tx: Int)] = [:]

    /// Parses `vnstat --json d N` / `--json m N` output.
    static func parse(daily dailyJSON: Data, monthly monthlyJSON: Data) -> UsageReport {
        var r = UsageReport()
        r.daily = parseInterfaces(dailyJSON, key: "day", totals: &r.totals)
        var ignored: [String: (rx: Int, tx: Int)] = [:]
        r.monthly = parseInterfaces(monthlyJSON, key: "month", totals: &ignored)
        return r
    }

    private static func parseInterfaces(_ data: Data, key: String, totals: inout [String: (rx: Int, tx: Int)]) -> [String: [UsagePeriod]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ifaces = root["interfaces"] as? [[String: Any]] else { return [:] }
        var out: [String: [UsagePeriod]] = [:]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        for i in ifaces {
            guard let name = i["name"] as? String, let traffic = i["traffic"] as? [String: Any] else { continue }
            if let t = traffic["total"] as? [String: Any] {
                totals[name] = (t["rx"] as? Int ?? 0, t["tx"] as? Int ?? 0)
            }
            let rows = traffic[key] as? [[String: Any]] ?? []
            out[name] = rows.compactMap { row in
                guard let d = row["date"] as? [String: Any], let y = d["year"] as? Int, let m = d["month"] as? Int else { return nil }
                let day = d["day"] as? Int ?? 1
                guard let date = cal.date(from: DateComponents(year: y, month: m, day: day)) else { return nil }
                return UsagePeriod(date: date, rx: row["rx"] as? Int ?? 0, tx: row["tx"] as? Int ?? 0)
            }
            .sorted { $0.date < $1.date }
        }
        return out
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
    var htmode = ""
    var hidden = false
    /// dBm as a string; empty means the driver maximum.
    var txpower = ""
    var htmodes: [String] = []
    var channels: [String] = []

    var bandTitle: String {
        switch band {
        case "2g": return "2,4 ГГц"
        case "5g": return "5 ГГц"
        case "6g": return "6 ГГц"
        default: return band
        }
    }

    /// Channels the radio offers without radar detection. When the band is
    /// switched off the driver lists nothing, so fall back to the usual set.
    var channelChoices: [String] {
        var list = channels
        if list.isEmpty {
            list = band == "2g" ? (1...11).map(String.init) : ["36", "40", "44", "48", "149", "153", "157", "161", "165"]
        }
        if channel != "auto", !channel.isEmpty, !list.contains(channel) { list.insert(channel, at: 0) }
        return list
    }

    /// Widths in MHz the radio supports, in the newest standard it offers.
    var widthChoices: [String] {
        let modes = htmodes.isEmpty ? (band == "2g" ? ["HE20", "HE40"] : ["HE20", "HE40", "HE80", "HE160"]) : htmodes
        let prefix = modes.contains { $0.hasPrefix("HE") } ? "HE" : (modes.contains { $0.hasPrefix("VHT") } ? "VHT" : "HT")
        var list = modes.filter { $0.range(of: "^\(prefix)[0-9]+$", options: .regularExpression) != nil }
        if !htmode.isEmpty, !list.contains(htmode) { list.insert(htmode, at: 0) }
        return list
    }

    static func widthTitle(_ mode: String) -> String {
        let mhz = mode.drop { !$0.isNumber }
        let std = mode.hasPrefix("HE") ? "Wi‑Fi 6" : (mode.hasPrefix("VHT") ? "Wi‑Fi 5" : "Wi‑Fi 4")
        return "\(mhz) МГц · \(std)"
    }

    static let encryptions: [(id: String, title: String)] = [
        ("psk-mixed", "WPA/WPA2 (старые устройства)"),
        ("psk2", "WPA2"),
        ("sae-mixed", "WPA2/WPA3 (рекомендуется)"),
        ("sae", "WPA3 (только новые)"),
    ]

    static let powers: [(id: String, title: String)] = [
        ("", "Максимальная"),
        ("23", "Высокая (200 мВт)"),
        ("20", "Средняя (100 мВт)"),
        ("17", "Пониженная (50 мВт)"),
        ("14", "Низкая (25 мВт)"),
    ]
}

/// A DHCP reservation: the device always gets the same address.
struct StaticLease: Identifiable, Hashable {
    let name: String
    let mac: String
    let ip: String
    var id: String { mac.lowercased() }

    static func parse(_ text: String) -> [StaticLease] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, !f[1].isEmpty else { return nil }
            return StaticLease(name: f[0], mac: f[1], ip: f[2])
        }
        .sorted { (Int($0.ip.split(separator: ".").last ?? "") ?? 0) < (Int($1.ip.split(separator: ".").last ?? "") ?? 0) }
    }
}

/// adblock-fast on the router: DNS-level ad blocking for the whole network.
struct AdblockStatus {
    struct List: Identifiable, Hashable {
        let index: Int
        var enabled: Bool
        let name: String
        var id: Int { index }
    }

    var installed = false
    var enabled = false
    var entries: Int?
    var lists: [List] = []

    static func parse(_ text: String) -> AdblockStatus {
        var s = AdblockStatus()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq], v = String(line[line.index(after: eq)...])
            switch k {
            case "installed": s.installed = v == "1"
            case "enabled": s.enabled = v == "1"
            case "entries": s.entries = Int(v)
            case "list":
                let f = v.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                if f.count == 3, let i = Int(f[0]) { s.lists.append(List(index: i, enabled: f[1] == "1", name: f[2])) }
            default: break
            }
        }
        return s
    }
}

/// Where traffic to one site goes, as the router's marking rules see it.
struct PathCheck {
    struct Hit: Identifiable {
        let ip: String
        let verdict: String
        /// Mode «Всё через VPN» was on: Russian addresses take the tunnel.
        var fullTunnel = false
        var id: String { ip }

        var title: String {
            switch verdict {
            case "vpn-list": return "через VPN — сайт в вашем списке «через VPN принудительно»"
            case "direct-list": return "напрямую — сайт в списке «напрямую» (ваш или встроенный)"
            case "ru" where fullTunnel: return "через туннель — российский адрес, но включён режим «Всё через VPN»"
            case "ru": return "напрямую — российский адрес"
            default: return "через туннель — зарубежный адрес"
            }
        }

        var direct: Bool { verdict == "direct-list" || (verdict == "ru" && !fullTunnel) }
    }

    var host = ""
    var active = ""
    var fullTunnel = false
    var resolved = true
    var hits: [Hit] = []

    static func parse(_ text: String, host: String) -> PathCheck {
        var c = PathCheck(host: host)
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq], v = String(line[line.index(after: eq)...])
            switch k {
            case "active": c.active = v
            case "full": c.fullTunnel = v == "1"
            case "noresolve": c.resolved = false
            case "ip":
                let f = v.split(separator: "|").map(String.init)
                if f.count == 2 { c.hits.append(Hit(ip: f[0], verdict: f[1])) }
            default: break
            }
        }
        for i in c.hits.indices { c.hits[i].fullTunnel = c.fullTunnel }
        return c
    }
}

/// Planned reboot from cron. `weekday` nil = every day; 0 = Sunday.
struct RebootSchedule: Equatable {
    var enabled = false
    var hour = 5
    var minute = 0
    var weekday: Int?

    static func parse(_ s: String) -> RebootSchedule {
        let f = s.split(separator: " ").map(String.init)
        guard f.count == 3, let m = Int(f[0]), let h = Int(f[1]) else { return RebootSchedule() }
        return RebootSchedule(enabled: true, hour: h, minute: m, weekday: Int(f[2]))
    }

    static let weekdays = ["воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота"]
}

/// Changes the router will undo by itself at `deadline` unless the user keeps them.
struct PendingChange: Equatable {
    var titles: [String]
    var deadline: Date

    /// Parses `safe-status`; nil when nothing is waiting for confirmation.
    static func parse(_ s: String, now: Date = Date()) -> PendingChange? {
        var armed = false
        var remaining = 0
        var titles: [String] = []
        for line in s.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "armed": armed = parts[1] == "1"
            case "remaining": remaining = Int(parts[1]) ?? 0
            case "title": titles.append(parts[1])
            default: break
            }
        }
        guard armed, remaining > 0 else { return nil }
        return PendingChange(titles: titles, deadline: now.addingTimeInterval(TimeInterval(remaining)))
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

struct DNSSettings {
    var ru: [String] = []
    var global: [String] = []
    var mode = ""        // tunnel | direct | "" (unknown yet)
    var active: [String] = []

    static func parse(_ text: String) -> DNSSettings {
        var s = DNSSettings()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq], v = String(line[line.index(after: eq)...])
            switch k {
            case "ru": s.ru = v.split(separator: " ").map(String.init)
            case "global": s.global = v.split(separator: " ").map(String.init)
            case "mode": s.mode = v
            case "active": s.active = v.split(separator: " ").map(String.init)
            default: break
            }
        }
        return s
    }

    struct Preset: Identifiable {
        let name: String
        let servers: [String]
        var id: String { name }
    }

    static let ruPresets: [Preset] = [
        .init(name: "Яндекс", servers: ["77.88.8.8", "77.88.8.1"]),
        .init(name: "Яндекс Безопасный", servers: ["77.88.8.88", "77.88.8.2"]),
        .init(name: "Яндекс Семейный", servers: ["77.88.8.7", "77.88.8.3"]),
        .init(name: "SkyDNS", servers: ["193.58.251.251"]),
    ]

    static let globalPresets: [Preset] = [
        .init(name: "Cloudflare", servers: ["1.1.1.1", "1.0.0.1"]),
        .init(name: "Google", servers: ["8.8.8.8", "8.8.4.4"]),
        .init(name: "Quad9", servers: ["9.9.9.9", "149.112.112.112"]),
        .init(name: "AdGuard (режет рекламу)", servers: ["94.140.14.14", "94.140.15.15"]),
        .init(name: "AdGuard без фильтров", servers: ["94.140.14.140", "94.140.14.141"]),
        .init(name: "OpenDNS", servers: ["208.67.222.222", "208.67.220.220"]),
    ]
}

struct RouterSettings {
    var mode: PathMode = .auto
    var passwordSet = false
    var sshPort = "22"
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
    var upnpInstalled = false
    var upnpEnabled = false
    var ledsOn = true
    var watchdogInterval = 20
    var watchdogFails = 3
    var watchdogOKs = 3
    var reboot = RebootSchedule()
    var model = ""
    /// OpenWrt board id, e.g. `xiaomi,redmi-router-ax6000-stock` (`/tmp/sysinfo/board_name`).
    var boardName = ""
    var firmware = ""
    /// `DISTRIB_RELEASE` (e.g. `24.10.0`).
    var openwrtRelease = ""
    /// `DISTRIB_TARGET` (e.g. `mediatek/filogic`).
    var openwrtTarget = ""
    var openwrtRevision = ""
    var kernel = ""
    var overlayTotalKB = 0
    var overlayUsedKB = 0
    var memTotalKB = 0
    /// `sysupgrade` binary present on the router.
    var sysupgradeAvailable = false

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
        s.passwordSet = kv["password"] == "1"
        s.sshPort = kv["ssh_port"] ?? "22"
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
                clients: Int(kv["wifi\(r)_clients"] ?? "") ?? 0,
                htmode: kv["wifi\(r)_htmode"] ?? "",
                hidden: kv["wifi\(r)_hidden"] == "1",
                txpower: kv["wifi\(r)_txpower"] ?? "",
                htmodes: (kv["wifi\(r)_htmodes"] ?? "").split(separator: " ").map(String.init),
                channels: (kv["wifi\(r)_channels"] ?? "").split(separator: " ").map(String.init)
            ))
        }
        s.upnpInstalled = kv["upnp_installed"] == "1"
        s.upnpEnabled = kv["upnp"] == "1"
        s.ledsOn = kv["leds"] != "0"
        s.watchdogInterval = Int(kv["wd_INTERVAL"] ?? "") ?? 20
        s.watchdogFails = Int(kv["wd_FAILS_NEEDED"] ?? "") ?? 3
        s.watchdogOKs = Int(kv["wd_OK_NEEDED"] ?? "") ?? 3
        s.reboot = RebootSchedule.parse(kv["reboot_cron"] ?? "")
        s.model = kv["model"] ?? ""
        s.boardName = kv["board_name"] ?? ""
        s.firmware = kv["firmware"] ?? ""
        s.openwrtRelease = kv["openwrt_release"] ?? ""
        s.openwrtTarget = kv["openwrt_target"] ?? ""
        s.openwrtRevision = kv["openwrt_revision"] ?? ""
        s.kernel = kv["kernel"] ?? ""
        let ov = (kv["overlay_kb"] ?? "").split(separator: " ").compactMap { Int($0) }
        if ov.count == 2 { s.overlayTotalKB = ov[0]; s.overlayUsedKB = ov[1] }
        s.memTotalKB = Int(kv["mem_total_kb"] ?? "") ?? 0
        s.sysupgradeAvailable = kv["sysupgrade"] == "1"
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

    static func bytes(_ b: Int) -> String {
        let d = Double(b)
        if d >= 1_099_511_627_776 { return String(format: "%.2f ТБ", d / 1_099_511_627_776) }
        if d >= 1_073_741_824 { return String(format: "%.2f ГБ", d / 1_073_741_824) }
        if d >= 1_048_576 { return String(format: "%.1f МБ", d / 1_048_576) }
        if d >= 1024 { return String(format: "%.0f КБ", d / 1024) }
        return "\(b) Б"
    }

    static func mbit(_ v: Double) -> String {
        if v >= 100 { return String(format: "%.0f Мбит/с", v) }
        if v >= 10 { return String(format: "%.1f Мбит/с", v) }
        if v >= 1 { return String(format: "%.2f Мбит/с", v) }
        return String(format: "%.0f кбит/с", v * 1000)
    }
}
