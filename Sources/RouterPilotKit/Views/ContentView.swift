import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case status = "Статус"
    case traffic = "Трафик"
    case interfaces = "Интерфейсы"
    case mode = "Режим работы"
    case tunnels = "Туннели"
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

    var icon: String {
        switch self {
        case .status: return "gauge.with.dots.needle.33percent"
        case .traffic: return "chart.xyaxis.line"
        case .interfaces: return "rectangle.stack"
        case .mode: return "point.3.connected.trianglepath.dotted"
        case .tunnels: return "lock.shield"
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
        case .traffic: await service.loadUsage()
        case .interfaces: await service.refresh()
        case .mode: await service.loadSettings(); await service.refresh()
        case .tunnels: await service.loadKeys(); await service.refresh()
        case .rules: await service.loadSplit()
        case .dns: await service.loadDNS(); await service.loadAdblock()
        case .devices: await service.loadSplit(); await service.loadLimits()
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
    case internet = "Интернет и туннели"
    case home = "Домашняя сеть"
    case router = "Роутер"

    var id: String { rawValue }

    var pages: [Page] {
        switch self {
        case .overview: return [.status, .traffic]
        case .internet: return [.interfaces, .mode, .tunnels, .rules, .dns, .lan]
        case .home: return [.devices, .wifi]
        case .router: return [.system, .diagnostics, .journal]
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

struct AutoConnectConnectingView: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)

                VStack(spacing: 6) {
                    Text("Подключение к \(service.host)…")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)

                    Text("Восстановление сохранённого подключения")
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

            Button("Отмена") {
                service.disconnect()
            }
            .buttonStyle(.bordered)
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

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)

                VStack(spacing: 6) {
                    Text("Не удалось подключиться к \(service.host)")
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
                    Button("Выбрать роутер") {
                        service.disconnect()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .accessibilityIdentifier("autoConnect.selectRouter")

                    Button("Повторить") {
                        Task {
                            await service.connect()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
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
    }
}

#if os(macOS)
/// One sheet of glass for the whole window. The sidebar is drawn by hand so
/// it shares the same background as the content instead of getting its own
/// system material.
private struct DesktopRoot: View {
    @Environment(RouterService.self) private var service
    @AppStorage("lastPage") private var pageRaw = Page.status.rawValue
    @AppStorage(GlassLevel.key) private var glassRaw = GlassLevel.clear.rawValue
    @State private var failureReport: DiagnosticReport?
    @State private var showFailureReportSheet = false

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

    private var isConnected: Bool {
        service.connection == .connected
    }

    private var isAutoConnecting: Bool {
        service.canAutoConnect && (service.connection == .connecting || !service.didStart)
    }

    private var isAutoConnectFailed: Bool {
        if service.canAutoConnect, case .failed = service.connection, !service.hostKeyChanged {
            return true
        }
        return false
    }

    var body: some View {
        Group {
            if isConnected {
                connectedWorkspace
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
                .overlay(alignment: .bottom) { BusyBanner() }
            }
        }
        .background(GlassBackground(level: GlassLevel(rawValue: glassRaw) ?? .clear).ignoresSafeArea())
        .background(WindowChrome())
        .alert(
            service.pendingActionFailure?.title ?? "Ошибка выполнения",
            isPresented: Binding(
                get: { service.pendingActionFailure != nil },
                set: { if !$0 { service.pendingActionFailure = nil } }
            ),
            presenting: service.pendingActionFailure
        ) { failure in
            Button("Создать отчёт") {
                failureReport = service.generateDiagnosticReport(for: failure.event)
                service.pendingActionFailure = nil
                showFailureReportSheet = true
            }
            Button("Отмена", role: .cancel) {
                service.dismissPendingFailure()
            }
        } message: { failure in
            Text(failure.message)
        }
        .sheet(isPresented: $showFailureReportSheet) {
            if let report = failureReport {
                DiagnosticReportSheet(report: report)
            }
        }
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
                .fill(Color.primary.opacity(0.08))
                .frame(width: 0.5)
                .ignoresSafeArea()
            Group {
                switch page {
                case .status: DesktopOverview(page: pageBinding)
                case .traffic: TrafficView()
                case .interfaces: InterfacesListView()
                case .mode: ModeView()
                case .tunnels: KeysView()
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
            .overlay(alignment: .bottom) { BusyBanner() }
        }
    }
}

private struct Sidebar: View {
    @Environment(RouterService.self) private var service
    @Binding var page: Page
    @State private var hovering: Page?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 36)   // room for the traffic lights
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(PageGroup.allCases) { g in
                        Text(g.rawValue)
                            .font(.caption.weight(.semibold))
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
                .fill(Color.primary.opacity(0.06))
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
                    .foregroundStyle(page == p ? Color.accentColor : .secondary)
                Text(p.rawValue)
                    .font(.system(size: 13, weight: page == p ? .medium : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(page == p ? 0.10 : (hovering == p ? 0.05 : 0)))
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
                Task { await page.reload(service) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(service.connection != .connected)
            .help("Обновить")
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
            VStack(alignment: .leading, spacing: 1) {
                Text(service.host.isEmpty ? "Роутер" : service.host)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text(service.connection.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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
            .help("Завершить сессию")
            .accessibilityIdentifier("router.disconnect")
        }
    }
}

struct BusyBanner: View {
    @Environment(RouterService.self) private var service

    private var hasContent: Bool {
        service.pendingConfirm != nil || service.isBusy || service.lastSuccess != nil || service.lastError != nil
    }

    private var stageDescription: (title: String, text: String) {
        switch service.commandStage {
        case .verifying(let desc):
            return ("Проверка", desc.isEmpty ? "Проверяю результат…" : desc)
        case .executing(let desc):
            return ("Выполнение", desc.isEmpty ? (service.busyText.isEmpty ? "Выполняю команду…" : service.busyText) : desc)
        default:
            return ("Выполнение", service.busyText.isEmpty ? "Выполняю команду…" : service.busyText)
        }
    }

    var body: some View {
        // Empty overlay must not sit over the system tab bar — it blocks
        // Liquid Glass from sampling the scrolling content underneath.
        if hasContent {
            VStack(spacing: 8) {
                SafeApplyBanner()
                if service.isBusy {
                    let stage = stageDescription
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stage.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text(stage.text)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.1), radius: 8, y: 3)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(stage.title): \(stage.text)")
                }
                if let ok = service.lastSuccess, !service.isBusy {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityHidden(true)
                        Text("Готово: \(ok)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(Color.green.opacity(0.3), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.1), radius: 8, y: 3)
                    .frame(maxWidth: 560)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Успешно: \(ok)")
                }
                if let err = service.lastError, !service.isBusy {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(err)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button {
                            service.lastError = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Закрыть сообщение об ошибке")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.1), radius: 8, y: 3)
                    .frame(maxWidth: 560)
                    .accessibilityElement(children: .contain)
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
