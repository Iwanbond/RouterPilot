import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case status = "Статус"
    case traffic = "Трафик"
    case wan = "Интернет-подключение"
    case mode = "Режим работы"
    case tunnels = "VPN-туннели"
    case rules = "Сайты и правила"
    case dns = "DNS и реклама"
    case devices = "Устройства"
    case registry = "Реестр устройств"
    case wifi = "Wi‑Fi"
    case lan = "Локальная сеть"
    case system = "Система"
    case diagnostics = "Диагностика"
    case journal = "Журналы"
    case connection = "Подключение"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .status: return "gauge.with.dots.needle.33percent"
        case .traffic: return "chart.xyaxis.line"
        case .wan: return "globe"
        case .mode: return "point.3.connected.trianglepath.dotted"
        case .tunnels: return "lock.shield"
        case .rules: return "arrow.triangle.branch"
        case .dns: return "shield.lefthalf.filled"
        case .devices: return "laptopcomputer.and.iphone"
        case .registry: return "checkmark.shield"
        case .wifi: return "wifi"
        case .lan: return "network"
        case .system: return "gear.circle"
        case .diagnostics: return "stethoscope"
        case .journal: return "list.bullet.rectangle"
        case .connection: return "wifi.router"
        }
    }

    /// What the refresh button (or pull-to-refresh) reloads on this page.
    @MainActor
    func reload(_ service: RouterService) async {
        switch self {
        case .status:
            if service.helperReady { await service.refresh(); await service.loadSplit() }
            else { await service.loadWAN(); await service.loadPorts() }
        case .traffic: await service.loadUsage()
        case .wan: await service.loadWAN()
        case .mode: await service.loadSettings(); await service.refresh()
        case .tunnels: await service.loadKeys(); await service.refresh()
        case .rules: await service.loadSplit()
        case .dns: await service.loadDNS(); await service.loadAdblock()
        case .devices: await service.loadSplit(); await service.loadLimits()
        case .registry: await service.loadSplit(); await service.loadRegistry()
        case .wifi: await service.loadSettings(); await service.loadAir()
        case .system: await service.loadSettings()
        case .lan: await service.loadSettings(); await service.loadLeases()
        case .diagnostics, .connection: break
        case .journal: await service.loadJournal()
        }
    }
}

enum PageGroup: String, CaseIterable, Identifiable {
    case overview = "Обзор"
    case internet = "Интернет и VPN"
    case home = "Домашняя сеть"
    case router = "Роутер"

    var id: String { rawValue }

    var pages: [Page] {
        switch self {
        case .overview: return [.status, .traffic]
        case .internet: return [.wan, .mode, .tunnels, .rules, .dns]
        case .home: return [.devices, .registry, .wifi, .lan]
        case .router: return [.system, .diagnostics, .journal, .connection]
        }
    }
}

public struct ContentView: View {
    public init() {}

    public var body: some View {
        #if os(iOS)
        MobileRoot()
        #else
        DesktopRoot()
        #endif
    }
}

#if os(macOS)
/// Native Mac sidebar and detail navigation.
private struct DesktopRoot: View {
    @Environment(RouterService.self) private var service
    @AppStorage("lastPage") private var pageRaw = Page.status.rawValue
    @AppStorage(GlassLevel.key) private var glassRaw = GlassLevel.clear.rawValue

    private var page: Page {
        get { Page(rawValue: pageRaw) ?? .status }
        nonmutating set { pageRaw = newValue.rawValue }
    }

    private var pageBinding: Binding<Page> {
        Binding(get: { page }, set: { page = $0 })
    }

    var body: some View {
        NavigationSplitView {
            Sidebar(page: pageBinding)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 290)
        } detail: {
            Group {
                switch page {
                case .status:
                    if service.helperReady { DesktopOverview(page: pageBinding) }
                    else { BasicRouterOverview() }
                case .traffic: TrafficView()
                case .wan: WANView()
                case .mode: ModeView()
                case .tunnels: KeysView()
                case .rules: RulesView()
                case .dns: DNSView()
                case .devices: DesktopDevices(page: pageBinding)
                case .registry: DeviceRegistryView()
                case .wifi: WiFiView()
                case .lan: LANView()
                case .system: SystemView()
                case .diagnostics: DiagnosticsView()
                case .journal: JournalView()
                case .connection: ConnectView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollContentBackground(.hidden)
            .overlay(alignment: .bottom) { BusyBanner() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) { PageRefresh(page: page) }
            }
        }
        .background(GlassBackground(level: GlassLevel(rawValue: glassRaw) ?? .clear).ignoresSafeArea())
        .background(WindowChrome())
        .onChange(of: service.helperReady) { _, ready in
            if !ready, ![.status, .wan, .devices, .connection].contains(page) { page = .status }
        }
        .onChange(of: service.capabilities?.routing) { _, routing in
            if routing != .available, [.mode, .tunnels, .rules].contains(page) { page = .status }
        }
        .onChange(of: service.connection) { _, new in
            // Only the very first failure (nothing loaded yet) sends the user
            // to the connection page. A hiccup mid-session stays where it is.
            if case .failed = new, page != .connection, service.status == nil {
                page = .connection
            }
        }
    }
}

private struct Sidebar: View {
    @Environment(RouterService.self) private var service
    @Binding var page: Page

    var body: some View {
        List(selection: $page) {
            ForEach(PageGroup.allCases) { g in
                Section(g.rawValue) {
                    ForEach(g.pages.filter { p in
                        (service.helperReady || [.status, .wan, .devices, .connection].contains(p)) &&
                        (![.mode, .tunnels, .rules].contains(p) || service.capabilities?.routing == .available)
                    }) { p in
                        Label(p.rawValue, systemImage: p.icon)
                            .tag(p)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            Button { page = .connection } label: {
                ConnectionBadge()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(12)
        }
    }
}

/// Native toolbar refresh for the selected page.
private struct PageRefresh: View {
    @Environment(RouterService.self) private var service
    let page: Page

    var body: some View {
        if page != .connection {
            Button {
                Task { await page.reload(service) }
            } label: {
                Label("Обновить", systemImage: "arrow.clockwise")
            }
            .disabled(service.connection != .connected)
            .help("Обновить")
        }
    }
}
#endif

extension ConnectionState {
    /// Toolbar connection indicator: green = up, yellow = weak/in progress, red = down.
    var color: Color {
        switch self {
        case .connected: return .green
        case .connecting: return .yellow
        case .disconnected, .failed: return .red
        }
    }
}

struct ConnectionBadge: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(service.connection.color).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(service.connection.title).font(.caption.weight(.medium))
                Text(service.host).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

struct BusyBanner: View {
    @Environment(RouterService.self) private var service

    private var hasContent: Bool {
        service.pendingConfirm != nil || service.isBusy || service.lastSuccess != nil || service.lastError != nil
    }

    var body: some View {
        // Empty overlay must not sit over the system tab bar — it blocks
        // Liquid Glass from sampling the scrolling content underneath.
        if hasContent {
            VStack(spacing: 8) {
                SafeApplyBanner()
                if service.isBusy {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(service.busyText)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .floatingGlass(in: Capsule())
                }
                if let ok = service.lastSuccess, !service.isBusy {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Готово: \(ok)")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .floatingGlass(in: Capsule())
                    .frame(maxWidth: 560)
                }
                if let err = service.lastError {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(err).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button {
                            service.lastError = nil
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .floatingGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: 560)
                }
            }
            .padding(16)
            .animation(.default, value: service.isBusy)
            .animation(.default, value: service.lastError)
            .animation(.default, value: service.lastSuccess)
            .animation(.default, value: service.pendingConfirm)
        }
    }
}

/// Section chrome shared by every page: a small muted title, then content
/// directly on the glass. The fill is invisible in the clear level and only
/// appears in "light glass" / opaque modes.
struct Card<Content: View>: View {
    let title: String
    var trailing: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    titleText
                    Spacer()
                    trailingText
                }
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                    trailingText
                }
            }
            content
        }
        .cardPadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    private var titleText: some View {
        Text(title.uppercased())
            #if os(iOS)
            .font(.footnote.weight(.semibold))
            #else
            .font(.caption.weight(.semibold))
            #endif
            .tracking(0.5)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var trailingText: some View {
        if let trailing {
            Text(trailing).font(.caption).foregroundStyle(.tertiary)
        }
    }
}

struct StatusDot: View {
    let ok: Bool
    var neutral = false
    var body: some View {
        Circle()
            .fill(neutral ? Color.gray : (ok ? Color.green : Color.red))
            .frame(width: 8, height: 8)
    }
}
