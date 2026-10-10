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

struct ContentView: View {
    @Environment(RouterService.self) private var service
    @State private var page: Page = .status
    @AppStorage(GlassLevel.key) private var glassRaw = GlassLevel.clear.rawValue

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $page) { s in
                Label(s.rawValue, systemImage: s.icon).tag(s)
            }
            .scrollContentBackground(.hidden)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) {
                ConnectionBadge()
                    .padding(12)
            }
        } detail: {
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
            .scrollContentBackground(.hidden)
            .navigationTitle(page.rawValue)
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

struct ConnectionBadge: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(service.connection.title).font(.callout.weight(.medium))
                Text(service.host).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 6)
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
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
            if let ok = service.lastSuccess, !service.isBusy {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Готово: \(ok)")
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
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
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: 560)
            }
        }
        .padding(16)
        .animation(.default, value: service.isBusy)
        .animation(.default, value: service.lastError)
        .animation(.default, value: service.lastSuccess)
    }
}

/// Shared card chrome for the detail pages.
struct Card<Content: View>: View {
    let title: String
    var trailing: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let trailing {
                    Text(trailing).font(.caption).foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(14)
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
            .frame(width: 10, height: 10)
    }
}
