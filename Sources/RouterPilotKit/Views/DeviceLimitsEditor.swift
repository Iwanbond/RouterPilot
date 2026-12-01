import SwiftUI

/// Modernized per-device Limits & Schedule editor (#52):
/// toggle-first controls, quick presets, non-truncating equal-width weekday pills,
/// phone-clock rule creation, and zero geo-referencing timezone strings.
struct DeviceLimitsEditor: View {
    @Environment(RouterService.self) private var service
    @Binding var draft: DeviceLimits
    let saved: DeviceLimits
    let deviceName: String
    let onClear: () -> Void

    @State private var downText = ""
    @State private var upText = ""
    @State private var speedEnabled = false
    @State private var dailyEnabled = false
    @State private var cutoffEnabled = false

    private var routerTZ: TimeZone {
        ScheduleClock.routerTimeZone(
            zonename: service.settings?.zonename ?? "",
            posix: service.settings?.timezone ?? ""
        )
    }

    private var phoneTZ: TimeZone { .current }

    private var hasUnsavedChanges: Bool {
        draft != saved
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            statusHeader
            if let clockNote = Self.clockDifferenceNote(phone: phoneTZ, router: routerTZ) {
                clockDifferenceBanner(clockNote)
            }
            speedCard
            dailyLimitCard
            cutoffCard
            scheduleCard
            actionFooter
        }
        .onAppear(perform: syncLocalControlsFromDraft)
        .onChange(of: draft) { _, _ in
            syncLocalControlsFromDraft()
        }
    }

    // MARK: - Header & Clock Notice

    @ViewBuilder
    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reason = saved.offReason {
                Label(
                    L("Сейчас ограничено: \(reason.title)"),
                    systemImage: "pause.circle.fill"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.orange)
            } else {
                Text(Self.summary(saved))
                    .font(.subheadline)
                    .foregroundStyle(saved.isEmpty ? .secondary : .primary)
            }

            if saved.dailyMinutes > 0 {
                let used = min(saved.usedMinutes, saved.dailyMinutes)
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: Double(used), total: Double(max(1, saved.dailyMinutes)))
                        .tint(saved.usedMinutes >= saved.dailyMinutes ? .orange : .accentColor)
                    Text(L("Использовано сегодня: \(Self.formatMinutes(saved.usedMinutes)) из \(Self.formatMinutes(saved.dailyMinutes))"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func clockDifferenceBanner(_ text: String) -> some View {
        Label(text, systemImage: "clock.badge.exclamationmark")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Speed Card

    private var speedCard: some View {
        editorBlock {
            Toggle(isOn: speedToggleBinding) {
                Label(L("Ограничить скорость"), systemImage: "speedometer")
                    .font(.subheadline.weight(.semibold))
            }

            if speedEnabled {
                speedPresetsRow
                HStack(spacing: 12) {
                    speedField(title: L("Приём"), text: $downText) {
                        draft.downKbit = Self.parseSpeedKbit(downText)
                    }
                    speedField(title: L("Отдача"), text: $upText) {
                        draft.upKbit = Self.parseSpeedKbit(upText)
                    }
                }
                Text(L("Укажите лимит в Мбит/с для одного направления или обоих."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var speedToggleBinding: Binding<Bool> {
        Binding(
            get: { speedEnabled },
            set: { on in
                speedEnabled = on
                if on {
                    if draft.downKbit == 0 && draft.upKbit == 0 {
                        draft.downKbit = 50_000
                        draft.upKbit = 50_000
                    }
                    downText = Self.formatMbit(draft.downKbit)
                    upText = Self.formatMbit(draft.upKbit)
                } else {
                    draft.downKbit = 0
                    draft.upKbit = 0
                    downText = ""
                    upText = ""
                }
            }
        )
    }

    private var speedPresetsRow: some View {
        let presets = [10, 25, 50, 100]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { mbit in
                    let kbit = mbit * 1000
                    let active = draft.downKbit == kbit && draft.upKbit == kbit
                    presetChip(L("\(mbit) Мбит/с"), selected: active) {
                        draft.downKbit = kbit
                        draft.upKbit = kbit
                        downText = "\(mbit)"
                        upText = "\(mbit)"
                    }
                }
            }
        }
    }

    private func speedField(title: String, text: Binding<String>, onCommit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField("50", text: text)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .onChange(of: text.wrappedValue) { _, _ in onCommit() }
                Text(L("Мбит/с"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Daily Limit Card

    private var dailyLimitCard: some View {
        editorBlock {
            Toggle(isOn: dailyToggleBinding) {
                Label(L("Лимит времени в день"), systemImage: "hourglass")
                    .font(.subheadline.weight(.semibold))
            }

            if dailyEnabled {
                dailyPresetsRow
                Stepper(value: dailyStepperBinding, in: 15...720, step: 15) {
                    HStack {
                        Text(L("В день"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(Self.formatMinutes(draft.dailyMinutes))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                }
            }
        }
    }

    private var dailyToggleBinding: Binding<Bool> {
        Binding(
            get: { dailyEnabled },
            set: { on in
                dailyEnabled = on
                if on {
                    if draft.dailyMinutes <= 0 { draft.dailyMinutes = 120 }
                } else {
                    draft.dailyMinutes = 0
                }
            }
        )
    }

    private var dailyStepperBinding: Binding<Int> {
        Binding(
            get: { max(15, draft.dailyMinutes) },
            set: { draft.dailyMinutes = $0 }
        )
    }

    private var dailyPresetsRow: some View {
        let presets: [(String, Int)] = [
            (L("30 мин"), 30),
            (L("1 ч"), 60),
            (L("2 ч"), 120),
            (L("3 ч"), 180),
            (L("4 ч"), 240),
        ]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(presets, id: \.1) { label, mins in
                    presetChip(label, selected: draft.dailyMinutes == mins) {
                        draft.dailyMinutes = mins
                    }
                }
            }
        }
    }

    // MARK: - Cutoff Card

    private var cutoffCard: some View {
        editorBlock {
            Toggle(isOn: cutoffToggleBinding) {
                Label(L("Отбой (ночная пауза)"), systemImage: "moon.stars")
                    .font(.subheadline.weight(.semibold))
            }

            if cutoffEnabled {
                cutoffPresetsRow
                HStack {
                    Text(L("Выключать с"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    DatePicker(
                        L("Отбой"),
                        selection: cutoffDateBinding,
                        displayedComponents: .hourAndMinute
                    )
                    .labelsHidden()
                }
                Text(L("Интернет отключается в выбранное время до полуночи по часам телефона."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var cutoffToggleBinding: Binding<Bool> {
        Binding(
            get: { cutoffEnabled },
            set: { on in
                cutoffEnabled = on
                draft.cutoff = on ? (draft.cutoff ?? "22:00") : nil
            }
        )
    }

    private var cutoffDateBinding: Binding<Date> {
        Binding(
            get: { Self.dateFromHHMM(draft.cutoff ?? "22:00") },
            set: { date in
                let hm = Calendar.current.dateComponents([.hour, .minute], from: date)
                draft.cutoff = String(format: "%02d:%02d", hm.hour ?? 22, hm.minute ?? 0)
            }
        )
    }

    private var cutoffPresetsRow: some View {
        let presets = ["21:00", "22:00", "23:00"]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { hhmm in
                    presetChip(hhmm, selected: draft.cutoff == hhmm) {
                        draft.cutoff = hhmm
                    }
                }
            }
        }
    }

    // MARK: - Schedule Card

    private var scheduleCard: some View {
        editorBlock {
            HStack {
                Label(L("Расписание доступа"), systemImage: "calendar.badge.clock")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    let defaultDays: Set<Int> = draft.schedule.isEmpty ? [1, 2, 3, 4, 5] : [6, 7]
                    draft.schedule.append(DeviceLimits.Window(days: defaultDays, start: 8 * 60, end: 22 * 60))
                } label: {
                    Label(L("Добавить"), systemImage: "plus")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if draft.schedule.isEmpty {
                Text(L("Доступ по времени не ограничен — интернет открыт всегда, кроме отбоя и дневного лимита."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach($draft.schedule) { $window in
                    let idx = draft.schedule.firstIndex(where: { $0.id == window.id }) ?? 0
                    scheduleWindowView(window: $window, index: idx)
                }
            }
        }
    }

    private func scheduleWindowView(window: Binding<DeviceLimits.Window>, index: Int) -> some View {
        let w = window.wrappedValue
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Окно \(index + 1)"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(role: .destructive) {
                    draft.schedule.removeAll { $0.id == w.id }
                } label: {
                    Image(systemName: "trash")
                        .font(.subheadline)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .accessibilityLabel(L("Удалить окно"))
            }

            HStack(spacing: 4) {
                ForEach(1...7, id: \.self) { day in
                    let active = w.days.contains(day)
                    Button {
                        toggleDay(day, window: window)
                    } label: {
                        Text(ScheduleClock.weekdayShort[day - 1])
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .foregroundStyle(active ? .white : .primary)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(active ? Color.accentColor : Color.secondary.opacity(0.14))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 6) {
                dayPresetButton(L("Будни"), target: [1, 2, 3, 4, 5], window: window)
                dayPresetButton(L("Выходные"), target: [6, 7], window: window)
                dayPresetButton(L("Все дни"), target: Set(1...7), window: window)
                Spacer(minLength: 0)
            }

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text(L("С")).font(.subheadline).foregroundStyle(.secondary)
                    DatePicker("", selection: windowStartBinding(window), displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
                Spacer()
                HStack(spacing: 6) {
                    Text(L("до")).font(.subheadline).foregroundStyle(.secondary)
                    DatePicker("", selection: windowEndBinding(window), displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func toggleDay(_ day: Int, window: Binding<DeviceLimits.Window>) {
        var next = window.wrappedValue.days
        if next.contains(day) {
            guard next.count > 1 else { return }
            next.remove(day)
        } else {
            next.insert(day)
        }
        window.wrappedValue.days = next
    }

    private func dayPresetButton(_ title: String, target: Set<Int>, window: Binding<DeviceLimits.Window>) -> some View {
        let active = window.wrappedValue.days == target
        return presetChip(title, selected: active) {
            window.wrappedValue.days = target
        }
    }

    private func windowStartBinding(_ window: Binding<DeviceLimits.Window>) -> Binding<Date> {
        Binding(
            get: { Self.dateFromMinutes(window.wrappedValue.start) },
            set: { date in
                let hm = Calendar.current.dateComponents([.hour, .minute], from: date)
                let start = (hm.hour ?? 0) * 60 + (hm.minute ?? 0)
                window.wrappedValue.start = min(start, 23 * 60 + 45)
                if window.wrappedValue.end <= window.wrappedValue.start {
                    window.wrappedValue.end = min(1440, window.wrappedValue.start + 60)
                }
            }
        )
    }

    private func windowEndBinding(_ window: Binding<DeviceLimits.Window>) -> Binding<Date> {
        Binding(
            get: { Self.dateFromMinutes(min(window.wrappedValue.end, 1439)) },
            set: { date in
                let hm = Calendar.current.dateComponents([.hour, .minute], from: date)
                var end = (hm.hour ?? 0) * 60 + (hm.minute ?? 0)
                if end == 0 { end = 1440 }
                window.wrappedValue.end = max(end, window.wrappedValue.start + 15)
            }
        )
    }

    // MARK: - Actions Footer

    @ViewBuilder
    private var actionFooter: some View {
        if hasUnsavedChanges {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Есть несохранённые изменения"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                HStack(spacing: 12) {
                    Button {
                        draft = Self.phoneDraft(from: saved, service: service)
                        syncLocalControlsFromDraft()
                    } label: {
                        Text(L("Отменить"))
                            .frame(maxWidth: .infinity)
                    }
                    .cancelActionButtonStyle()

                    Button {
                        let payload = routerForm(draft)
                        let desc = payload.isEmpty
                            ? L("Снять ограничения для \(deviceName)")
                            : L("Сохранить ограничения для \(deviceName)")
                        service.requestApply(description: desc) {
                            await service.setLimits(payload, name: deviceName)
                        }
                    } label: {
                        Text(L("Сохранить"))
                            .frame(maxWidth: .infinity)
                    }
                    .primaryActionButtonStyle()
                    .disabled(service.isBusy)
                }
            }
        }

        if !saved.isEmpty {
            Button(role: .destructive) {
                onClear()
            } label: {
                Text(L("Сбросить ограничения"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(service.isBusy)
        }
    }

    // MARK: - Helpers & Reusable Builders

    private func editorBlock<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func presetChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(selected ? .accentColor : .secondary)
    }

    private func syncLocalControlsFromDraft() {
        speedEnabled = draft.downKbit > 0 || draft.upKbit > 0
        downText = draft.downKbit > 0 ? Self.formatMbit(draft.downKbit) : ""
        upText = draft.upKbit > 0 ? Self.formatMbit(draft.upKbit) : ""
        dailyEnabled = draft.dailyMinutes > 0
        cutoffEnabled = draft.cutoff != nil
    }

    private func routerForm(_ phoneDraft: DeviceLimits) -> DeviceLimits {
        var d = phoneDraft.editable
        d.timeZoneID = phoneTZ.identifier
        return d
    }

    // MARK: - Static Formatting & Conversion

    static func phoneDraft(from router: DeviceLimits, service: RouterService) -> DeviceLimits {
        let rTZ = ScheduleClock.routerTimeZone(
            zonename: service.settings?.zonename ?? "",
            posix: service.settings?.timezone ?? router.legacyTimeZone ?? ""
        )
        let sourceTZ = router.timeZoneID.flatMap { TimeZone(identifier: $0) } ?? rTZ
        let phone = TimeZone.current
        var d = router.editable
        d.cutoff = ScheduleClock.cutoffToPhone(router.cutoff, phone: phone, router: sourceTZ)
        d.schedule = router.schedule.flatMap { ScheduleClock.toPhone($0, phone: phone, router: sourceTZ) }
        d.timeZoneID = phone.identifier
        return d
    }

    /// Neutral non-geographic clock-difference message shown only when router & phone clocks differ.
    static func clockDifferenceNote(phone: TimeZone, router: TimeZone, now: Date = Date()) -> String? {
        let diff = phone.secondsFromGMT(for: now) - router.secondsFromGMT(for: now)
        guard diff != 0 else { return nil }
        let absSeconds = abs(diff)
        let hours = absSeconds / 3600
        let mins = (absSeconds % 3600) / 60
        let sign = diff > 0 ? "+" : "−"
        let delta = mins == 0
            ? L("\(sign)\(hours) ч")
            : L("\(sign)\(hours) ч \(mins) мин")
        return L("Часы телефона и Wi‑Fi роутера различаются (\(delta)). Правила задаются по времени телефона — Wi‑Fi роутер пересчитает их автоматически.")
    }

    static func summary(_ limits: DeviceLimits) -> String {
        if limits.isEmpty {
            return L("Ограничений нет — интернет доступен всегда, пока не сработают другие правила.")
        }
        var parts: [String] = []
        if limits.downKbit > 0 || limits.upKbit > 0 {
            let down = limits.downKbit > 0 ? "↓\(formatMbit(limits.downKbit))" : "↓∞"
            let up = limits.upKbit > 0 ? "↑\(formatMbit(limits.upKbit))" : "↑∞"
            parts.append(L("скорость \(down) \(up) Мбит/с"))
        }
        if limits.dailyMinutes > 0 {
            parts.append(L("до \(formatMinutes(limits.dailyMinutes)) в день"))
        }
        if let cutoff = limits.cutoff {
            parts.append(L("отбой в \(cutoff)"))
        }
        if !limits.schedule.isEmpty {
            parts.append(L("окон расписания: \(limits.schedule.count)"))
        }
        return L("Действует: \(parts.joined(separator: ", ")).")
    }

    private static func parseSpeedKbit(_ text: String) -> Int {
        DeviceLimits.parseMbit(text)
    }

    private static func formatMbit(_ kbit: Int) -> String {
        guard kbit > 0 else { return "" }
        if kbit % 1000 == 0 { return "\(kbit / 1000)" }
        return String(format: "%.1f", Double(kbit) / 1000.0)
    }

    private static func formatMinutes(_ minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return L("\(m) мин") }
        if m == 0 { return L("\(h) ч") }
        return L("\(h) ч \(m) мин")
    }

    private static func dateFromHHMM(_ hhmm: String) -> Date {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        let minutes = parts.count == 2 ? (parts[0] * 60 + parts[1]) : 22 * 60
        return dateFromMinutes(minutes)
    }

    private static func dateFromMinutes(_ minutes: Int) -> Date {
        let clamped = max(0, min(1439, minutes))
        return Calendar.current.date(bySettingHour: clamped / 60, minute: clamped % 60, second: 0, of: Date()) ?? Date()
    }
}
