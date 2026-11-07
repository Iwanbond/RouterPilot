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
                    RouterVPNHeroCard(status: s, openRouter: { page = .system }, openVPN: { page = .mode })
                    LoadCard { page = .traffic }
                    AdaptiveStack {
                        tunnelsCard(s)
                        protectionCard(s)
                        dnsCard(s)
                    }
                    if service.statusFromCache {
                        Text("из кэша, роутер ещё не подтвердил")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let note = service.linkNote {
                        Text(note).font(.caption).foregroundStyle(.orange)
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
            if s.tunnels.isEmpty {
                Text(s.tunnelsMissingTitle).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(s.tunnels) { t in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusDot(ok: t.alive, neutral: !t.present || !t.probeAnswered)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(t.role) · \(t.id)")
                        Text(tunnelDetail(t))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    if s.shownTunnel?.id == t.id {
                        if t.alive {
                            Tag(text: "активен", tint: .green)
                        } else if t.probeAnswered && !t.probeOK {
                            Tag(text: "не отвечает", tint: .red)
                        } else {
                            Tag(text: "выбран", tint: .secondary)
                        }
                    }
                }
                .font(.callout)
            }
            Button("Туннели и ключи…") { page = .tunnels }
                .buttonStyle(.link).font(.callout)
        }
    }

    private func protectionCard(_ s: RouterStatus) -> some View {
        Card(title: "Сторож и защита") {
            flag("Сторож (программа)", s.watchdogRunning ? "работает" : "остановлен", ok: s.watchdogRunning)
            flag("zapret", s.zapretRunning ? "включён" : "выключен", ok: true, neutral: !s.zapretRunning)
            flag("Интернет", s.internetState.title, ok: s.internetState == .ok, neutral: s.internetState == .unknown)
            Button("Журнал сторожа…") { page = .journal }
                .buttonStyle(.link).font(.callout)
        }
    }

    private func dnsCard(_ s: RouterStatus) -> some View {
        Card(title: "DNS") {
            let ru = s.dnsServers.filter { $0.hasPrefix("/") }
            let global = s.dnsServers.filter { !$0.hasPrefix("/") }
            InfoRow("Прямой доступ", ru.isEmpty ? "—" : "через провайдера")
            InfoRow("Остальное", global.isEmpty ? "—" : global.joined(separator: ", "))
            Button("DNS и блокировка рекламы…") { page = .dns }
                .buttonStyle(.link).font(.callout)
        }
    }

    private func tunnelDetail(_ t: TunnelStatus) -> String {
        guard t.present else { return "интерфейс не поднят" }
        if service.status?.tunnelProbePending(t.id) == true || !t.probeAnswered {
            return "\(t.handshakeText), зонд ещё не обновлён"
        }
        let state = t.alive ? "живой" : "не отвечает"
        if let ping = t.pingText { return "\(state), \(t.handshakeText), пинг \(ping)" }
        return "\(state), \(t.handshakeText)"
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

/// Router art + VPN path/ping/exit in one card.
private struct RouterVPNHeroCard: View {
    @Environment(RouterService.self) private var service
    let status: RouterStatus
    let openRouter: () -> Void
    let openVPN: () -> Void
    @State private var country: ExitCountry.Info?

    private var model: String { service.settings?.model ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button(action: openRouter) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) {
                        art.frame(width: 170, height: 96)
                        titles
                        Spacer(minLength: 16)
                        stats
                        Image(systemName: "chevron.right")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 18) {
                        art.frame(width: 150, height: 86)
                        VStack(alignment: .leading, spacing: 12) {
                            titles
                            stats
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Система роутера")
            .accessibilityIdentifier("overview.router")

            OverviewSpeedMini()

            Divider().opacity(0.35)

            Button(action: openVPN) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: icon)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(tint)
                        .frame(width: 46, height: 46)
                        .background(tint.opacity(0.15), in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(headline).font(.headline)
                        Text(pathLine).foregroundStyle(.secondary)
                        pingLine
                        exitLine
                        if service.modeApply == .none {
                            Text(StatusView.pathDetail(status))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Режим работы")
            .accessibilityIdentifier("overview.vpnStatus")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .glassCard()
        .task(id: status.exitIP) {
            country = ExitCountry.cached(status.exitIP)
            if let found = await ExitCountry.lookup(status.exitIP) { country = found }
        }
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
            img.resizable().scaledToFit().accessibilityHidden(true)
        } else {
            Image(systemName: "wifi.router")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var subtitle: String {
        let fw = service.settings?.firmware.split(separator: " ").prefix(2).joined(separator: " ") ?? ""
        let name = fw.hasPrefix(status.hostname) ? "" : status.hostname
        return [name, fw].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var stats: some View {
        HStack(spacing: 22) {
            Stat(title: "Температура", value: status.tempC.map { "\($0) °C" } ?? "—")
            Stat(title: "Свободно памяти", value: status.memAvailKB > 0 ? Format.megabytes(status.memAvailKB) : "—")
            Stat(title: "в сети", value: service.onlineCountText)
        }
    }

    @ViewBuilder private var pingLine: some View {
        if service.modeApply != .none {
            EmptyView()
        } else if case .unknown = status.reading.shown {
            Text("путь неизвестен").font(.callout).foregroundStyle(.secondary)
        } else if status.isDirect {
            Text("Пинг: туннель отключён").font(.callout).foregroundStyle(.secondary)
        } else if let id = status.shownTunnel?.id, status.tunnelProbePending(id) {
            Text("зонд ещё не обновлён").font(.callout).foregroundStyle(.secondary)
        } else if let ms = activeTunnel?.pingText {
            Text("Пинг \(ms)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        } else if activeTunnel?.probeOK == true {
            Text("Пинг: нет данных").font(.callout).foregroundStyle(.tertiary)
        } else {
            Text("Пинг: недоступен").font(.callout).foregroundStyle(.secondary)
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
        }
    }

    private var activeTunnel: TunnelStatus? { status.shownTunnel }
    private var tunnelDown: Bool { service.modeApply == .none && status.glanceHeadline == "туннель не отвечает" }

    private var headline: String { status.cardHeadline(modeApply: service.modeApply) }

    private var pathLine: String { status.cardPathLine(modeApply: service.modeApply) }

    private var icon: String {
        if status.isDirect || tunnelDown { return "exclamationmark.shield.fill" }
        return "lock.shield.fill"
    }

    private var tint: Color {
        if status.activePath == "direct" { return .red }
        return status.isDirect || tunnelDown ? .orange : .green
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
