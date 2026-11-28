import Foundation

/// Per-device speed limit, daily time and internet schedule (helper's
/// ctl-list / ctl-set). Enforced on the router in "netdev pilot_ctl", before
/// flow offload, so established connections obey it too.
///
/// **Semantics:** schedule/cutoff mean the user's wall-clock (phone TZ).
/// New rules retain their editing device's IANA zone and TZif data on the router.
/// Legacy rules without a zone are converted explicitly when edited.
struct DeviceLimits: Equatable {
    var mac: String
    /// kbit/s, 0 = no limit.
    var downKbit = 0
    var upKbit = 0
    /// Minutes of internet a day, 0 = no limit. A minute counts when the
    /// device sent more than 20 KB in it.
    var dailyMinutes = 0
    /// "HH:MM": internet off from then until midnight.
    var cutoff: String?
    /// Allowed windows; outside them internet is off. Empty = no schedule.
    var schedule: [Window] = []
    /// Minutes used today (from the router).
    var usedMinutes = 0
    /// Why the device is off right now, nil while it is online.
    var offReason: OffReason?
    var timeZoneID: String? = nil
    /// Frozen POSIX zone of a pre-timezone rule, used only for migration.
    var legacyTimeZone: String? = nil

    enum OffReason: String {
        case quota, cutoff, schedule, clock
        var title: String {
            switch self {
            case .quota: return L("время на сегодня вышло")
            case .cutoff: return L("после отбоя")
            case .schedule: return L("вне расписания")
            case .clock: return L("не удалось определить время правила")
            }
        }
    }

    struct Window: Equatable, Hashable, Identifiable {
        var id: UUID = UUID()
        /// ISO weekdays 1 (Mon) … 7 (Sun).
        var days: Set<Int>
        /// Minutes since midnight; `end` up to 1440.
        var start: Int
        var end: Int

        init(id: UUID = UUID(), days: Set<Int>, start: Int, end: Int) {
            self.id = id
            self.days = days
            self.start = start
            self.end = end
        }

        static func == (lhs: Window, rhs: Window) -> Bool {
            lhs.days == rhs.days && lhs.start == rhs.start && lhs.end == rhs.end
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(days)
            hasher.combine(start)
            hasher.combine(end)
        }

        var spec: String {
            days.sorted().map(String.init).joined() + "@" + Self.hhmm(start) + "-" + Self.hhmm(end)
        }

        static func hhmm(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }

        static func parse(_ s: Substring) -> Window? {
            let p = s.split(separator: "@")
            guard p.count == 2 else { return nil }
            let t = p[1].split(separator: "-")
            func minutes(_ x: Substring) -> Int? {
                let hm = x.split(separator: ":").compactMap { Int($0) }
                return hm.count == 2 ? hm[0] * 60 + hm[1] : nil
            }
            guard t.count == 2, let a = minutes(t[0]), let b = minutes(t[1]) else { return nil }
            return Window(days: Set(p[0].compactMap { Int(String($0)) }), start: a, end: b)
        }
    }

    var isEmpty: Bool { downKbit == 0 && upKbit == 0 && dailyMinutes == 0 && cutoff == nil && schedule.isEmpty }

    static func parseMbit(_ value: String) -> Int {
        let text = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let m = Double(text), m.isFinite, m > 0 else { return 0 }
        return Int((min(m, 1000) * 1000).rounded())
    }

    /// Limits fields that the user edits (ignores live usage / off reason).
    var editable: DeviceLimits {
        var c = self
        c.usedMinutes = 0
        c.offReason = nil
        c.legacyTimeZone = nil
        return c
    }

    /// Lines for ctl-set's stdin.
    var body: String {
        var text = """
        down=\(downKbit)
        up=\(upKbit)
        daily=\(dailyMinutes)
        cutoff=\(cutoff ?? "-")
        schedule=\(schedule.isEmpty ? "-" : schedule.map(\.spec).joined(separator: ";"))

        """
        if let id = timeZoneID, let zone = TimeZone(identifier: id) {
            text += "timezone=\(id)\ntzdata=\((zone as NSTimeZone).data.base64EncodedString())\n"
        }
        return text
    }
}

/// Output of ctl-list.
struct DeviceLimitsState: Equatable {
    var limits: [String: DeviceLimits] = [:]
    /// The router's POSIX time zone, for previews and legacy-rule migration.
    var routerTZ = ""
    /// "4 19:18": ISO weekday and time on the router.
    var routerNow = ""
    var active = false
    var cronOn = false

    static func parse(_ text: String) -> DeviceLimitsState {
        var s = DeviceLimitsState()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq], v = line[line.index(after: eq)...]
            switch k {
            case "tz": s.routerTZ = String(v)
            case "now": s.routerNow = String(v)
            case "active": s.active = v == "1"
            case "cron": s.cronOn = v == "1"
            case "rule":
                let f = v.split(separator: "|", omittingEmptySubsequences: false)
                guard f.count >= 8 else { continue }
                let mac = String(f[0])
                s.limits[mac] = DeviceLimits(
                    mac: mac, downKbit: Int(f[1]) ?? 0, upKbit: Int(f[2]) ?? 0, dailyMinutes: Int(f[3]) ?? 0,
                    cutoff: f[4] == "-" ? nil : String(f[4]),
                    schedule: f[5] == "-" ? [] : f[5].split(separator: ";").compactMap(DeviceLimits.Window.parse),
                    usedMinutes: Int(f[6]) ?? 0, offReason: DeviceLimits.OffReason(rawValue: String(f[7])),
                    timeZoneID: f.count > 8 && f[8] != "-" ? String(f[8]) : nil,
                    legacyTimeZone: f.count > 9 && f[9] != "-" ? String(f[9]) : nil)
            default: continue
            }
        }
        return s
    }
}
