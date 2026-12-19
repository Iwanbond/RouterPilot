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
                ThemedGlassContainer(spacing: 16) {
                    VStack(alignment: .leading, spacing: 16) {
                        RouterVPNCard(status: s, openRouter: { select(.router) }, openVPN: { select(.internet) }, openMode: { open(.mode) }, openRules: { open(.rules) })
                        CustomScriptsBanner()
                        DnsmasqDisabledBanner()
                        OverviewSpeedCard(openTraffic: { open(.traffic) })
                        MobileLoadCard()
                        if s.hasUpVPNs {
                            vpnsCard(s)
                        }
                        dnsCard(s)
                        freshness
                        if let d = service.lastRefresh {
                            Text(L("Обновлено в \(d.formatted(date: .omitted, time: .standard))"))
                                .themedFont(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(16)
                }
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
            async let settings: Void = service.settings == nil ? service.loadSettings() : ()
            async let split: Void = service.domainsLoaded ? () : service.loadSplit()
            _ = await (settings, split)
        }
    }

    @ViewBuilder private var freshness: some View {
        if service.statusFromCache {
            Text(L("из кэша, Wi‑Fi роутер ещё не подтвердил"))
                .themedFont(.footnote)
                .foregroundStyle(.orange)
        }
        if let note = service.linkNote {
            Text(note).themedFont(.footnote).foregroundStyle(.orange)
        }
    }

    private func vpnsCard(_ s: RouterStatus) -> some View {
        Card(title: L("VPN")) {
            if s.vpns.isEmpty {
                Text(s.vpnsMissingTitle).themedFont(.callout).foregroundStyle(.secondary)
            }
            ForEach(s.vpns) { t in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StatusDot(ok: t.alive, neutral: !t.present || !t.probeAnswered)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(t.role) · \(t.id)")
                            .themedFont(.body)
                        Text(vpnDetail(t)).themedFont(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if s.shownVPN?.id == t.id {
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
            Button(L("VPN и ключи…")) { open(.vpns) }
                .buttonStyle(.link)
                .accessibilityIdentifier("overview.vpns")
        }
    }

    private func vpnDetail(_ t: VPNStatus) -> String {
        guard t.present else { return L("интерфейс не поднят") }
        if service.status?.vpnProbePending(t.id) == true || !t.probeAnswered {
            return L("\(t.handshakeText), зонд ещё не обновлён")
        }
        let state = t.alive ? L("живой") : L("не отвечает")
        if let ping = t.pingText {
            return L("\(state), \(t.handshakeText), пинг \(ping)")
        }
        return L("\(state), \(t.handshakeText)")
    }

    private func dnsCard(_ s: RouterStatus) -> some View {
        Card(title: "DNS") {
            let ru = s.dnsServers.filter { $0.hasPrefix("/") }
            let global = s.dnsServers.filter { !$0.hasPrefix("/") }
            InfoRow(L("Прямой доступ"), ru.isEmpty ? "—" : L("через провайдера"))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Остальное")).foregroundStyle(.secondary)
                if global.isEmpty {
                    Text("—").monospacedDigit()
                } else {
                    let globalText = global.joined(separator: ", ")
                    Text(globalText)
                        .monospacedDigit()
                        .sensitiveAddress(globalText)
                }
            }
            .themedFont(.callout)
            .accessibilityElement(children: .contain)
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
    @Environment(\.appDesignTheme) private var theme
    let status: RouterStatus
    let openRouter: () -> Void
    let openVPN: () -> Void
    let openMode: () -> Void
    let openRules: () -> Void
    @State private var country: ExitCountry.Info?
    @ScaledMetric(relativeTo: .title2) private var badge: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: openRouter) {
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack { titles; Spacer(minLength: 8); Chevron() }
                            art.frame(maxWidth: 200)
                        }
                    } else {
                        HStack(spacing: 14) {
                            titles
                            Spacer(minLength: 8)
                            art.frame(width: 112)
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

            if status.vpnCardMode == .visible {
                HStack(alignment: .top, spacing: 12) {
                    Button(action: openVPN) {
                        Image(systemName: icon)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(tint)
                            .frame(width: badge, height: badge)
                            .background(tint.opacity(0.15), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Button(action: openVPN) {
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(headline).font(theme.font(.subheadline, weight: .semibold))
                                    Text(pathLine).font(theme.font(.footnote)).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Chevron()
                                    .padding(.top, 2)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("overview.vpnStatus")

                        pingAndExitRow
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let vpnName = service.unconfiguredSplitRoutesVPNName {
                    UnconfiguredSplitRoutesHint(vpnName: vpnName, openRules: openRules)
                }
            } else {
                Button(action: openMode) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Режим работы")).font(theme.font(.subheadline, weight: .semibold))
                            Text(status.vpnCardMode == .unknown ? L("Состояние VPN неизвестно") : L("Сейчас: через провайдера"))
                                .font(theme.font(.footnote))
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

            let connections = InternetConnectionSummary.build(interfaces: status.interfaces, status: status)
            let primary = connections.first
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    StatusDot(ok: status.internetState == .ok, neutral: status.internetState == .unknown)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("Интернет: \(status.internetState.title)"))
                            .font(theme.font(.subheadline))
                        if let primary {
                            HStack(spacing: 4) {
                                Text(primary.title)
                                if let detail = primary.detailAddress, !detail.isEmpty {
                                    Text("·")
                                    Text(detail)
                                        .monospacedDigit()
                                        .sensitiveAddress(detail)
                                }
                            }
                            .font(theme.font(.footnote))
                            .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("overview.internetStatus")

                ForEach(connections.dropFirst()) { conn in
                    HStack(alignment: .center, spacing: 10) {
                        StatusDot(ok: conn.isUp, neutral: !conn.isUpKnown)
                        HStack(spacing: 4) {
                            Text("\(conn.title) · \(conn.statusText)")
                            if let detail = conn.detailAddress, !detail.isEmpty {
                                Text("·")
                                Text(detail)
                                    .monospacedDigit()
                                    .sensitiveAddress(detail)
                            }
                        }
                        .font(theme.font(.footnote))
                        .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }
            }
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
            HStack(spacing: 6) {
                Text(model.isEmpty ? L("Wi‑Fi Роутер") : model).font(theme.font(.headline, weight: .semibold))
                if service.isDemoMode {
                    DemoModeBadge()
                }
            }
            Text(subtitle).font(theme.font(.subheadline)).foregroundStyle(.secondary)
            Label(L("работает \(Format.age(status.uptimeSeconds))"), systemImage: "clock")
                .font(theme.font(.footnote))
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
            Text(L("путь неизвестен")).font(theme.font(.footnote)).foregroundStyle(.secondary)
        } else if status.isDirect {
            Text(L("Пинг: VPN отключён")).font(theme.font(.footnote)).foregroundStyle(.secondary)
        } else if let id = status.shownVPN?.id, status.vpnProbePending(id) {
            Text(L("зонд ещё не обновлён")).font(theme.font(.footnote)).foregroundStyle(.secondary)
        } else if let ms = activeVPN?.pingText {
            Text(L("Пинг \(ms)")).font(theme.font(.footnote)).monospacedDigit().foregroundStyle(.secondary)
        } else if activeVPN?.probeOK == true {
            Text(L("Пинг: нет данных")).font(theme.font(.footnote)).foregroundStyle(.tertiary)
        } else {
            Text(L("Пинг: недоступен")).font(theme.font(.footnote)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var exitLine: some View {
        ExternalAddressLineView(status: status, countryName: country?.name, flag: country?.flag)
            .font(theme.font(.footnote))
            .foregroundStyle(.secondary)
    }

    private var activeVPN: VPNStatus? { status.shownVPN }
    private var vpnDown: Bool {
        service.modeApply == .none && (activeVPN.map { $0.probeAnswered && !$0.probeOK && !status.vpnAlive($0.id) } ?? false)
    }

    private var headline: String { status.cardHeadline(modeApply: service.modeApply) }

    private var pathLine: String { status.cardPathLine(modeApply: service.modeApply) }

    private var icon: String {
        if status.isDirect || vpnDown { return "exclamationmark.shield.fill" }
        return "lock.shield.fill"
    }

    private var tint: Color {
        if status.activePath == "direct" { return .red }
        return status.isDirect || vpnDown ? .orange : .green
    }
}

/// A one-line card that leads to another screen.
struct LinkCard: View {
    @Environment(\.appDesignTheme) private var theme
    let title: String
    let icon: String
    var detail: String?
    var animateDetail: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(.tint)
                .frame(minWidth: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    if animateDetail {
                        Text(detail)
                            .font(theme.font(.footnote))
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                            .animation(.easeInOut(duration: 0.25), value: detail)
                    } else {
                        Text(detail).font(theme.font(.footnote)).foregroundStyle(.secondary)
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
    @Environment(\.appDesignTheme) private var theme
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(theme.font(.caption, weight: .semibold))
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
