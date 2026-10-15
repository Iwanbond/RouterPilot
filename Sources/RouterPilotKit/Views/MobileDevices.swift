#if os(iOS)
import SwiftUI

/// Device lists of the Network tab that are not a Wi‑Fi band.
enum DeviceGroup: String, Hashable {
    case wired, unknown, offline, all

    var title: String {
        switch self {
        case .wired: return "По кабелю"
        case .unknown: return "Подключение не определено"
        case .offline: return "Не в сети"
        case .all: return "Все устройства"
        }
    }

    var icon: String {
        switch self {
        case .wired: return "cable.connector"
        case .unknown: return "questionmark.circle"
        case .offline: return "moon.zzz"
        case .all: return Page.devices.icon
        }
    }

    func contains(_ d: LANDevice) -> Bool {
        switch self {
        case .wired: return d.online && d.isWired
        case .unknown: return d.online && d.link.isEmpty
        case .offline: return !d.online
        case .all: return true
        }
    }
}

extension RouterService {
    /// Devices on this Wi‑Fi network now. Falls back to the band for a
    /// device whose interface the router did not report.
    func devices(on radio: WiFiRadio) -> [LANDevice] {
        let band = "wifi" + radio.band.prefix(1)
        return devices.filter { d in
            d.online && (d.radioID.map { $0 == radio.id } ?? (d.link == band))
        }
    }
}

extension Array where Element == LANDevice {
    /// Named devices alphabetically, then the nameless ones by address.
    var byName: [LANDevice] {
        sorted { a, b in
            switch (a.name.isEmpty, b.name.isEmpty) {
            case (false, true): return true
            case (true, false): return false
            case (true, true): return a.ip.compare(b.ip, options: .numeric) == .orderedAscending
            case (false, false): return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }
}

/// One line of a device list: the name and, at most, a small status mark.
struct DeviceNameRow: View {
    let device: LANDevice

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(device.online ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 8, height: 8)
            Text(device.displayName)
                .foregroundStyle(device.name.isEmpty ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if device.blocked {
                Image(systemName: "nosign").foregroundStyle(.red)
            } else if device.bypass {
                Image(systemName: "arrow.up.right").foregroundStyle(.orange)
            }
        }
        .font(.body)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(device.displayName)
        .accessibilityValue(accessibilityState)
    }

    private var accessibilityState: String {
        var s = [device.online ? "в сети" : "не в сети"]
        if device.blocked { s.append("интернет выключен") } else if device.bypass { s.append("напрямую") }
        return s.joined(separator: ", ")
    }
}

private struct DeviceLink: View {
    let device: LANDevice

    var body: some View {
        NavigationLink(value: MobileRoute.device(device.ip)) {
            DeviceNameRow(device: device)
        }
        .accessibilityIdentifier("device.\(device.ip)")
    }
}

private let listLegend = "Зелёная точка — в сети. Оранжевая стрелка — идёт напрямую, мимо VPN; красный знак — интернет выключен. Нажмите на устройство, чтобы управлять им."

/// Wired, offline, undetermined or all devices.
struct DeviceListScreen: View {
    @Environment(RouterService.self) private var service
    let group: DeviceGroup
    @State private var filter = ""

    var body: some View {
        List {
            if group == .all, !service.devicesBlockedByIP.isEmpty {
                Section { BlockMigrationBanner() }
            }
            if group == .all {
                let online = shown.filter(\.online)
                let offline = shown.filter { !$0.online }
                if !online.isEmpty {
                    Section("В сети · \(online.count)") { ForEach(online) { DeviceLink(device: $0) } }
                }
                if !offline.isEmpty {
                    Section {
                        ForEach(offline) { DeviceLink(device: $0) }
                    } header: {
                        Text("Не в сети · \(offline.count)")
                    } footer: {
                        Text(listLegend)
                    }
                }
            } else if !shown.isEmpty {
                Section {
                    ForEach(shown) { DeviceLink(device: $0) }
                } footer: {
                    Text(footer)
                }
            }
        }
        .listStyle(.insetGrouped)
        .modifier(SearchIfAll(enabled: group == .all, text: $filter))
        .overlay {
            if service.devices.isEmpty {
                PagePlaceholder(icon: group.icon)
            } else if shown.isEmpty {
                if filter.isEmpty {
                    ContentUnavailableView(emptyTitle, systemImage: group.icon)
                } else {
                    ContentUnavailableView.search(text: filter)
                }
            }
        }
        .loadWhenConnected { if service.devices.isEmpty { await service.loadSplit() } }
    }

    private var shown: [LANDevice] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return service.devices.filter { d in
            group.contains(d)
                && (q.isEmpty || d.displayName.lowercased().contains(q) || d.ip.contains(q) || d.mac.lowercased().contains(q))
        }.byName
    }

    private var emptyTitle: String {
        switch group {
        case .wired: return "По кабелю никого нет"
        case .unknown: return "Таких устройств нет"
        case .offline: return "Все устройства в сети"
        case .all: return "Список пуст"
        }
    }

    private var footer: String {
        switch group {
        case .wired: return "Устройства, подключённые к портам роутера. Время подключения для кабеля роутер не записывает. " + listLegend
        case .unknown: return "Роутер видит эти устройства в сети, но не знает, через какой порт или диапазон они подключены — например, они за другим коммутатором или точкой доступа. " + listLegend
        case .offline: return "Устройства, которые роутер помнит, но которых сейчас нет в сети. Отключённое устройство можно забыть на его экране. " + listLegend
        case .all: return listLegend
        }
    }
}

private struct SearchIfAll: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, prompt: "Имя, адрес или MAC")
        } else {
            content
        }
    }
}

/// One Wi‑Fi network: who is on it now, and the way to its settings.
struct WiFiNetworkScreen: View {
    @Environment(RouterService.self) private var service
    let id: Int

    var body: some View {
        List {
            if let r = service.settings?.radios.first(where: { $0.id == id }) {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: r.on ? "wifi" : "wifi.slash")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(r.on ? Color.accentColor : .secondary)
                            .frame(width: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.on ? r.ssid : "Сеть выключена").font(.headline)
                            Text(r.on ? "Канал \(r.channel.isEmpty ? "авто" : r.channel)" : "Устройства к ней не подключатся")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
                if r.on {
                    let list = service.devices(on: r).byName
                    Section {
                        if list.isEmpty {
                            Text(service.devices.isEmpty ? "Загружаю…" : "Сейчас никто не подключён")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(list) { DeviceLink(device: $0) }
                    } header: {
                        Text("Подключены · \(list.count)")
                    } footer: {
                        if !list.isEmpty { Text(listLegend) }
                    }
                }
                Section {
                    NavigationLink(value: MobileRoute.wifiSettings(id)) {
                        HomeRow(title: "Настройки сети", icon: "slider.horizontal.3",
                                detail: "Название, пароль, канал, мощность")
                    }
                    .accessibilityIdentifier("network.band.settings")
                }
            } else {
                PagePlaceholder(icon: "wifi")
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .loadWhenConnected {
            if service.settings == nil { await service.loadSettings() }
            if service.devices.isEmpty { await service.loadSplit() }
        }
    }
}

/// Everything about one device and every action on it.
struct DeviceScreen: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    let ip: String
    @State private var renaming = false
    @State private var nameDraft = ""
    @State private var askForget = false
    @State private var askClearLimits = false
    @State private var draft = DeviceLimits(mac: "")
    /// CoreTypes PNGs carry empty padding; a short frame + scaledToFill crops it so the device sits under the nav bar.
    @ScaledMetric(relativeTo: .largeTitle) private var pictureWidth: CGFloat = 152
    @ScaledMetric(relativeTo: .largeTitle) private var pictureHeight: CGFloat = 96
    @ScaledMetric(relativeTo: .largeTitle) private var symbolBadge: CGFloat = 56

    private var device: LANDevice? { service.devices.first { $0.ip == ip } }
    private var saved: DeviceLimits {
        guard let mac = device?.mac.lowercased(), !mac.isEmpty else { return DeviceLimits(mac: "") }
        return service.limits.limits[mac] ?? DeviceLimits(mac: mac)
    }

    var body: some View {
        if let d = device {
            // Hero is the first list row so it scrolls away (not pinned above the List).
            // Tight top margins keep it under the nav bar when the page opens.
            List {
                header(d)
                nameSection(d)
                connectionSection(d)
                internetSection(d)
                if !d.mac.isEmpty { limitsSection(d) }
                if !d.online { forgetSection(d) }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 0, for: .scrollContent)
            .listSectionSpacing(12)
            .disabled(service.isBusy)
            .onAppear { syncDraft(from: d) }
            .onChange(of: saved) { old, new in if draft == old { draft = new } }
            .alert("Имя устройства", isPresented: $renaming) {
                TextField(d.name.isEmpty ? "Своё имя" : d.name, text: $nameDraft)
                    .inputTraits(.name)
                    .accessibilityIdentifier("device.nameField")
                Button("Сохранить") { service.rename(d, draft: nameDraft) }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("До 32 символов. Пустое поле вернёт автоматическое имя. Имя хранится на роутере и видно на всех ваших устройствах.")
            }
            .confirmationDialog("Забыть «\(d.displayName)»?", isPresented: $askForget, titleVisibility: .visible) {
                Button("Забыть", role: .destructive) {
                    Task {
                        await service.forgetDevice(d)
                        if device == nil { dismiss() }
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text(d.forgetWarning)
            }
            .confirmationDialog("Снять все ограничения с «\(d.displayName)»?", isPresented: $askClearLimits, titleVisibility: .visible) {
                Button("Снять", role: .destructive) {
                    Task { await service.setLimits(DeviceLimits(mac: d.mac.lowercased()), name: d.displayName) }
                }
                .accessibilityIdentifier("device.limits.clear.confirm")
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Скорость, дневной лимит и расписание снова станут без ограничений. Доступ в интернет этим не включается — за него отвечает переключатель выше.")
            }
        } else {
            ContentUnavailableView("Устройства нет в списке", systemImage: Page.devices.icon,
                                   description: Text("Его забыли или роутер его больше не видит."))
        }
    }

    private func syncDraft(from d: LANDevice) {
        let mac = d.mac.lowercased()
        draft = service.limits.limits[mac] ?? DeviceLimits(mac: mac)
    }

    private func header(_ d: LANDevice) -> some View {
        let id = service.identity(for: d)
        let tint = d.online ? Color.accentColor : Color.secondary
        return Section {
            VStack(spacing: 4) {
                Group {
                    if let img = id.productPicture {
                        // PNGs from CoreTypes are padded; pin to the top of a short
                        // frame so empty space is cropped below, not above the device.
                        img.resizable()
                            .scaledToFill()
                            .frame(width: pictureWidth, height: pictureHeight, alignment: .top)
                            .clipped()
                    } else {
                        Image(systemName: id.symbol)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(tint)
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: symbolBadge, height: symbolBadge)
                            .background(tint.opacity(0.14), in: Circle())
                    }
                }
                .accessibilityHidden(true)
                Text(d.displayName)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(id.summary)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("device.model")
                if let sys = id.system {
                    Text(sys).font(.caption).foregroundStyle(.tertiary)
                }
                Text(statusLine(d))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("device.header")
        }
    }

    private func statusLine(_ d: LANDevice) -> String {
        guard d.online else { return "Не в сети" }
        var s = ["В сети"]
        if let l = d.linkTitle { s.append(l) }
        if d.blocked { s.append("интернет выключен") } else if d.bypass { s.append("напрямую") }
        return s.joined(separator: " · ")
    }

    private func nameSection(_ d: LANDevice) -> some View {
        Section {
            LabeledContent("Имя", value: d.displayName)
            Button("Переименовать") {
                nameDraft = d.alias.isEmpty ? d.name : d.alias
                renaming = true
            }
            .disabled(d.mac.isEmpty)
            .accessibilityIdentifier("device.rename")
            if !d.alias.isEmpty {
                Button("Вернуть автоматическое имя") {
                    Task { await service.renameDevice(d, to: "") }
                }
                .accessibilityIdentifier("device.resetName")
            }
        } header: {
            Text("Имя")
        } footer: {
            if d.mac.isEmpty {
                Text("Роутер не знает MAC-адрес устройства, поэтому своё имя дать нельзя.")
            } else if let o = d.nameOrigin {
                Text(o.prefix(1).uppercased() + o.dropFirst() + ".")
            } else if !d.alias.isEmpty {
                Text("Ваше имя, хранится на роутере.")
            } else {
                Text("Устройство не сообщило своё имя. Дайте ему понятное, чтобы узнавать его в списках.")
            }
        }
    }

    private func connectionSection(_ d: LANDevice) -> some View {
        Section {
            if d.online {
                LabeledContent("Сеть", value: d.linkTitle.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "не определена")
            }
            if let s = d.sessionText {
                LabeledContent("Подключено", value: s)
            }
            if d.online, let sig = d.signal {
                LabeledContent("Сигнал", value: "\(sig) дБм · \(signalWord(sig))")
            }
            if d.online, let rate = d.rateMbps, rate > 0 {
                LabeledContent(d.isWired ? "Скорость порта" : "Скорость связи", value: rateText(rate))
            }
            LabeledContent("IP-адрес") {
                Text(d.ip).monospacedDigit().textSelection(.enabled)
            }
            LabeledContent("MAC-адрес") {
                Text(d.mac.isEmpty ? "неизвестен" : d.mac).font(.body.monospaced()).textSelection(.enabled)
            }
        } header: {
            Text("Подключение")
        } footer: {
            if d.randomMAC {
                Text("Случайный MAC: телефон или ноутбук придумал этот адрес для вашей сети сам. Если он его сменит, устройство появится в списке заново.")
            } else if d.online, d.isWired {
                Text("Время подключения для кабеля роутер не записывает.")
            }
        }
    }

    private func rateText(_ mbps: Int) -> String {
        guard mbps >= 1000 else { return "\(mbps) Мбит/с" }
        let g = Double(mbps) / 1000
        return (g.rounded() == g ? String(Int(g)) : String(format: "%.1f", g).replacingOccurrences(of: ".", with: ",")) + " Гбит/с"
    }

    private func signalWord(_ dbm: Int) -> String {
        switch dbm {
        case (-55)...: return "отличный"
        case (-67)...: return "хороший"
        case (-75)...: return "средний"
        default: return "слабый"
        }
    }

    private func internetSection(_ d: LANDevice) -> some View {
        Section {
            Toggle("Напрямую, мимо VPN", isOn: Binding(
                get: { d.bypass },
                set: { on in Task { await service.setBypass(d, on: on) } }
            ))
            .tint(.orange)
            .accessibilityIdentifier("device.bypass")
            Toggle("Доступ в интернет", isOn: Binding(
                get: { !d.blocked },
                set: { on in Task { await service.setBlocked(d, on: !on) } }
            ))
            .tint(.green)
            .accessibilityIdentifier("device.internet")
        } header: {
            Text("Интернет")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("«Напрямую» — устройство целиком идёт мимо туннеля, через провайдера. Без доступа в интернет остаётся только домашняя сеть. Оба переключателя действуют сразу: открытые соединения сбрасываются.")
                if d.blocked, d.blockedBy == "ip" {
                    Text("Интернет выключен по IP-адресу и включится сам, если роутер выдаст устройству другой адрес. Перевести блокировку на MAC можно в списке «Все устройства».")
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func limitsSection(_ d: LANDevice) -> some View {
        let dirty = draft != saved
        return Section {
            if let reason = saved.offReason {
                Label("Сейчас без интернета: \(reason.title)", systemImage: "moon.zzz.fill")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("device.limits.off")
            }
            speedRow("Приём", kbit: $draft.downKbit, id: "device.limits.down")
            speedRow("Отдача", kbit: $draft.upKbit, id: "device.limits.up")
            dailyRow
            cutoffRow
            ForEach(Array(draft.schedule.enumerated()), id: \.offset) { i, _ in
                scheduleRow(index: i)
            }
            Button("Добавить окно расписания") {
                draft.schedule.append(DeviceLimits.Window(days: [1, 2, 3, 4, 5], start: 8 * 60, end: 22 * 60))
            }
            .accessibilityIdentifier("device.limits.schedule.add")
            if dirty {
                HStack {
                    Button("Отменить") { syncDraft(from: d) }
                        .accessibilityIdentifier("device.limits.cancel")
                    Spacer()
                    Button("Сохранить") {
                        Task { await service.setLimits(draft, name: d.displayName) }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("device.limits.save")
                }
            }
            if !saved.isEmpty {
                Button("Снять ограничения…", role: .destructive) { askClearLimits = true }
                    .accessibilityIdentifier("device.limits.clear")
            }
        } header: {
            Text("Ограничения")
        } footer: {
            Text(limitsFooter)
        }
    }

    private var limitsFooter: String {
        var parts = ["Скорость и расписание действуют по часам роутера"]
        if !service.limits.routerTZ.isEmpty {
            parts[0] += " (\(service.limits.routerTZ)"
            if !service.limits.routerNow.isEmpty { parts[0] += ", сейчас \(service.limits.routerNow)" }
            parts[0] += ")"
        }
        parts[0] += ". Пустые значения — без ограничения. Минута дневного лимита засчитывается, если устройство отправило больше 20 КБ."
        if saved.dailyMinutes > 0 {
            parts.append("Сегодня использовано \(Self.minutesText(saved.usedMinutes)) из \(Self.minutesText(saved.dailyMinutes)).")
        }
        return parts.joined(separator: " ")
    }

    private func speedRow(_ title: String, kbit: Binding<Int>, id: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField("0", text: Binding(
                    get: { kbit.wrappedValue == 0 ? "" : Self.mbitText(kbit.wrappedValue) },
                    set: { kbit.wrappedValue = Self.parseMbit($0) }
                ))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 56)
                .accessibilityIdentifier(id)
                Text("Мбит/с").foregroundStyle(.secondary)
            }
        }
    }

    private var dailyRow: some View {
        LabeledContent("В день") {
            HStack(spacing: 6) {
                TextField("0", text: Binding(
                    get: { draft.dailyMinutes == 0 ? "" : String(draft.dailyMinutes) },
                    set: { draft.dailyMinutes = min(max(Int($0.filter(\.isNumber)) ?? 0, 0), 1440) }
                ))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 48)
                .accessibilityIdentifier("device.limits.daily")
                Text("мин").foregroundStyle(.secondary)
            }
        }
    }

    private var cutoffRow: some View {
        LabeledContent("Отбой") {
            HStack(spacing: 8) {
                if draft.cutoff != nil {
                    DatePicker("", selection: Binding(
                        get: { Self.date(from: draft.cutoff ?? "22:00") },
                        set: { draft.cutoff = Self.hhmm($0) }
                    ), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .accessibilityIdentifier("device.limits.cutoff")
                    Button("Нет") { draft.cutoff = nil }
                        .font(.callout)
                } else {
                    Button("Задать…") { draft.cutoff = "22:00" }
                        .accessibilityIdentifier("device.limits.cutoff.add")
                }
            }
        }
    }

    private func scheduleRow(index: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Окно \(index + 1)").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Удалить", role: .destructive) { draft.schedule.remove(at: index) }
                    .font(.callout)
                    .accessibilityIdentifier("device.limits.schedule.\(index).remove")
            }
            HStack(spacing: 4) {
                ForEach(1...7, id: \.self) { day in
                    let on = draft.schedule[index].days.contains(day)
                    Button(Self.weekdayShort[day - 1]) {
                        if on { draft.schedule[index].days.remove(day) }
                        else { draft.schedule[index].days.insert(day) }
                    }
                    .buttonStyle(.bordered)
                    .tint(on ? .accentColor : .secondary)
                    .font(.caption.weight(.semibold))
                    .accessibilityIdentifier("device.limits.schedule.\(index).day.\(day)")
                }
            }
            HStack {
                DatePicker("С", selection: Binding(
                    get: { Self.date(minutes: draft.schedule[index].start) },
                    set: { draft.schedule[index].start = Self.minutes($0) }
                ), displayedComponents: .hourAndMinute)
                DatePicker("до", selection: Binding(
                    get: { Self.date(minutes: min(draft.schedule[index].end, 23 * 60 + 59)) },
                    set: { draft.schedule[index].end = Self.minutes($0) }
                ), displayedComponents: .hourAndMinute)
            }
            .font(.callout)
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("device.limits.schedule.\(index)")
    }

    private func forgetSection(_ d: LANDevice) -> some View {
        Section {
            Button("Забыть устройство", role: .destructive) { askForget = true }
                .disabled(d.blocked)
                .accessibilityIdentifier("device.forget")
        } footer: {
            Text(d.blocked
                 ? "Чтобы забыть устройство, сначала включите ему интернет."
                 : "Роутер удалит всё, что о нём помнит. Если устройство подключится снова, оно появится как новое.")
        }
    }

    private static let weekdayShort = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]

    private static func mbitText(_ kbit: Int) -> String {
        let m = Double(kbit) / 1000
        return m.rounded() == m ? String(Int(m)) : String(format: "%.1f", m).replacingOccurrences(of: ".", with: ",")
    }

    private static func parseMbit(_ s: String) -> Int {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let m = Double(t), m > 0 else { return 0 }
        return min(Int((m * 1000).rounded()), 1_000_000)
    }

    private static func minutesText(_ m: Int) -> String {
        if m < 60 { return "\(m) мин" }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) ч" : "\(h) ч \(r) мин"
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
#endif
