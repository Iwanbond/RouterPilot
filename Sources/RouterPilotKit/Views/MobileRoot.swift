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
        case .overview: return L("Wi‑Fi Роутер")
        case .internet: return L("Интернет")
        case .network: return L("Сеть")
        case .router: return L("Настройки")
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
        case .interfaces: return L("Интерфейсы")
        case .traffic: return L("Нагрузка и потребление")
        case .vpns: return L("VPN")
        case .rules: return L("Маршруты")
        case .devices: return DeviceGroup.all.title
        case .lan: return "DHCP"
        case .journal: return L("Журнал")
        default: return title
        }
    }

    var mobileTab: MobileTab {
        switch self {
        case .status, .traffic: return .overview
        case .interfaces, .mode, .vpns, .rules, .dns, .lan: return .internet
        case .devices, .wifi: return .network
        case .packages, .system, .diagnostics, .journal, .connection: return .router
        }
    }

    /// Shown as the root of its tab rather than pushed onto it.
    var isMobileTabRoot: Bool {
        self == .status || self == .wifi
    }
}

/// Pure root-phase state machine shared across views and unit tests so cold-launch
/// auto-connect never races with a manual login inside `RouterConnectSheet`.
enum RouterRootPhase: Equatable, Sendable {
    case workspace
    case autoConnecting
    case autoConnectFailed
    case routerSelection

    static func resolve(
        connection: ConnectionState,
        isConnectingInSheet: Bool,
        isSheetPresented: Bool,
        sheetOrigin: RouterRootPhase?,
        isInitialStatusLoading: Bool,
        canAutoConnect: Bool,
        hasAuthorizedConnection: Bool,
        didStart: Bool,
        hostKeyChanged: Bool
    ) -> RouterRootPhase {
        if !isConnectingInSheet && !isInitialStatusLoading && connection == .connected {
            return .workspace
        }
        if isConnectingInSheet || isSheetPresented {
            if sheetOrigin == .autoConnectFailed,
               case .failed = connection,
               !hostKeyChanged {
                return .autoConnectFailed
            }
            return .routerSelection
        }
        if canAutoConnect && (connection == .connecting || !didStart || isInitialStatusLoading) {
            return .autoConnecting
        }
        if (canAutoConnect || hasAuthorizedConnection),
           case .failed = connection,
           !hostKeyChanged {
            return .autoConnectFailed
        }
        return .routerSelection
    }
}

#if os(iOS)
struct MobileRoot: View {
    @Environment(RouterService.self) private var service
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appDesignTheme) private var theme
    @State private var tab: MobileTab = .overview
    @State private var paths: [MobileTab: [MobileRoute]] = [:]
    @State private var connectSheetTarget: ConnectSheetTarget?
    @State private var deletePromptHost: String?

    private struct ConnectSheetTarget: Identifiable {
        let id: String
        let origin: RouterRootPhase
    }

    private var rootPhase: RouterRootPhase {
        RouterRootPhase.resolve(
            connection: service.connection,
            isConnectingInSheet: service.isConnectingInSheet,
            isSheetPresented: connectSheetTarget != nil,
            sheetOrigin: connectSheetTarget?.origin,
            isInitialStatusLoading: service.isInitialStatusLoading,
            canAutoConnect: service.canAutoConnect,
            hasAuthorizedConnection: service.hasAuthorizedConnection(for: service.host),
            didStart: service.didStart,
            hostKeyChanged: service.hostKeyChanged
        )
    }

    private var autoConnectFailureMessage: String {
        if case .failed(let why) = service.connection {
            return why
        }
        return ""
    }

    private var isSheetBackdropBlurred: Bool {
        connectSheetTarget != nil && rootPhase != .workspace
    }

    private var backdropBlurred: Bool {
        isSheetBackdropBlurred || service.commandDialog()?.usesCommandOverlaySheet == true
    }

    private func openConnectSheet(for host: String) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        connectSheetTarget = ConnectSheetTarget(id: trimmed, origin: rootPhase)
    }

    var body: some View {
        ZStack {
            switch rootPhase {
            case .workspace:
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
                                .mobileScreen(MobileTab.network.title, root: true) {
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
                .blur(radius: backdropBlurred ? CommandBackdrop.blurRadius : 0)
                .animation(reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.32), value: backdropBlurred)
                .zIndex(1)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.965)),
                            removal: .opacity
                        )
                )
            case .autoConnecting:
                AutoConnectConnectingView()
                    .background {
                        if theme.isAmbientGlass { AmbientBackgroundView(theme: theme).ignoresSafeArea() }
                    }
                    .task { await service.start() }
                    .zIndex(0)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
            case .autoConnectFailed:
                AutoConnectFailedView(
                    message: autoConnectFailureMessage,
                    onOpenConnectSheet: { openConnectSheet(for: $0) }
                )
                .background {
                    if theme.isAmbientGlass { AmbientBackgroundView(theme: theme).ignoresSafeArea() }
                }
                .blur(radius: backdropBlurred ? CommandBackdrop.blurRadius : 0)
                .animation(reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.32), value: backdropBlurred)
                .zIndex(0)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
            case .routerSelection:
                NavigationStack {
                    RouterSelectionView(onSelectRouter: { openConnectSheet(for: $0) })
                        .pageBackground()
                }
                .blur(radius: backdropBlurred ? CommandBackdrop.blurRadius : 0)
                .animation(reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.32), value: backdropBlurred)
                .zIndex(0)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(
            reduceMotion ? .easeInOut(duration: 0.25) : .spring(duration: 0.52, bounce: 0.06),
            value: rootPhase
        )
        .hdrDynamicRange()
        .sheet(item: $connectSheetTarget, onDismiss: {
            service.isConnectingInSheet = false
            service.clearPresentedLoginFailure()
        }) { target in
            RouterConnectSheet(
                host: target.id,
                onBeginWorkspaceReveal: {
                    Task { @MainActor in
                        if !reduceMotion {
                            try? await Task.sleep(for: .milliseconds(70))
                        }
                        service.isConnectingInSheet = false
                    }
                },
                onDeclinedNewKey: { declinedHost in
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(420))
                        deletePromptHost = declinedHost
                    }
                }
            )
        }
        .confirmationDialog(
            L("Удалить Wi‑Fi роутер \(deletePromptHost ?? "")?"),
            isPresented: Binding(
                get: { deletePromptHost != nil },
                set: { if !$0 { deletePromptHost = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L("Удалить"), role: .destructive) {
                if let host = deletePromptHost {
                    service.removeKnownHost(host)
                }
                deletePromptHost = nil
            }
            Button(L("Оставить"), role: .cancel) {
                deletePromptHost = nil
            }
        }
        .commandStatusAlerts()
        .onChange(of: rootPhase == .workspace) { _, _ in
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
            .toolbar {
                if service.isDemoMode {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Text(L("Демо-режим · \(DemoMode.routerModel)"))
                            Button(role: .destructive) {
                                service.exitDemoMode()
                            } label: {
                                Label(L("Выйти из демо"), systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        } label: {
                            DemoModeBadge()
                        }
                        .accessibilityIdentifier("demo.toolbarMenu")
                    }
                }
            }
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
                .mobileScreen(L("Настройки \(bandTitle(id))")) {
                    await service.loadSettings(force: true)
                    await service.loadAir()
                }
        case .devices(let group):
            DeviceListScreen(group: group)
                .mobileScreen(group.title) { await service.loadSplit(force: true) }
        case .device(let ip):
            DeviceScreen(ip: ip)
                .mobileScreen(service.devices.first { $0.ip == ip }?.displayName ?? L("Устройство")) {
                    await service.loadSplit(force: true)
                    await service.loadLimits()
                }
        case .password:
            SettingsCardScreen(icon: "key") { AdminCard(settings: $0) }
                .mobileScreen(L("Пароль")) { await service.loadSettings(force: true) }
        case .leds:
            SettingsCardScreen(icon: "lightbulb") { LEDsCard(settings: $0) }
                .mobileScreen(L("Индикаторы")) { await service.loadSettings(force: true) }
        case .rebootSchedule:
            SettingsCardScreen(icon: "clock.arrow.circlepath") { RebootScheduleCard(settings: $0) }
                .mobileScreen(L("Перезагрузка по расписанию")) { await service.loadSettings(force: true) }
        case .backup:
            ScrollView { BackupCard().pagePadding() }
                .screenRefreshable()
                .mobileScreen(L("Резервная копия")) {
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
        case .mode: ModeView(openRules: { open(.rules) })
        case .vpns: KeysView()
        case .packages: PackagesView()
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
    var iconColor: Color? = nil

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } icon: {
            if let iconColor {
                Image(systemName: icon)
                    .foregroundStyle(iconColor)
                    .symbolRenderingMode(.hierarchical)
            } else {
                Image(systemName: icon)
                    .foregroundStyle(.tint)
            }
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
    var iconColor: Color? = nil

    var body: some View {
        NavigationLink(value: route) {
            HomeRow(title: title, icon: icon, detail: detail, iconColor: iconColor)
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
                    .themedListRowBackground()
            }
            Section("Wi‑Fi") {
                if let radios = service.settings?.radios, !radios.isEmpty {
                    ForEach(radios) { r in
                        HomeLink(route: .wifiBand(r.id), id: "network.wifi.\(r.id)", title: "Wi‑Fi \(r.bandTitle)",
                                 icon: r.on ? "wifi" : "wifi.slash",
                                 detail: r.on ? "\(r.ssid) · \(count(service.devices(on: r).count, fallback: r.clients))" : L("Выключена"),
                                 iconColor: r.on ? .cyan : .secondary)
                    }
                } else {
                    Text(service.connection == .connected ? L("Загружаю…") : L("Нет связи с Wi‑Fi роутером"))
                        .foregroundStyle(.secondary)
                }
            }
            .themedListRowBackground()
            Section(L("Кабель")) {
                HomeLink(route: .devices(.wired), id: "network.wired", title: DeviceGroup.wired.title,
                         icon: DeviceGroup.wired.icon, detail: devicesDetail(.wired), iconColor: .mint)
            }
            .themedListRowBackground()
            Section(L("Устройства")) {
                if devices.contains(where: DeviceGroup.unknown.contains) {
                    HomeLink(route: .devices(.unknown), id: "network.unknown", title: DeviceGroup.unknown.title,
                             icon: DeviceGroup.unknown.icon, detail: devicesDetail(.unknown), iconColor: .orange)
                }
                HomeLink(route: .devices(.offline), id: "network.offline", title: DeviceGroup.offline.title,
                         icon: DeviceGroup.offline.icon, detail: devicesDetail(.offline), iconColor: .purple)
                HomeLink(route: .devices(.all), id: "network.allDevices", title: DeviceGroup.all.title,
                         icon: DeviceGroup.all.icon,
                         detail: devices.isEmpty ? L("Поиск по имени, адресу и MAC") : L("в сети \(devices.filter(\.online).count) из \(devices.count), поиск"),
                         iconColor: .teal)
            }
            .themedListRowBackground()
            Section {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) { WiFiHints() }
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } label: {
                    Label {
                        Text(L("Подсказки по Wi‑Fi"))
                    } icon: {
                        Image(systemName: "lightbulb")
                            .foregroundStyle(.yellow)
                            .symbolRenderingMode(.hierarchical)
                    }
                }
                .accessibilityIdentifier("network.wifiHints")
            }
            .themedListRowBackground()
        }
        .listStyle(.insetGrouped)
        .themedInsetGroupedList()
        .reservedIconWidth()
        .screenRefreshable()
        .loadWhenConnected {
            await service.loadSettings()
            await service.loadSplit()
        }
    }

    private func count(_ n: Int, fallback: Int) -> String {
        let v = service.devices.isEmpty ? fallback : n
        return L("\(v) устройств")
    }

    private func devicesDetail(_ g: DeviceGroup) -> String? {
        guard !service.devices.isEmpty else { return nil }
        let n = service.devices.filter(g.contains).count
        return n == 0 ? L("нет") : L("\(n) устройств")
    }
}

private struct RouterHome: View {
    @Environment(RouterService.self) private var service
    @AppStorage(AppDesignTheme.storageKey) private var themeRaw = AppDesignTheme.standard.rawValue
    @AppStorage(SpeedDisplayUnit.storageKey) private var speedUnitRaw = SpeedDisplayUnit.mbps.rawValue
    @AppStorage(AddressPrivacy.storageKey) private var hideAddresses = false

    var body: some View {
        let s = service.settings
        List {
            Section {
                HomeLink(route: .page(.packages), id: "router.packages", title: L("Приложения"), icon: Page.packages.icon, iconColor: .orange)
                HomeLink(route: .page(.system), id: "router.system", title: L("Система"), icon: Page.system.icon,
                         detail: s.map { [$0.hostname, $0.model].filter { !$0.isEmpty }.joined(separator: " · ") } ?? L("Имя, часовой пояс, сведения"),
                         iconColor: Color(red: 0.78, green: 0.82, blue: 0.88))
                HomeLink(route: .password, id: "router.password", title: L("Пароль"), icon: "key",
                         detail: s.map { $0.passwordSet ? L("Установлен") : L("Не установлен — вход свободный") },
                         iconColor: .yellow)
                HomeLink(route: .leds, id: "router.leds", title: L("Индикаторы"), icon: "lightbulb",
                         detail: s.map { $0.ledsOn ? L("Включены") : L("Погашены") },
                         iconColor: .yellow)
                HomeLink(route: .rebootSchedule, id: "router.rebootSchedule", title: L("Перезагрузка по расписанию"),
                         icon: "clock.arrow.circlepath", detail: s.map { rebootSummary($0.reboot) },
                         iconColor: .pink)
                HomeLink(route: .backup, id: "router.backup", title: L("Резервная копия"), icon: "externaldrive",
                         detail: L("Архив всех настроек Wi‑Fi роутера"),
                         iconColor: .mint)
            }
            .themedListRowBackground()
            Section {
                HomeLink(route: .page(.diagnostics), id: "router.diagnostics", title: L("Диагностика"),
                         icon: Page.diagnostics.icon, detail: L("Куда идёт сайт, ping, трассировка"),
                         iconColor: .teal)
                HomeLink(route: .page(.journal), id: "router.journal", title: L("Журнал"), icon: Page.journal.icon,
                         detail: L("Команды Wi‑Fi роутера и приложения"),
                         iconColor: .purple)
            }
            .themedListRowBackground()
            Section(L("Отображение")) {
                Picker(selection: $themeRaw) {
                    ForEach(AppDesignTheme.allCases) { theme in
                        Label {
                            Text(theme.title)
                        } icon: {
                            theme.menuSwatch
                        }
                        .tag(theme.rawValue)
                    }
                } label: {
                    Label {
                        Text(L("Оформление"))
                    } icon: {
                        Image(systemName: "paintbrush")
                            .foregroundStyle(.pink)
                            .symbolRenderingMode(.hierarchical)
                    }
                }
                .accessibilityIdentifier("router.designTheme")
                Picker(selection: $speedUnitRaw) {
                    ForEach(SpeedDisplayUnit.allCases) { unit in
                        Text(unit.title).tag(unit.rawValue)
                    }
                } label: {
                    Label {
                        Text(L("Единицы скорости"))
                    } icon: {
                        Image(systemName: "speedometer")
                            .foregroundStyle(.cyan)
                            .symbolRenderingMode(.hierarchical)
                    }
                }
                .accessibilityIdentifier("router.speedUnit")
                Toggle(isOn: $hideAddresses) {
                    Label {
                        Text(L("Скрывать адреса"))
                    } icon: {
                        Image(systemName: "eye.slash")
                            .foregroundStyle(.indigo)
                            .symbolRenderingMode(.hierarchical)
                    }
                }
                .accessibilityIdentifier("router.hideAddresses")
            }
            .themedListRowBackground()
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
                            Text(service.isDemoMode ? L("Выйти из демо") : L("Отключиться"))
                                .font(.body)
                                .foregroundStyle(.red)
                            Text(service.isDemoMode ? L("Вернуться к выбору роутера") : L("Завершить сессию"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("router.disconnect")
            } footer: {
                if service.isDemoMode {
                    HStack(spacing: 4) {
                        Text(L("Демо-режим ·"))
                        Text(service.host)
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if !service.host.isEmpty {
                    HStack(spacing: 4) {
                        Text(L("Текущее подключение ·"))
                        Text(service.host)
                            .monospacedDigit()
                            .sensitiveAddress(service.host)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .themedListRowBackground()
            Section {
                LabeledContent(L("Сборка приложения"), value: AppBuildInfo.label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("router.build")
            }
            .themedListRowBackground()
        }
        .listStyle(.insetGrouped)
        .themedInsetGroupedList()
        .reservedIconWidth()
        .screenRefreshable()
        .loadWhenConnected { await service.loadSettings() }
    }

    private func rebootSummary(_ r: RebootSchedule) -> String {
        guard r.enabled else { return L("Выключена") }
        let day = r.weekday.map { RebootSchedule.weekdays[$0] } ?? L("каждый день")
        let capitalizedDay = day.prefix(1).uppercased() + day.dropFirst()
        let timeStr = String(format: "%02d:%02d", r.hour, r.minute)
        return L("\(capitalizedDay) в \(timeStr)")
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
