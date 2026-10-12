#if os(iOS)
import SwiftUI

/// Four tabs on a phone (a sidebar on an iPad), each a navigation stack of
/// short screens. The Mac's thirteen pages map onto them: overview on its
/// own, the rest as rows inside VPN, Network and Router.
enum MobileTab: String, Hashable {
    case overview, vpn, network, router
}

/// A screen pushed inside a tab.
enum MobileRoute: Hashable {
    case page(Page)
    case wifiBand(Int)
    case password, leds, rebootSchedule, backup
}

extension Page {
    var mobileTitle: String {
        switch self {
        case .tunnels: return "Туннели"
        case .rules: return "Маршруты"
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
}

struct MobileRoot: View {
    @Environment(RouterService.self) private var service
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: MobileTab = .overview
    @State private var paths: [MobileTab: [MobileRoute]] = [:]
    @State private var showConnection = false

    var body: some View {
        TabView(selection: $tab) {
            Tab("Обзор", systemImage: "gauge.with.dots.needle.33percent", value: .overview) {
                stack(.overview) {
                    StatusView(page: Binding(get: { .status }, set: { open($0) }))
                        .mobileScreen("Обзор", root: true, showConnection: $showConnection) {
                            await service.refresh()
                            await service.loadUsage()
                        }
                }
            }
            Tab("VPN", systemImage: "lock.shield", value: .vpn) {
                stack(.vpn) {
                    VPNHome()
                        .mobileScreen("VPN", root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.refresh()
                        }
                }
            }
            Tab("Сеть", systemImage: "network", value: .network) {
                stack(.network) {
                    NetworkHome()
                        .mobileScreen("Сеть", root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.loadSplit()
                        }
                }
            }
            Tab("Роутер", systemImage: "wifi.router", value: .router) {
                stack(.router) {
                    RouterHome()
                        .mobileScreen("Роутер", root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.refresh()
                        }
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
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
        paths[t] = t == .overview ? [] : [.page(page)]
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
            .refreshable { await reload() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(root ? .large : .inline)
            .toolbar {
                if root, let showConnection {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showConnection.wrappedValue = true } label: {
                            HStack(spacing: 6) {
                                Circle().fill(service.connection.color).frame(width: 8, height: 8)
                                Text(service.connection == .connected ? service.host : service.connection.title)
                                    .font(.footnote.weight(.medium))
                            }
                        }
                        .accessibilityLabel("Подключение: \(service.connection.title)")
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
            WiFiBandScreen(id: id)
                .mobileScreen(service.settings?.radios.first { $0.id == id }.map { "Wi‑Fi \($0.bandTitle)" } ?? "Wi‑Fi") {
                    await service.loadSettings()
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
            ScrollView { BackupCard().padding(16) }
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
        case .wifi: WiFiBandsScreen()
        case .lan: LANView()
        case .system: SystemView()
        case .diagnostics: DiagnosticsView()
        case .journal: JournalView()
        case .connection: ConnectView()
        }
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
                card(s).padding(16)
            } else {
                PagePlaceholder(icon: icon)
            }
        }
        .loadWhenConnected { await service.loadSettings() }
    }
}

// MARK: - Tab roots

/// A row of a tab root: icon, title and a one-line summary of what is inside.
private struct HomeRow: View {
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
        }
    }
}

/// Current path with a quick mode switch on top, then the VPN screens.
private struct VPNHome: View {
    @Environment(RouterService.self) private var service
    @State private var confirmMode: PathMode?

    var body: some View {
        List {
            Section("Сейчас") {
                currentPath
                modeMenu
            }
            Section {
                NavigationLink(value: MobileRoute.page(.mode)) {
                    HomeRow(title: "Режим работы", icon: Page.mode.icon, detail: "Пять режимов, сторож и его чувствительность")
                }
                NavigationLink(value: MobileRoute.page(.tunnels)) {
                    HomeRow(title: "Туннели", icon: Page.tunnels.icon, detail: tunnelsSummary)
                }
                NavigationLink(value: MobileRoute.page(.rules)) {
                    HomeRow(title: "Маршруты", icon: Page.rules.icon, detail: "Какие сайты идут напрямую, а какие через VPN")
                }
                NavigationLink(value: MobileRoute.page(.dns)) {
                    HomeRow(title: "DNS и реклама", icon: Page.dns.icon, detail: "Серверы имён и блокировка рекламы")
                }
            }
        }
        .listStyle(.insetGrouped)
        .loadWhenConnected {
            await service.loadSettings()
            if service.status == nil { await service.refresh() }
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
                    Text("Внешний адрес: \(s.exitIP.isEmpty ? "—" : s.exitIP)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        } else {
            Text(service.connection == .connected ? "Загружаю…" : "Нет связи с роутером")
                .foregroundStyle(.secondary)
        }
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
    }

    private var tunnelsSummary: String {
        guard let s = service.status, !s.tunnels.isEmpty else { return "Конфигурации awg0 и awg1" }
        return s.tunnels.map { t in
            "\(t.id): " + (!t.present ? "не поднят" : (t.alive ? "живой" : "не отвечает"))
        }.joined(separator: " · ")
    }
}

private struct NetworkHome: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        List {
            NavigationLink(value: MobileRoute.page(.devices)) {
                HomeRow(title: "Устройства", icon: Page.devices.icon, detail: devicesSummary)
            }
            NavigationLink(value: MobileRoute.page(.wifi)) {
                HomeRow(title: "Wi‑Fi", icon: Page.wifi.icon, detail: wifiSummary)
            }
            NavigationLink(value: MobileRoute.page(.lan)) {
                HomeRow(title: "LAN", icon: Page.lan.icon, detail: "Раздача адресов, закреплённые адреса, UPnP")
            }
        }
        .listStyle(.insetGrouped)
        .loadWhenConnected {
            await service.loadSettings()
            if service.devices.isEmpty { await service.loadSplit() }
        }
    }

    private var devicesSummary: String {
        let all = service.devices
        guard !all.isEmpty else { return "Список, поиск, «напрямую» и блокировка" }
        var s = "в сети \(all.filter(\.online).count) из \(all.count)"
        let blocked = all.filter(\.blocked).count
        if blocked > 0 { s += ", без интернета \(blocked)" }
        return s
    }

    private var wifiSummary: String {
        guard let radios = service.settings?.radios, !radios.isEmpty else { return "Сети 2,4 и 5 ГГц" }
        return radios.map { r in
            "\(r.bandTitle): " + (r.on ? r.ssid : "выкл.")
        }.joined(separator: " · ")
    }
}

private struct RouterHome: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        let s = service.settings
        List {
            Section {
                NavigationLink(value: MobileRoute.page(.system)) {
                    HomeRow(title: "Система", icon: Page.system.icon,
                            detail: s.map { [$0.hostname, $0.model].filter { !$0.isEmpty }.joined(separator: " · ") } ?? "Имя, часовой пояс, сведения")
                }
                NavigationLink(value: MobileRoute.password) {
                    HomeRow(title: "Пароль", icon: "key",
                            detail: s.map { $0.passwordSet ? "Установлен" : "Не установлен — вход свободный" })
                }
                NavigationLink(value: MobileRoute.leds) {
                    HomeRow(title: "Индикаторы", icon: "lightbulb",
                            detail: s.map { $0.ledsOn ? "Включены" : "Погашены" })
                }
                NavigationLink(value: MobileRoute.rebootSchedule) {
                    HomeRow(title: "Перезагрузка по расписанию", icon: "clock.arrow.circlepath",
                            detail: s.map { rebootSummary($0.reboot) })
                }
                NavigationLink(value: MobileRoute.backup) {
                    HomeRow(title: "Резервная копия", icon: "externaldrive",
                            detail: "Архив всех настроек роутера")
                }
            }
            Section {
                NavigationLink(value: MobileRoute.page(.diagnostics)) {
                    HomeRow(title: "Диагностика", icon: Page.diagnostics.icon,
                            detail: "Куда идёт сайт, ping, трассировка")
                }
                NavigationLink(value: MobileRoute.page(.journal)) {
                    HomeRow(title: "Журнал", icon: Page.journal.icon,
                            detail: "Сторож на роутере и команды приложения")
                }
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

/// The bands as rows; each opens its own settings screen.
private struct WiFiBandsScreen: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        List {
            if let radios = service.settings?.radios {
                Section {
                    ForEach(radios) { r in
                        NavigationLink(value: MobileRoute.wifiBand(r.id)) {
                            HomeRow(title: "Wi‑Fi \(r.bandTitle)", icon: r.on ? "wifi" : "wifi.slash",
                                    detail: r.on ? "\(r.ssid) · \(r.clients) устр." : "Выключена")
                        }
                    }
                }
                Section("Подсказки") {
                    VStack(alignment: .leading, spacing: 8) { WiFiHints() }
                        .padding(.vertical, 4)
                }
            } else {
                PagePlaceholder(icon: "wifi")
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .loadWhenConnected { await service.loadSettings() }
    }
}

private struct WiFiBandScreen: View {
    @Environment(RouterService.self) private var service
    let id: Int

    var body: some View {
        ScrollView {
            if let r = service.settings?.radios.first(where: { $0.id == id }) {
                WiFiCard(radio: r).padding(16)
            } else {
                PagePlaceholder(icon: "wifi")
            }
        }
    }
}
#endif
