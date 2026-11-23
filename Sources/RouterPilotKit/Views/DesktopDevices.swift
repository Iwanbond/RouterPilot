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
    @State private var cachedShown: [LANDevice] = []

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
            let needSettings = service.settings == nil
            async let s: Void = needSettings ? service.loadSettings() : ()
            async let sp: Void = service.loadSplit()
            async let l: Void = service.loadLimits()
            _ = await (s, sp, l)
        }
        .onAppear { updateCachedShown() }
        .onChange(of: service.devices) { _, _ in updateCachedShown() }
        .onChange(of: filter) { _, _ in updateCachedShown() }
        .onChange(of: sourceRaw) { _, _ in
            filter = ""
            updateCachedShown()
        }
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
        if cachedShown.isEmpty && !service.devices.isEmpty && filter.isEmpty {
            return computeShown()
        }
        return cachedShown
    }

    private func computeShown() -> [LANDevice] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let list = service.devices.filter { d in
            source.contains(d, radios: radios)
                && (q.isEmpty || d.displayName.lowercased().contains(q) || d.ip.contains(q) || d.mac.lowercased().contains(q))
        }
        return Self.byName(list)
    }

    private func updateCachedShown() {
        cachedShown = computeShown()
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
                        ForEach(online) { DesktopDeviceRow(device: $0) }
                    }
                    if !offline.isEmpty {
                        groupTitle("Не в сети · \(offline.count)")
                        ForEach(offline) { DesktopDeviceRow(device: $0) }
                    }
                } else if source == .wired {
                    let sections = LANPort.sections(devices: shown, ports: service.lanPorts)
                    ForEach(sections) { section in
                        groupTitle("\(section.port.title) · \(section.port.speedLabel)")
                        if section.devices.isEmpty {
                            Text("На порту никого нет")
                                .foregroundStyle(.secondary)
                                .selectionDisabled()
                        }
                        ForEach(section.devices) { DesktopDeviceRow(device: $0) }
                        if section.id == sections.last?.id {
                            Text("роутер не видит порты свитча за этим кабелем")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .selectionDisabled()
                        }
                    }
                } else {
                    ForEach(shown) { DesktopDeviceRow(device: $0) }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .overlay {
                if service.devices.isEmpty {
                    PagePlaceholder(icon: Page.devices.icon)
                } else if shown.isEmpty && !(source == .wired && !service.lanPorts.isEmpty) {
                    if filter.isEmpty {
                        ContentUnavailableView(emptyTitle, systemImage: "tray")
                    } else {
                        ContentUnavailableView.search(text: filter)
                    }
                }
            }
            Text("Зелёная точка — в сети. Оранжевая стрелка — исключение «Всегда напрямую»; красный знак — интернет выключен.")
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
                Text("Живое устройство, которому мост не назвал порт, отличный от Wi‑Fi.")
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
        if let id = selection, let d = service.devices.first(where: { $0.id == id }), !d.ip.isEmpty {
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
                trafficCard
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
        .onChange(of: saved) { _, new in
            let phoneSaved = DeviceLimitsEditor.phoneDraft(from: new, service: service)
            if draft.editable == phoneSaved.editable { draft = phoneSaved }
        }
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
        let router = service.limits.limits[mac] ?? DeviceLimits(mac: mac)
        draft = DeviceLimitsEditor.phoneDraft(from: router, service: service)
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
            if let img = identity.productPicture {
                ProductPicture(image: img, maxWidth: 72, maxHeight: 72)
            } else {
                Image(systemName: identity.symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(tint)
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 56, height: 56)
                    .background(tint.opacity(0.14), in: Circle())
            }
        }
    }

    private var statusLine: String {
        guard d.online else { return "Не в сети" }
        var s = [DevicePath.sentence(device: d, status: service.status, modeApply: service.modeApply)]
        if let l = d.linkTitle { s.append(l) }
        if !d.staticName.isEmpty { s.append("адрес закреплён") }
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
                InfoRow(d.isWired ? "скорость соединения порта" : "Скорость связи", Self.rateText(rate))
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

    private var trafficCard: some View {
        Card(title: "Трафик") {
            DeviceTrafficView(device: d)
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
            switchRow("Всегда напрямую", "Исключение устройства: мимо туннеля, даже если дом в режиме «Всё через туннель».", tint: .orange, id: "device.bypass",
                      isOn: Binding(get: { d.bypass }, set: { on in service.requestApply(description: service.bypassQuestion(d, on: on)) { await service.setBypass(d, on: on) } }))
            switchRow("Доступ в интернет", "Без него остаётся только домашняя сеть.", tint: .green, id: "device.internet",
                      isOn: Binding(get: { !d.blocked }, set: { on in service.requestApply(description: service.internetQuestion(d, on: on)) { await service.setBlocked(d, on: !on) } }))
            Text("Оба переключателя действуют сразу: открытые соединения сбрасываются, на устройстве достаточно обновить страницу.")
                .font(.caption).foregroundStyle(.secondary)
            if !d.blocked {
                Text("Расход этого устройства роутер по дням не ведёт. График на странице трафика — весь дом.")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
                .disabled(service.isBusy)
                .accessibilityIdentifier(id)
        }
    }

    // MARK: Limits

    private var limitsCard: some View {
        Card(title: "Ограничения и расписание") {
            DeviceLimitsEditor(
                draft: $draft,
                saved: saved,
                deviceName: d.displayName,
                onClear: { askClearLimits = true }
            )
        }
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

private struct DesktopDeviceRow: View {
    @Environment(RouterService.self) private var service
    let device: LANDevice

    var body: some View {
        let id = service.identity(for: device)
        let title: String = {
            if !device.name.isEmpty || device.ip.isEmpty { return device.displayName }
            if let announced = id.announcedName, !announced.isEmpty { return announced }
            return "Без имени · \(device.ip)"
        }()
        HStack(spacing: 8) {
            DeviceIconView(device: device, identity: id, info: service.info(for: device), size: 22)
            Circle()
                .fill(device.online ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .foregroundStyle(device.name.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                if id.kind != .unknown || id.manufacturer != nil {
                    Text(id.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if let rate = service.rate(for: device), device.online {
                if rate.hasActiveTraffic {
                    Text("↓ \(rate.formattedRxRate)  ↑ \(rate.formattedTxRate)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if rate.isZeroTraffic {
                    Text("0 Б/с")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            if !device.staticName.isEmpty {
                Text("адрес закреплён").font(.caption2).foregroundStyle(.secondary)
            }
            if device.blocked {
                Image(systemName: "nosign").foregroundStyle(.red).help("Интернет выключен")
            } else if device.bypass {
                Image(systemName: "arrow.up.right").foregroundStyle(.orange).help("исключение")
            }
        }
        .padding(.vertical, 2)
        .tag(device.id)
        .selectionDisabled(device.ip.isEmpty)
        .contextMenu {
            if !device.ip.isEmpty {
                Toggle("Всегда напрямую", isOn: Binding(
                    get: { device.bypass },
                    set: { on in service.requestApply(description: service.bypassQuestion(device, on: on)) { await service.setBypass(device, on: on) } }
                ))
                .disabled(service.isBusy)
                Toggle("Доступ в интернет", isOn: Binding(
                    get: { !device.blocked },
                    set: { on in service.requestApply(description: service.internetQuestion(device, on: on)) { await service.setBlocked(device, on: !on) } }
                ))
                .disabled(service.isBusy)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(DevicePath.sentence(device: device, status: service.status, modeApply: service.modeApply))
        .accessibilityIdentifier("device.\(device.ip.isEmpty ? device.id : device.ip)")
    }
}
#endif
