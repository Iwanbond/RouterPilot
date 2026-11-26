import Foundation

/// Display and migration of legacy router-local windows. New rules keep their
/// original IANA zone on the router rather than storing a one-time UTC offset.
///
/// **Rule meaning:** “разрешено с 06:00” = 06:00 on the **phone**, not “when
/// the router’s clock shows 06:00”. Example: phone 06:00 / router 03:00 → user
/// sets 06:00–20:00 → ctl-set keeps 06:00–20:00 plus the phone's timezone.
///
/// Only legacy rules without timeZoneID store router-local numbers. New rules
/// execute in their saved zone, independent of the router's system timezone.
enum ScheduleClock {
    /// Prefer IANA zonename from settings; map known POSIX `tz=` strings; else phone.
    static func routerTimeZone(zonename: String, posix: String) -> TimeZone {
        let zone = zonename.trimmingCharacters(in: .whitespaces)
        if !zone.isEmpty, let z = TimeZone(identifier: zone) { return z }
        let posixTrim = posix.trimmingCharacters(in: .whitespaces)
        if let match = TimeZoneChoice.common.first(where: { $0.tz == posixTrim || $0.zonename == posixTrim }) {
            if let z = TimeZone(identifier: match.zonename) { return z }
        }
        if !posixTrim.isEmpty, let z = TimeZone(identifier: posixTrim) { return z }
        return .current
    }

    /// Phone-local window for editing; `w` is router-local from ctl-list.
    static func toPhone(_ w: DeviceLimits.Window, phone: TimeZone, router: TimeZone) -> [DeviceLimits.Window] {
        convert(w, from: router, to: phone)
    }

    /// Router-local window for ctl-set; `w` is phone-local from the pickers.
    static func toRouter(_ w: DeviceLimits.Window, phone: TimeZone, router: TimeZone) -> [DeviceLimits.Window] {
        convert(w, from: phone, to: router)
    }

    /// Shift an absolute weekday+time from one zone to another (days may move
    /// across midnight).
    static func convert(_ w: DeviceLimits.Window, from: TimeZone, to: TimeZone, near: Date = Date()) -> [DeviceLimits.Window] {
        guard w.start >= 0, w.end <= 1440, w.start < w.end else { return [] }
        if from.identifier == to.identifier { return [w] }
        var source = calendar(from)
        let target = calendar(to)
        var result: [DeviceLimits.Window] = []
        for day in w.days.sorted() where (1...7).contains(day) {
            guard let start = date(isoWeekday: day, minutes: w.start, near: near, calendar: &source),
                  let sourceEnd = source.date(bySettingHour: w.end == 1440 ? 0 : w.end / 60,
                                              minute: w.end % 60, second: 0, of: start),
                  let end = w.end == 1440 ? source.date(byAdding: .day, value: 1, to: sourceEnd) : sourceEnd else { continue }
            var cursor = start
            while cursor < end {
                guard let midnight = target.date(byAdding: .day, value: 1, to: target.startOfDay(for: cursor)) else { break }
                let stop = min(end, midnight)
                let a = target.component(.hour, from: cursor) * 60 + target.component(.minute, from: cursor)
                let b = stop == midnight ? 1440 : target.component(.hour, from: stop) * 60 + target.component(.minute, from: stop)
                let iso = isoWeekday(target.component(.weekday, from: cursor))
                if a < b {
                    if let i = result.firstIndex(where: { $0.start == a && $0.end == b }) { result[i].days.insert(iso) }
                    else { result.append(.init(days: [iso], start: a, end: b)) }
                }
                cursor = stop
            }
        }
        return result.sorted { ($0.days.min() ?? 0, $0.start) < ($1.days.min() ?? 0, $1.start) }
    }

    static func cutoffToPhone(_ hhmm: String?, phone: TimeZone, router: TimeZone) -> String? {
        shiftCutoff(hhmm, from: router, to: phone)
    }

    static func cutoffToRouter(_ hhmm: String?, phone: TimeZone, router: TimeZone) -> String? {
        shiftCutoff(hhmm, from: phone, to: router)
    }

    static func shiftCutoff(_ hhmm: String?, from: TimeZone, to: TimeZone) -> String? {
        guard let hhmm, let m = minutes(hhmm) else { return hhmm }
        if from.identifier == to.identifier { return hhmm }
        let cal = calendar(from)
        let now = Date()
        let day = isoWeekday(cal.component(.weekday, from: now))
        let shifted = shift(day: day, minutes: m, from: from, to: to)
        return DeviceLimits.Window.hhmm(shifted.minutes)
    }

    static func shift(day isoDay: Int, minutes: Int, from: TimeZone, to: TimeZone) -> (day: Int, minutes: Int) {
        var cal = calendar(from)
        let now = Date()
        guard let base = date(isoWeekday: isoDay, minutes: minutes, near: now, calendar: &cal) else {
            return (isoDay, minutes)
        }
        cal.timeZone = to
        let wd = cal.component(.weekday, from: base)
        let h = cal.component(.hour, from: base)
        let m = cal.component(.minute, from: base)
        return (isoWeekday(wd), h * 60 + m)
    }

    /// Dual label when zones differ: phone is the rule, router is the stored translation.
    static func previewLine(phone: DeviceLimits.Window, router: DeviceLimits.Window) -> String {
        let phoneDays = dayPart(phone.days)
        let routerDays = dayPart(router.days)
        let phoneRange = rangeText(phone)
        let routerRange = rangeText(router)
        if phoneRange == routerRange && phone.days == router.days {
            return "\(phoneDays) \(phoneRange)"
        }
        let phoneBit = "\(phoneDays) \(phoneRange)"
        let routerBit = phone.days == router.days
            ? routerRange
            : "\(routerDays) \(routerRange)"
        return L("на телефоне \(phoneBit) · на Wi‑Fi роутере \(routerBit)")
    }

    static func rangeText(_ w: DeviceLimits.Window) -> String {
        "\(DeviceLimits.Window.hhmm(w.start))–\(DeviceLimits.Window.hhmm(w.end))"
    }

    static var weekdayShort: [String] {
        [L("Пн"), L("Вт"), L("Ср"), L("Чт"), L("Пт"), L("Сб"), L("Вс")]
    }

    // MARK: - helpers

    private static func dayPart(_ days: Set<Int>) -> String {
        let sorted = days.sorted()
        if sorted.isEmpty { return L("дни") }
        let names = weekdayShort
        return sorted.map { names[$0 - 1] }.joined(separator: " ")
    }

    private static func calendar(_ tz: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c
    }

    /// Gregorian weekday (1=Sun…7=Sat) → ISO (1=Mon…7=Sun).
    private static func isoWeekday(_ gregorian: Int) -> Int {
        gregorian == 1 ? 7 : gregorian - 1
    }

    private static func gregorianWeekday(iso: Int) -> Int {
        iso == 7 ? 1 : iso + 1
    }

    private static func minutes(_ hhmm: String) -> Int? {
        let p = hhmm.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2 else { return nil }
        return p[0] * 60 + p[1]
    }

    private static func date(isoWeekday: Int, minutes: Int, near: Date, calendar cal: inout Calendar) -> Date? {
        let want = gregorianWeekday(iso: isoWeekday)
        for offset in 0..<8 {
            guard let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: near)) else { continue }
            if cal.component(.weekday, from: day) != want { continue }
            return cal.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
        }
        return nil
    }
}
