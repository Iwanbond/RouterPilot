import Foundation

/// A physical network port reported by OpenWrt. Device membership is joined
/// separately because a port can exist with no clients or no carrier.
struct NetworkPort: Identifiable, Hashable {
    enum Role: String { case lan, wan }
    enum Link: String { case up, down, unknown }

    let name: String
    let role: Role
    let link: Link
    let speedMbps: Int?
    var id: String { name }

    var title: String { name.uppercased().replacingOccurrences(of: "LAN", with: "LAN ") }

    static func parse(_ text: String) -> [NetworkPort] {
        var seen = Set<String>()
        return text.split(whereSeparator: \.isNewline).compactMap { row in
            let fields = row.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3 else { return nil }
            let name = fields[0]
            guard name.range(of: "^(lan[0-9]+|wan[0-9]*)$", options: .regularExpression) != nil,
                  seen.insert(name).inserted else { return nil }
            let role: Role = name.hasPrefix("wan") ? .wan : .lan
            let link: Link = fields[1] == "1" ? .up : fields[1] == "0" ? .down : .unknown
            let speed = Int(fields[2]).flatMap { $0 > 0 ? $0 : nil }
            return NetworkPort(name: name, role: role, link: link, speedMbps: speed)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// `ip` or `bridge` query is deliberately avoided here; these sysfs
    /// reads cannot interrupt a link. A legacy switch without DSA will yield
    /// no named physical ports and the UI must say detection is unavailable.
    static let probeScript = #"""
    # routerpilot-port-probe; read-only
    for path in /sys/class/net/lan[0-9]* /sys/class/net/wan /sys/class/net/wan[0-9]*; do
        [ -e "$path" ] || continue
        name=${path##*/}
        carrier=$(cat "$path/carrier" 2>/dev/null)
        speed=$(cat "$path/speed" 2>/dev/null)
        printf '%s|%s|%s\n' "$name" "$carrier" "$speed"
    done
    """#
}

/// A speed cap for one physical LAN port. Every device on that cable shares it.
/// A single device still has its own limit in `DeviceLimits`.
struct PortLimit: Equatable {
    var port: String
    var downKbit: Int
    var upKbit: Int

    static func parse(_ text: String) -> [String: PortLimit] {
        var result: [String: PortLimit] = [:]
        for row in text.split(whereSeparator: \.isNewline) {
            let fields = row.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, fields[0].hasPrefix("port=") else { continue }
            let name = String(fields[0].dropFirst("port=".count))
            guard name.range(of: #"^lan[0-9]+$"#, options: .regularExpression) != nil,
                  let down = Int(fields[1]), let up = Int(fields[2]), down >= 0, up >= 0 else { continue }
            result[name] = PortLimit(port: name, downKbit: down, upKbit: up)
        }
        return result
    }
}
