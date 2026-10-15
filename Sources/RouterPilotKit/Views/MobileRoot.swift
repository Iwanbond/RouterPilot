#if os(iOS)
import SwiftUI
import UIKit
import OSLog

private let tabAnimLog = Logger(subsystem: "local.vanya.routerpilot", category: "TabAnim")

/// Tiny main-thread flag so delayed tab-animation retries share one success.
private final class LockedFlag: @unchecked Sendable {
    private var done = false
    var value: Bool { done }
    func trySet() -> Bool {
        if done { return false }
        done = true
        return true
    }
    func reset() { done = false }
}

/// Four tabs on a phone (a sidebar on an iPad), each a navigation stack of
/// short screens. The Mac's thirteen pages map onto them: the overview on
/// its own, the rest as rows inside VPN, Network and Router. Devices live
/// in Network, under the Wi‑Fi band or cable they are on.
enum MobileTab: String, Hashable, CaseIterable {
    case overview, vpn, network, router

    var title: String {
        switch self {
        case .overview: return "Роутер"
        case .vpn: return "VPN"
        case .network: return "Сеть"
        case .router: return "Настройки"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "wifi.router"
        case .vpn: return "lock.shield"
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
        case .system, .diagnostics, .journal, .connection: return .router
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
    /// Bumps so SwiftUI can request a one-shot symbol effect; the real play
    /// happens on the system tab bar’s UIImageViews (see TabBarSymbolEffects).
    @State private var tabSymbolPulse = 0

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
            Tab(value: .network) {
                stack(.network) {
                    NetworkHome()
                        .mobileScreen("Сеть", root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.loadSplit()
                        }
                }
            } label: {
                // SF Symbols “network”: Rotate · Once · Whole Symbol · Default.
                Label {
                    Text(MobileTab.network.title)
                } icon: {
                    Image(systemName: MobileTab.network.icon)
                        .symbolEffect(.rotate.wholeSymbol, options: .nonRepeating, value: tabSymbolPulse)
                }
            }
            .accessibilityIdentifier("tab.network")
            Tab(value: .router) {
                stack(.router) {
                    RouterHome(showConnection: $showConnection)
                        .mobileScreen(MobileTab.router.title, root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.refresh()
                        }
                }
            } label: {
                // SF Symbol `gear.circle` (outline). TabView prefers .fill when
                // selected — lock `.none` so it stays gear.circle, not gear.circle.fill.
                Label {
                    Text(MobileTab.router.title)
                } icon: {
                    Image(systemName: MobileTab.router.icon)
                        .symbolEffect(.wiggle, options: .nonRepeating, value: tabSymbolPulse)
                }
                // TabView injects .fill; `.symbolVariant(.none)` is ignored — set the
                // environment directly so we keep outline `gear.circle`.
                .environment(\.symbolVariants, .none)
            }
            .accessibilityIdentifier("tab.router")
        }
        .tabViewStyle(.sidebarAdaptable)
        // System API: bar recedes so more content stays under Liquid Glass.
        .tabBarMinimizeBehavior(.onScrollDown)
        // SwiftUI ignores Tab label symbolEffect — drive UIImageViews in the
        // system UITabBar (Telegram uses a custom bar; we keep Liquid Glass).
        .background { TabBarSymbolEffects(tab: tab, pulse: tabSymbolPulse) }
        .onChange(of: tab) { _, _ in tabSymbolPulse &+= 1 }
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
                if root, let showConnection {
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
        case .status: StatusView(page: Binding(get: { .status }, set: { open($0) }))
        case .traffic: TrafficView()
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

/// Current path with a quick mode switch on top, then the VPN screens.
private struct VPNHome: View {
    @Environment(RouterService.self) private var service
    @State private var confirmMode: PathMode?
    @State private var country: ExitCountry.Info?

    var body: some View {
        List {
            Section("Сейчас") {
                currentPath
                modeMenu
            }
            Section {
                HomeLink(route: .page(.mode), id: "vpn.mode", title: "Режим работы", icon: Page.mode.icon,
                         detail: "Пять режимов, сторож и его чувствительность")
                HomeLink(route: .page(.tunnels), id: "vpn.tunnels", title: "Туннели", icon: Page.tunnels.icon,
                         detail: tunnelsSummary)
                HomeLink(route: .page(.rules), id: "vpn.rules", title: "Маршруты", icon: Page.rules.icon,
                         detail: "Какие сайты идут напрямую, а какие через VPN")
                HomeLink(route: .page(.dns), id: "vpn.dns", title: "DNS и реклама", icon: Page.dns.icon,
                         detail: "Серверы имён и блокировка рекламы")
            }
        }
        .listStyle(.insetGrouped)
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
        guard let s = service.status, !s.tunnels.isEmpty else { return "Конфигурации awg0 и awg1" }
        return s.tunnels.map { t in
            "\(t.id): " + (!t.present ? "не поднят" : (t.alive ? "живой" : "не отвечает"))
        }.joined(separator: " · ")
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

private struct RouterHome: View {
    @Environment(RouterService.self) private var service
    @Binding var showConnection: Bool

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
                         detail: "Сторож на роутере и команды приложения")
            }
            Section {
                Button { showConnection = true } label: {
                    HomeRow(title: "Подключение", icon: Page.connection.icon,
                            detail: "\(service.connection.title) · \(service.host)")
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("router.connection")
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

// MARK: - Tab bar SF Symbol effects

/// SwiftUI’s `Tab` labels ignore `.symbolEffect`. Telegram animates icons in a
/// custom bar; we keep system Liquid Glass and poke the real `UIImageView`s
/// (bottom strip / `UITabBar`) with `addSymbolEffect` when selection pulses.
private struct TabBarSymbolEffects: UIViewRepresentable {
    var tab: MobileTab
    var pulse: Int

    final class Coordinator {
        var lastPlayedPulse = 0
        let gate = LockedFlag()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let tab = self.tab
        let pulse = self.pulse
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            if let root = uiView.window ?? Self.keyWindow {
                Self.pinOutlineGear(in: root)
            }
        }
        // New selection pulse only — duplicate updateUIView must not re-arm retries.
        guard pulse > 0, tab == .network || tab == .router, pulse != coordinator.lastPlayedPulse else { return }
        coordinator.gate.reset()
        coordinator.lastPlayedPulse = pulse
        // Liquid Glass rebuilds tab chrome after selection — retry until one play sticks.
        for delay in [0.0, 0.05, 0.12, 0.28] as [TimeInterval] {
            let wait = delay
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                guard let root = uiView.window ?? Self.keyWindow else { return }
                Self.pinOutlineGear(in: root)
                guard pulse == coordinator.lastPlayedPulse, !coordinator.gate.value else { return }
                guard let imageView = Self.iconImageView(for: tab, in: root) else { return }
                guard coordinator.gate.trySet() else { return }
                Self.playEffect(for: tab, on: imageView)
                tabAnimLog.info("played \(tab.rawValue, privacy: .public)")
            }
        }
    }

    private static func playEffect(for tab: MobileTab, on imageView: UIImageView) {
        if tab == .router || tab == .network,
           let symbol = UIImage(systemName: tab.icon)?.withRenderingMode(.alwaysTemplate) {
            // Ensure the view hosts a symbol image (required for addSymbolEffect).
            imageView.image = symbol
            imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(scale: .medium)
        }
        imageView.removeAllSymbolEffects()
        switch tab {
        case .network:
            // SF Symbols: Rotate · Once · Whole Symbol · Default direction.
            imageView.addSymbolEffect(.rotate.wholeSymbol, options: .nonRepeating, animated: true)
        case .router:
            imageView.addSymbolEffect(.wiggle, options: .nonRepeating, animated: true)
        default:
            break
        }
    }

    /// Force `gear.circle` (not `gear.circle.fill`) on the settings tab item.
    private static func pinOutlineGear(in root: UIView) {
        guard let outline = UIImage(systemName: MobileTab.router.icon)?.withRenderingMode(.alwaysTemplate)
        else { return }
        if let bar = firstSubview(ofType: UITabBar.self, in: root),
           let items = bar.items,
           let index = MobileTab.allCases.firstIndex(of: .router),
           index < items.count {
            items[index].image = outline
            items[index].selectedImage = outline
        }
        if let host = (root as? UIWindow)?.rootViewController
            ?? firstSubview(ofType: UITabBar.self, in: root)?.next as? UIViewController,
           let tbc = firstTabBarController(from: host),
           let index = MobileTab.allCases.firstIndex(of: .router),
           index < tbc.tabs.count {
            tbc.tabs[index].image = outline
            tbc.tabs[index].selectedImage = outline
        }
    }

    private static func firstTabBarController(from root: UIViewController) -> UITabBarController? {
        if let tbc = root as? UITabBarController { return tbc }
        for child in root.children {
            if let found = firstTabBarController(from: child) { return found }
        }
        if let presented = root.presentedViewController {
            return firstTabBarController(from: presented)
        }
        return nil
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }

    private static func firstSubview<T: UIView>(ofType type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let found = firstSubview(ofType: type, in: child) { return found }
        }
        return nil
    }

    private static func iconImageView(for tab: MobileTab, in root: UIView) -> UIImageView? {
        let searchRoots: [UIView] = {
            if let bar = firstSubview(ofType: UITabBar.self, in: root) { return [bar, root] }
            return [root]
        }()
        let screenH = root.bounds.height > 1 ? root.bounds.height : (root.window?.bounds.height ?? 0)
        let wantedId = "tab.\(tab.rawValue)"
        var byId: UIImageView?
        var byTitle: UIImageView?
        var bottomStrip: [(view: UIImageView, x: CGFloat)] = []

        func consider(_ imageView: UIImageView, host: UIView) {
            guard imageView.image != nil,
                  imageView.bounds.width >= 10, imageView.bounds.height >= 10
            else { return }
            let frame = imageView.convert(imageView.bounds, to: nil)
            // Tab chrome lives in the bottom band (incl. minimized floating pill).
            guard screenH < 1 || frame.midY > screenH - 140 else { return }

            var identifier = host.accessibilityIdentifier ?? imageView.accessibilityIdentifier
            var label = host.accessibilityLabel ?? imageView.accessibilityLabel
            var ancestor: UIView? = host.superview
            while ancestor != nil, (identifier == nil || identifier?.isEmpty == true) || (label == nil || label?.isEmpty == true) {
                if identifier == nil || identifier?.isEmpty == true {
                    identifier = ancestor?.accessibilityIdentifier
                }
                if label == nil || label?.isEmpty == true {
                    label = ancestor?.accessibilityLabel
                }
                ancestor = ancestor?.superview
            }
            if identifier == wantedId { byId = imageView }
            if let label, label == tab.title || label.localizedCaseInsensitiveContains(tab.title) {
                byTitle = imageView
            }
            bottomStrip.append((imageView, frame.midX))
        }

        func walk(_ view: UIView) {
            if let imageView = view as? UIImageView {
                consider(imageView, host: view)
            }
            if let button = view as? UIButton, let imageView = button.imageView {
                consider(imageView, host: button)
            }
            view.subviews.forEach(walk)
        }
        searchRoots.forEach(walk)

        if let byId { return byId }
        if let byTitle { return byTitle }

        let ordered = bottomStrip.sorted { $0.x < $1.x }.map(\.view)
        var unique: [UIImageView] = []
        for view in ordered {
            if let last = unique.last {
                let dx = abs(view.convert(view.bounds, to: nil).midX - last.convert(last.bounds, to: nil).midX)
                if dx < 8 { continue }
            }
            unique.append(view)
        }
        guard let index = MobileTab.allCases.firstIndex(of: tab), index < unique.count else { return nil }
        return unique[index]
    }
}
#endif
