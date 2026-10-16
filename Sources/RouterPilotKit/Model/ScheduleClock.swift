import Foundation

/// Phone wall-clock ↔ router-local translation for device-limit windows.
///
/// **Rule meaning:** “разрешено с 06:00” = 06:00 on the **phone**, not “when
/// the router’s clock shows 06:00”. Example: phone 06:00 / router 03:00 → user
/// sets 06:00–20:00 → ctl-set writes 03:00–17:00 so access opens **now**.
///
/// Stored `DeviceLimits` / ctl-list times are always **router-local** (what
/// `pilot_ctl` compares to `/etc/TZ`). The UI edits phone-local values.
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
    static func toPhone(_ w: DeviceLimits.Window, phone: TimeZone, router: TimeZone) -> DeviceLimits.Window {
        convert(w, from: router, to: phone)
    }

    /// Router-local window for ctl-set; `w` is phone-local from the pickers.
    static func toRouter(_ w: DeviceLimits.Window, phone: TimeZone, router: TimeZone) -> DeviceLimits.Window {
        convert(w, from: phone, to: router)
    }

    /// Shift an absolute weekday+time from one zone to another (days may move
    /// across midnight).
    static func convert(_ w: DeviceLimits.Window, from: TimeZone, to: TimeZone) -> DeviceLimits.Window {
        if from.identifier == to.identifier { return w }
        let sampleDays = w.days.isEmpty ? Set(1...7) : w.days
        guard let anchor = sampleDays.sorted().first else { return w }
        let startShift = shift(day: anchor, minutes: w.start, from: from, to: to)
        let endMinutes = min(max(w.end, w.start), 24 * 60)
        let endShift = shift(day: anchor, minutes: endMinutes == 24 * 60 ? 23 * 60 + 59 : endMinutes, from: from, to: to)
        var days = Set<Int>()
        for day in sampleDays {
            days.insert(shift(day: day, minutes: w.start, from: from, to: to).day)
        }
        var end = endShift.minutes
        if w.end >= 24 * 60 { end = 24 * 60 }
        // Router stores one start/end for the day set; keep duration if the
        // end landed on another calendar day relative to start.
        if end <= startShift.minutes && w.end > w.start {
            end = min(startShift.minutes + (w.end - w.start), 24 * 60)
        }
        return DeviceLimits.Window(days: days, start: startShift.minutes, end: end)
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
        return "на телефоне \(phoneBit) · на роутере \(routerBit)"
    }

    static func rangeText(_ w: DeviceLimits.Window) -> String {
        "\(DeviceLimits.Window.hhmm(w.start))–\(DeviceLimits.Window.hhmm(min(w.end, 23 * 60 + 59)))"
    }

    static let weekdayShort = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]

    // MARK: - helpers

    private static func dayPart(_ days: Set<Int>) -> String {
        let sorted = days.sorted()
        if sorted.isEmpty { return "дни" }
        return sorted.map { weekdayShort[$0 - 1] }.joined(separator: " ")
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
