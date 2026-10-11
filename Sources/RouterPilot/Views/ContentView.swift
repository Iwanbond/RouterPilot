import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case status = "Статус"
    case keys = "VPN"
    case split = "Раздельный туннель"
    case settings = "Настройки роутера"
    case journal = "Журналы"
    case connection = "Подключение"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .status: return "gauge.with.dots.needle.33percent"
        case .keys: return "key.horizontal"
        case .split: return "arrow.triangle.branch"
        case .settings: return "slider.horizontal.3"
        case .journal: return "list.bullet.rectangle"
        case .connection: return "wifi.router"
        }
    }
}

/// One sheet of glass for the whole window. The sidebar is drawn by hand so
/// it shares the same background as the content instead of getting its own
/// system material.
struct ContentView: View {
    @Environment(RouterService.self) private var service
    @State private var page: Page = .status
    @AppStorage(GlassLevel.key) private var glassRaw = GlassLevel.clear.rawValue

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(page: $page)
                .frame(width: 208)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 0.5)
                .ignoresSafeArea()
            Group {
                switch page {
                case .status: StatusView()
                case .keys: KeysView()
                case .split: SplitView()
                case .settings: SettingsView()
                case .journal: JournalView()
                case .connection: ConnectView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollContentBackground(.hidden)
            .overlay(alignment: .topTrailing) { PageRefresh(page: page) }
            .overlay(alignment: .bottom) { BusyBanner() }
        }
        .background(GlassBackground(level: GlassLevel(rawValue: glassRaw) ?? .clear).ignoresSafeArea())
        .background(WindowChrome())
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
    @State private var hovering: Page?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer().frame(height: 36)   // room for the traffic lights
            Text("RouterPilot")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            ForEach(Page.allCases) { p in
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
                        if p == .connection, case .failed = service.connection {
                            Circle().fill(.red).frame(width: 6, height: 6)
                        }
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
            Spacer()
            ConnectionBadge()
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
        }
    }
}

/// Refresh sits in the title-bar band on the right, with no toolbar strip.
private struct PageRefresh: View {
    @Environment(RouterService.self) private var service
    let page: Page

    var body: some View {
        if page != .connection {
            Button {
                Task { await run() }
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
            .padding(.top, 6)
            .padding(.trailing, 14)
        }
    }

    private func run() async {
        switch page {
        case .status: await service.refresh()
        case .keys: await service.loadKeys(); await service.refresh()
        case .split: await service.loadSplit()
        case .settings: await service.loadSettings(); await service.loadDNS()
        case .journal: await service.loadJournal()
        case .connection: break
        }
    }
}

struct ConnectionBadge: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(service.connection.title).font(.caption.weight(.medium))
                Text(service.host).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var color: Color {
        switch service.connection {
        case .connected: return .green
        case .connecting: return .yellow
        case .disconnected: return .gray
        case .failed: return .red
        }
    }
}

struct BusyBanner: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        VStack(spacing: 8) {
            if service.isBusy {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(service.busyText)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.thinMaterial, in: Capsule())
            }
            if let ok = service.lastSuccess, !service.isBusy {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Готово: \(ok)")
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.thinMaterial, in: Capsule())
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
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .frame(maxWidth: 560)
            }
        }
        .padding(16)
        .animation(.default, value: service.isBusy)
        .animation(.default, value: service.lastError)
        .animation(.default, value: service.lastSuccess)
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
            HStack(alignment: .firstTextBaseline) {
                Text(title.uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(0.5)
                    .foregroundStyle(.secondary)
                Spacer()
                if let trailing {
                    Text(trailing).font(.caption).foregroundStyle(.tertiary)
                }
            }
            content
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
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
