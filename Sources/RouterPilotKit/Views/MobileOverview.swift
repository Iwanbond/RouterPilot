#if os(iOS)
import SwiftUI

/// The phone's first screen: the router itself, where traffic goes, load
/// and live speed, and the details below for whoever scrolls.
struct MobileOverview: View {
    @Environment(RouterService.self) private var service
    let open: (Page) -> Void
    let select: (MobileTab) -> Void

    var body: some View {
        ScrollView {
            if let s = service.status {
                VStack(alignment: .leading, spacing: 16) {
                    RouterVPNCard(status: s, openRouter: { select(.router) }, openVPN: { select(.internet) }, openMode: { open(.mode) })
                    OverviewSpeedCard(openTraffic: { open(.traffic) })
                    MobileLoadCard()
                    if s.hasUpTunnels {
                        tunnelsCard(s)
                    }
                    dnsCard(s)
                    freshness
                    if let d = service.lastRefresh {
                        Text(L("Обновлено в \(d.formatted(date: .omitted, time: .standard))"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(16)
            } else if service.connection == .connected || service.connection == .connecting {
                ContentUnavailableView {
                    Label(service.connection == .connecting ? L("Подключаюсь к Wi‑Fi роутеру…") : L("Загружаю состояние…"), systemImage: "wifi.router")
                } description: {
                    ProgressView()
                }
                .padding(.top, 60)
            } else {
                ContentUnavailableView(L("Нет данных"), systemImage: "wifi.router",
                                       description: Text(PagePlaceholder.connectHint))
                    .padding(.top, 60)
            }
        }
        .screenRefreshable()
        .loadWhenConnected {
            if service.settings == nil { await service.loadSettings() }
        }
    }

    @ViewBuilder private var freshness: some View {
        if service.statusFromCache {
            Text(L("из кэша, Wi‑Fi роутер ещё не подтвердил"))
                .font(.footnote)
                .foregroundStyle(.orange)
        }
        if let note = service.linkNote {
            Text(note).font(.footnote).foregroundStyle(.orange)
        }
    }

    private func tunnelsCard(_ s: RouterStatus) -> some View {
        Card(title: L("Туннели")) {
            if s.tunnels.isEmpty {
                Text(s.tunnelsMissingTitle).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(s.tunnels) { t in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StatusDot(ok: t.alive, neutral: !t.present || !t.probeAnswered)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(t.role) · \(t.id)")
                        Text(tunnelDetail(t)).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if s.shownTunnel?.id == t.id {
                        if t.alive {
                            Pill(text: L("активен"), tint: .green)
                        } else if t.probeAnswered && !t.probeOK {
                            Pill(text: L("не отвечает"), tint: .red)
                        } else {
                            Pill(text: L("выбран"), tint: .secondary)
                        }
                    }
                }
            }
            Button(L("Туннели и ключи…")) { open(.tunnels) }
                .buttonStyle(.link)
                .accessibilityIdentifier("overview.tunnels")
        }
    }

    private func tunnelDetail(_ t: TunnelStatus) -> String {
        guard t.present else { return L("интерфейс не поднят") }
        if service.status?.tunnelProbePending(t.id) == true || !t.probeAnswered {
            return L("\(t.handshakeText), зонд ещё не обновлён")
        }
        let state = t.alive ? L("живой") : L("не отвечает")
        if let ping = t.pingText {
            return L("\(state), \(t.handshakeText), пинг \(ping)")
        }
        return "\(state), \(t.handshakeText)"
    }

    private func dnsCard(_ s: RouterStatus) -> some View {
        Card(title: "DNS") {
            let ru = s.dnsServers.filter { $0.hasPrefix("/") }
            let global = s.dnsServers.filter { !$0.hasPrefix("/") }
            InfoRow(L("Прямой доступ"), ru.isEmpty ? "—" : L("через провайдера"))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Остальное")).foregroundStyle(.secondary)
                Text(global.isEmpty ? "—" : global.joined(separator: ", "))
                    .monospacedDigit()
                    .textSelection(.enabled)
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
            Button(L("DNS и блокировка рекламы…")) { open(.dns) }
                .buttonStyle(.link)
                .accessibilityIdentifier("overview.dns")
        }
    }
}

/// Router + VPN in one card: art, live stats, path, ping, exit IP.
private struct RouterVPNCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dynamicTypeSize) private var typeSize
    let status: RouterStatus
    let openRouter: () -> Void
    let openVPN: () -> Void
    let openMode: () -> Void
    @State private var country: ExitCountry.Info?
    @ScaledMetric(relativeTo: .title2) private var badge: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: openRouter) {
                Group {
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
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("overview.router")

            stats

            if status.tunnelCardMode == .visible {
                Button(action: openVPN) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: icon)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(tint)
                            .frame(width: badge, height: badge)
                            .background(tint.opacity(0.15), in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(headline).font(.subheadline.weight(.semibold))
                            Text(pathLine).font(.footnote).foregroundStyle(.secondary)
                            pingAndExitRow
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Chevron()
                            .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("overview.vpnStatus")
            } else {
                Button(action: openMode) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Режим работы")).font(.subheadline.weight(.semibold))
                            Text(status.tunnelCardMode == .unknown ? L("Состояние туннеля неизвестно") : L("Сейчас: через провайдера"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Chevron()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("overview.modeLink")
            }

            Divider().opacity(0.35)

            HStack(alignment: .center, spacing: 10) {
                StatusDot(ok: status.internetState == .ok, neutral: status.internetState == .unknown)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("Интернет: \(status.internetState.title)"))
                        .font(.subheadline)
                    let wan = status.wanDevice.isEmpty ? "WAN" : status.wanDevice
                    let gw = status.wanGateway.isEmpty ? "" : " · " + L("шлюз \(status.wanGateway)")
                    Text("\(wan)\(gw)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("overview.internetStatus")
        }
        .cardPadding()
        .glassCard()
        .task(id: status.exitIP) {
            country = ExitCountry.cached(status.exitIP)
            if let found = await ExitCountry.lookup(status.exitIP) { country = found }
        }
    }

    private var model: String { service.settings?.model ?? "" }

    @ViewBuilder private var art: some View {
        if let img = RouterArt.image(for: model) {
            img.resizable().scaledToFit().accessibilityHidden(true)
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
            Text(model.isEmpty ? L("Wi‑Fi Роутер") : model).font(.headline)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            Label(L("работает \(Format.age(status.uptimeSeconds))"), systemImage: "clock")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var subtitle: String {
        let fw = service.settings?.firmware.split(separator: " ").prefix(2).joined(separator: " ") ?? ""
        let name = fw.hasPrefix(status.hostname) ? "" : status.hostname
        return [name, fw].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var stats: some View {
        let temp = status.tempC.map { "\($0) °C" } ?? "—"
        let mem = status.memAvailKB > 0 ? Format.megabytes(status.memAvailKB) : "—"
        let online = service.onlineCountText
        return VStack(spacing: 6) {
            InfoRow(L("Температура"), temp, monospaced: true)
            InfoRow(L("Свободно памяти"), mem, monospaced: true)
            InfoRow(L("Устройств в сети"), online, monospaced: true)
        }
    }

    @ViewBuilder private var pingAndExitRow: some View {
        if service.modeApply != .none {
            exitLine
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    pingLine
                    Spacer(minLength: 8)
                    exitLine
                        .multilineTextAlignment(.trailing)
                }
                VStack(alignment: .leading, spacing: 2) {
                    pingLine
                    exitLine
                }
            }
        }
    }

    @ViewBuilder private var pingLine: some View {
        if service.modeApply != .none {
            EmptyView()
        } else if case .unknown = status.reading.shown {
            Text(L("путь неизвестен")).font(.footnote).foregroundStyle(.secondary)
        } else if status.isDirect {
            Text(L("Пинг: туннель отключён")).font(.footnote).foregroundStyle(.secondary)
        } else if let id = status.shownTunnel?.id, status.tunnelProbePending(id) {
            Text(L("зонд ещё не обновлён")).font(.footnote).foregroundStyle(.secondary)
        } else if let ms = activeTunnel?.pingText {
            Text(L("Пинг \(ms)")).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        } else if activeTunnel?.probeOK == true {
            Text(L("Пинг: нет данных")).font(.footnote).foregroundStyle(.tertiary)
        } else {
            Text(L("Пинг: недоступен")).font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var exitLine: some View {
        Text(status.externalAddressLine(countryName: country?.name, flag: country?.flag))
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private var activeTunnel: TunnelStatus? { status.shownTunnel }
    private var tunnelDown: Bool {
        service.modeApply == .none && (activeTunnel.map { $0.probeAnswered && !$0.probeOK && !status.tunnelAlive($0.id) } ?? false)
    }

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

/// A one-line card that leads to another screen.
struct LinkCard: View {
    let title: String
    let icon: String
    var detail: String?
    var animateDetail: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    if animateDetail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                            .animation(.easeInOut(duration: 0.25), value: detail)
                    } else {
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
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

private struct MobileLoadCard: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        NavigationLink(value: MobileRoute.page(.traffic)) {
            LinkCard(title: L("Нагрузка и потребление"), icon: Page.traffic.icon, detail: loadSummary, animateDetail: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("overview.traffic")
    }

    private var loadSummary: String {
        guard let p = service.rates.last else { return L("Процессор, память, трафик по дням") }
        return String(format: L("Процессор %.0f %% · память %.0f %%"), p.cpuPercent, p.memUsedPercent)
    }
}
#endif
