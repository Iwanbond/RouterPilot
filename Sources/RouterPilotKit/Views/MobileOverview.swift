#if os(iOS)
import SwiftUI

/// The phone's first screen: where traffic goes right now, live speed, the
/// router itself, and the details below for whoever scrolls.
struct MobileOverview: View {
    @Environment(RouterService.self) private var service
    let open: (Page) -> Void
    let select: (MobileTab) -> Void

    var body: some View {
        ScrollView {
            if let s = service.status {
                VStack(alignment: .leading, spacing: 16) {
                    VPNSummaryCard(status: s) { select(.vpn) }
                    SpeedChart()
                    NavigationLink(value: MobileRoute.page(.traffic)) {
                        LinkCard(title: "Нагрузка и потребление", icon: Page.traffic.icon, detail: loadSummary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("overview.traffic")
                    RouterPreviewCard(status: s) { select(.router) }
                    tunnelsCard(s)
                    protectionCard(s)
                    dnsCard(s)
                    if let d = service.lastRefresh {
                        Text("Обновлено в " + d.formatted(date: .omitted, time: .standard))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(16)
            } else if service.connection == .connected || service.connection == .connecting {
                ContentUnavailableView {
                    Label(service.connection == .connecting ? "Подключаюсь к роутеру…" : "Загружаю состояние…", systemImage: "wifi.router")
                } description: {
                    ProgressView()
                }
                .padding(.top, 60)
            } else {
                ContentUnavailableView("Нет данных", systemImage: "wifi.router",
                                       description: Text(PagePlaceholder.connectHint))
                    .padding(.top, 60)
            }
        }
        .loadWhenConnected {
            if service.settings == nil { await service.loadSettings() }
        }
    }

    private var loadSummary: String {
        guard let p = service.rates.last else { return "Процессор, память, трафик по дням" }
        return String(format: "Процессор %.0f %% · память %.0f %%", p.cpuPercent, p.memUsedPercent)
    }

    private func tunnelsCard(_ s: RouterStatus) -> some View {
        Card(title: "Туннели") {
            ForEach(s.tunnels) { t in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StatusDot(ok: t.alive, neutral: !t.present)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(t.role) · \(t.id)")
                        Text(tunnelDetail(t)).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if s.activePath == t.id { Pill(text: "активен", tint: .green) }
                }
            }
            Button("Туннели и ключи…") { open(.tunnels) }
                .buttonStyle(.link)
                .accessibilityIdentifier("overview.tunnels")
        }
    }

    private func tunnelDetail(_ t: TunnelStatus) -> String {
        guard t.present else { return "интерфейс не поднят" }
        let state = t.alive ? "живой" : "не отвечает"
        return "\(state), \(t.handshakeText)"
    }

    private func protectionCard(_ s: RouterStatus) -> some View {
        Card(title: "Защита") {
            flag("Сторож туннелей", s.watchdogRunning ? "работает" : "остановлен", ok: s.watchdogRunning)
            flag("zapret", s.zapretRunning ? "включён" : "выключен", ok: true, neutral: !s.zapretRunning)
            flag("Российский интернет", s.ruReachable ? "доступен" : "недоступен", ok: s.ruReachable)
        }
    }

    private func dnsCard(_ s: RouterStatus) -> some View {
        Card(title: "DNS") {
            let ru = s.dnsServers.filter { $0.hasPrefix("/") }
            let global = s.dnsServers.filter { !$0.hasPrefix("/") }
            InfoRow("Российские зоны", ru.isEmpty ? "—" : "Яндекс, напрямую")
            VStack(alignment: .leading, spacing: 2) {
                Text("Остальное").foregroundStyle(.secondary)
                Text(global.isEmpty ? "—" : global.joined(separator: ", "))
                    .monospacedDigit()
                    .textSelection(.enabled)
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
            Button("DNS и блокировка рекламы…") { open(.dns) }
                .buttonStyle(.link)
                .accessibilityIdentifier("overview.dns")
        }
    }

    private func flag(_ title: String, _ value: String, ok: Bool, neutral: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StatusDot(ok: ok, neutral: neutral)
            Text(title)
            Spacer(minLength: 8)
            Text(value).foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

/// VPN state and the exit country in one glance; opens the VPN tab.
private struct VPNSummaryCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let status: RouterStatus
    let action: () -> Void
    @State private var country: ExitCountry.Info?
    @ScaledMetric(relativeTo: .title2) private var badge: CGFloat = 46

    var body: some View {
        Button(action: action) {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack { shield; Spacer(); Chevron() }
                        texts
                    }
                } else {
                    HStack(spacing: 14) {
                        shield
                        texts
                        Spacer(minLength: 8)
                        Chevron()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardPadding()
            .glassCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("overview.vpnStatus")
        .task(id: status.exitIP) {
            country = ExitCountry.cached(status.exitIP)
            if let found = await ExitCountry.lookup(status.exitIP) { country = found }
        }
    }

    private var shield: some View {
        Image(systemName: icon)
            .font(.title2.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: badge, height: badge)
            .background(tint.opacity(0.15), in: Circle())
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(headline).font(.headline)
            Text(pathLine).font(.subheadline).foregroundStyle(.secondary)
            exitLine
        }
    }

    @ViewBuilder private var exitLine: some View {
        if status.exitIP.isEmpty {
            Text("Внешний адрес не определён").font(.subheadline).foregroundStyle(.secondary)
        } else {
            let ip = Text(status.exitIP).monospacedDigit().foregroundStyle(.secondary)
            Group {
                if let country {
                    Text("\(country.flag) \(Text(country.name).fontWeight(.medium)) · \(ip)")
                } else {
                    ip
                }
            }
            .font(.subheadline)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Выход в интернет: \(country?.name ?? "страна неизвестна"), адрес \(status.exitIP)")
        }
    }

    private var activeTunnel: TunnelStatus? { status.tunnels.first { $0.id == status.activePath } }

    private var tunnelDown: Bool { !status.isDirect && activeTunnel?.alive == false }

    private var headline: String {
        if status.isDirect { return "VPN выключен" }
        return tunnelDown ? "VPN не отвечает" : "VPN включён"
    }

    private var pathLine: String {
        status.pathTitle + (status.forcedMode.isEmpty ? "" : " · вручную")
    }

    private var icon: String {
        if status.isDirect || tunnelDown { return "exclamationmark.shield.fill" }
        return "lock.shield.fill"
    }

    private var tint: Color {
        if status.activePath == "direct" { return .red }
        return status.isDirect || tunnelDown ? .orange : .green
    }
}

/// The router as an object: its picture, name and a few live numbers.
private struct RouterPreviewCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    let status: RouterStatus
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        art.frame(maxWidth: 220)
                        HStack { titles; Spacer(minLength: 8); Chevron() }
                    }
                } else {
                    HStack(spacing: 14) {
                        art.frame(width: 132)
                        titles
                        Spacer(minLength: 8)
                        Chevron()
                    }
                }
                stats
            }
            .cardPadding()
            .glassCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("overview.router")
    }

    private var model: String { service.settings?.model ?? "" }

    @ViewBuilder private var art: some View {
        if let img = RouterArt.image(for: model) {
            img.resizable()
                .scaledToFit()
                .padding(.vertical, 4)
                .background {
                    // A black router on a dark card needs a little light behind it.
                    if scheme == .dark {
                        Ellipse()
                            .fill(RadialGradient(colors: [.white.opacity(0.11), .clear], center: .center, startRadius: 0, endRadius: 90))
                            .scaleEffect(x: 1.3, y: 1)
                    }
                }
                .accessibilityHidden(true)
        } else {
            Image(systemName: "wifi.router")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 60)
                .accessibilityHidden(true)
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.isEmpty ? "Роутер" : model).font(.headline)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            Label("работает \(Format.age(status.uptimeSeconds))", systemImage: "clock")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var subtitle: String {
        let fw = service.settings?.firmware.split(separator: " ").prefix(2).joined(separator: " ") ?? ""
        // The default name "OpenWrt" says nothing next to "OpenWrt 25.12.0".
        let name = fw.hasPrefix(status.hostname) ? "" : status.hostname
        return [name, fw].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var stats: some View {
        let temp = status.tempC.map { "\($0) °C" } ?? "—"
        let mem = status.memAvailKB > 0 ? Format.megabytes(status.memAvailKB) : "—"
        let clients = service.latestStats.map { "\($0.clients)" } ?? "—"
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                StatTile(title: "Температура", value: temp)
                StatTile(title: "Свободно памяти", value: mem)
                StatTile(title: "Устройств", value: clients)
            }
            VStack(spacing: 6) {
                InfoRow("Температура", temp)
                InfoRow("Свободно памяти", mem)
                InfoRow("Устройств в сети", clients)
            }
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.callout.weight(.semibold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A one-line card that leads to another screen.
struct LinkCard: View {
    let title: String
    let icon: String
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Chevron()
        }
        .cardPadding()
        .glassCard()
        .contentShape(Rectangle())
    }
}

struct Pill: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}
#endif
