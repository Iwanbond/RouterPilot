#if os(iOS)
import SwiftUI

/// Four tabs on a phone (a sidebar on an iPad), each a navigation stack of
/// short screens. Overview, devices, network and settings. VPN, routing modes
/// and the watchdog are rows inside Network, and only when that router has them.
enum MobileTab: String, Hashable, CaseIterable {
    case overview, devices, network, settings

    var title: String {
        switch self {
        case .overview: return "Обзор"
        case .devices: return "Устройства"
        case .network: return "Сеть"
        case .settings: return "Настройки"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "wifi.router"
        case .devices: return "laptopcomputer.and.iphone"
        case .network: return "network"
        case .settings: return "gear.circle"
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
}

extension Page {
    var mobileTitle: String {
        switch self {
        case .traffic: return "Нагрузка и потребление"
        case .tunnels: return "Туннели"
        case .rules: return "Маршруты"
        case .devices: return DeviceGroup.all.title
        case .registry: return "Реестр устройств"
        case .lan: return "LAN"
        case .journal: return "Журнал"
        default: return rawValue
        }
    }

    var mobileTab: MobileTab {
        switch self {
        case .status, .traffic: return .overview
        case .devices, .registry: return .devices
        case .wan, .wifi, .lan, .dns, .mode, .tunnels, .rules: return .network
        case .system, .diagnostics, .journal, .connection: return .settings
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
                    Group {
                        if service.helperReady { MobileOverview(open: open, select: { tab = $0 }) }
                        else { BasicRouterOverview() }
                    }
                    .mobileScreen(MobileTab.overview.title, root: true, showConnection: $showConnection) {
                        await Page.status.reload(service)
                        if service.helperReady { await service.loadSettings() }
                    }
                }
            }
            .accessibilityIdentifier("tab.overview")
            Tab(MobileTab.devices.title, systemImage: MobileTab.devices.icon, value: .devices) {
                stack(.devices) {
                    DevicesHome()
                        .mobileScreen(MobileTab.devices.title, root: true, showConnection: $showConnection) {
                            await service.loadWAN()
                            if service.helperReady { await service.loadSplit(); await service.loadLimits() }
                            if service.ports.isEmpty { await service.loadPorts() }
                        }
                }
            }
            .accessibilityIdentifier("tab.devices")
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
            Tab(value: .settings) {
                stack(.settings) {
                    RouterHome(showConnection: $showConnection)
                        .mobileScreen(MobileTab.settings.title, root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.refresh()
                        }
                }
            } label: {
                // Outline `gear.circle` (TabView would otherwise prefer .fill).
                Label(MobileTab.settings.title, systemImage: MobileTab.settings.icon)
                    .environment(\.symbolVariants, .none)
            }
            .accessibilityIdentifier("tab.settings")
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
        .onChange(of: service.helperReady) { _, ready in
            if !ready { paths = [:]; tab = .overview }
        }
        .onChange(of: service.capabilities?.routing) { _, routing in
            guard routing != .available else { return }
            paths[.network]?.removeAll { route in
                if case .page(let page) = route { return [.mode, .tunnels, .rules].contains(page) }
                return false
            }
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
                if root, let showConnection {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showConnection.wrappedValue = true
                        } label: {
                            // Status dot only — palette+Color.primary made this a black disc.
                            Image(systemName: "circle.fill")
                                .font(.body)
                                .foregroundStyle(service.connection.color)
                        }
                        .accessibilityLabel("Подключение")
                        .accessibilityValue(service.connection.title)
                        .accessibilityIdentifier("connectionButton")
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
        }
    }

    @ViewBuilder
    private func pageView(_ p: Page) -> some View {
        switch p {
        case .status:
            if service.helperReady { StatusView(page: Binding(get: { .status }, set: { open($0) })) }
            else { BasicRouterOverview() }
        case .traffic: TrafficView()
        case .wan: WANView()
        case .mode: ModeView()
        case .tunnels: KeysView()
        case .rules: RulesView()
        case .dns: DNSView()
        case .devices: DevicesView()
        case .registry: DeviceRegistryView()
        case .wifi: NetworkHome()
        case .lan: LANView()
        case .system: SystemView()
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

/// Internet, Wi‑Fi, LAN, and — only when this router has them — routing modes and the watchdog.
private struct NetworkHome: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        List {
            Section("Интернет") {
                HomeLink(route: .page(.wan), id: "network.wan", title: "Интернет-подключение",
                         icon: Page.wan.icon, detail: wanSummary)
            }
            if service.helperReady { Section("Wi‑Fi") {
                if let radios = service.settings?.radios, !radios.isEmpty {
                    ForEach(radios) { r in
                        HomeLink(route: .wifiSettings(r.id), id: "network.wifi.\(r.id)", title: "Wi‑Fi \(r.bandTitle)",
                                 icon: r.on ? "wifi" : "wifi.slash",
                                 detail: r.on ? r.ssid : "Выключена")
                    }
                } else {
                    Text(service.connection == .connected ? "Загружаю…" : "Нет связи с роутером")
                        .foregroundStyle(.secondary)
                }
            } }
            Section("LAN") {
                HomeLink(route: .devices(.wired), id: "network.wired", title: "Порты",
                         icon: DeviceGroup.wired.icon, detail: portSummary)
                if service.helperReady {
                    HomeLink(route: .page(.lan), id: "network.lan", title: "Адреса и DHCP", icon: Page.lan.icon,
                             detail: lanSummary)
                }
            }
            if service.capabilities?.routing == .available {
                Section("VPN") {
                    HomeLink(route: .page(.mode), id: "vpn.mode", title: "Режим работы", icon: Page.mode.icon,
                             detail: service.capabilities?.watchdog == .available ? "Режим пути и отдельно сторож туннелей" : "Режим пути")
                    HomeLink(route: .page(.tunnels), id: "vpn.tunnels", title: "Туннели", icon: Page.tunnels.icon,
                             detail: "Конфигурации туннелей")
                    HomeLink(route: .page(.rules), id: "vpn.rules", title: "Маршруты", icon: Page.rules.icon,
                             detail: "Какие сайты идут напрямую, а какие через VPN")
                }
            } else if service.helperReady, service.capabilities?.routing == .unavailable {
                Section("VPN") {
                    Text("Режимы RouterPilot на роутере не обнаружены")
                        .foregroundStyle(.secondary)
                }
            }
            if service.helperReady {
                Section {
                    HomeLink(route: .page(.dns), id: "vpn.dns", title: "DNS и реклама", icon: Page.dns.icon,
                             detail: "Серверы имён и блокировка рекламы")
                }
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
            await service.loadWAN()
            if service.helperReady { await service.loadSettings() }
            if service.ports.isEmpty { await service.loadPorts() }
        }
    }

    private var wanSummary: String {
        guard let wan = service.wanConnections.first(where: { $0.name == "wan" }) else { return "WAN: статус и настройки" }
        let state = wan.online.map { $0 ? "подключено" : "нет соединения" } ?? "состояние неизвестно"
        return "\(wan.proto.uppercased()) · \(state)"
    }

    private var portSummary: String {
        let lan = service.ports.filter { $0.role == .lan }
        guard !lan.isEmpty else { return "Все порты, включая свободные" }
        let up = lan.filter { $0.link == .up }.count
        return "\(lan.count) \(Self.plural(lan.count, "порт", "порта", "портов")), с кабелем \(up)"
    }

    fileprivate static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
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

/// Clients: by Wi‑Fi band, by LAN port, registered or not.
private struct DevicesHome: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        let devices = service.devices
        List {
            if !service.devicesBlockedByIP.isEmpty {
                Section { BlockMigrationBanner() }
            }
            if service.helperReady { Section("Wi‑Fi") {
                if let radios = service.settings?.radios, !radios.isEmpty {
                    ForEach(radios) { r in
                        HomeLink(route: .wifiBand(r.id), id: "devices.wifi.\(r.id)", title: "Wi‑Fi \(r.bandTitle)",
                                 icon: r.on ? "wifi" : "wifi.slash",
                                 detail: r.on ? "\(r.ssid) · \(count(service.devices(on: r).count, fallback: r.clients))" : "Выключена")
                    }
                } else {
                    Text(service.connection == .connected ? "Загружаю…" : "Нет связи с роутером")
                        .foregroundStyle(.secondary)
                }
            } }
            Section("Кабель") {
                HomeLink(route: .devices(.wired), id: "devices.wired", title: DeviceGroup.wired.title,
                         icon: DeviceGroup.wired.icon, detail: devicesDetail(.wired) ?? "Список по портам, включая пустые")
            }
            if service.helperReady { Section("Устройства") {
                HomeLink(route: .page(.registry), id: "network.registry", title: "Свои и новые устройства",
                         icon: Page.registry.icon, detail: "\(service.registeredMACs.count) зарегистрировано")
                if devices.contains(where: DeviceGroup.unknown.contains) {
                    HomeLink(route: .devices(.unknown), id: "network.unknown", title: DeviceGroup.unknown.title,
                             icon: DeviceGroup.unknown.icon, detail: devicesDetail(.unknown))
                }
                HomeLink(route: .devices(.offline), id: "network.offline", title: DeviceGroup.offline.title,
                         icon: DeviceGroup.offline.icon, detail: devicesDetail(.offline))
                HomeLink(route: .devices(.all), id: "network.allDevices", title: DeviceGroup.all.title,
                         icon: DeviceGroup.all.icon,
                         detail: devices.isEmpty ? "Поиск по имени, адресу и MAC" : "в сети \(devices.filter(\.online).count) из \(devices.count), поиск")
            } }
        }
        .listStyle(.insetGrouped)
        .loadWhenConnected {
            if service.ports.isEmpty { await service.loadPorts() }
            if service.helperReady {
                await service.loadSettings()
                if service.devices.isEmpty { await service.loadSplit() }
            }
        }
    }

    private func count(_ n: Int, fallback: Int) -> String {
        let v = service.devices.isEmpty ? fallback : n
        return "\(v) " + NetworkHome.plural(v, "устройство", "устройства", "устройств")
    }

    private func devicesDetail(_ g: DeviceGroup) -> String? {
        guard !service.devices.isEmpty else { return nil }
        let n = service.devices.filter(g.contains).count
        return n == 0 ? "нет" : "\(n) " + NetworkHome.plural(n, "устройство", "устройства", "устройств")
    }
}

private struct RouterHome: View {
    @Environment(RouterService.self) private var service
    @Binding var showConnection: Bool

    var body: some View {
        let s = service.settings
        List {
            if service.helperReady {
            Section {
                HomeLink(route: .page(.system), id: "router.system", title: "Система", icon: Page.system.icon,
                         detail: s.map { [$0.hostname, $0.model].filter { !$0.isEmpty }.joined(separator: " · ") } ?? "Имя, часовой пояс, сведения")
                HomeLink(route: .password, id: "router.password", title: "Пароль", icon: "key",
                         detail: s.map { $0.passwordSet ? "Установлен" : "Не установлен — вход свободный" })
                HomeLink(route: .leds, id: "router.leds", title: "Индикаторы", icon: "lightbulb",
                         detail: s.map { $0.ledsOn ? "Включены" : "Погашены" })
                HomeLink(route: .rebootSchedule, id: "router.rebootSchedule", title: "Перезагрузка по расписанию",
                         icon: "clock.arrow.circlepath", detail: s.map { rebootSummary($0.reboot) })
                HomeLink(route: .backup, id: "router.backup", title: "Резервная копия", icon: "externaldrive",
                         detail: "Архив всех настроек роутера")
            }
            Section {
                HomeLink(route: .page(.diagnostics), id: "router.diagnostics", title: "Диагностика",
                         icon: Page.diagnostics.icon, detail: "Куда идёт сайт, ping, трассировка")
                HomeLink(route: .page(.journal), id: "router.journal", title: "Журнал", icon: Page.journal.icon,
                         detail: service.capabilities?.watchdog == .available ? "Сторож на роутере и команды приложения" : "Команды приложения")
            }
            }
            Section {
                Button { showConnection = true } label: {
                    HomeRow(title: "Подключение", icon: Page.connection.icon,
                            detail: "\(service.connection.title) · \(service.host)")
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("router.connection")
            }
            Section {
                LabeledContent("Сборка приложения", value: AppBuildInfo.label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("router.build")
            }
        }
        .listStyle(.insetGrouped)
        .loadWhenConnected { await service.loadSettings() }
    }

    private func rebootSummary(_ r: RebootSchedule) -> String {
        guard r.enabled else { return "Выключена" }
        let day = r.weekday.map { RebootSchedule.weekdays[$0] } ?? "каждый день"
        return "\(day.prefix(1).uppercased() + day.dropFirst()) в \(String(format: "%02d:%02d", r.hour, r.minute))"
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
