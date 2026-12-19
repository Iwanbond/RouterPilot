import SwiftUI

struct StatusView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @Binding var page: Page

    var body: some View {
        ScrollView {
            if let s = service.status {
                ThemedGlassContainer(spacing: 16) {
                    VStack(alignment: .leading, spacing: 16) {
                        pathCard(s)
                        if s.hasUpVPNs {
                            AdaptiveStack {
                                ForEach(s.vpns.filter { $0.present }) { t in
                                    vpnCard(t, active: s.shownVPN?.id == t.id)
                                }
                            }
                        }
                        routerCard(s)
                        AdaptiveStack {
                            NowCard(page: $page)
                            dnsCard(s)
                        }
                    }
                    .padding(compact ? 16 : 20)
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
        .screenRefreshable()
    }

    private func pathCard(_ s: RouterStatus) -> some View {
        Card(title: L("Куда идёт трафик"), trailing: refreshedText) {
            HStack(spacing: 14) {
                Image(systemName: s.isDirect ? "exclamationmark.shield" : "lock.shield")
                    .font(.system(size: compact ? 28 : 34))
                    .foregroundStyle(s.isDirect ? .orange : .green)
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.cardHeadline(modeApply: service.modeApply))
                        .font(compact ? .title3.weight(.semibold) : .title2.weight(.semibold))
                    Text(s.cardPathLine(modeApply: service.modeApply)).foregroundStyle(.secondary)
                        .font(compact ? .callout : .body)
                    if service.modeApply == .none {
                        Text(Self.pathDetail(s)).foregroundStyle(.secondary)
                            .font(compact ? .callout : .body)
                    }
                    if let vpnName = service.unconfiguredSplitRoutesVPNName {
                        UnconfiguredSplitRoutesHint(vpnName: vpnName, openRules: { page = .rules })
                    }
                    if service.statusFromCache {
                        Text(L("из кэша, Wi‑Fi роутер ещё не подтвердил")).font(.caption).foregroundStyle(.orange)
                    }
                    if let note = service.linkNote {
                        Text(note).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                if !compact {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(L("Внешний")).font(.caption).foregroundStyle(.secondary)
                        Text(s.exitIP.isEmpty ? "—" : s.exitIP)
                            .font(.title3.monospaced())
                            .sensitiveAddress(s.exitIP)
                    }
                }
            }
            if compact {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("Внешний")).foregroundStyle(.secondary)
                    Spacer()
                    Text(s.exitIP.isEmpty ? "—" : s.exitIP)
                        .monospaced()
                        .sensitiveAddress(s.exitIP)
                }
                .font(.callout)
            }
            if !s.forcedMode.isEmpty {
                AdaptiveStack(spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                        Text(L("Путь закреплён вручную, пока закрепление не снимете."))
                            .font(.callout)
                    }
                    Button(L("Режим работы…")) { page = .mode }
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
        }
    }

    static func pathDetail(_ s: RouterStatus) -> String {
        if case .unknown = s.reading.shown {
            return L("Активный VPN не определён и маршрут по умолчанию не называет путь.")
        }
        let shown = s.reading.shown.name
        if !s.forcedMode.isEmpty {
            switch shown {
            case "wan":
                return s.zapretRunning
                    ? L("Режим «Только zapret»: всё идёт напрямую через провайдера, заблокированные сайты пробивает zapret.")
                    : L("Режим «Только zapret»: всё идёт напрямую через провайдера, заблокированные сайты пробивает zapret (zapret ещё запускается).")
            case "direct": return L("Режим «Без VPN»: всё идёт напрямую через провайдера, zapret выключен. Заблокированные сайты не откроются.")
            case "awg1": return L("Запасной VPN закреплён вручную.")
            default: return L("Основной VPN закреплён вручную.")
            }
        }
        switch shown {
        case "direct":
            return L("Всё идёт напрямую через провайдера, без VPN и без zapret.")
        case "wan":
            return s.zapretRunning
                ? L("Оба VPN молчат. Включён zapret, заблокированные сайты пробиваются напрямую.")
                : L("Оба VPN молчат, zapret не запущен.")
        case "awg1":
            return L("Основной VPN недоступен, активен запасной VPN.")
        default:
            return s.fullVPN
                ? L("Всё через VPN, в том числе прямой доступ и список «Напрямую». Список сохранён и снова включится в «Автоматически». Напрямую только почта и исключения устройств.")
                : L("Разделение через VPN: прямой доступ через провайдера, остальное через VPN. Почта напрямую.")
        }
    }

    private func vpnCard(_ t: VPNStatus, active: Bool) -> some View {
        let alive = service.status?.vpnAlive(t.id) ?? t.alive
        let pending = service.status?.vpnProbePending(t.id) == true
        let trailing: String? = {
            guard active else { return nil }
            if alive { return L("активен") }
            if t.probeAnswered && !t.probeOK { return L("не отвечает") }
            return L("выбран")
        }()
        return Card(title: "\(t.role) · \(t.id)", trailing: trailing) {
            if !t.present {
                Text(L("Интерфейс не поднят")).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    StatusDot(ok: alive, neutral: pending || !t.probeAnswered)
                    Text(alive ? L("Живой") : (pending ? L("Проверяется") : (t.probeAnswered && !t.probeOK ? L("Не отвечает") : L("Неизвестно")))).fontWeight(.medium)
                    Spacer()
                }
                row(L("Сервер"), t.endpoint, sensitive: true)
                row(L("Адрес в VPN"), t.address, sensitive: true)
                if t.type.isAWGOrWireGuard {
                    row(L("Рукопожатие"), t.handshakeAge.map { L("\(Format.age($0)) назад") } ?? L("не было"))
                } else if t.type == .xray {
                    row(L("Сервис"), t.handshakeText)
                }
                row(L("Зонд"), probeText(t))
                row(L("Трафик"), "↓ \(Int(t.rx).map(Format.bytes) ?? t.rx)  ↑ \(Int(t.tx).map(Format.bytes) ?? t.tx)")
            }
        }
    }

    private func routerCard(_ s: RouterStatus) -> some View {
        Card(title: L("Wi‑Fi Роутер")) {
            row(L("Имя"), s.hostname)
            row(L("Работает"), Format.age(s.uptimeSeconds))
            row(L("Свободно памяти"), Format.megabytes(s.memAvailKB))
            if let t = s.tempC { row(L("Температура"), "\(t) °C") }
            row(L("Маршрут по умолчанию"), s.defaultDevice)
            row(L("Интернет"), s.internetState.title)
        }
    }

    private func dnsCard(_ s: RouterStatus) -> some View {
        Card(title: "DNS") {
            let ru = s.dnsServers.filter { $0.hasPrefix("/") }
            let global = s.dnsServers.filter { !$0.hasPrefix("/") }
            row(L("Прямой доступ"), ru.isEmpty ? "—" : L("через провайдера"))
            row(L("Остальное"), global.isEmpty ? "—" : global.joined(separator: ", "), sensitive: !global.isEmpty)
            Button(L("Настроить DNS и блокировку рекламы…")) { page = .dns }
                .buttonStyle(.link).font(.callout)
        }
    }

    private func probeText(_ t: VPNStatus) -> String {
        if service.status?.vpnProbePending(t.id) == true || !t.probeAnswered { return L("зонд ещё не обновлён") }
        return t.probeOK ? L("отвечает") : L("молчит")
    }

    private func row(_ k: String, _ v: String, sensitive: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            if sensitive {
                Text(v).multilineTextAlignment(.trailing).sensitiveAddress(v)
            } else {
                Text(v).textSelection(.enabled).multilineTextAlignment(.trailing)
            }
        }
        .font(.callout)
    }

    private var refreshedText: String? {
        var parts: [String] = []
        if service.statusFromCache { parts.append(L("из кэша, Wi‑Fi роутер ещё не подтвердил")) }
        if let d = service.lastRefresh {
            parts.append(L("обновлено \(d.formatted(date: .omitted, time: .standard))"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct NowCard: View {
    @Environment(RouterService.self) private var service
    @AppStorage(SpeedDisplayUnit.storageKey) private var speedUnitRaw = SpeedDisplayUnit.mbps.rawValue
    @Binding var page: Page

    private var speedUnit: SpeedDisplayUnit {
        SpeedDisplayUnit.resolve(rawValue: speedUnitRaw)
    }

    var body: some View {
        Card(title: L("Сейчас")) {
            let last = service.isStatsDelayed() ? nil : service.rates.last(where: \.speedKnown)
            row(L("Приём"), last.map { Format.speedFromMbit($0.wanDown, unit: speedUnit) } ?? "—")
            row(L("Отдача"), last.map { Format.speedFromMbit($0.wanUp, unit: speedUnit) } ?? "—")
            row(L("в сети"), service.onlineCountText)
            #if os(macOS)
            Button(L("Графики и потребление…")) { page = .traffic }
                .buttonStyle(.link).font(.callout)
            #endif
        }
    }

    private func row(_ k: String, _ v: String, sensitive: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            if sensitive {
                Text(v).multilineTextAlignment(.trailing).sensitiveAddress(v)
            } else {
                Text(v).textSelection(.enabled).multilineTextAlignment(.trailing)
            }
        }
        .font(.callout)
    }
}
