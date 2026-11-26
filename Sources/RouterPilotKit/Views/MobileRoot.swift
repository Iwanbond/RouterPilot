import SwiftUI

/// Four tabs on a phone (a sidebar on an iPad), each a navigation stack of
/// short screens. The Mac's fourteen pages map onto them: the overview on
/// its own, the rest as rows inside Internet, Network and Router. Devices live
/// in Network, under the Wi‑Fi band or cable they are on.
enum MobileTab: String, Hashable, CaseIterable {
    case overview, internet, network, router

    static let vpn = MobileTab.internet

    var title: String {
        switch self {
        case .overview: return "Роутер"
        case .internet: return "Интернет"
        case .network: return "Сеть"
        case .router: return "Настройки"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "wifi.router"
        case .internet: return "globe"
        case .network: return "network"
        case .router: return "gear.circle"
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
        case .interfaces: return "Интерфейсы"
        case .traffic: return "Нагрузка и потребление"
        case .tunnels: return "Туннели"
        case .rules: return "Маршруты"
        case .devices: return DeviceGroup.all.title
        case .lan: return "DHCP"
        case .journal: return "Журнал"
        default: return rawValue
        }
    }

    var mobileTab: MobileTab {
        switch self {
        case .status, .traffic: return .overview
        case .interfaces, .mode, .tunnels, .rules, .dns, .lan: return .internet
        case .devices, .wifi: return .network
        case .system, .diagnostics, .journal, .connection: return .router
        }
    }

    /// Shown as the root of its tab rather than pushed onto it.
    var isMobileTabRoot: Bool {
        self == .status || self == .wifi
    }
}

#if os(iOS)
struct MobileRoot: View {
    @Environment(RouterService.self) private var service
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: MobileTab = .overview
    @State private var paths: [MobileTab: [MobileRoute]] = [:]

    private enum RootPhase: Equatable {
        case workspace, autoConnecting, autoConnectFailed, routerSelection
    }

    private var rootPhase: RootPhase {
        if showWorkspace { return .workspace }
        if isAutoConnecting { return .autoConnecting }
        if isAutoConnectFailed { return .autoConnectFailed }
        return .routerSelection
    }

    private var showWorkspace: Bool {
        if service.isConnectingInSheet {
            return false
        }
        if service.isInitialStatusLoading {
            return false
        }
        return service.connection == .connected
    }

    private var isAutoConnecting: Bool {
        service.canAutoConnect && (service.connection == .connecting || !service.didStart || service.isInitialStatusLoading)
    }

    private var isAutoConnectFailed: Bool {
        if (service.canAutoConnect || service.hasAuthorizedConnection(for: service.host)),
           case .failed = service.connection,
           !service.hostKeyChanged {
            return true
        }
        return false
    }

    var body: some View {
        Group {
            if showWorkspace {
                TabView(selection: $tab) {
                    Tab(MobileTab.overview.title, systemImage: MobileTab.overview.icon, value: .overview) {
                        stack(.overview) {
                            MobileOverview(open: open, select: { tab = $0 })
                                .mobileScreen(MobileTab.overview.title, root: true) {
                                    async let r: Void = service.refresh()
                                    async let s: Void = service.loadSettings(force: true)
                                    _ = await (r, s)
                                }
                        }
                    }
                    .accessibilityIdentifier("tab.overview")
                    Tab(MobileTab.internet.title, systemImage: MobileTab.internet.icon, value: .internet) {
                        stack(.internet) {
                            InternetRootView(open: open)
                                .mobileScreen(MobileTab.internet.title, root: true) {
                                    async let s: Void = service.loadSettings(force: true)
                                    async let r: Void = service.refresh()
                                    _ = await (s, r)
                                }
                        }
                    }
                    .accessibilityIdentifier("tab.internet")
                    Tab(MobileTab.network.title, systemImage: MobileTab.network.icon, value: .network) {
                        stack(.network) {
                            NetworkHome()
                                .mobileScreen("Сеть", root: true) {
                                    async let s: Void = service.loadSettings(force: true)
                                    async let sp: Void = service.loadSplit(force: true)
                                    _ = await (s, sp)
                                }
                        }
                    }
                    .accessibilityIdentifier("tab.network")
                    Tab(value: .router) {
                        stack(.router) {
                            RouterHome()
                                .mobileScreen(MobileTab.router.title, root: true) {
                                    async let s: Void = service.loadSettings(force: true)
                                    async let r: Void = service.refresh()
                                    _ = await (s, r)
                                }
                        }
                    } label: {
                        Label(MobileTab.router.title, systemImage: MobileTab.router.icon)
                            .environment(\.symbolVariants, .none)
                    }
                    .accessibilityIdentifier("tab.router")
                }
                .tabViewStyle(.sidebarAdaptable)
                .tabBarMinimizeBehavior(.onScrollDown)
                .transition(.opacity)
            } else if isAutoConnecting {
                AutoConnectConnectingView()
                    .task { await service.start() }
                    .transition(.opacity)
            } else if isAutoConnectFailed, case .failed(let why) = service.connection {
                AutoConnectFailedView(message: why)
                    .transition(.opacity)
            } else {
                NavigationStack {
                    RouterSelectionView()
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.32), value: rootPhase)
        .commandStatusAlerts()
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: service.didEnterBackground()
            case .active: Task { await service.didBecomeActive() }
            default: break
            }
        }
        .onChange(of: showWorkspace) { _, _ in
            tab = .overview
            paths.removeAll()
        }
        .onAppear {
            tab = .overview
            paths.removeAll()
        }
    }

    private func stack<Root: View>(_ t: MobileTab, @ViewBuilder root: () -> Root) -> some View {
        NavigationStack(path: Binding(get: { paths[t] ?? [] }, set: { paths[t] = $0 })) {
            root()
                .navigationDestination(for: MobileRoute.self) { route in
                    MobileDestination(route: route, open: open)
                }
        }
    }

    /// Jumps to a Mac-style page from a link inside a screen.
    private func open(_ page: Page) {
        if page == .connection { service.disconnect(); return }
        let t = page.mobileTab
        paths[t] = page.isMobileTabRoot ? [] : [.page(page)]
        tab = t
    }
}

/// Screen chrome on iOS: grouped background, pull-to-refresh, and title.
/// Tab roots use the system inline-large title so it rests in the bar,
/// just under the status bar, and collapses to the centered inline title.
private struct MobileScreen: ViewModifier {
    @Environment(RouterService.self) private var service
    let title: String
    let root: Bool
    let reload: @Sendable @MainActor () async -> Void

    func body(content: Content) -> some View {
        content
            .environment(\.screenRefresh) { @MainActor in
                await service.manualRefresh {
                    await reload()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .pageBackground()
            // Progressive soft blur under the status / nav bar as content scrolls.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle(title)
            // `.large` leaves an empty toolbar row under the status bar and
            // draws the title beneath it. `.inlineLarge` is still the system
            // title: at rest it sits in that row, and on scroll it collapses
            // to the centered inline title. Pushed screens stay inline.
            .toolbarTitleDisplayMode(root ? .inlineLarge : .inline)
    }
}

extension View {
    fileprivate func mobileScreen(_ title: String, root: Bool = false,
                                  reload: @escaping @Sendable @MainActor () async -> Void) -> some View {
        modifier(MobileScreen(title: title, root: root, reload: reload))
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
                    await service.loadSettings(force: true)
                    await service.loadSplit(force: true)
                }
        case .wifiSettings(let id):
            WiFiBandScreen(id: id)
                .mobileScreen("Настройки \(bandTitle(id))") {
                    await service.loadSettings(force: true)
                    await service.loadAir()
                }
        case .devices(let group):
            DeviceListScreen(group: group)
                .mobileScreen(group.title) { await service.loadSplit(force: true) }
        case .device(let ip):
            DeviceScreen(ip: ip)
                .mobileScreen(service.devices.first { $0.ip == ip }?.displayName ?? "Устройство") {
                    await service.loadSplit(force: true)
                    await service.loadLimits()
                }
        case .password:
            SettingsCardScreen(icon: "key") { AdminCard(settings: $0) }
                .mobileScreen("Пароль") { await service.loadSettings(force: true) }
        case .leds:
            SettingsCardScreen(icon: "lightbulb") { LEDsCard(settings: $0) }
                .mobileScreen("Индикаторы") { await service.loadSettings(force: true) }
        case .rebootSchedule:
            SettingsCardScreen(icon: "clock.arrow.circlepath") { RebootScheduleCard(settings: $0) }
                .mobileScreen("Перезагрузка по расписанию") { await service.loadSettings(force: true) }
        case .backup:
            ScrollView { BackupCard().pagePadding() }
                .screenRefreshable()
                .mobileScreen("Резервная копия") {
                    await service.loadSettings(force: true)
                    await service.refresh()
                }
        }
    }

    @ViewBuilder
    private func pageView(_ p: Page) -> some View {
        switch p {
        case .status: StatusView(page: Binding(get: { .status }, set: { open($0) }))
        case .traffic: TrafficView()
        case .interfaces: InterfacesListView()
        case .mode: ModeView()
        case .tunnels: KeysView()
        case .rules: RulesView()
        case .dns: DNSView()
        case .devices: DevicesView()
        case .wifi: NetworkHome()
        case .lan: LANView()
        case .system: SystemView()
        case .diagnostics: DiagnosticsView()
        case .journal: JournalView()
        case .connection: RouterSelectionView()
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
        .screenRefreshable()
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
struct HomeLink: View {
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
        .screenRefreshable()
        .loadWhenConnected {
            await service.loadSettings()
            await service.loadSplit()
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
}

private struct RouterHome: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        let s = service.settings
        List {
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
                         detail: "Команды роутера и приложения")
            }
            Section {
                Button(role: .destructive) {
                    service.disconnect()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .font(.body)
                            .foregroundStyle(.red)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Отключиться")
                                .font(.body)
                                .foregroundStyle(.red)
                            Text("Завершить сессию · \(service.host)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("router.disconnect")
            }
            Section {
                LabeledContent("Сборка приложения", value: AppBuildInfo.label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("router.build")
            }
        }
        .listStyle(.insetGrouped)
        .screenRefreshable()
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
        .screenRefreshable()
    }
}
#endif
