import SwiftUI

/// Device lists of the Network tab that are not a Wi‑Fi band.
enum DeviceGroup: String, Hashable {
    case wired, unknown, offline, all

    var title: String {
        switch self {
        case .wired: return L("По кабелю")
        case .unknown: return L("Подключение не определено")
        case .offline: return L("Не в сети")
        case .all: return L("Все устройства")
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

#if os(iOS)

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
    @Environment(RouterService.self) private var service
    @Environment(\.appDesignTheme) private var theme
    @AppStorage(SpeedDisplayUnit.storageKey) private var speedUnitRaw = SpeedDisplayUnit.mbps.rawValue
    @AppStorage(AddressPrivacy.storageKey) private var hideAddresses = false
    let device: LANDevice

    private var speedUnit: SpeedDisplayUnit {
        SpeedDisplayUnit.resolve(rawValue: speedUnitRaw)
    }

    private var isUnnamedIP: Bool {
        device.name.isEmpty && !device.ip.isEmpty && (service.identity(for: device).announcedName?.isEmpty ?? true)
    }

    private var rowTitle: String {
        if !device.name.isEmpty || device.ip.isEmpty { return device.displayName }
        if let announced = service.identity(for: device).announcedName, !announced.isEmpty {
            return announced
        }
        return L("Без имени · \(device.ip)")
    }

    private var rowSubtitle: String? {
        let id = service.identity(for: device)
        var parts: [String] = []
        if id.kind != .unknown || id.manufacturer != nil {
            parts.append(id.summary)
        }
        if !device.staticName.isEmpty {
            parts.append(L("адрес закреплён"))
        }
        if let rate = service.rate(for: device), device.online {
            if rate.hasActiveTraffic {
                parts.append("↓ \(rate.formattedRxRate(unit: speedUnit)) ↑ \(rate.formattedTxRate(unit: speedUnit))")
            } else if rate.isZeroTraffic {
                parts.append(Format.speed(bytesPerSecond: 0, unit: speedUnit))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            DeviceIconView(device: device, identity: service.identity(for: device), info: service.info(for: device), size: 28)
            Circle()
                .fill(device.online ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                if isUnnamedIP {
                    HStack(spacing: 4) {
                        Text(L("Без имени ·"))
                        Text(device.ip)
                            .monospacedDigit()
                            .sensitiveAddress(device.ip, interactive: false)
                    }
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                } else {
                    Text(rowTitle)
                        .foregroundStyle(device.name.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                }
                if let sub = rowSubtitle {
                    Text(sub).font(theme.font(.caption2)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if device.blocked {
                Image(systemName: "nosign").foregroundStyle(.red)
            } else if device.bypass {
                Image(systemName: "arrow.up.right").foregroundStyle(.orange)
                    .accessibilityLabel(L("исключение"))
            }
        }
        .font(theme.font(.body))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hideAddresses && isUnnamedIP ? L("Без имени · скрытый адрес") : rowTitle)
        .accessibilityValue(accessibilityState)
    }

    private var accessibilityState: String {
        var s = [device.online ? L("в сети") : L("не в сети")]
        s.append(DevicePath.sentence(device: device, status: service.status, modeApply: service.modeApply))
        if !device.staticName.isEmpty { s.append(L("адрес закреплён")) }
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

private struct DeviceRowItem: View {
    let device: LANDevice

    var body: some View {
        if device.ip.isEmpty {
            DeviceNameRow(device: device)
        } else {
            DeviceLink(device: device)
        }
    }
}

private var listLegend: String {
    L("Зелёная точка — в сети. Оранжевая стрелка — исключение «Всегда напрямую»; красный знак — интернет выключен. Нажмите на устройство, чтобы управлять им. Карточка открывается, только если адрес известен.")
}

/// Wired, offline, undetermined or all devices.
struct DeviceListScreen: View {
    @Environment(RouterService.self) private var service
    let group: DeviceGroup
    @State private var filter = ""
    @State private var cachedShown: [LANDevice] = []

    var body: some View {
        List {
            if group == .all, !service.devicesBlockedByIP.isEmpty {
                Section { BlockMigrationBanner() }
                    .themedListRowBackground()
            }
            if group == .all {
                let online = shown.filter(\.online)
                let offline = shown.filter { !$0.online }
                if !online.isEmpty {
                    Section(L("В сети · \(online.count)")) { ForEach(online) { DeviceLink(device: $0) } }
                        .themedListRowBackground()
                }
                if !offline.isEmpty {
                    Section {
                        ForEach(offline) { DeviceLink(device: $0) }
                    } header: {
                        Text(L("Не в сети · \(offline.count)"))
                    } footer: {
                        Text(listLegend)
                    }
                    .themedListRowBackground()
                }
            } else if group == .wired {
                let sections = LANPort.sections(devices: shown, ports: service.lanPorts)
                ForEach(sections) { section in
                    Section {
                        if section.devices.isEmpty {
                            Text(L("На порту никого нет")).foregroundStyle(.secondary)
                        }
                        ForEach(section.devices) { device in
                            DeviceRowItem(device: device)
                        }
                    } header: {
                        Text("\(section.port.title) · \(section.port.speedLabel)")
                    } footer: {
                        if section.id == sections.last?.id {
                            Text(L("Wi‑Fi роутер не видит порты свитча за этим кабелем.") + " " + listLegend)
                        }
                    }
                    .themedListRowBackground()
                }
            } else if !shown.isEmpty {
                Section {
                    ForEach(shown) { device in
                        DeviceRowItem(device: device)
                    }
                } footer: {
                    Text(footer)
                }
                .themedListRowBackground()
            }
        }
        .listStyle(.insetGrouped)
        .themedInsetGroupedList()
        .screenRefreshable()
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
        .loadWhenConnected { await service.loadSplit() }
        .onAppear { updateCachedShown() }
        .onChange(of: service.devices) { _, _ in updateCachedShown() }
        .onChange(of: filter) { _, _ in updateCachedShown() }
    }

    private var shown: [LANDevice] {
        if cachedShown.isEmpty && !service.devices.isEmpty && filter.isEmpty {
            return computeShown()
        }
        return cachedShown
    }

    private func computeShown() -> [LANDevice] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return service.devices.filter { d in
            group.contains(d)
                && (q.isEmpty || d.displayName.lowercased().contains(q) || d.ip.contains(q) || d.mac.lowercased().contains(q))
        }.byName
    }

    private func updateCachedShown() {
        cachedShown = computeShown()
    }

    private var emptyTitle: String {
        switch group {
        case .wired: return L("По кабелю никого нет")
        case .unknown: return L("Таких устройств нет")
        case .offline: return L("Все устройства в сети")
        case .all: return L("Список пуст")
        }
    }

    private var footer: String {
        switch group {
        case .wired: return L("Устройства, подключённые к портам Wi‑Fi роутера. Время подключения для кабеля Wi‑Fi роутер не записывает.") + " " + listLegend
        case .unknown: return L("Живое устройство, которому мост не назвал порт, отличный от Wi‑Fi.") + " " + listLegend
        case .offline: return L("Устройства, которые Wi‑Fi роутер помнит, но которых сейчас нет в сети. Отключённое устройство можно забыть на его экране.") + " " + listLegend
        case .all: return listLegend
        }
    }
}

private struct SearchIfAll: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, prompt: L("Имя, адрес или MAC"))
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
                            Text(r.on ? r.ssid : L("Сеть выключена")).font(.headline)
                            Text(r.on ? L("Канал \(r.channel.isEmpty ? L("авто") : r.channel)") : L("Устройства к ней не подключатся"))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
                .themedListRowBackground()
                if r.on {
                    let list = service.devices(on: r).byName
                    Section {
                        if list.isEmpty {
                            Text(service.devices.isEmpty ? L("Загружаю…") : L("Сейчас никто не подключён"))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(list) { DeviceLink(device: $0) }
                    } header: {
                        Text(L("Подключены · \(list.count)"))
                    } footer: {
                        if !list.isEmpty { Text(listLegend) }
                    }
                    .themedListRowBackground()
                }
                Section {
                    NavigationLink(value: MobileRoute.wifiSettings(id)) {
                        HomeRow(title: L("Настройки сети"), icon: "slider.horizontal.3",
                                detail: L("Название, пароль, канал, мощность"))
                    }
                    .accessibilityIdentifier("network.band.settings")
                }
                .themedListRowBackground()
            } else {
                PagePlaceholder(icon: "wifi")
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .themedInsetGroupedList()
        .screenRefreshable()
        .loadWhenConnected {
            if service.settings == nil { await service.loadSettings() }
            await service.loadSplit()
        }
    }
}

/// Everything about one device and every action on it.
struct DeviceScreen: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isCompactWidth) private var compact
    @Environment(\.appDesignTheme) private var theme
    let ip: String
    @State private var renaming = false
    @State private var nameDraft = ""
    @State private var askForget = false
    @State private var askClearLimits = false
    @State private var draft = DeviceLimits(mac: "")
    @State private var presenceMuted = false
    /// Fit the full silhouette (volume / Action Button and similar) without clipping.
    @ScaledMetric(relativeTo: .largeTitle) private var pictureWidth: CGFloat = 200
    @ScaledMetric(relativeTo: .largeTitle) private var pictureHeight: CGFloat = 148
    @ScaledMetric(relativeTo: .largeTitle) private var symbolBadge: CGFloat = 56

    private var device: LANDevice? { service.devices.first { $0.ip == ip } }
    private var saved: DeviceLimits {
        guard let mac = device?.mac.lowercased(), !mac.isEmpty else { return DeviceLimits(mac: "") }
        return service.limits.limits[mac] ?? DeviceLimits(mac: mac)
    }

    var body: some View {
        if let d = device {
            // ScrollView + matching horizontal insets matches TrafficView so ScreenEdgeSlide lets
            // the usage pager cards slide cleanly to both screen edges without List row clipping.
            // Do NOT wrap this LazyVStack in `ThemedGlassContainer`: `GlassEffectContainer` breaks
            // `DeviceUsageSection`'s horizontal `ScreenEdgeSlide` clipping/offset (#77).
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    header(d)
                    nameSection(d)
                    connectionSection(d)
                    speedSection(d)
                    DeviceUsageSection(deviceID: d.id, mac: d.mac)
                        .equatable()
                    internetSection(d)
                    if !d.mac.isEmpty, LocalAlerts.shared.devicePresenceEnabled { notificationsSection(d) }
                    if !d.mac.isEmpty { limitsSection(d) }
                    if !d.online { forgetSection(d) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PageMetrics.inset(compact: compact))
                .padding(.top, 4)
                .padding(.bottom, PageMetrics.inset(compact: compact))
                .containerRelativeFrame(.horizontal, alignment: .top)
            }
            .background {
                if !theme.isAmbientGlass {
                    Color(UIColor.systemGroupedBackground).ignoresSafeArea()
                }
            }
            .screenRefreshable()
            .loadWhenConnected { await service.loadLimits() }
            .onAppear {
                presenceMuted = LocalAlerts.shared.isDeviceMuted(d.mac)
                syncDraft(from: d)
            }
            .onChange(of: saved) { _, new in
                let phoneSaved = DeviceLimitsEditor.phoneDraft(from: new, service: service)
                if draft.editable == phoneSaved.editable { draft = phoneSaved }
            }
            .alert(L("Имя устройства"), isPresented: $renaming) {
                TextField(d.name.isEmpty ? L("Своё имя") : d.name, text: $nameDraft)
                    .inputTraits(.name)
                    .accessibilityIdentifier("device.nameField")
                Button(L("Сохранить")) { service.rename(d, draft: nameDraft) }
                Button(L("Отмена"), role: .cancel) {}
            } message: {
                Text(L("До 32 символов. Пустое поле вернёт автоматическое имя. Имя хранится на Wi‑Fi роутере и видно на всех ваших устройствах."))
            }
            .confirmationDialog(L("Забыть «\(d.displayName)»?"), isPresented: $askForget, titleVisibility: .visible) {
                Button(L("Забыть"), role: .destructive) {
                    Task {
                        await service.forgetDevice(d)
                        if device == nil { dismiss() }
                    }
                }
                Button(L("Отмена"), role: .cancel) {}
            } message: {
                Text(d.forgetWarning)
            }
            .confirmationDialog(L("Снять все ограничения с «\(d.displayName)»?"), isPresented: $askClearLimits, titleVisibility: .visible) {
                Button(L("Снять"), role: .destructive) {
                    Task { await service.setLimits(DeviceLimits(mac: d.mac.lowercased()), name: d.displayName) }
                }
                .accessibilityIdentifier("device.limits.clear.confirm")
                Button(L("Отмена"), role: .cancel) {}
            } message: {
                Text(L("Скорость, дневной лимит и расписание снова станут без ограничений. Доступ в интернет этим не включается — за него отвечает переключатель выше."))
            }
        } else {
            ScrollView {
                ContentUnavailableView(L("Устройства нет в списке"), systemImage: Page.devices.icon,
                                       description: Text(L("Его забыли или Wi‑Fi роутер его больше не видит.")))
                    .padding(.top, 40)
            }
            .screenRefreshable()
        }
    }

    private func syncDraft(from d: LANDevice) {
        let mac = d.mac.lowercased()
        let router = service.limits.limits[mac] ?? DeviceLimits(mac: mac)
        draft = DeviceLimitsEditor.phoneDraft(from: router, service: service)
    }

    private func header(_ d: LANDevice) -> some View {
        let id = service.identity(for: d)
        let tint = d.online ? (theme.accentTint ?? Color.accentColor) : Color.secondary
        return VStack(spacing: 4) {
            Group {
                if let img = id.productPicture {
                    ProductPicture(image: img, maxWidth: pictureWidth, maxHeight: pictureHeight)
                } else {
                    Image(systemName: id.symbol)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(tint)
                        .symbolRenderingMode(.hierarchical)
                        .frame(width: symbolBadge, height: symbolBadge)
                        .background(tint.opacity(0.14), in: Circle())
                        .accessibilityHidden(true)
                }
            }
            Text(d.displayName)
                .font(theme.font(.title3, weight: .semibold))
                .multilineTextAlignment(.center)
            Text(id.summary)
                .font(theme.font(.subheadline, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("device.model")
            if let sys = id.system {
                Text(sys).font(theme.font(.caption)).foregroundStyle(.tertiary)
            }
            Text(statusLine(d))
                .font(theme.font(.footnote))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("device.header")
    }

    private func statusLine(_ d: LANDevice) -> String {
        guard d.online else { return L("Не в сети") }
        var s = [DevicePath.sentence(device: d, status: service.status, modeApply: service.modeApply)]
        if let l = d.linkTitle { s.append(l) }
        if !d.staticName.isEmpty { s.append(L("адрес закреплён")) }
        return s.joined(separator: " · ")
    }

    private func nameSection(_ d: LANDevice) -> some View {
        DeviceGroupedSection(header: L("Имя")) {
            VStack(alignment: .leading, spacing: 0) {
                DeviceListRow {
                    LabeledContent(L("Имя"), value: d.displayName)
                }
                DeviceListDivider()
                Button(L("Переименовать")) {
                    nameDraft = d.alias.isEmpty ? d.name : d.alias
                    renaming = true
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
                .disabled(d.mac.isEmpty || service.isBusy)
                .accessibilityIdentifier("device.rename")
                if !d.alias.isEmpty {
                    DeviceListDivider()
                    Button(L("Вернуть автоматическое имя")) {
                        Task { await service.renameDevice(d, to: "") }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 16)
                    .contentShape(Rectangle())
                    .disabled(service.isBusy)
                    .accessibilityIdentifier("device.resetName")
                }
            }
        } footer: {
            if d.mac.isEmpty {
                Text(L("Wi‑Fi Роутер не знает MAC-адрес устройства, поэтому своё имя дать нельзя."))
            } else if let o = d.nameOrigin {
                Text(o.prefix(1).uppercased() + o.dropFirst() + ".")
            } else if !d.alias.isEmpty {
                Text(L("Ваше имя, хранится на Wi‑Fi роутере."))
            } else {
                Text(L("Устройство не сообщило своё имя. Дайте ему понятное, чтобы узнавать его в списках."))
            }
        }
    }

    private func connectionSection(_ d: LANDevice) -> some View {
        DeviceGroupedSection(header: L("Подключение")) {
            VStack(alignment: .leading, spacing: 0) {
                if d.online {
                    DeviceListRow {
                        LabeledContent(L("Сеть"), value: d.linkTitle.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? L("не определена"))
                    }
                    DeviceListDivider()
                }
                if let s = d.sessionText {
                    DeviceListRow {
                        LabeledContent(L("Подключено"), value: s)
                    }
                    DeviceListDivider()
                }
                if d.online, let sig = d.signal {
                    DeviceListRow {
                        LabeledContent(L("Сигнал"), value: L("\(sig) дБм · \(signalWord(sig))"))
                    }
                    DeviceListDivider()
                }
                if d.online, let rate = d.rateMbps, rate > 0 {
                    DeviceListRow {
                        LabeledContent(d.isWired ? L("скорость соединения порта") : L("Скорость связи"), value: rateText(rate))
                    }
                    DeviceListDivider()
                }
                DeviceListRow {
                    LabeledContent(L("IP-адрес")) {
                        Text(d.ip).monospacedDigit().sensitiveAddress(d.ip)
                    }
                }
                DeviceListDivider()
                DeviceListRow {
                    LabeledContent(L("MAC-адрес")) {
                        if d.mac.isEmpty {
                            Text(L("неизвестен")).font(.body.monospaced())
                        } else {
                            Text(d.mac).font(.body.monospaced()).sensitiveAddress(d.mac)
                        }
                    }
                }
            }
        } footer: {
            if d.randomMAC {
                Text(L("Случайный MAC: телефон или ноутбук придумал этот адрес для вашей сети сам. Если он его сменит, устройство появится в списке заново."))
            } else if d.online, d.isWired {
                Text(L("Время подключения для кабеля Wi‑Fi роутер не записывает."))
            }
        }
    }

    private func speedSection(_ d: LANDevice) -> some View {
        let rate = service.rate(for: d)
        return DeviceGroupedSection(header: L("Скорость")) {
            DeviceTrafficView(device: d)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        } footer: {
            Text(ClientTrafficAccuracy.speedFooter(scope: rate?.scope, source: rate?.source))
        }
    }

    private func rateText(_ mbps: Int) -> String {
        guard mbps >= 1000 else { return L("\(mbps) Мбит/с") }
        let g = Double(mbps) / 1000
        let num = g.rounded() == g ? String(Int(g)) : (RouterPilotLocalization.isEnglish ? String(format: "%.1f", g) : String(format: "%.1f", g).replacingOccurrences(of: ".", with: ","))
        return L("\(num) Гбит/с")
    }

    private func signalWord(_ dbm: Int) -> String {
        switch dbm {
        case (-55)...: return L("отличный")
        case (-67)...: return L("хороший")
        case (-75)...: return L("средний")
        default: return L("слабый")
        }
    }

    private func internetSection(_ d: LANDevice) -> some View {
        DeviceGroupedSection(header: L("Интернет")) {
            VStack(alignment: .leading, spacing: 0) {
                DeviceListRow(verticalPadding: 6) {
                    Toggle(L("Всегда напрямую"), isOn: Binding(
                        get: { d.bypass },
                        set: { on in service.requestApply(description: service.bypassQuestion(d, on: on)) { await service.setBypass(d, on: on) } }
                    ))
                    .tint(.orange)
                    .disabled(service.isBusy)
                    .accessibilityIdentifier("device.bypass")
                }
                DeviceListDivider()
                DeviceListRow(verticalPadding: 6) {
                    Toggle(L("Доступ в интернет"), isOn: Binding(
                        get: { !d.blocked },
                        set: { on in service.requestApply(description: service.internetQuestion(d, on: on)) { await service.setBlocked(d, on: !on) } }
                    ))
                    .tint(.green)
                    .disabled(service.isBusy)
                    .accessibilityIdentifier("device.internet")
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("«Всегда напрямую» — исключение устройства: оно идёт мимо VPN, даже если дом в режиме «Всё через VPN». Оранжевая стрелка в списке — это исключение, не выключенный VPN. Без доступа в интернет остаётся только домашняя сеть. Оба переключателя действуют сразу: открытые соединения сбрасываются."))
                if d.blocked, d.blockedBy == "ip" {
                    Text(L("Интернет выключен по IP-адресу и включится сам, если Wi‑Fi роутер выдаст устройству другой адрес. Перевести блокировку на MAC можно в списке «Все устройства»."))
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func notificationsSection(_ d: LANDevice) -> some View {
        DeviceGroupedSection(header: L("Уведомления")) {
            DeviceListRow(verticalPadding: 6) {
                Toggle(L("Сообщать о подключении и отключении"), isOn: Binding(
                    get: { !presenceMuted },
                    set: { enabled in
                        presenceMuted = !enabled
                        LocalAlerts.shared.setDeviceMuted(d.mac, muted: !enabled)
                    }
                ))
                .accessibilityIdentifier("device.presenceAlerts")
            }
        } footer: {
            Text(L("Если выключить, уведомления для этого устройства не будут приходить."))
        }
    }

    private func limitsSection(_ d: LANDevice) -> some View {
        DeviceGroupedSection(header: L("Ограничения и расписание")) {
            DeviceLimitsEditor(
                draft: $draft,
                saved: saved,
                deviceName: d.displayName,
                onClear: { askClearLimits = true }
            )
            .disabled(service.isBusy)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        } footer: {
            Text(L("Все правила задаются по часам телефона. Изменения вступают в силу после нажатия «Сохранить»."))
        }
    }

    private func forgetSection(_ d: LANDevice) -> some View {
        DeviceGroupedSection(header: nil) {
            Button(L("Забыть устройство"), role: .destructive) { askForget = true }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
                .disabled(d.blocked || service.isBusy)
                .accessibilityIdentifier("device.forget")
        } footer: {
            Text(d.blocked
                 ? L("Чтобы забыть устройство, сначала включите ему интернет.")
                 : L("Wi‑Fi Роутер удалит всё, что о нём помнит. Если устройство подключится снова, оно появится как новое."))
        }
    }
}

/// Isolated Equatable wrapper for the device usage chart so ~3 s `service.devices` polls
/// do not invalidate or re-measure the usage pager during swipes or settle animations.
private struct DeviceUsageSection: View, Equatable {
    let deviceID: String
    let mac: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DeviceUsageView(deviceID: deviceID, mac: mac)
                .equatable()
            Text(L("Учёт расхода: радиомодули Wi‑Fi и порты LAN (или br-lan для свитчей); на роутере хранится до 31 дня и до 12 месяцев."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
    }
}

private struct DeviceListRow<Content: View>: View {
    var verticalPadding: CGFloat = 11
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, verticalPadding)
            .contentShape(Rectangle())
    }
}

private struct DeviceListDivider: View {
    var body: some View {
        EmptyView()
    }
}

/// Inset-grouped section visual container for `ScrollView`-based iPhone `DeviceScreen`.
private struct DeviceGroupedSection<Content: View, Footer: View>: View {
    @Environment(\.appDesignTheme) private var theme
    let header: String?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let header, !header.isEmpty {
                Text(header.uppercased())
                    .font(theme.font(.footnote))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
            }
            if theme.isAmbientGlass {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 12)
            } else {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color(UIColor.secondarySystemGroupedBackground))
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            footer()
                .font(theme.font(.footnote))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
    }
}
#endif
