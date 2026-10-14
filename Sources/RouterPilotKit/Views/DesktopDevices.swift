#if os(macOS)
import SwiftUI

/// Where to look for devices: one Wi‑Fi network, the cable, or a list
/// across the whole house.
private enum DeviceSource: Hashable {
    case radio(Int), wired, unknown, offline, all

    init(raw: String) {
        if raw.hasPrefix("radio:"), let id = Int(raw.dropFirst(6)) {
            self = .radio(id)
            return
        }
        switch raw {
        case "wired": self = .wired
        case "unknown": self = .unknown
        case "offline": self = .offline
        default: self = .all
        }
    }

    var raw: String {
        switch self {
        case .radio(let id): return "radio:\(id)"
        case .wired: return "wired"
        case .unknown: return "unknown"
        case .offline: return "offline"
        case .all: return "all"
        }
    }

    func contains(_ d: LANDevice, radios: [WiFiRadio]) -> Bool {
        switch self {
        case .radio(let id):
            guard d.online else { return false }
            if let r = d.radioID { return r == id }
            // The router did not name the interface: go by the band.
            guard let radio = radios.first(where: { $0.id == id }) else { return false }
            return d.link == "wifi" + radio.band.prefix(1)
        case .wired: return d.online && d.isWired
        case .unknown: return d.online && d.link.isEmpty
        case .offline: return !d.online
        case .all: return true
        }
    }
}

/// Devices the Mac way: where they are on the left, who is there in the
/// middle, everything about the chosen one on the right.
struct DesktopDevices: View {
    @Environment(RouterService.self) private var service
    @Binding var page: Page
    @AppStorage("devicesSource") private var sourceRaw = "all"
    @State private var selection: String?
    @State private var filter = ""

    private var source: DeviceSource { DeviceSource(raw: sourceRaw) }
    private var radios: [WiFiRadio] { service.settings?.radios ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            if !service.devicesBlockedByIP.isEmpty {
                BlockMigrationBanner()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.leading, 16).padding(.trailing, 50).padding(.top, 14)
            }
            HStack(spacing: 0) {
                sourceList
                    .frame(width: 205)
                hairline
                deviceList
                    .frame(width: 250)
                hairline
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .loadWhenConnected {
            if service.settings == nil { await service.loadSettings() }
            await service.loadSplit()
            await service.loadLimits()
        }
        .onChange(of: sourceRaw) { _, _ in filter = "" }
    }

    private var hairline: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 0.5)
    }

    // MARK: Sources

    private var sourceBinding: Binding<String?> {
        Binding(get: { sourceRaw }, set: { if let v = $0 { sourceRaw = v } })
    }

    private var sourceList: some View {
        let devices = service.devices
        return List(selection: sourceBinding) {
            Section("Wi‑Fi") {
                if radios.isEmpty {
                    Text(service.connection == .connected ? "Загружаю…" : "Нет связи с роутером")
                        .foregroundStyle(.secondary)
                }
                ForEach(radios) { r in
                    sourceRow(.radio(r.id), title: "Wi‑Fi \(r.bandTitle)", icon: r.on ? "wifi" : "wifi.slash",
                              detail: r.on ? r.ssid : "выключена")
                }
            }
            Section("Кабель") {
                sourceRow(.wired, title: "По кабелю", icon: "cable.connector", detail: nil)
            }
            Section("Устройства") {
                if devices.contains(where: { DeviceSource.unknown.contains($0, radios: radios) }) || source == .unknown {
                    sourceRow(.unknown, title: "Не определено", icon: "questionmark.circle", detail: nil)
                }
                sourceRow(.offline, title: "Не в сети", icon: "moon.zzz", detail: nil)
                sourceRow(.all, title: "Все устройства", icon: Page.devices.icon, detail: nil)
            }
        }
        .listStyle(.sidebar)
        .padding(.top, 8)
    }

    private func sourceRow(_ s: DeviceSource, title: String, icon: String, detail: String?) -> some View {
        let n = service.devices.filter { s.contains($0, radios: radios) }.count
        return HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if !service.devices.isEmpty {
                Text("\(n)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .tag(s.raw)
        .accessibilityIdentifier("devices.source.\(s.raw)")
    }

    // MARK: Device list

    private var shown: [LANDevice] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let list = service.devices.filter { d in
            source.contains(d, radios: radios)
                && (q.isEmpty || d.displayName.lowercased().contains(q) || d.ip.contains(q) || d.mac.lowercased().contains(q))
        }
        return Self.byName(list)
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 8) {
            listHeader
                .padding(.horizontal, 14)
                .padding(.top, 16)
            TextField("Имя, адрес или MAC", text: $filter)
                .inputField(.name)
                .padding(.horizontal, 12)
            List(selection: $selection) {
                if source == .all {
                    let online = shown.filter(\.online)
                    let offline = shown.filter { !$0.online }
                    // Plain rows rather than sections: pinned section
                    // headers get an opaque bar that hides the glass.
                    if !online.isEmpty {
                        groupTitle("В сети · \(online.count)")
                        ForEach(online) { row($0) }
                    }
                    if !offline.isEmpty {
                        groupTitle("Не в сети · \(offline.count)")
                        ForEach(offline) { row($0) }
                    }
                } else {
                    ForEach(shown) { row($0) }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .overlay {
                if service.devices.isEmpty {
                    PagePlaceholder(icon: Page.devices.icon)
                } else if shown.isEmpty {
                    if filter.isEmpty {
                        ContentUnavailableView(emptyTitle, systemImage: "tray")
                    } else {
                        ContentUnavailableView.search(text: filter)
                    }
                }
            }
            Text("Зелёная точка — в сети. Оранжевая стрелка — напрямую, мимо VPN; красный знак — интернет выключен.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
    }

    @ViewBuilder private var listHeader: some View {
        switch source {
        case .radio(let id):
            if let r = radios.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wi‑Fi \(r.bandTitle)").font(.headline)
                    Text(r.on ? "«\(r.ssid)» · канал \(r.channel.isEmpty || r.channel == "auto" ? "авто" : r.channel)" : "Сеть выключена, устройства к ней не подключатся")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2)
                    Button("Настройки сети…") { page = .wifi }
                        .buttonStyle(.link)
                        .font(.caption)
                        .accessibilityIdentifier("devices.wifiSettings")
                }
            } else {
                Text("Wi‑Fi").font(.headline)
            }
        case .wired:
            VStack(alignment: .leading, spacing: 2) {
                Text("По кабелю").font(.headline)
                Text("Устройства в портах роутера. Время подключения для кабеля роутер не записывает.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Адреса и DHCP…") { page = .lan }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        case .unknown:
            VStack(alignment: .leading, spacing: 2) {
                Text("Подключение не определено").font(.headline)
                Text("Роутер видит их в сети, но не знает порт или диапазон: например, они за другим коммутатором или точкой доступа.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .offline:
            VStack(alignment: .leading, spacing: 2) {
                Text("Не в сети").font(.headline)
                Text("Роутер их помнит, но сейчас их нет. Отключённое устройство можно забыть.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .all:
            VStack(alignment: .leading, spacing: 2) {
                Text("Все устройства").font(.headline)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var summary: String {
        let all = service.devices
        guard !all.isEmpty else { return "Поиск по имени, адресу и MAC" }
        var s = "в сети \(all.filter(\.online).count) из \(all.count)"
        if let t = service.devicesRefreshedAt { s += " · обновлено " + t.formatted(date: .omitted, time: .shortened) }
        return s
    }

    private var emptyTitle: String {
        switch source {
        case .radio: return "Сейчас никто не подключён"
        case .wired: return "По кабелю никого нет"
        case .unknown: return "Таких устройств нет"
        case .offline: return "Все устройства в сети"
        case .all: return "Список пуст"
        }
    }

    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 6)
            .listRowSeparator(.hidden)
            .selectionDisabled()
    }

    private func row(_ d: LANDevice) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(d.online ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 7, height: 7)
            Text(d.displayName)
                .foregroundStyle(d.name.isEmpty ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 6)
            if d.blocked {
                Image(systemName: "nosign").foregroundStyle(.red).help("Интернет выключен")
            } else if d.bypass {
                Image(systemName: "arrow.up.right").foregroundStyle(.orange).help("Напрямую, мимо VPN")
            }
        }
        .padding(.vertical, 2)
        .tag(d.ip)
        .contextMenu {
            Toggle("Напрямую, мимо VPN", isOn: Binding(
                get: { d.bypass },
                set: { on in Task { await service.setBypass(d, on: on) } }
            ))
            Toggle("Доступ в интернет", isOn: Binding(
                get: { !d.blocked },
                set: { on in Task { await service.setBlocked(d, on: !on) } }
            ))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(d.displayName)
        .accessibilityIdentifier("device.\(d.ip)")
    }

    /// Named devices alphabetically, then the nameless ones by address.
    private static func byName(_ list: [LANDevice]) -> [LANDevice] {
        list.sorted { a, b in
            switch (a.name.isEmpty, b.name.isEmpty) {
            case (false, true): return true
            case (true, false): return false
            case (true, true): return a.ip.compare(b.ip, options: .numeric) == .orderedAscending
            case (false, false): return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let ip = selection, let d = service.devices.first(where: { $0.ip == ip }) {
            DesktopDeviceDetail(device: d)
                .id(d.ip)
        } else {
            ContentUnavailableView(
                selection == nil ? "Выберите устройство" : "Устройства нет в списке",
                systemImage: Page.devices.icon,
                description: Text(selection == nil
                                  ? "Имя, подключение и доступ в интернет — здесь."
                                  : "Его забыли или роутер его больше не видит.")
            )
        }
    }
}

/// Everything about one device and every action on it.
struct DesktopDeviceDetail: View {
    @Environment(RouterService.self) private var service
    let device: LANDevice
    @State private var renaming = false
    @State private var nameDraft = ""
    @State private var askForget = false
    @State private var askClearLimits = false
    @State private var draft = DeviceLimits(mac: "")
    @FocusState private var nameFocused: Bool

    private var d: LANDevice { device }
    private var identity: DeviceIdentity { service.identity(for: d) }
    private var saved: DeviceLimits {
        let mac = d.mac.lowercased()
        return mac.isEmpty ? DeviceLimits(mac: "") : (service.limits.limits[mac] ?? DeviceLimits(mac: mac))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                nameCard
                connectionCard
                internetCard
                if !d.mac.isEmpty { limitsCard }
                if !d.online { forgetCard }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 36)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { syncDraft() }
        .onChange(of: d.mac) { _, _ in syncDraft() }
        .onChange(of: saved) { old, new in if draft == old { draft = new } }
        .confirmationDialog("Забыть «\(d.displayName)»?", isPresented: $askForget, titleVisibility: .visible) {
            Button("Забыть", role: .destructive) { Task { await service.forgetDevice(d) } }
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
    }

    private func syncDraft() {
        let mac = d.mac.lowercased()
        draft = service.limits.limits[mac] ?? DeviceLimits(mac: mac)
    }

    private var header: some View {
        HStack(spacing: 14) {
            deviceBadge
            VStack(alignment: .leading, spacing: 3) {
                Text(d.displayName)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Text(identity.summary)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("device.model")
                if let sys = identity.system {
                    Text(sys).font(.caption).foregroundStyle(.tertiary)
                }
                Text(statusLine).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("device.header")
    }

    @ViewBuilder private var deviceBadge: some View {
        let tint = d.online ? Color.accentColor : Color.secondary
        Group {
            if let img = identity.productImage {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 52, height: 52)
            } else {
                Image(systemName: identity.symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(tint)
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 52, height: 52)
                    .background(tint.opacity(0.14), in: Circle())
            }
        }
    }

    private var statusLine: String {
        guard d.online else { return "Не в сети" }
        var s = ["В сети"]
        if let l = d.linkTitle { s.append(l) }
        if d.blocked { s.append("интернет выключен") } else if d.bypass { s.append("напрямую") }
        return s.joined(separator: " · ")
    }

    // MARK: Name

    private var nameCard: some View {
        Card(title: "Имя") {
            if renaming {
                HStack {
                    TextField(d.name.isEmpty ? "Своё имя" : d.name, text: $nameDraft)
                        .inputField(.name)
                        .focused($nameFocused)
                        .onSubmit(saveName)
                        .onExitCommand { renaming = false }
                        .accessibilityIdentifier("device.nameField")
                    Button("Отмена") { renaming = false }
                    Button("Сохранить", action: saveName)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                Text("До 32 символов. Пустое поле вернёт автоматическое имя. Имя хранится на роутере и видно на всех ваших устройствах.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    Text(d.displayName).foregroundStyle(d.name.isEmpty ? .secondary : .primary)
                    Spacer()
                    if !d.alias.isEmpty {
                        Button("Вернуть автоматическое") {
                            Task { await service.renameDevice(d, to: "") }
                        }
                        .accessibilityIdentifier("device.resetName")
                    }
                    Button("Переименовать…") {
                        nameDraft = d.alias.isEmpty ? d.name : d.alias
                        renaming = true
                        nameFocused = true
                    }
                    .disabled(d.mac.isEmpty)
                    .accessibilityIdentifier("device.rename")
                }
                .disabled(service.isBusy)
                if let note = nameNote {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var nameNote: String? {
        if d.mac.isEmpty { return "Роутер не знает MAC-адрес устройства, поэтому своё имя дать нельзя." }
        if let o = d.nameOrigin { return o.prefix(1).uppercased() + o.dropFirst() + "." }
        if !d.alias.isEmpty { return "Ваше имя, хранится на роутере." }
        return nil
    }

    private func saveName() {
        renaming = false
        service.rename(d, draft: nameDraft)
    }

    // MARK: Connection

    private var connectionCard: some View {
        Card(title: "Подключение") {
            InfoRow("Сеть", d.linkTitle.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? (d.online ? "не определена" : "—"))
            if let s = d.sessionText {
                InfoRow("Подключено", s)
            }
            if d.online, let sig = d.signal {
                InfoRow("Сигнал", "\(sig) дБм · \(Self.signalWord(sig))")
            }
            if d.online, let rate = d.rateMbps, rate > 0 {
                InfoRow(d.isWired ? "Скорость порта" : "Скорость связи", Self.rateText(rate))
            }
            monoRow("IP-адрес", d.ip)
            monoRow("MAC-адрес", d.mac.isEmpty ? "неизвестен" : d.mac)
            if d.randomMAC {
                Text("Случайный MAC: телефон или ноутбук придумал этот адрес для вашей сети сам. Если он его сменит, устройство появится в списке заново.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if d.online, d.isWired {
                Text("Время подключения для кабеля роутер не записывает.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func monoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospaced().textSelection(.enabled)
        }
        .font(.callout)
    }

    private static func rateText(_ mbps: Int) -> String {
        guard mbps >= 1000 else { return "\(mbps) Мбит/с" }
        let g = Double(mbps) / 1000
        return (g.rounded() == g ? String(Int(g)) : String(format: "%.1f", g).replacingOccurrences(of: ".", with: ",")) + " Гбит/с"
    }

    private static func signalWord(_ dbm: Int) -> String {
        switch dbm {
        case (-55)...: return "отличный"
        case (-67)...: return "хороший"
        case (-75)...: return "средний"
        default: return "слабый"
        }
    }

    // MARK: Internet

    private var internetCard: some View {
        Card(title: "Интернет") {
            switchRow("Напрямую, мимо VPN", "Устройство целиком идёт через провайдера, мимо туннеля.", tint: .orange, id: "device.bypass",
                      isOn: Binding(get: { d.bypass }, set: { on in Task { await service.setBypass(d, on: on) } }))
            switchRow("Доступ в интернет", "Без него остаётся только домашняя сеть.", tint: .green, id: "device.internet",
                      isOn: Binding(get: { !d.blocked }, set: { on in Task { await service.setBlocked(d, on: !on) } }))
            Text("Оба переключателя действуют сразу: открытые соединения сбрасываются, на устройстве достаточно обновить страницу.")
                .font(.caption).foregroundStyle(.secondary)
            if d.blocked, d.blockedBy == "ip" {
                Text("Интернет выключен по IP-адресу и включится сам, если роутер выдаст устройству другой адрес. Перевести блокировку на MAC можно кнопкой над списком устройств.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .disabled(service.isBusy)
    }

    /// Title and hint on the left, the switch at the card's right edge.
    private func switchRow(_ title: String, _ hint: String, tint: Color, id: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(tint)
                .accessibilityIdentifier(id)
        }
    }

    // MARK: Limits

    private var limitsCard: some View {
        let dirty = draft != saved
        return Card(title: "Ограничения") {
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
                    Button("Отменить") { syncDraft() }
                        .accessibilityIdentifier("device.limits.cancel")
                    Spacer()
                    Button("Сохранить") {
                        Task { await service.setLimits(draft, name: d.displayName) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(service.isBusy)
                    .accessibilityIdentifier("device.limits.save")
                }
            }
            if !saved.isEmpty {
                Button("Снять ограничения…", role: .destructive) { askClearLimits = true }
                    .disabled(service.isBusy)
                    .accessibilityIdentifier("device.limits.clear")
            }
            Text(limitsFooter).font(.caption).foregroundStyle(.secondary)
        }
        .disabled(service.isBusy)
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
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            TextField("0", text: Binding(
                get: { kbit.wrappedValue == 0 ? "" : Self.mbitText(kbit.wrappedValue) },
                set: { kbit.wrappedValue = Self.parseMbit($0) }
            ))
            .inputField(.address)
            .frame(width: 72)
            .multilineTextAlignment(.trailing)
            .accessibilityIdentifier(id)
            Text("Мбит/с").foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private var dailyRow: some View {
        HStack {
            Text("В день").foregroundStyle(.secondary)
            Spacer()
            TextField("0", text: Binding(
                get: { draft.dailyMinutes == 0 ? "" : String(draft.dailyMinutes) },
                set: { draft.dailyMinutes = min(max(Int($0.filter(\.isNumber)) ?? 0, 0), 1440) }
            ))
            .inputField(.address)
            .frame(width: 72)
            .multilineTextAlignment(.trailing)
            .accessibilityIdentifier("device.limits.daily")
            Text("мин").foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private var cutoffRow: some View {
        HStack {
            Text("Отбой").foregroundStyle(.secondary)
            Spacer()
            if draft.cutoff != nil {
                DatePicker("", selection: Binding(
                    get: { Self.date(from: draft.cutoff ?? "22:00") },
                    set: { draft.cutoff = Self.hhmm($0) }
                ), displayedComponents: .hourAndMinute)
                .labelsHidden()
                .accessibilityIdentifier("device.limits.cutoff")
                Button("Нет") { draft.cutoff = nil }
            } else {
                Button("Задать…") { draft.cutoff = "22:00" }
                    .accessibilityIdentifier("device.limits.cutoff.add")
            }
        }
        .font(.callout)
    }

    private func scheduleRow(index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Окно \(index + 1)").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Удалить", role: .destructive) { draft.schedule.remove(at: index) }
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

    // MARK: Forget

    private var forgetCard: some View {
        Card(title: "Забыть") {
            Text(d.blocked
                 ? "Чтобы забыть устройство, сначала включите ему интернет."
                 : "Роутер удалит всё, что о нём помнит. Если устройство подключится снова, оно появится как новое.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Забыть устройство…", role: .destructive) { askForget = true }
                .disabled(d.blocked || service.isBusy)
                .accessibilityIdentifier("device.forget")
        }
    }
}
#endif
