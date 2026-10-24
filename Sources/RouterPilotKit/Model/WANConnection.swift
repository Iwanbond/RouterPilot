import Foundation

/// Non-secret WAN configuration and live state from standard OpenWrt tools.
struct WANConnection: Equatable {
    let name: String
    let proto: String
    let device: String
    let configuredAddress: String
    let netmask: String
    let configuredGateway: String
    let configuredDNS: String
    let peerDNS: Bool
    let mtu: String
    let username: String
    let online: Bool?
    let currentAddress: String
    let currentGateway: String
    /// Physical device that carries the WAN link, when sysfs can name it.
    let linkDevice: String
    /// Link speed of that device in Mbit/s. Nil when the port does not report one.
    let linkSpeedMbps: Int?
    /// OpenWrt netifd error code, empty when the interface did not report one.
    let errorCode: String
    let errorSubsystem: String

    var editable: Bool { name == "wan" && ["dhcp", "static", "pppoe"].contains(proto) }

    static let probeScript = #"""
    # routerpilot-wan-probe; read-only, never prints passwords
    for iface in wan wan6; do
        [ "$(uci -q get network.$iface 2>/dev/null)" = interface ] || continue
        echo "[$iface]"
        for key in proto device ipaddr netmask gateway dns peerdns mtu username; do
            value=$(uci -q get network.$iface.$key 2>/dev/null | tr '\r\n' '  ')
            printf '%s=%s\n' "$key" "$value"
        done
        if command -v ifstatus >/dev/null 2>&1 && command -v jsonfilter >/dev/null 2>&1; then
            status=$(ifstatus "$iface" 2>/dev/null)
            printf 'up=%s\n' "$(printf '%s' "$status" | jsonfilter -e '@.up' 2>/dev/null)"
            printf 'current_ip=%s\n' "$(printf '%s' "$status" | jsonfilter -e '@["ipv4-address"][0].address' 2>/dev/null)"
            printf 'current_gateway=%s\n' "$(printf '%s' "$status" | jsonfilter -e '@.route[0].nexthop' 2>/dev/null)"
            err=$(printf '%s' "$status" | jsonfilter -e '@.errors[0].code' 2>/dev/null)
            sub=$(printf '%s' "$status" | jsonfilter -e '@.errors[0].subsystem' 2>/dev/null)
            case "$err" in null|"") err="" ;; esac
            case "$sub" in null|"") sub="" ;; esac
            printf 'error=%s\n' "$err"
            printf 'error_subsystem=%s\n' "$sub"
            l3=$(printf '%s' "$status" | jsonfilter -e '@.l3_device' 2>/dev/null)
            case "$l3" in null|"") l3="" ;; esac
            dev=$(uci -q get network.$iface.device 2>/dev/null)
            link_dev=""; link_speed=""
            for cand in "$dev" "$l3"; do
                [ -n "$cand" ] || continue
                case "$cand" in pppoe-*|br-*|tun*|awg*|wg*) continue ;; esac
                sp=$(cat "/sys/class/net/$cand/speed" 2>/dev/null)
                case "$sp" in ""|-*|0) continue ;; esac
                link_dev=$cand; link_speed=$sp; break
            done
            printf 'link_device=%s\n' "$link_dev"
            printf 'link_speed=%s\n' "$link_speed"
        fi
    done
    """#

    static func parse(_ text: String) -> [WANConnection] {
        var result: [WANConnection] = []
        var name: String?
        var fields: [String: String] = [:]
        func connection(_ name: String, _ f: [String: String]) -> WANConnection {
            let up: Bool? = f["up"] == "true" ? true : f["up"] == "false" ? false : nil
            let speed = Int(f["link_speed"] ?? "").flatMap { $0 > 0 ? $0 : nil }
            func clean(_ key: String) -> String {
                let value = f[key] ?? ""
                return value == "null" ? "" : value
            }
            return WANConnection(name: name, proto: f["proto"] ?? "", device: f["device"] ?? "",
                                 configuredAddress: f["ipaddr"] ?? "", netmask: f["netmask"] ?? "",
                                 configuredGateway: f["gateway"] ?? "", configuredDNS: f["dns"] ?? "",
                                 peerDNS: f["peerdns"] != "0", mtu: f["mtu"] ?? "",
                                 username: f["username"] ?? "", online: up,
                                 currentAddress: f["current_ip"] ?? "", currentGateway: f["current_gateway"] ?? "",
                                 linkDevice: clean("link_device"), linkSpeedMbps: speed,
                                 errorCode: clean("error"), errorSubsystem: clean("error_subsystem"))
        }
        for row in text.split(whereSeparator: \.isNewline) {
            if row.first == "[", row.last == "]" {
                if let name { result.append(connection(name, fields)) }
                let candidate = String(row.dropFirst().dropLast())
                name = ["wan", "wan6"].contains(candidate) ? candidate : nil
                fields = [:]
            } else if let key = row.firstIndex(of: "="), name != nil {
                fields[String(row[..<key])] = String(row[row.index(after: key)...])
            }
        }
        if let name { result.append(connection(name, fields)) }
        return result
    }
}

/// Explicit, validated WAN edit. Password is held in the editor only and is
/// sent through SSH stdin; it is never stored in RouterCache or command args.
struct WANChange {
    var proto: String
    var ip: String
    var mask: String
    var gateway: String
    var dns: String
    var peerDNS: Bool
    var mtu: String
    var username: String
    var password: String
    var previousProto: String

    init(_ connection: WANConnection) {
        proto = connection.proto
        ip = connection.configuredAddress
        mask = connection.netmask
        gateway = connection.configuredGateway
        dns = connection.configuredDNS
        peerDNS = connection.peerDNS
        mtu = connection.mtu
        username = connection.username
        password = ""
        previousProto = connection.proto
    }

    private static func validIPv4(_ address: String) -> Bool {
        let fields = address.split(separator: ".", omittingEmptySubsequences: false)
        return fields.count == 4 && fields.allSatisfy { field in
            !field.isEmpty && field.allSatisfy(\.isNumber) && Int(field).map { (0...255).contains($0) } == true
        }
    }

    private static func validMask(_ address: String) -> Bool {
        guard validIPv4(address) else { return false }
        let octets = address.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        var sawZero = false
        for octet in octets {
            for shift in (0...7).reversed() {
                if octet & (1 << shift) == 0 { sawZero = true }
                else if sawZero { return false }
            }
        }
        return sawZero
    }

    var isValid: Bool {
        guard ["dhcp", "static", "pppoe"].contains(proto),
              [ip, mask, gateway, dns, mtu, username, password].allSatisfy({ !$0.contains("\n") && !$0.contains("\r") }),
              username.count <= 128, password.count <= 256,
              mtu.isEmpty || Int(mtu).map({ (576...9000).contains($0) }) == true else { return false }
        if proto == "static", !Self.validIPv4(ip) || !Self.validMask(mask) || !Self.validIPv4(gateway) { return false }
        if !dns.split(whereSeparator: \.isWhitespace).allSatisfy({ Self.validIPv4(String($0)) }) { return false }
        if proto == "pppoe", username.isEmpty || (password.isEmpty && previousProto != "pppoe") { return false }
        return true
    }

    var stdin: String {
        [proto, ip, mask, gateway, dns, peerDNS ? "1" : "0", mtu, username, password].joined(separator: "\n") + "\n"
    }
}
