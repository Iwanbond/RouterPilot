import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case status = "Статус"
    case traffic = "Трафик"
    case interfaces = "Интерфейсы"
    case mode = "Режим работы"
    case vpns = "VPN"
    case packages = "Приложения"
    case rules = "Сайты и правила"
    case dns = "DNS и реклама"
    case devices = "Устройства"
    case wifi = "Wi‑Fi"
    case lan = "Локальная сеть"
    case system = "Система"
    case diagnostics = "Диагностика"
    case journal = "Журналы"
    case connection = "Подключение"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .status: return L("Статус")
        case .traffic: return L("Трафик")
        case .interfaces: return L("Интерфейсы")
        case .mode: return L("Режим работы")
        case .vpns: return L("VPN")
        case .packages: return L("Приложения")
        case .rules: return L("Сайты и правила")
        case .dns: return L("DNS и реклама")
        case .devices: return L("Устройства")
        case .wifi: return "Wi‑Fi"
        case .lan: return L("Локальная сеть")
        case .system: return L("Система")
        case .diagnostics: return L("Диагностика")
        case .journal: return L("Журналы")
        case .connection: return L("Подключение")
        }
    }

    var icon: String {
        switch self {
        case .status: return "gauge.with.dots.needle.33percent"
        case .traffic: return "chart.xyaxis.line"
        case .interfaces: return "rectangle.stack"
        case .mode: return "point.3.connected.trianglepath.dotted"
        case .vpns: return "lock.shield"
        case .packages: return "shippingbox"
        case .rules: return "arrow.triangle.branch"
        case .dns: return "shield.lefthalf.filled"
        case .devices: return "laptopcomputer.and.iphone"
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
        case .status: await service.refresh()
        case .traffic:
            async let s: Void = service.sampleStats()
            async let u: Void = service.loadUsage()
            async let c: Void = service.loadClientRates()
            async let r: Void = service.refresh()
            _ = await (s, u, c, r)
        case .interfaces: await service.loadInterfaces()
        case .mode:
            async let s: Void = service.loadSettings(force: true)
            async let r: Void = service.refresh()
            _ = await (s, r)
        case .vpns:
            async let k: Void = service.loadKeys()
            async let r: Void = service.refresh()
            _ = await (k, r)
        case .packages: await service.loadPackages()
        case .rules: await service.loadSplit(force: true)
        case .dns:
            async let d: Void = service.loadDNS()
            async let a: Void = service.loadAdblock()
            async let r: Void = service.refresh()
            _ = await (d, a, r)
        case .devices:
            async let s: Void = service.loadSplit(force: true)
            async let l: Void = service.loadLimits()
            _ = await (s, l)
        case .wifi:
            async let s: Void = service.loadSettings(force: true)
            async let a: Void = service.loadAir()
            _ = await (s, a)
        case .system: await service.loadSettings(force: true)
        case .lan:
            async let s: Void = service.loadSettings(force: true)
            async let l: Void = service.loadLeases()
            _ = await (s, l)
        case .diagnostics:
            async let r: Void = service.refresh()
            async let s: Void = service.loadSettings(force: true)
            _ = await (r, s)
        case .journal: await service.loadJournal()
        case .connection:
            await service.scan()
            if service.connection == .connected {
                await service.refresh()
            }
        }
    }
}

enum PageGroup: String, CaseIterable, Identifiable {
    case overview = "Обзор"
    case internet = "Интернет и VPN"
    case home = "Домашняя сеть"
    case router = "Wi‑Fi Роутер"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return L("Обзор")
        case .internet: return L("Интернет и VPN")
        case .home: return L("Домашняя сеть")
        case .router: return L("Wi‑Fi Роутер")
        }
    }

    var pages: [Page] {
        switch self {
        case .overview: return [.status, .traffic]
        case .internet: return [.interfaces, .mode, .vpns, .rules, .dns, .lan]
        case .home: return [.devices, .wifi]
        case .router: return [.packages, .system, .diagnostics, .journal]
        }
    }
}

public struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppDesignTheme.storageKey) private var themeRaw = AppDesignTheme.standard.rawValue

    public init() {}

    public var body: some View {
        let theme = AppDesignTheme.resolve(themeRaw)
        Group {
            #if os(iOS)
            MobileRoot()
                .redacted(reason: scenePhase == .active ? [] : .privacy)
            #else
            DesktopRoot()
            #endif
        }
        .environment(\.appDesignTheme, theme)
        .environment(\.font, theme.baseEnvironmentFont)
        .tint(theme.accentTint)
        .preferredColorScheme(theme.preferredColorScheme)
    }
}

struct AutoConnectConnectingView: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 16) {
                ThinkingOrb(state: .connecting, size: .px64, displaySize: 128, hdr: true)
                    .accessibilityLabel(L("Подключение к Wi‑Fi роутеру"))

                VStack(spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(L("Подключение к"))
                        Text(service.host)
                            .monospacedDigit()
                            .sensitiveAddress(service.host)
                    }
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)

                    Text(service.hasAuthorizedConnection(for: service.host)
                        ? L("Восстановление сохранённого подключения")
                        : L("Подключение к Wi‑Fi роутеру…"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            #if os(macOS)
            .frame(maxWidth: 400)
            .glassCard()
            #endif

            Button(role: .cancel) {
                service.disconnect()
            } label: {
                Text(L("Отмена"))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .controlSize(.regular)
            .accessibilityIdentifier("autoConnect.cancel")

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

struct AutoConnectFailedView: View {
    @Environment(RouterService.self) private var service
    let message: String
    var onOpenConnectSheet: ((String) -> Void)? = nil
    #if os(iOS)
    @State private var showConnectSheet = false
    #endif

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)

                VStack(spacing: 6) {
                    VStack(spacing: 2) {
                        Text(L("Не удалось подключиться к"))
                        Text(service.host)
                            .monospacedDigit()
                            .sensitiveAddress(service.host)
                    }
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.primary)

                    if !message.isEmpty {
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                    }
                }

                HStack(spacing: 12) {
                    Button(L("Выбрать Wi‑Fi роутер")) {
                        service.disconnect()
                    }
                    #if os(iOS)
                    .font(.headline)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    #else
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    #endif
                    .accessibilityIdentifier("autoConnect.selectRouter")

                    Button(L("Повторить")) {
                        #if os(iOS)
                        if service.needsPassword || service.password == nil || message.lowercased().contains("пароль") || message.lowercased().contains("password") {
                            if let onOpenConnectSheet {
                                onOpenConnectSheet(service.host)
                            } else {
                                showConnectSheet = true
                            }
                        } else {
                            Task {
                                await service.connect()
                            }
                        }
                        #else
                        if service.needsPassword || service.password == nil || message.lowercased().contains("пароль") || message.lowercased().contains("password") {
                            service.disconnect()
                        } else {
                            Task {
                                await service.connect()
                            }
                        }
                        #endif
                    }
                    #if os(iOS)
                    .font(.headline)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    #else
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    #endif
                    .accessibilityIdentifier("autoConnect.retry")
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            #if os(macOS)
            .frame(maxWidth: 440)
            .glassCard()
            #endif

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        #if os(iOS)
        .sheet(isPresented: $showConnectSheet) {
            RouterConnectSheet(host: service.host)
        }
        #endif
    }
}

#if os(macOS)
/// One sheet of glass for the whole window. The sidebar is drawn by hand so
/// it shares the same background as the content instead of getting its own
/// system material.
private struct DesktopRoot: View {
    @Environment(RouterService.self) private var service
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appDesignTheme) private var theme
    @AppStorage("lastPage") private var pageRaw = Page.status.rawValue
    @AppStorage(GlassLevel.key) private var glassRaw = GlassLevel.clear.rawValue

    private var page: Page {
        get {
            let p = Page(rawValue: pageRaw) ?? .status
            return p == .connection ? .status : p
        }
        nonmutating set { pageRaw = newValue.rawValue }
    }

    private var pageBinding: Binding<Page> {
        Binding(get: { page }, set: { page = $0 })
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
        !service.isConnectingInSheet
            && service.canAutoConnect
            && (service.connection == .connecting || !service.didStart || service.isInitialStatusLoading)
    }

    private var commandBackdropBlurred: Bool {
        service.commandDialog()?.usesCommandOverlaySheet == true
    }

    private var isAutoConnectFailed: Bool {
        if !service.isConnectingInSheet,
           (service.canAutoConnect || service.hasAuthorizedConnection(for: service.host)),
           case .failed = service.connection,
           !service.hostKeyChanged {
            return true
        }
        return false
    }

    var body: some View {
        Group {
            if showWorkspace {
                connectedWorkspace
                    .blur(radius: commandBackdropBlurred ? CommandBackdrop.blurRadius : 0)
                    .animation(reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.32), value: commandBackdropBlurred)
            } else if isAutoConnecting {
                AutoConnectConnectingView()
                    .task { await service.start() }
            } else if isAutoConnectFailed, case .failed(let why) = service.connection {
                AutoConnectFailedView(message: why)
            } else {
                NavigationStack {
                    RouterSelectionView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scrollContentBackground(.hidden)
            }
        }
        .commandStatusAlerts()
        .background {
            if theme.isAmbientGlass {
                AmbientBackgroundView(theme: theme).ignoresSafeArea()
            } else {
                GlassBackground(level: GlassLevel(rawValue: glassRaw) ?? .clear).ignoresSafeArea()
            }
        }
        .background(WindowChrome())
        .onAppear {
            if pageRaw == Page.connection.rawValue {
                pageRaw = Page.status.rawValue
            }
        }
    }

    private var connectedWorkspace: some View {
        HStack(spacing: 0) {
            Sidebar(page: pageBinding)
                .frame(width: 208)
            Rectangle()
                .fill(theme.isAmbientGlass ? Color.white.opacity(0.12) : Color.primary.opacity(0.08))
                .frame(width: 0.5)
                .ignoresSafeArea()
            Group {
                switch page {
                case .status: DesktopOverview(page: pageBinding)
                case .traffic: TrafficView()
                case .interfaces: InterfacesListView()
                case .mode: ModeView(openRules: { page = .rules })
                case .vpns: KeysView()
                case .packages: PackagesView()
                case .rules: RulesView()
                case .dns: DNSView()
                case .devices: DesktopDevices(page: pageBinding)
                case .wifi: WiFiView()
                case .lan: LANView()
                case .system: SystemView()
                case .diagnostics: DiagnosticsView()
                case .journal: JournalView()
                case .connection: DesktopOverview(page: pageBinding)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollContentBackground(.hidden)
            .overlay(alignment: .topTrailing) { PageRefresh(page: page) }
        }
    }
}

private struct Sidebar: View {
    @Environment(RouterService.self) private var service
    @Environment(\.appDesignTheme) private var theme
    @Binding var page: Page
    @State private var hovering: Page?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 36)   // room for the traffic lights
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(PageGroup.allCases) { g in
                        Text(g.title)
                            .font(theme.font(.caption, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 18)
                            .padding(.top, g == .overview ? 0 : 12)
                            .padding(.bottom, 4)
                        ForEach(g.pages) { p in item(p) }
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            Rectangle()
                .fill(theme.isAmbientGlass ? Color.white.opacity(0.10) : Color.primary.opacity(0.06))
                .frame(height: 0.5)
            ConnectionBadge()
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
    }

    private func item(_ p: Page) -> some View {
        Button {
            page = p
        } label: {
            HStack(spacing: 9) {
                Image(systemName: p.icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(page == p ? (theme.accentTint ?? Color.accentColor) : .secondary)
                Text(p.title)
                    .font(theme.usesCustomFont
                          ? theme.font(.callout, weight: page == p ? .medium : .regular)
                          : .system(size: 13, weight: page == p ? .medium : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.isAmbientGlass
                          ? Color.white.opacity(page == p ? 0.14 : (hovering == p ? 0.07 : 0))
                          : Color.primary.opacity(page == p ? 0.10 : (hovering == p ? 0.05 : 0)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 ? p : (hovering == p ? nil : hovering) }
        .padding(.horizontal, 8)
    }
}

/// Refresh sits in the title-bar band on the right, with no toolbar strip.
private struct PageRefresh: View {
    @Environment(RouterService.self) private var service
    let page: Page

    var body: some View {
        if page != .connection {
            Button {
                Task { await service.manualRefresh { await page.reload(service) } }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(service.connection != .connected)
            .help(L("Обновить"))
            .keyboardShortcut("r", modifiers: .command)
            .padding(.top, 6)
            .padding(.trailing, 14)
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
    @State private var hoveringDisconnect = false

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(service.connection.color).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                if service.isDemoMode {
                    HStack(spacing: 5) {
                        DemoModeBadge()
                    }
                    Text(service.host)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    if service.host.isEmpty {
                        Text(L("Wi‑Fi Роутер"))
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    } else {
                        Text(service.host)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .sensitiveAddress(service.host)
                    }
                    Text(service.connection.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button {
                service.disconnect()
            } label: {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hoveringDisconnect ? .red : .secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(hoveringDisconnect ? Color.red.opacity(0.12) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .onHover { hoveringDisconnect = $0 }
            .help(service.isDemoMode ? L("Выйти из демо") : L("Завершить сессию"))
            .accessibilityIdentifier("router.disconnect")
        }
    }
}

/// Section chrome shared by every page: a small muted title, then content
/// directly on the glass. The fill is invisible in the clear level and only
/// appears in "light glass" / opaque modes.
struct Card<Content: View>: View {
    @Environment(\.appDesignTheme) private var theme
    let title: String
    var trailing: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    titleText.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    trailingText.fixedSize(horizontal: true, vertical: false)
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
            .font(theme.font(.footnote, weight: .semibold))
            #else
            .font(theme.font(.caption, weight: .semibold))
            #endif
            .tracking(0.5)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var trailingText: some View {
        if let trailing {
            Text(trailing).font(theme.font(.caption)).foregroundStyle(.tertiary)
        }
    }
}

struct StatusDot: View {
    let ok: Bool
    var neutral = false
    var body: some View {
        Circle()
            .fill(neutral ? Color.gray : (ok ? Color.green.hdrBoost(0.45) : Color.red.hdrBoost(0.45)))
            .frame(width: 8, height: 8)
    }
}
