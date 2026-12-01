import SwiftUI

/// Speed / daily / cutoff / schedule editor.
/// Rules retain the editing device's timezone. Router-local conversions below
/// are previews and migration of old rules, not the persisted rule format.
struct DeviceLimitsEditor: View {
    @Environment(RouterService.self) private var service
    @Binding var draft: DeviceLimits
    let saved: DeviceLimits
    let deviceName: String
    var style: Style = .list
    var onClear: () -> Void

    enum Style { case list, card }

    @State private var speedExpanded = false
    @State private var timeExpanded = true
    @State private var scheduleExpanded = false

    private var phoneTZ: TimeZone { draft.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current }
    private var routerTZ: TimeZone {
        ScheduleClock.routerTimeZone(
            zonename: service.settings?.zonename ?? "",
            posix: service.limits.routerTZ
        )
    }

    private var dirty: Bool {
        routerForm(draft).editable != saved.editable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            offlineBanner
            savedSummary
            speedSection
            timeSection
            scheduleSection
            if dirty {
                ApplyBar(note: L("Есть несохранённые изменения")) {
                    Button(L("Отменить")) { reloadFromSaved() }
                        .cancelActionButtonStyle()
                        .accessibilityIdentifier("device.limits.cancel")
                    Button(L("Сохранить")) { Task { await save() } }
                        .primaryActionButtonStyle()
                        .disabled(service.isBusy)
                        .accessibilityIdentifier("device.limits.save")
                }
            }
            if !saved.isEmpty {
                Button(L("Снять ограничения…"), role: .destructive, action: onClear)
                    .disabled(service.isBusy)
                    .accessibilityIdentifier("device.limits.clear")
            }
            footerBlock
        }
        .disabled(service.isBusy)
        .onAppear { syncSectionExpansion() }
        .onChange(of: saved.editable) { _, _ in syncSectionExpansion() }
    }

    private var offlineBanner: some View {
        Group {
            if let reason = saved.offReason {
                VStack(alignment: .leading, spacing: 6) {
                    Label(L("Сейчас без интернета: \(reason.title)"), systemImage: "moon.zzz.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(offlineExplanation(reason))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: Self.nestedSurfaceCornerRadius, style: .continuous))
                .accessibilityIdentifier("device.limits.off")
            }
        }
    }

    private var savedSummary: some View {
        Text(Self.summary(saved))
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var speedSection: some View {
        sectionDisclosure(L("Скорость"), expanded: $speedExpanded, count: (draft.downKbit > 0 ? 1 : 0) + (draft.upKbit > 0 ? 1 : 0)) {
            Text(L("0 — без ограничения. Значения в Мбит/с."))
                .font(.caption).foregroundStyle(.secondary)
            speedRow(L("Приём"), kbit: $draft.downKbit, id: "device.limits.down")
            speedRow(L("Отдача"), kbit: $draft.upKbit, id: "device.limits.up")
        }
    }

    private var timeSection: some View {
        let active = (draft.dailyMinutes > 0 ? 1 : 0) + (draft.cutoff != nil ? 1 : 0)
        return sectionDisclosure(L("Время и отбой"), expanded: $timeExpanded, count: active) {
            dailyRow
            cutoffRow
        }
    }

    private var scheduleSection: some View {
        sectionDisclosure(L("Расписание"), expanded: $scheduleExpanded, count: draft.schedule.count) {
            scheduleBlock
        }
    }

    private func sectionDisclosure<Content: View>(
        _ title: String,
        expanded: Binding<Bool>,
        count: Int,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let trailing = count > 0 ? "\(count)" : L("выкл.")
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.wrappedValue.toggle()
            } label: {
                HStack {
                    Text(title).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(trailing).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded.wrappedValue {
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Self.nestedSurfaceCornerRadius, style: .continuous))
            }
        }
    }

    private var footerBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(footerLines, id: \.self) { line in
                Text(line).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func syncSectionExpansion() {
        speedExpanded = saved.downKbit > 0 || saved.upKbit > 0
        timeExpanded = saved.dailyMinutes > 0 || saved.cutoff != nil || saved.offReason != nil
        scheduleExpanded = !saved.schedule.isEmpty || saved.offReason == .schedule
        if saved.offReason != nil {
            timeExpanded = true
            scheduleExpanded = scheduleExpanded || saved.offReason == .schedule
        }
    }

    private func offlineExplanation(_ reason: DeviceLimits.OffReason) -> String {
        switch reason {
        case .quota:
            return L("Дневной лимит \(Self.minutesText(saved.dailyMinutes)) исчерпан (сегодня \(Self.minutesText(saved.usedMinutes))). Интернет включится завтра или после снятия лимита.")
        case .cutoff:
            if let c = saved.cutoff {
                return L("Действует отбой с \(c) до полуночи по поясу правила (\(phoneTZ.identifier)).")
            }
            return L("Действует отбой до полуночи по поясу правила.")
        case .schedule:
            return L("Сейчас вне разрешённых окон расписания. Интернет появится в ближайшем окне или после правки правил.")
        case .clock:
            return L("Wi‑Fi роутер не смог сверить время правила с поясом устройства. Проверьте расписание и сохраните заново.")
        }
    }

    static func summary(_ limits: DeviceLimits) -> String {
        var parts: [String] = []
        if limits.downKbit > 0 || limits.upKbit > 0 {
            let down = limits.downKbit > 0 ? mbitText(limits.downKbit) : "—"
            let up = limits.upKbit > 0 ? mbitText(limits.upKbit) : "—"
            parts.append(L("Скорость ≤ \(down) / \(up) Мбит/с"))
        }
        if limits.dailyMinutes > 0 {
            parts.append(L("В день \(minutesText(limits.dailyMinutes))"))
        }
        if let c = limits.cutoff {
            parts.append(L("Отбой \(c)"))
        }
        if !limits.schedule.isEmpty {
            parts.append(L("Окон расписания: \(limits.schedule.count)"))
        }
        if parts.isEmpty {
            return L("Ограничений нет — интернет доступен, пока не сработают другие правила.")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - TZ bridge

    /// Call when seeding draft from ctl-list (router-local → phone-local).
    static func phoneDraft(from router: DeviceLimits, service: RouterService) -> DeviceLimits {
        if router.timeZoneID != nil { return router }
        let phone = TimeZone.current
        let rTZ = ScheduleClock.routerTimeZone(
            zonename: router.legacyTimeZone == nil ? (service.settings?.zonename ?? "") : "",
            posix: router.legacyTimeZone ?? service.limits.routerTZ
        )
        var d = router
        d.cutoff = ScheduleClock.cutoffToPhone(router.cutoff, phone: phone, router: rTZ)
        d.schedule = router.schedule.flatMap { ScheduleClock.toPhone($0, phone: phone, router: rTZ) }
        d.timeZoneID = phone.identifier
        d.legacyTimeZone = nil
        return d
    }

    private func routerForm(_ phone: DeviceLimits) -> DeviceLimits {
        var d = phone
        d.schedule = phone.schedule
            .filter { !$0.days.isEmpty && $0.end > $0.start }
        d.timeZoneID = phoneTZ.identifier
        d.legacyTimeZone = nil
        return d
    }

    private func reloadFromSaved() {
        draft = Self.phoneDraft(from: saved, service: service)
    }

    private func save() async {
        guard await service.askToApply(description: L("\(deviceName): Wi‑Fi роутер сохранит новые ограничения.")) else { return }
        await service.setLimits(routerForm(draft), name: deviceName)
        draft = Self.phoneDraft(
            from: service.limits.limits[draft.mac.lowercased()] ?? DeviceLimits(mac: draft.mac),
            service: service
        )
    }

    // MARK: - Rows

    private func speedRow(_ title: String, kbit: Binding<Int>, id: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            TextField("0", text: Binding(
                get: { kbit.wrappedValue == 0 ? "" : Self.mbitText(kbit.wrappedValue) },
                set: { kbit.wrappedValue = Self.parseMbit($0) }
            ))
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
            .accessibilityIdentifier(id)
            Text(L("Мбит/с")).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private var dailyRow: some View {
        HStack {
            Text(L("В день")).foregroundStyle(.secondary)
            Spacer()
            TextField("0", text: Binding(
                get: { draft.dailyMinutes == 0 ? "" : String(draft.dailyMinutes) },
                set: { draft.dailyMinutes = min(max(Int($0.filter(\.isNumber)) ?? 0, 0), 1440) }
            ))
            #if os(iOS)
            .keyboardType(.numberPad)
            #endif
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
            .accessibilityIdentifier("device.limits.daily")
            Text(L("мин")).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private var cutoffRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Отбой")).foregroundStyle(.secondary)
                Spacer()
                if draft.cutoff != nil {
                    DatePicker("", selection: Binding(
                        get: { Self.date(from: draft.cutoff ?? "22:00") },
                        set: { draft.cutoff = Self.hhmm($0) }
                    ), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .accessibilityIdentifier("device.limits.cutoff")
                    Button(L("Нет")) { draft.cutoff = nil }
                } else {
                    Button(L("Задать…")) { draft.cutoff = "22:00" }
                        .accessibilityIdentifier("device.limits.cutoff.add")
                }
            }
            .font(.callout)
            if let phone = draft.cutoff, let router = ScheduleClock.cutoffToRouter(phone, phone: phoneTZ, router: routerTZ), phone != router {
                Text(L("отбой \(phone) в поясе правила · сейчас \(router) в поясе Wi‑Fi роутера"))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private var scheduleBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Окна, отбой и начало суток — в поясе устройства при сохранении правила: \(phoneTZ.identifier)."))
                .font(.caption).foregroundStyle(.secondary)
            if draft.schedule.isEmpty {
                Text(L("Окон нет — расписание не ограничивает доступ."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach($draft.schedule) { $window in
                let index = draft.schedule.firstIndex(where: { $0.id == $window.wrappedValue.id }) ?? 0
                scheduleCard(window: $window, index: index)
            }
            Button {
                draft.schedule.append(DeviceLimits.Window(days: [1, 2, 3, 4, 5], start: 8 * 60, end: 22 * 60))
            } label: {
                Label(L("Добавить окно"), systemImage: "plus.circle")
            }
            .accessibilityIdentifier("device.limits.schedule.add")
            if !draft.schedule.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Превью")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(draft.schedule) { w in
                        let router = ScheduleClock.toRouter(w, phone: phoneTZ, router: routerTZ)
                        Text(router.map { ScheduleClock.previewLine(phone: w, router: $0) }.joined(separator: "; "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func scheduleCard(window: Binding<DeviceLimits.Window>, index: Int) -> some View {
        let currentWindow = window.wrappedValue
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Окно \(index + 1)")).font(.subheadline.weight(.semibold))
                Spacer()
                Button(L("Удалить"), role: .destructive) {
                    draft.schedule.removeAll { $0.id == currentWindow.id }
                }
                .font(.callout)
                .accessibilityIdentifier("device.limits.schedule.\(index).remove")
            }
            HStack(spacing: 4) {
                ForEach(1...7, id: \.self) { day in
                    let on = window.wrappedValue.days.contains(day)
                    Button(ScheduleClock.weekdayShort[day - 1]) {
                        if on { window.wrappedValue.days.remove(day) }
                        else { window.wrappedValue.days.insert(day) }
                    }
                    .buttonStyle(.bordered)
                    .tint(on ? Color.accentColor : .secondary)
                    .font(.caption.weight(.semibold))
                    .accessibilityIdentifier("device.limits.schedule.\(index).day.\(day)")
                }
            }
            HStack {
                DatePicker(L("С"), selection: Binding(
                    get: { Self.date(minutes: window.wrappedValue.start) },
                    set: { window.wrappedValue.start = Self.minutes($0) }
                ), displayedComponents: .hourAndMinute)
                DatePicker(L("до"), selection: Binding(
                    get: { Self.date(minutes: min(window.wrappedValue.end, 23 * 60 + 59)) },
                    set: { window.wrappedValue.end = Self.minutes($0) }
                ), displayedComponents: .hourAndMinute)
            }
            .font(.callout)
            let phone = currentWindow
            let router = ScheduleClock.toRouter(phone, phone: phoneTZ, router: routerTZ)
            if phoneTZ.identifier != routerTZ.identifier {
                Text(router.map { ScheduleClock.previewLine(phone: phone, router: $0) }.joined(separator: "; "))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Self.nestedSurfaceCornerRadius, style: .continuous))
        .accessibilityIdentifier("device.limits.schedule.\(index)")
    }

    private var footerLines: [String] {
        var parts: [String] = []
        parts.append(L("Расписание, отбой и суточная квота считаются в сохранённом поясе \(phoneTZ.identifier), включая сезонные переводы часов."))
        let zone = service.settings?.zonename.isEmpty == false
            ? (service.settings?.zonename ?? "")
            : service.limits.routerTZ
        if !zone.isEmpty {
            var line = L("Пояс Wi‑Fi роутера (технический): \(zone)")
            if !service.limits.routerNow.isEmpty { line += ", " + L("сейчас там \(service.limits.routerNow)") }
            parts.append(line)
        }
        parts.append(L("Пустые значения — без ограничения. Минута дневного лимита засчитывается, если устройство отправило больше 20 КБ."))
        if saved.dailyMinutes > 0 {
            parts.append(L("Сегодня использовано \(Self.minutesText(saved.usedMinutes)) из \(Self.minutesText(saved.dailyMinutes))."))
        }
        return parts
    }

    private static var nestedSurfaceCornerRadius: CGFloat {
        #if os(iOS)
        12
        #else
        10
        #endif
    }

    // MARK: - formatting

    private static func mbitText(_ kbit: Int) -> String {
        let m = Double(kbit) / 1000
        return m.rounded() == m ? String(Int(m)) : String(format: "%.1f", m).replacingOccurrences(of: ".", with: ",")
    }

    private static func parseMbit(_ s: String) -> Int {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        return DeviceLimits.parseMbit(t)
    }

    private static func minutesText(_ m: Int) -> String {
        if m < 60 { return L("\(m) мин") }
        let h = m / 60, r = m % 60
        return r == 0 ? L("\(h) ч") : L("\(h) ч \(r) мин")
    }

    private static func hhmm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private static func date(from hhmm: String) -> Date {
        let p = hhmm.split(separator: ":").compactMap { Int($0) }
        var c = DateComponents(); c.hour = p.first ?? 22; c.minute = p.count > 1 ? p[1] : 0
        return Calendar.current.date(from: c) ?? Date()
    }

    private static func date(minutes: Int) -> Date {
        var c = DateComponents(); c.hour = minutes / 60; c.minute = minutes % 60
        return Calendar.current.date(from: c) ?? Date()
    }

    private static func minutes(_ d: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}
