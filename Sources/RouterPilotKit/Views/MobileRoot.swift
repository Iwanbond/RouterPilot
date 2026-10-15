#if os(iOS)
import SwiftUI

/// Four tabs on a phone (a sidebar on an iPad), each a navigation stack of
/// short screens. Mac's five sidebar groups map onto them: overview alone,
/// VPN / Network as stacks, Modules + Firmware nested under Система.
enum MobileTab: String, Hashable, CaseIterable {
    case overview, vpn, network, system

    var title: String {
        switch self {
        case .overview: return "Обзор"
        case .vpn: return "VPN"
        case .network: return "Сеть"
        case .system: return "Система"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .vpn: return "lock.shield"
        case .network: return "network"
        case .system: return "gear.circle"
        }
    }
}

/// A screen pushed inside a tab.
enum MobileRoute: Hashable {
    case page(Page)
    /// A Wi‑Fi band with the devices on it.
    case wifiBand(Int)
    case wifiSettings(Int)
    case devices(DeviceGroup)
    /// One device, by IP address.
    case device(String)
    case password, leds, rebootSchedule, backup
    case modules, firmware
}

extension Page {
    var mobileTitle: String {
        switch self {
        case .traffic: return "Нагрузка и потребление"
        case .tunnels: return "Туннели"
        case .rules: return "Маршруты"
        case .devices: return DeviceGroup.all.title
        case .lan: return "LAN"
        case .journal: return "Журнал"
        default: return rawValue
        }
    }

    var mobileTab: MobileTab {
        switch self {
        case .status, .traffic: return .overview
        case .mode, .tunnels, .rules, .dns: return .vpn
        case .devices, .wifi, .lan: return .network
        case .modules, .system, .firmware, .diagnostics, .journal, .connection: return .system
        }
    }

    /// Shown as the root of its tab rather than pushed onto it.
    var isMobileTabRoot: Bool {
        self == .status || self == .wifi
    }
}

struct MobileRoot: View {
    @Environment(RouterService.self) private var service
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: MobileTab = .overview
    @State private var paths: [MobileTab: [MobileRoute]] = [:]
    @State private var showConnection = false

    var body: some View {
        // System TabView only — Liquid Glass bar + selection pill come from
        // iOS. Custom MobileTabBar was introduced in bc70db8 (Cursor) to get
        // per-tab accessibility ids; that replaced the native bar and is gone.
        TabView(selection: $tab) {
            Tab(MobileTab.overview.title, systemImage: MobileTab.overview.icon, value: .overview) {
                stack(.overview) {
                    MobileOverview(open: open, select: { tab = $0 })
                        .mobileScreen(MobileTab.overview.title, root: true, showConnection: $showConnection) {
                            await service.refresh()
                            await service.loadSettings()
                        }
                }
            }
            .accessibilityIdentifier("tab.overview")
            Tab(MobileTab.vpn.title, systemImage: MobileTab.vpn.icon, value: .vpn) {
                stack(.vpn) {
                    VPNHome()
                        .mobileScreen("VPN", root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.refresh()
                        }
                }
            }
            .accessibilityIdentifier("tab.vpn")
            Tab(MobileTab.network.title, systemImage: MobileTab.network.icon, value: .network) {
                stack(.network) {
                    NetworkHome()
                        .mobileScreen("Сеть", root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.loadSplit()
                        }
                }
            }
            .accessibilityIdentifier("tab.network")
            Tab(value: .system) {
                stack(.system) {
                    SystemHome(showConnection: $showConnection)
                        .mobileScreen(MobileTab.system.title, root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.refresh()
                        }
                }
            } label: {
                // Outline `gear.circle` (TabView would otherwise prefer .fill).
                Label(MobileTab.system.title, systemImage: MobileTab.system.icon)
                    .environment(\.symbolVariants, .none)
            }
            .accessibilityIdentifier("tab.system")
        }
        .tabViewStyle(.sidebarAdaptable)
        // System API: bar recedes so more content stays under Liquid Glass.
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(isPresented: $showConnection) {
            NavigationStack {
                ConnectView()
                    .pageBackground()
                    .navigationTitle("Подключение")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onChange(of: service.connection) { _, new in
            // Only the very first failure (nothing loaded yet) opens the
            // connection sheet. A hiccup mid-session stays where it is.
            if case .failed = new, service.status == nil { showConnection = true }
            if new == .connected, showConnection, !service.needsPassword { showConnection = false }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: service.didEnterBackground()
            case .active: Task { await service.didBecomeActive() }
            default: break
            }
        }
    }

    private func stack<Root: View>(_ t: MobileTab, @ViewBuilder root: () -> Root) -> some View {
        NavigationStack(path: Binding(get: { paths[t] ?? [] }, set: { paths[t] = $0 })) {
            root()
                .navigationDestination(for: MobileRoute.self) { route in
                    MobileDestination(route: route, open: open)
                }
        }
        .overlay(alignment: .bottom) { BusyBanner() }
    }

    /// Jumps to a Mac-style page from a link inside a screen.
    private func open(_ page: Page) {
        if page == .connection { showConnection = true; return }
        let t = page.mobileTab
        paths[t] = page.isMobileTabRoot ? [] : [.page(page)]
        tab = t
    }
}

/// Screen chrome on iOS: grouped background, pull-to-refresh, title, and on
/// tab roots the connection status button.
private struct MobileScreen: ViewModifier {
    @Environment(RouterService.self) private var service
    let title: String
    let root: Bool
    var showConnection: Binding<Bool>?
    let reload: () async -> Void

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .pageBackground()
            // Progressive soft blur under the status / nav bar as content scrolls.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .refreshable { await reload() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(root ? .large : .inline)
            .toolbar {
                if root {
                    ToolbarItem(placement: .topBarLeading) {
                        RouterSelectorControl(compact: true)
                    }
                    if let showConnection {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                showConnection.wrappedValue = true
                            } label: {
                                Label("Подключение", systemImage: "circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(service.connection.color, Color.primary)
                            }
                            .accessibilityLabel("Подключение")
                            .accessibilityValue(service.connection.title)
                            .accessibilityIdentifier("connectionButton")
                        }
                    }
                }
            }
    }
}

extension View {
    fileprivate func mobileScreen(_ title: String, root: Bool = false, showConnection: Binding<Bool>? = nil,
                                  reload: @escaping () async -> Void) -> some View {
        modifier(MobileScreen(title: title, root: root, showConnection: showConnection, reload: reload))
    }
}

private struct MobileDestination: View {
    @Environment(RouterService.self) private var service
    let route: MobileRoute
    let open: (Page) -> Void

    var body: some View {
        switch route {
        case .page(let p):
            pageView(p)
                .mobileScreen(p.mobileTitle) { await p.reload(service) }
        case .wifiBand(let id):
            WiFiNetworkScreen(id: id)
                .mobileScreen(bandTitle(id)) {
                    await service.loadSettings()
                    await service.loadSplit()
                }
        case .wifiSettings(let id):
            WiFiBandScreen(id: id)
                .mobileScreen("Настройки \(bandTitle(id))") {
                    await service.loadSettings()
                    await service.loadAir()
                }
        case .devices(let group):
            DeviceListScreen(group: group)
                .mobileScreen(group.title) { await service.loadSplit() }
        case .device(let ip):
            DeviceScreen(ip: ip)
                .mobileScreen(service.devices.first { $0.ip == ip }?.displayName ?? "Устройство") {
                    await service.loadSplit()
                    await service.loadLimits()
                }
        case .password:
            SettingsCardScreen(icon: "key") { AdminCard(settings: $0) }
                .mobileScreen("Пароль") { await service.loadSettings() }
        case .leds:
            SettingsCardScreen(icon: "lightbulb") { LEDsCard(settings: $0) }
                .mobileScreen("Индикаторы") { await service.loadSettings() }
        case .rebootSchedule:
            SettingsCardScreen(icon: "clock.arrow.circlepath") { RebootScheduleCard(settings: $0) }
                .mobileScreen("Перезагрузка по расписанию") { await service.loadSettings() }
        case .backup:
            ScrollView { BackupCard().pagePadding() }
                .mobileScreen("Резервная копия") {}
        case .modules:
            ModulesView()
                .mobileScreen("Модули") { await service.loadModules() }
        case .firmware:
            FirmwareView()
                .mobileScreen("Прошивка") {
                    await service.loadSettings()
                    await service.refreshCapabilities()
                }
        }
    }

    @ViewBuilder
    private func pageView(_ p: Page) -> some View {
        switch p {
        case .status: StatusView(page: Binding(get: { .status }, set: { open($0) }))
        case .traffic: TrafficView()
        case .mode: ModeView()
        case .tunnels: KeysView()
        case .rules: RulesView()
        case .dns: DNSView()
        case .devices: DevicesView()
        case .wifi: NetworkHome()
        case .lan: LANView()
        case .modules: ModulesView()
        case .system: SystemView()
        case .firmware: FirmwareView()
        case .diagnostics: DiagnosticsView()
        case .journal: JournalView()
        case .connection: ConnectView()
        }
    }

    private func bandTitle(_ id: Int) -> String {
        service.settings?.radios.first { $0.id == id }.map { "Wi‑Fi \($0.bandTitle)" } ?? "Wi‑Fi"
    }
}

/// One card that needs router settings, alone on a screen.
private struct SettingsCardScreen<CardView: View>: View {
    @Environment(RouterService.self) private var service
    let icon: String
    @ViewBuilder let card: (RouterSettings) -> CardView

    var body: some View {
        ScrollView {
            if let s = service.settings {
                card(s).pagePadding()
            } else {
                PagePlaceholder(icon: icon)
            }
        }
        .loadWhenConnected { await service.loadSettings() }
    }
}

// MARK: - Tab roots

/// A row of a tab root: icon, title and a one-line summary of what is inside.
struct HomeRow: View {
    let title: String
    let icon: String
    var detail: String?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
        }
        // Keep named glyphs (e.g. gear.circle), not automatic .fill.
        .environment(\.symbolVariants, .none)
        .padding(.vertical, 2)
    }
}

/// A navigation row of a tab root with a stable test identifier.
private struct HomeLink: View {
    let route: MobileRoute
    let id: String
    let title: String
    let icon: String
    var detail: String?

    var body: some View {
        NavigationLink(value: route) {
            HomeRow(title: title, icon: icon, detail: detail)
        }
        .accessibilityIdentifier(id)
    }
}

/// VPN tab is always usable: path/policy when ready, diagnostic + Z4/Z5 CTAs otherwise.
private struct VPNHome: View {
    @Environment(RouterService.self) private var service
    @State private var confirmMode: PathMode?
    @State private var country: ExitCountry.Info?
    @State private var ctaNote: String?

    var body: some View {
        List {
            if !service.vpnSupportStatus.isReady {
                Section("Поддержка VPN") {
                    VPNUnsupportedDiagnosticView(
                        status: service.vpnSupportStatus,
                        onInstallModule: { ctaNote = "Установка модулей появится в Z4" },
                        onUpdateFirmware: { ctaNote = "Обновление прошивки появится в Z5" }
                    )
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                }
            }
            Section("Сейчас") {
                if let chip = service.capabilities {
                    VPNSupportStatusChip(status: chip.vpnSupport)
                }
                currentPath
                modeMenu
            }
            Section {
                HomeLink(route: .page(.mode), id: "vpn.mode", title: "Режим работы", icon: Page.mode.icon,
                         detail: modeDetail)
                HomeLink(route: .page(.tunnels), id: "vpn.tunnels", title: "Туннели", icon: Page.tunnels.icon,
                         detail: tunnelsSummary)
                HomeLink(route: .page(.rules), id: "vpn.rules", title: "Маршруты", icon: Page.rules.icon,
                         detail: "Какие сайты идут напрямую, а какие через VPN")
                HomeLink(route: .page(.dns), id: "vpn.dns", title: "DNS и реклама", icon: Page.dns.icon,
                         detail: "Серверы имён и блокировка рекламы")
            }
        }
        .listStyle(.insetGrouped)
        .alert("Скоро", isPresented: Binding(
            get: { ctaNote != nil },
            set: { if !$0 { ctaNote = nil } }
        )) {
            Button("OK", role: .cancel) { ctaNote = nil }
        } message: {
            Text(ctaNote ?? "")
        }
        .loadWhenConnected {
            await service.loadSettings()
            if service.status == nil { await service.refresh() }
        }
        .task(id: service.status?.exitIP) {
            guard let ip = service.status?.exitIP else { return }
            country = ExitCountry.cached(ip)
            if let found = await ExitCountry.lookup(ip) { country = found }
        }
        .confirmationDialog(
            confirmMode.map { "Включить режим «\($0.title)»?" } ?? "",
            isPresented: Binding(get: { confirmMode != nil }, set: { if !$0 { confirmMode = nil } }),
            titleVisibility: .visible
        ) {
            Button("Включить") {
                if let m = confirmMode { Task { await service.setMode(m) } }
                confirmMode = nil
            }
            Button("Отмена", role: .cancel) { confirmMode = nil }
        } message: {
            Text(confirmMode?.switchWarning(service.status) ?? "")
        }
    }

    @ViewBuilder private var currentPath: some View {
        if let s = service.status {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: s.isDirect ? "exclamationmark.shield" : "lock.shield")
                    .font(.title2)
                    .foregroundStyle(s.isDirect ? .orange : .green)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.pathTitle).font(.headline)
                    Text(exitText(s))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("vpn.currentPath")
        } else {
            Text(service.connection == .connected ? "Загружаю…" : "Нет связи с роутером")
                .foregroundStyle(.secondary)
        }
    }

    private func exitText(_ s: RouterStatus) -> String {
        guard !s.exitIP.isEmpty else { return "Внешний адрес: —" }
        guard let country else { return "Внешний адрес: \(s.exitIP)" }
        return "Выход: \(country.flag) \(country.name) · \(s.exitIP)"
    }

    private var modeMenu: some View {
        let current = service.settings?.mode
        return Menu {
            ForEach(PathMode.allCases) { m in
                Button {
                    if m == .auto {
                        Task { await service.setMode(.auto) }
                    } else {
                        confirmMode = m
                    }
                } label: {
                    if m == current {
                        Label(m.title, systemImage: "checkmark")
                    } else {
                        Text(m.title)
                    }
                }
                .disabled(m == current)
            }
        } label: {
            HStack {
                Text("Режим")
                    .foregroundStyle(.primary)
                Spacer()
                Text(current?.title ?? "—")
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote).foregroundStyle(.tertiary)
            }
        }
        .disabled(current == nil || service.isBusy || service.connection != .connected)
        .accessibilityIdentifier("vpn.modeMenu")
    }

    private var tunnelsSummary: String {
        let layout = VPNBackends.current
        guard let s = service.status, !s.tunnels.isEmpty else {
            return "Конфигурации \(layout.primaryIface) и \(layout.backupIface)"
        }
        return s.tunnels.map { t in
            "\(t.id): " + (!t.present ? "не поднят" : (t.alive ? "живой" : "не отвечает"))
        }.joined(separator: " · ")
    }

    private var modeDetail: String {
        let wd = service.capabilities?.watchdog.present == true
        return wd
            ? "Политика split/full и отдельно Сторож"
            : "Политика маршрутизации (Авто = split); Сторож не установлен"
    }
}

/// Where devices are: each Wi‑Fi band, the cable, and those gone offline.
/// The address settings sit next to the cable.
private struct NetworkHome: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        let devices = service.devices
        List {
            if !service.devicesBlockedByIP.isEmpty {
                Section { BlockMigrationBanner() }
            }
            Section("Wi‑Fi") {
                if let radios = service.settings?.radios, !radios.isEmpty {
                    ForEach(radios) { r in
                        HomeLink(route: .wifiBand(r.id), id: "network.wifi.\(r.id)", title: "Wi‑Fi \(r.bandTitle)",
                                 icon: r.on ? "wifi" : "wifi.slash",
                                 detail: r.on ? "\(r.ssid) · \(count(service.devices(on: r).count, fallback: r.clients))" : "Выключена")
                    }
                } else {
                    Text(service.connection == .connected ? "Загружаю…" : "Нет связи с роутером")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Кабель") {
                HomeLink(route: .devices(.wired), id: "network.wired", title: DeviceGroup.wired.title,
                         icon: DeviceGroup.wired.icon, detail: devicesDetail(.wired))
                HomeLink(route: .page(.lan), id: "network.lan", title: "LAN: адреса и DHCP", icon: Page.lan.icon,
                         detail: lanSummary)
            }
            Section("Устройства") {
                if devices.contains(where: DeviceGroup.unknown.contains) {
                    HomeLink(route: .devices(.unknown), id: "network.unknown", title: DeviceGroup.unknown.title,
                             icon: DeviceGroup.unknown.icon, detail: devicesDetail(.unknown))
                }
                HomeLink(route: .devices(.offline), id: "network.offline", title: DeviceGroup.offline.title,
                         icon: DeviceGroup.offline.icon, detail: devicesDetail(.offline))
                HomeLink(route: .devices(.all), id: "network.allDevices", title: DeviceGroup.all.title,
                         icon: DeviceGroup.all.icon,
                         detail: devices.isEmpty ? "Поиск по имени, адресу и MAC" : "в сети \(devices.filter(\.online).count) из \(devices.count), поиск")
            }
            Section {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) { WiFiHints() }
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } label: {
                    Label {
                        Text("Подсказки по Wi‑Fi")
                    } icon: {
                        Image(systemName: "lightbulb").foregroundStyle(Color.accentColor)
                    }
                }
                .accessibilityIdentifier("network.wifiHints")
            }
        }
        .listStyle(.insetGrouped)
        .loadWhenConnected {
            await service.loadSettings()
            if service.devices.isEmpty { await service.loadSplit() }
        }
    }

    private func count(_ n: Int, fallback: Int) -> String {
        let v = service.devices.isEmpty ? fallback : n
        return "\(v) " + Self.plural(v, "устройство", "устройства", "устройств")
    }

    private func devicesDetail(_ g: DeviceGroup) -> String? {
        guard !service.devices.isEmpty else { return nil }
        let n = service.devices.filter(g.contains).count
        return n == 0 ? "нет" : "\(n) " + Self.plural(n, "устройство", "устройства", "устройств")
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1, m100 != 11 { return one }
        if (2...4).contains(m10), !(12...14).contains(m100) { return few }
        return many
    }

    private var lanSummary: String {
        guard let s = service.settings, !s.lanIP.isEmpty else { return "Раздача адресов, закреплённые адреса, UPnP" }
        let ip = s.lanIP.split(separator: "/").first.map(String.init) ?? s.lanIP
        return "Роутер \(ip) · закреплённые адреса, UPnP"
    }
}

private struct SystemHome: View {
    @Environment(RouterService.self) private var service
    @Binding var showConnection: Bool

    var body: some View {
        let s = service.settings
        List {
            Section {
                HomeLink(route: .page(.system), id: "system.info", title: "Система", icon: Page.system.icon,
                         detail: s.map { [$0.hostname, $0.model].filter { !$0.isEmpty }.joined(separator: " · ") } ?? "Имя, часовой пояс, сведения")
                HomeLink(route: .password, id: "system.password", title: "Пароль", icon: "key",
                         detail: s.map { $0.passwordSet ? "Установлен" : "Не установлен — вход свободный" })
                HomeLink(route: .leds, id: "system.leds", title: "Индикаторы", icon: "lightbulb",
                         detail: s.map { $0.ledsOn ? "Включены" : "Погашены" })
                HomeLink(route: .rebootSchedule, id: "system.rebootSchedule", title: "Перезагрузка по расписанию",
                         icon: "clock.arrow.circlepath", detail: s.map { rebootSummary($0.reboot) })
                HomeLink(route: .backup, id: "system.backup", title: "Резервная копия", icon: "externaldrive",
                         detail: "Архив всех настроек роутера")
            }
            Section("Расширения") {
                HomeLink(route: .modules, id: "system.modules", title: "Модули", icon: Page.modules.icon,
                         detail: modulesSummary)
                HomeLink(route: .firmware, id: "system.firmware", title: "Прошивка", icon: Page.firmware.icon,
                         detail: firmwareDetail(s))
            }
            Section {
                HomeLink(route: .page(.diagnostics), id: "system.diagnostics", title: "Диагностика",
                         icon: Page.diagnostics.icon, detail: "Куда идёт сайт, ping, трассировка")
                HomeLink(route: .page(.journal), id: "system.journal", title: "Журнал", icon: Page.journal.icon,
                         detail: "Сторож на роутере и команды приложения")
            }
            Section {
                Button { showConnection = true } label: {
                    HomeRow(title: "Подключение", icon: Page.connection.icon,
                            detail: "\(service.connection.title) · \(service.host)")
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("system.connection")
            }
        }
        .listStyle(.insetGrouped)
        .loadWhenConnected {
            await service.loadSettings()
            await service.loadModules()
        }
    }

    private var modulesSummary: String {
        guard let cat = service.modules else {
            return "AmneziaWG, Подкоп, Zapret, блокировка рекламы"
        }
        let n = cat.modules.filter(\.isInstalled).count
        let free = cat.overlay.isKnown ? " · \(cat.overlay.freeTitle)" : ""
        return "Установлено \(n) из \(cat.modules.count)" + free
    }

    private func rebootSummary(_ r: RebootSchedule) -> String {
        guard r.enabled else { return "Выключена" }
        let day = r.weekday.map { RebootSchedule.weekdays[$0] } ?? "каждый день"
        return "\(day.prefix(1).uppercased() + day.dropFirst()) в \(String(format: "%02d:%02d", r.hour, r.minute))"
    }

    private func firmwareDetail(_ s: RouterSettings?) -> String {
        guard let s else { return "OpenWrt Firmware Selector, sysupgrade -T" }
        let line = [s.openwrtRelease, s.boardName].filter { !$0.isEmpty }.joined(separator: " · ")
        return line.isEmpty ? "OpenWrt Firmware Selector, sysupgrade -T" : line
    }
}

// MARK: - Wi‑Fi

private struct WiFiBandScreen: View {
    @Environment(RouterService.self) private var service
    let id: Int

    var body: some View {
        ScrollView {
            if let r = service.settings?.radios.first(where: { $0.id == id }) {
                VStack(spacing: 16) {
                    WiFiCard(radio: r)
                    if r.on { ChannelLoadCard(id: id) }
                }
                .pagePadding()
            } else {
                PagePlaceholder(icon: "wifi")
            }
        }
    }
}
#endif
