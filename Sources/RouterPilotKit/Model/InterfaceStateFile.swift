import Foundation

/// One port's row in `/tmp/pilot-ifaces`. The timestamp belongs to this row.
struct InterfaceStateRow: Equatable, Sendable {
    var name: String
    var timestamp: Int
    var fields: [String: String]

    static let comparedKeys = [
        "proto", "enabled", "ipaddr", "netmask", "gateway", "broadcast", "dns",
        "zone", "mtu", "metric", "macaddr", "mssfix", "reqprefix",
        "ip6addr", "ip6gw", "ip6prefix", "username"
    ]

    /// A rewrite names one port. Two names, or a name the helper would reject, are not a port.
    static func isOnePort(_ name: String) -> Bool {
        !name.hasPrefix("-") && name.range(of: "^[A-Za-z0-9_.-]{1,15}$", options: .regularExpression) != nil
    }

    func matches(_ other: InterfaceStateRow) -> Bool {
        guard name == other.name else { return false }
        return Self.comparedKeys.allSatisfy { key in
            Self.canon(key, fields[key]) == Self.canon(key, other.fields[key])
        }
    }

    /// The live port matches the fields that were sent. A password is not in the live row.
    func matchesSent(_ sent: [String: String]) -> Bool {
        for (key, value) in sent {
            if key == "password" { continue }
            guard Self.comparedKeys.contains(key) else { continue }
            if Self.canon(key, fields[key]) != Self.canon(key, value) { return false }
        }
        return true
    }

    static func canon(_ key: String, _ value: String?) -> String {
        let raw = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch key {
        case "proto":
            return raw.lowercased()
        case "dns":
            return raw
                .replacingOccurrences(of: " ", with: ",")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ",")
        default:
            return raw
        }
    }

    /// Stdin for a rewrite of this port. The port is an argument, not a second row.
    func stdinBody() -> String {
        let body = Self.comparedKeys.map { key in
            "\(key)=\(Self.canon(key, fields[key]))"
        }.joined(separator: "\n")
        return body + "\n"
    }

    var proto: String { Self.canon("proto", fields["proto"]) }

    var upState: Bool? {
        switch Self.canon("enabled", fields["enabled"]) {
        case "1": return true
        case "0": return false
        default: return nil
        }
    }

    /// A missing timestamp is not a confirmation. `nil` stays stale.
    var confirmedAt: Date? {
        guard timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(timestamp))
    }

    func text(_ key: String) -> String? {
        let value = Self.canon(key, fields[key])
        return value.isEmpty ? nil : value
    }

    /// Live netifd presence reported by `iface-live` via `ubus call network.interface.<if> status`.
    /// `nil` when omitted by a legacy helper or mock.
    var netifdPresent: Bool? {
        switch Self.canon("netifd_present", fields["netifd_present"]) {
        case "1": return true
        case "0": return false
        default: return nil
        }
    }

    var netifdUp: Bool? {
        switch Self.canon("netifd_up", fields["netifd_up"]) {
        case "1": return true
        case "0": return false
        default: return nil
        }
    }

    var netifdDevice: String? {
        text("netifd_device")
    }

    /// True when live netifd state confirms the sent change.
    /// If `netifd_present` is reported, UCI alone is never enough: the interface must exist in netifd,
    /// and when enabled it must be `up` (with an `l3_device`/`device` for non-unmanaged protocols).
    func matchesNetifd(sent: [String: String]) -> Bool {
        guard let present = netifdPresent else { return true }
        guard present else { return false }
        let wantEnabled = Self.canon("enabled", sent["enabled"] ?? fields["enabled"]) != "0"
        if !wantEnabled {
            return netifdUp == false
        }
        guard netifdUp == true else { return false }
        let effectiveProto = Self.canon("proto", sent["proto"] ?? fields["proto"])
        if effectiveProto != "none", fields["netifd_device"] != nil {
            return netifdDevice != nil
        }
        return true
    }

    var dnsList: [String] {
        let dns = Self.canon("dns", fields["dns"])
        guard !dns.isEmpty else { return [] }
        return NetworkInterfaceInfo.interfaceDNS(dns.split(separator: ",").map(String.init))
    }
}

/// The shared file. Parsing never drops a row the caller did not ask to replace.
enum InterfaceStateFile {
    static func parse(_ text: String) -> [InterfaceStateRow] {
        text.split(whereSeparator: \.isNewline).compactMap { parseLine(String($0)) }
    }

    static func parseLine(_ line: String) -> InterfaceStateRow? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "ok" else { return nil }
        var fields: [String: String] = [:]
        for part in trimmed.split(separator: "\t", omittingEmptySubsequences: false) {
            let piece = String(part)
            guard let eq = piece.firstIndex(of: "=") else { continue }
            let key = String(piece[..<eq])
            let value = String(piece[piece.index(after: eq)...])
            guard !key.isEmpty else { continue }
            fields[key] = value
        }
        guard let name = fields.removeValue(forKey: "name"), InterfaceStateRow.isOnePort(name) else { return nil }
        let timestamp = Int(fields.removeValue(forKey: "ts") ?? "") ?? 0
        return InterfaceStateRow(name: name, timestamp: timestamp, fields: fields)
    }

    /// Live state of one port. An answer that names a different port is not used.
    static func parseLive(_ text: String, port: String) -> InterfaceStateRow? {
        let rows = parse(text).filter { $0.name == port }
        guard var row = rows.first, rows.count == 1 else { return nil }
        if row.timestamp <= 0 {
            row.timestamp = Int(Date().timeIntervalSince1970)
        }
        return row
    }
}

/// What the interface list shows for a port edit after «Выполняю…» closes.
enum InterfaceApplyMark: Equatable, Sendable {
    /// Waiting until the live port matches what was sent.
    case spinning
    /// Live port matched. This is the only success mark.
    case ready
    case failed(String)
}

struct InterfaceApplyWatch: Equatable, Sendable {
    var port: String
    var mark: InterfaceApplyMark
    var deadline: Date
    var didRewrite = false
}

struct InterfaceLiveCorrection: Equatable, Sendable {
    var port: String
    var seed: InterfaceEditorSeed
}

/// Fields the interface editor shows for one port, including the protocol tab.
struct InterfaceEditorSeed: Equatable, Sendable {
    var proto: String
    var ipaddr: String
    var netmask: String
    var gateway: String
    var broadcast: String
    var username: String
    var enabled: Bool
    var upStateKnown: Bool
    var dns: String
    var macaddr: String
    var metric: String
    var zone: String
    var mssfix: Bool
    var reqprefix: String
    var ip6addr: String
    var ip6gw: String
    var ip6prefix: String
    var mtu: String

    init(live: InterfaceStateRow) {
        proto = live.proto
        ipaddr = live.text("ipaddr") ?? ""
        netmask = live.text("netmask") ?? ""
        gateway = live.text("gateway") ?? ""
        broadcast = live.text("broadcast") ?? ""
        username = live.text("username") ?? ""
        if let up = live.upState {
            enabled = up
            upStateKnown = true
        } else {
            enabled = false
            upStateKnown = false
        }
        dns = live.dnsList.joined(separator: " ")
        macaddr = live.text("macaddr") ?? ""
        metric = live.text("metric") ?? ""
        zone = live.text("zone") ?? ""
        mssfix = live.text("mssfix") == "1"
        reqprefix = live.text("reqprefix") ?? ""
        ip6addr = live.text("ip6addr") ?? ""
        ip6gw = live.text("ip6gw") ?? ""
        ip6prefix = live.text("ip6prefix") ?? ""
        mtu = live.text("mtu") ?? ""
    }
}
