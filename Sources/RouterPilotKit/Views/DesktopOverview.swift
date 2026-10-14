#if os(macOS)
import SwiftUI

/// The Mac's first page, in the phone's order: the router itself, where
/// traffic goes, load, live speed; the details below.
struct DesktopOverview: View {
    @Environment(RouterService.self) private var service
    @Binding var page: Page

    var body: some View {
        ScrollView {
            if let s = service.status {
                VStack(alignment: .leading, spacing: 16) {
                    RouterHeroCard(status: s) { page = .system }
                    AdaptiveStack {
                        VPNCard(status: s) { page = .mode }
                        LoadCard { page = .traffic }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    SpeedChart()
                    AdaptiveStack {
                        tunnelsCard(s)
                        protectionCard(s)
                        dnsCard(s)
                    }
                    if let d = service.lastRefresh {
                        Text("Обновлено в " + d.formatted(date: .omitted, time: .standard))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(20)
                .padding(.top, 8)
            } else {
                ContentUnavailableView(
                    service.connection == .connecting ? "Подключаюсь к роутеру…" : "Нет данных",
                    systemImage: "wifi.router",
                    description: Text(service.connection == .connected ? "Обновите статус." : PagePlaceholder.connectHint)
                )
                .padding(40)
            }
        }
        .loadWhenConnected {
            if service.settings == nil { await service.loadSettings() }
        }
    }

    private func tunnelsCard(_ s: RouterStatus) -> some View {
        Card(title: "Туннели") {
            ForEach(s.tunnels) { t in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusDot(ok: t.alive, neutral: !t.present)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(t.role) · \(t.id)")
                        Text(t.present ? "\(t.alive ? "живой" : "не отвечает"), \(t.handshakeText)" : "интерфейс не поднят")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    if s.activePath == t.id { Tag(text: "активен", tint: .green) }
                }
                .font(.callout)
            }
            Button("Туннели и ключи…") { page = .tunnels }
                .buttonStyle(.link).font(.callout)
        }
    }

    private func protectionCard(_ s: RouterStatus) -> some View {
        Card(title: "Защита") {
            flag("Сторож туннелей", s.watchdogRunning ? "работает" : "остановлен", ok: s.watchdogRunning)
            flag("zapret", s.zapretRunning ? "включён" : "выключен", ok: true, neutral: !s.zapretRunning)
            flag("Российский интернет", s.ruReachable ? "доступен" : "недоступен", ok: s.ruReachable)
            Button("Журнал сторожа…") { page = .journal }
                .buttonStyle(.link).font(.callout)
        }
    }

    private func dnsCard(_ s: RouterStatus) -> some View {
        Card(title: "DNS") {
            let ru = s.dnsServers.filter { $0.hasPrefix("/") }
            let global = s.dnsServers.filter { !$0.hasPrefix("/") }
            InfoRow("Российские зоны", ru.isEmpty ? "—" : "Яндекс, напрямую")
            InfoRow("Остальное", global.isEmpty ? "—" : global.joined(separator: ", "))
            Button("DNS и блокировка рекламы…") { page = .dns }
                .buttonStyle(.link).font(.callout)
        }
    }

    private func flag(_ title: String, _ value: String, ok: Bool, neutral: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDot(ok: ok, neutral: neutral)
            Text(title)
            Spacer(minLength: 6)
            Text(value).foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

/// A card that is one big button to another page.
private struct CardButton<Content: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                content
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .glassCard()
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.03 : 0))
                    .allowsHitTesting(false)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// The router as an object: its picture, name and a few live numbers.
private struct RouterHeroCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.colorScheme) private var scheme
    let status: RouterStatus
    let action: () -> Void

    private var model: String { service.settings?.model ?? "" }

    var body: some View {
        CardButton(help: "Система роутера", action: action) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    art.frame(width: 170, height: 96)
                    titles
                    Spacer(minLength: 16)
                    stats
                }
                HStack(spacing: 18) {
                    art.frame(width: 150, height: 86)
                    VStack(alignment: .leading, spacing: 12) {
                        titles
                        stats
                    }
                }
            }
        }
        .accessibilityIdentifier("overview.router")
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.isEmpty ? "Роутер" : model)
                .font(.title2.weight(.semibold))
            if !subtitle.isEmpty {
                Text(subtitle).foregroundStyle(.secondary)
            }
            Label("работает \(Format.age(status.uptimeSeconds))", systemImage: "clock")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    @ViewBuilder private var art: some View {
        if let img = RouterArt.image(for: model) {
            img.resizable()
                .scaledToFit()
                .background {
                    // A black router on a dark card needs a little light behind it.
                    if scheme == .dark {
                        Ellipse()
                            .fill(RadialGradient(colors: [.white.opacity(0.11), .clear], center: .center, startRadius: 0, endRadius: 100))
                            .scaleEffect(x: 1.3, y: 1)
                    }
                }
                .accessibilityHidden(true)
        } else {
            Image(systemName: "wifi.router")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var subtitle: String {
        let fw = service.settings?.firmware.split(separator: " ").prefix(2).joined(separator: " ") ?? ""
        // The default name "OpenWrt" says nothing next to "OpenWrt 25.12.0".
        let name = fw.hasPrefix(status.hostname) ? "" : status.hostname
        return [name, fw].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var stats: some View {
        let clients = service.latestStats.map { s in
            s.wifiClients > 0 ? "\(s.clients), по Wi‑Fi \(s.wifiClients)" : "\(s.clients)"
        } ?? "—"
        return HStack(spacing: 22) {
            Stat(title: "Температура", value: status.tempC.map { "\($0) °C" } ?? "—")
            Stat(title: "Свободно памяти", value: status.memAvailKB > 0 ? Format.megabytes(status.memAvailKB) : "—")
            Stat(title: "Устройств в сети", value: clients)
        }
    }
}

private struct Stat: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// VPN state and the exit country in one glance; opens the mode page.
private struct VPNCard: View {
    let status: RouterStatus
    let action: () -> Void
    @State private var country: ExitCountry.Info?

    var body: some View {
        CardButton(help: "Режим работы", action: action) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 46, height: 46)
                    .background(tint.opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline).font(.headline)
                    Text(pathLine).foregroundStyle(.secondary)
                    exitLine
                    Text(StatusView.pathDetail(status))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
        .accessibilityIdentifier("overview.vpnStatus")
        .task(id: status.exitIP) {
            country = ExitCountry.cached(status.exitIP)
            if let found = await ExitCountry.lookup(status.exitIP) { country = found }
        }
    }

    @ViewBuilder private var exitLine: some View {
        if status.exitIP.isEmpty {
            Text("Внешний адрес не определён").foregroundStyle(.secondary)
        } else {
            let ip = Text(status.exitIP).monospacedDigit().foregroundStyle(.secondary)
            Group {
                if let country {
                    Text("\(country.flag) \(Text(country.name).fontWeight(.medium)) · \(ip)")
                } else {
                    ip
                }
            }
            .textSelection(.enabled)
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

/// Processor and memory now; opens the charts and usage by day.
private struct LoadCard: View {
    @Environment(RouterService.self) private var service
    let action: () -> Void

    var body: some View {
        CardButton(help: "Графики нагрузки и потребление", action: action) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: Page.traffic.icon)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 46, height: 46)
                    .background(Color.accentColor.opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 6) {
                    Text("Нагрузка и потребление").font(.headline)
                    if let p = service.rates.last {
                        HStack(spacing: 22) {
                            Stat(title: "Процессор", value: String(format: "%.0f %%", p.cpuPercent))
                            Stat(title: "Память", value: String(format: "%.0f %%", p.memUsedPercent))
                            Stat(title: "Соединений", value: "\(p.conns)")
                        }
                    } else {
                        Text("Собираю первые замеры…").foregroundStyle(.secondary)
                    }
                    Text("Графики процессора и памяти, трафик по дням и месяцам")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityIdentifier("overview.traffic")
    }
}

/// A small coloured label such as "активен".
private struct Tag: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }
}
#endif
