#if os(iOS)
import SwiftUI

/// Four tabs on a phone (a sidebar on an iPad), each a navigation stack of
/// short screens. The Mac's thirteen pages map onto them: the overview on
/// its own, the rest as rows inside VPN, Network and Router. Devices live
/// in Network, under the Wi‑Fi band or cable they are on.
enum MobileTab: String, Hashable, CaseIterable {
    case overview, vpn, network, router

    var title: String {
        switch self {
        case .overview: return "Обзор"
        case .vpn: return "VPN"
        case .network: return "Сеть"
        case .router: return "Роутер"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .vpn: return "lock.shield"
        case .network: return "wifi"
        case .router: return "wifi.router"
        }
    }
}

extension EnvironmentValues {
    /// Extra bottom scroll margin so the last rows clear the floating capsule.
    @Entry var tabBarInset: CGFloat = 0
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
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tab: MobileTab = .overview
    @State private var paths: [MobileTab: [MobileRoute]] = [:]
    @State private var showConnection = false
    @State private var keyboardShown = false

    /// The system tab bar (iOS 26–27) shows up to accessibility and UI tests
    /// as one opaque group with no buttons in it, so a phone gets its own bar
    /// with a button per tab. An iPad keeps the system sidebar.
    private var ownTabBar: Bool { sizeClass == .compact }

    var body: some View {
        TabView(selection: $tab) {
            Tab(MobileTab.overview.title, systemImage: MobileTab.overview.icon, value: .overview) {
                stack(.overview) {
                    MobileOverview(open: open, select: { tab = $0 })
                        .mobileScreen("Обзор", root: true, showConnection: $showConnection) {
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
            Tab(MobileTab.router.title, systemImage: MobileTab.router.icon, value: .router) {
                stack(.router) {
                    RouterHome(showConnection: $showConnection)
                        .mobileScreen("Роутер", root: true, showConnection: $showConnection) {
                            await service.loadSettings()
                            await service.refresh()
                        }
                }
            }
            .accessibilityIdentifier("tab.router")
        }
        .tabViewStyle(.sidebarAdaptable)
        .environment(\.tabBarInset, ownTabBar && !keyboardShown ? 72 : 0)
        // Yesterday's working host (f487b93): TabView safeAreaInset + compact
        // floatingGlass — not overlay, not an empty safeAreaBar matte strip.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if ownTabBar, !keyboardShown {
                MobileTabBar(selection: $tab) { paths[$0] = [] }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardShown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardShown = false
        }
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
        .overlay(alignment: .bottom) {
            BusyBanner().padding(.bottom, ownTabBar && !keyboardShown ? 64 : 0)
        }
        .toolbarVisibility(ownTabBar ? .hidden : .automatic, for: .tabBar)
    }

    /// Jumps to a Mac-style page from a link inside a screen.
    private func open(_ page: Page) {
        if page == .connection { showConnection = true; return }
        let t = page.mobileTab
        paths[t] = page.isMobileTabRoot ? [] : [.page(page)]
        tab = t
    }
}

/// The phone's tab bar: compact floating glass capsule with a draggable
/// Liquid Glass selection pill. Drag the pill (or tap a tab) to change
/// selection; tapping the current tab returns to its root.
///
/// History: `71e5efc` dropped the selection pill; `95fb64e` restored an
/// interactive glass pill inside a matte sample shell; `40267de` kept the
/// compact shell but left only tap-driven `matchedGeometryEffect` — the pill
/// jumped on click and could not be grabbed. Buttons stole the drag, so the
/// gesture lives on the bar itself and the pill tracks the finger.
private struct MobileTabBar: View {
    @Binding var selection: MobileTab
    let reselect: (MobileTab) -> Void
    @Namespace private var highlight
    @State private var barWidth: CGFloat = 0
    /// Finger X while dragging the pill; `nil` when at rest on `selection`.
    @State private var dragX: CGFloat?
    @State private var dragMoved = false
    @State private var touchStartedOn: MobileTab?

    private var tabs: [MobileTab] { Array(MobileTab.allCases) }

    var body: some View {
        GlassEffectContainer {
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.clear)
                    .frame(width: pillWidth, height: 52)
                    .glassEffect(.regular.interactive())
                    .glassEffectID("selection", in: highlight)
                    .offset(x: pillOffset)
                    .allowsHitTesting(false)

                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { t in
                        label(t)
                    }
                }
            }
            .frame(minHeight: 52)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
            .padding(4)
            .floatingGlass(in: Capsule(), interactive: true)
            // Gesture must sit outside floatingGlass — interactive glass
            // otherwise eats the drag and the pill only moves on tap.
            .contentShape(Capsule())
            .highPriorityGesture(finger)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 2)
        .animation(dragX == nil ? .snappy(duration: 0.25) : nil, value: selection)
    }

    private var pillWidth: CGFloat {
        guard barWidth > 0, !tabs.isEmpty else { return 0 }
        return barWidth / CGFloat(tabs.count)
    }

    private var pillOffset: CGFloat {
        let w = pillWidth
        guard w > 0 else { return 0 }
        if let dragX {
            // Gesture coords include the 4pt padding around the track.
            let x = dragX - 4
            return min(max(0, x - w / 2), barWidth - w)
        }
        guard let idx = tabs.firstIndex(of: selection) else { return 0 }
        return CGFloat(idx) * w
    }

    /// One gesture owns tap + drag so nothing else can steal the pill grab.
    private var finger: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if touchStartedOn == nil {
                    touchStartedOn = tab(at: value.startLocation.x) ?? selection
                    dragMoved = false
                }
                if abs(value.translation.width) > 6 {
                    dragMoved = true
                    dragX = value.location.x
                    if let t = tab(at: value.location.x), t != selection {
                        selection = t
                    }
                }
            }
            .onEnded { value in
                let end = tab(at: value.location.x) ?? selection
                if dragMoved {
                    selection = end
                } else if end == touchStartedOn, end == selection {
                    reselect(end)
                } else {
                    selection = end
                }
                dragX = nil
                dragMoved = false
                touchStartedOn = nil
            }
    }

    private func tab(at x: CGFloat) -> MobileTab? {
        guard barWidth > 0, !tabs.isEmpty else { return nil }
        // Strip the 4pt horizontal padding so indices match the track.
        let trackX = min(max(0, x - 4), barWidth - 0.001)
        let idx = Int(trackX / (barWidth / CGFloat(tabs.count)))
        return tabs[min(max(0, idx), tabs.count - 1)]
    }

    private func label(_ t: MobileTab) -> some View {
        let selected = selection == t
        return VStack(spacing: 3) {
            Image(systemName: t.icon)
                .font(.system(size: 19, weight: .medium))
                .frame(height: 24)
            Text(t.title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
        .frame(maxWidth: .infinity, minHeight: 52)
        .contentShape(Capsule())
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(t.title)
        .accessibilityIdentifier("tab.\(t.rawValue)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction {
            if selected { reselect(t) } else { selection = t }
        }
        .accessibilityShowsLargeContentViewer {
            Label(t.title, systemImage: t.icon)
        }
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

    @Environment(\.tabBarInset) private var tabBarInset

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentMargins(.bottom, tabBarInset, for: .scrollContent)
            .pageBackground()
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .refreshable { await reload() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(root ? .large : .inline)
            .toolbar {
                if root, let showConnection {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showConnection.wrappedValue = true } label: {
                            HStack(spacing: 6) {
                                Circle().fill(service.connection.color).frame(width: 8, height: 8)
                                Text("Подключение")
                                    .font(.subheadline.weight(.medium))
                            }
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
            Image(systemName: icon).foregroundStyle(Color.accentColor)
        }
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
#endif
