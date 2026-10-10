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
