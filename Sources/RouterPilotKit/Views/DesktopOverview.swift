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
                ThemedGlassContainer(spacing: 16) {
                    VStack(alignment: .leading, spacing: 16) {
                        RouterVPNHeroCard(status: s, openRouter: { page = .system }, openVPN: { page = .mode }, openRules: { page = .rules })
                        CustomScriptsBanner()
                        DnsmasqDisabledBanner()
                        OverviewSpeedCard(openTraffic: { page = .traffic })
                        LoadCard { page = .traffic }
                        AdaptiveStack {
                            if s.hasUpVPNs {
                                vpnsCard(s)
                            }
                            dnsCard(s)
                        }
                        if service.statusFromCache {
                            Text(L("из кэша, Wi‑Fi роутер ещё не подтвердил"))
                                .themedFont(.caption).foregroundStyle(.orange)
                        }
                        if let note = service.linkNote {
                            Text(note).themedFont(.caption).foregroundStyle(.orange)
                        }
                        if let d = service.lastRefresh {
                            Text(L("Обновлено в \(d.formatted(date: .omitted, time: .standard))"))
                                .themedFont(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(20)
                    .padding(.top, 8)
                }
            } else {
                ContentUnavailableView(
                    service.connection == .connecting ? L("Подключаюсь к Wi‑Fi роутеру…") : L("Нет данных"),
                    systemImage: "wifi.router",
                    description: Text(service.connection == .connected ? L("Обновите статус.") : PagePlaceholder.connectHint)
                )
                .padding(40)
            }
        }
        .loadWhenConnected {
            async let settings: Void = service.settings == nil ? service.loadSettings() : ()
            async let split: Void = service.domainsLoaded ? () : service.loadSplit()
            _ = await (settings, split)
        }
    }

    private func vpnsCard(_ s: RouterStatus) -> some View {
        Card(title: L("VPN")) {
            if s.vpns.isEmpty {
                Text(s.vpnsMissingTitle).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(s.vpns) { t in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusDot(ok: t.alive, neutral: !t.present || !t.probeAnswered)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(t.role) · \(t.id)")
                        Text(vpnDetail(t))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    if s.shownVPN?.id == t.id {
                        if t.alive {
                            Tag(text: L("активен"), tint: .green)
                        } else if t.probeAnswered && !t.probeOK {
                            Tag(text: L("не отвечает"), tint: .red)
                        } else {
                            Tag(text: L("выбран"), tint: .secondary)
                        }
                    }
                }
                .font(.callout)
            }
            Button(L("VPN и ключи…")) { page = .vpns }
                .buttonStyle(.link).font(.callout)
        }
    }

    private func dnsCard(_ s: RouterStatus) -> some View {
        Card(title: "DNS") {
            let ru = s.dnsServers.filter { $0.hasPrefix("/") }
            let global = s.dnsServers.filter { !$0.hasPrefix("/") }
            let globalText = global.isEmpty ? "—" : global.joined(separator: ", ")
            InfoRow(L("Прямой доступ"), ru.isEmpty ? "—" : L("через провайдера"))
            InfoRow(L("Остальное"), globalText, monospaced: true, sensitive: !global.isEmpty)
            Button(L("DNS и блокировка рекламы…")) { page = .dns }
                .buttonStyle(.link).font(.callout)
        }
    }

    private func vpnDetail(_ t: VPNStatus) -> String {
        guard t.present else { return L("интерфейс не поднят") }
        if service.status?.vpnProbePending(t.id) == true || !t.probeAnswered {
            return L("\(t.handshakeText), зонд ещё не обновлён")
        }
        let state = t.alive ? L("живой") : L("не отвечает")
        if let ping = t.pingText { return L("\(state), \(t.handshakeText), пинг \(ping)") }
        return L("\(state), \(t.handshakeText)")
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
    let openRules: () -> Void
    @State private var country: ExitCountry.Info?

    private var model: String { service.settings?.model ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button(action: openRouter) {
                HStack(spacing: 18) {
                    art.frame(width: 150, height: 86)
                    titles
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Система Wi‑Fi роутера"))
            .accessibilityIdentifier("overview.router")

            stats

            Divider().opacity(0.35)

            if status.vpnCardMode == .visible {
                HStack(alignment: .top, spacing: 14) {
                    Button(action: openVPN) {
                        Image(systemName: icon)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(tint)
                            .frame(width: 46, height: 46)
                            .background(tint.opacity(0.15), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Button(action: openVPN) {
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(headline).themedFont(.headline, weight: .semibold)
                                    Text(pathLine).themedFont(.body).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 4)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("Режим работы"))
                        .accessibilityIdentifier("overview.vpnStatus")

                        pingAndExitRow
                        if service.modeApply == .none {
                            Text(StatusView.pathDetail(status))
                                .themedFont(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let vpnName = service.unconfiguredSplitRoutesVPNName {
                    UnconfiguredSplitRoutesHint(vpnName: vpnName, openRules: openRules)
                }
            } else {
                Button(action: openVPN) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Режим работы")).font(.headline)
                            Text(status.vpnCardMode == .unknown ? L("Состояние VPN неизвестно") : L("Сейчас: через провайдера"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.tertiary)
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
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Интернет: \(status.internetState.title)"))
                            .font(.callout.weight(.medium))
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
                            .font(.caption)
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
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }
            }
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
            HStack(spacing: 8) {
                Text(model.isEmpty ? L("Wi‑Fi Роутер") : model)
                    .font(.title2.weight(.semibold))
                if service.isDemoMode {
                    DemoModeBadge()
                }
            }
            if !subtitle.isEmpty {
                Text(subtitle).foregroundStyle(.secondary)
            }
            Label(L("работает \(Format.age(status.uptimeSeconds))"), systemImage: "clock")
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
            Text(L("путь неизвестен")).font(.callout).foregroundStyle(.secondary)
        } else if status.isDirect {
            Text(L("Пинг: VPN отключён")).font(.callout).foregroundStyle(.secondary)
        } else if let id = status.shownVPN?.id, status.vpnProbePending(id) {
            Text(L("зонд ещё не обновлён")).font(.callout).foregroundStyle(.secondary)
        } else if let ms = activeVPN?.pingText {
            Text(L("Пинг \(ms)")).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        } else if activeVPN?.probeOK == true {
            Text(L("Пинг: нет данных")).font(.callout).foregroundStyle(.tertiary)
        } else {
            Text(L("Пинг: недоступен")).font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var exitLine: some View {
        ExternalAddressLineView(status: status, countryName: country?.name, flag: country?.flag)
            .font(.callout)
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

private struct Stat: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize()
        .animation(.easeInOut(duration: 0.25), value: value)
        .accessibilityElement(children: .combine)
    }
}

/// Processor and memory now; opens the charts and usage by day.
private struct LoadCard: View {
    @Environment(RouterService.self) private var service
    let action: () -> Void

    var body: some View {
        CardButton(help: L("Графики нагрузки и потребление"), action: action) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: Page.traffic.icon)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 46, height: 46)
                    .background(Color.accentColor.opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Нагрузка и потребление")).font(.headline)
                    if let p = service.rates.last {
                        HStack(spacing: 22) {
                            Stat(title: L("Процессор"), value: String(format: "%.0f %%", p.cpuPercent))
                            Stat(title: L("Память"), value: String(format: "%.0f %%", p.memUsedPercent))
                            Stat(title: L("Соединений"), value: "\(p.conns)")
                        }
                    } else {
                        Text(L("Собираю первые замеры…")).foregroundStyle(.secondary)
                    }
                    Text(L("Графики процессора и памяти, трафик по дням и месяцам"))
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
