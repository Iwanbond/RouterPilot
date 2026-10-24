import Foundation

/// nlbwmon counts per MAC for its own accounting period. A period is only a
/// day when the router explicitly uses a one-day database interval.
struct DeviceTraffic {
    struct Volume: Equatable {
        let received: Int
        let sent: Int
        var total: Int { received.addingReportingOverflow(sent).overflow ? Int.max : received + sent }
    }

    let interval: String
    let current: [String: Volume]
    let daily: [String: [String: Volume]]

    var hasDailyPeriods: Bool { interval.range(of: #"^\d{4}-\d{2}-\d{2}/1$"#, options: .regularExpression) != nil }

    func volume(for mac: String) -> Volume? { current[mac.lowercased()] }

    func busiest() -> (mac: String, volume: Volume)? {
        current.max { $0.value.total < $1.value.total }.map { ($0.key, $0.value) }
    }

    func days(for mac: String) -> [(date: String, volume: Volume)] {
        daily.compactMap { date, values in values[mac.lowercased()].map { (date, $0) } }
            .sorted { $0.date < $1.date }
    }

    static func parse(_ text: String) -> DeviceTraffic? {
        var interval = ""
        var section = ""
        var current: [String: Volume] = [:]
        var daily: [String: [String: Volume]] = [:]
        var sawAvailability = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if line == "available=0" { return nil }
            if line == "available=1" { sawAvailability = true; continue }
            if line.hasPrefix("interval=") { interval = String(line.dropFirst("interval=".count)); continue }
            if line == "[current]" { section = "current"; continue }
            if line.first == "[", line.last == "]" {
                let date = String(line.dropFirst().dropLast())
                section = date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? date : ""
                continue
            }
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 6,
                  fields[0].range(of: #"^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$"#, options: .regularExpression) != nil,
                  let rx = Int(fields[2]), let tx = Int(fields[4]), rx >= 0, tx >= 0 else { continue }
            let mac = fields[0].lowercased()
            let volume = Volume(received: rx, sent: tx)
            if section == "current" { current[mac] = volume }
            else if !section.isEmpty { daily[section, default: [:]][mac] = volume }
        }
        return sawAvailability ? DeviceTraffic(interval: interval, current: current, daily: daily) : nil
    }

    /// All commands only query nlbwmon. Historical databases are read only
    /// when the configured accounting interval is one day.
    static let probeScript = #"""
    # routerpilot-device-traffic; read-only
    if ! command -v nlbw >/dev/null 2>&1; then echo available=0; exit 0; fi
    echo available=1
    interval=$(uci -q get nlbwmon.@nlbwmon[0].database_interval 2>/dev/null)
    printf 'interval=%s\n' "$interval"
    echo '[current]'
    nlbw -c csv -g mac -o mac -q 2>/dev/null
    case "$interval" in
        ????-??-??/1)
            nlbw -c list 2>/dev/null | grep -Eo '[0-9]{4}-[0-9]{2}-[0-9]{2}' | sort -u | tail -n 30 | while read -r day; do
                printf '[%s]\n' "$day"
                nlbw -t "$day" -c csv -g mac -o mac -q 2>/dev/null
            done
            ;;
    esac
    """#
}
