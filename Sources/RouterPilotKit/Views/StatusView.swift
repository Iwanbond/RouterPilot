import SwiftUI

struct StatusView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @Binding var page: Page

    var body: some View {
        ScrollView {
            if let s = service.status {
                VStack(alignment: .leading, spacing: 16) {
                    pathCard(s)
                    if s.tunnels.isEmpty {
                        Text(s.tunnelsMissingTitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    AdaptiveStack {
                        ForEach(s.tunnels) { t in
                            tunnelCard(t, active: s.shownTunnel?.id == t.id)
                        }
                    }
                    AdaptiveStack {
                        routerCard(s)
                        guardsCard(s)
                    }
                    AdaptiveStack {
                        nowCard
                        dnsCard(s)
                    }
                }
                .padding(compact ? 16 : 20)
            } else {
                ContentUnavailableView(
                    service.connection == .connecting ? "Подключаюсь к роутеру…" : "Нет данных",
                    systemImage: "wifi.router",
                    description: Text(service.connection == .connected ? "Обновите статус." : PagePlaceholder.connectHint)
                )
                .padding(40)
            }
        }
    }

    private func pathCard(_ s: RouterStatus) -> some View {
        Card(title: "Куда идёт трафик", trailing: refreshedText) {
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
                    if service.statusFromCache {
                        Text("из кэша, роутер ещё не подтвердил").font(.caption).foregroundStyle(.orange)
                    }
                    if let note = service.linkNote {
                        Text(note).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                if !compact {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("Внешний адрес").font(.caption).foregroundStyle(.secondary)
                        Text(s.exitIP.isEmpty ? "—" : s.exitIP).font(.title3.monospaced())
                    }
                }
            }
            if compact {
                HStack(alignment: .firstTextBaseline) {
                    Text("Внешний адрес").foregroundStyle(.secondary)
                    Spacer()
                    Text(s.exitIP.isEmpty ? "—" : s.exitIP).monospaced().textSelection(.enabled)
                }
                .font(.callout)
            }
            if !s.forcedMode.isEmpty {
                AdaptiveStack(spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                        Text("Путь закреплён вручную — программа-сторож не сменит туннель, пока закрепление не снимете.")
                            .font(.callout)
                    }
                    Button("Режим работы…") { page = .mode }
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
        }
    }

    static func pathDetail(_ s: RouterStatus) -> String {
        if case .unknown = s.reading.shown {
            return "Файл сторожа пуст и маршрут по умолчанию не называет путь."
        }
        let shown = s.reading.shown.name
        if !s.forcedMode.isEmpty {
            switch shown {
            case "wan": return "Режим «Только zapret»: всё идёт напрямую через провайдера, заблокированные сайты пробивает zapret" + (s.zapretRunning ? "." : " (zapret ещё запускается).")
            case "direct": return "Режим «Без туннеля»: всё идёт напрямую через провайдера, zapret выключен. Заблокированные сайты не откроются."
            case "awg1": return "Запасной туннель закреплён вручную."
            default: return "Основной туннель закреплён вручную."
            }
        }
        switch shown {
        case "direct":
            return "Всё идёт напрямую через провайдера, без туннеля и без zapret."
        case "wan":
            return s.zapretRunning
                ? "Оба туннеля молчат. Включён zapret, заблокированные сайты пробиваются напрямую."
                : "Оба туннеля молчат, zapret не запущен."
        case "awg1":
            return "Основной туннель упал, работает запасной. Программа-сторож вернёт основной, когда тот оживёт (это не смена режима «Автоматически»)."
        default:
            return s.fullTunnel
                ? "Всё через туннель, в том числе прямой доступ и список «Напрямую». Список сохранён и снова включится в «Автоматически». Напрямую только почта и исключения устройств."
                : "Раздельное туннелирование: прямой доступ через провайдера, остальное через туннель. Почта напрямую."
        }
    }

    private func tunnelCard(_ t: TunnelStatus, active: Bool) -> some View {
        let alive = service.status?.tunnelAlive(t.id) ?? t.alive
        let pending = service.status?.tunnelProbePending(t.id) == true
        let trailing: String? = {
            guard active else { return nil }
            if alive { return "активен" }
            if t.probeAnswered && !t.probeOK { return "не отвечает" }
            return "выбран"
        }()
        return Card(title: "\(t.role) · \(t.id)", trailing: trailing) {
            if !t.present {
                Text("Интерфейс не поднят").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    StatusDot(ok: alive, neutral: pending || !t.probeAnswered)
                    Text(alive ? "Живой" : (pending ? "Проверяется" : (t.probeAnswered && !t.probeOK ? "Не отвечает" : "Неизвестно"))).fontWeight(.medium)
                    Spacer()
                }
                row("Сервер", t.endpoint)
                row("Адрес", t.address)
                row("Рукопожатие", t.handshakeAge.map { "\(Format.age($0)) назад" } ?? "не было")
                row("Зонд", probeText(t))
                row("Трафик", "↓ \(Int(t.rx).map(Format.bytes) ?? t.rx)  ↑ \(Int(t.tx).map(Format.bytes) ?? t.tx)")
            }
        }
    }

    private func routerCard(_ s: RouterStatus) -> some View {
        Card(title: "Роутер") {
            row("Имя", s.hostname)
            row("Работает", Format.age(s.uptimeSeconds))
            row("Свободно памяти", Format.megabytes(s.memAvailKB))
            if let t = s.tempC { row("Температура", "\(t) °C") }
            row("Маршрут по умолчанию", s.defaultDevice)
        }
    }

    private func guardsCard(_ s: RouterStatus) -> some View {
        Card(title: "Сторож и защита") {
            HStack(spacing: 8) {
                StatusDot(ok: s.watchdogRunning)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Сторож туннелей")
                    Text("отдельная программа на роутере").font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer()
                Text(s.watchdogRunning ? "работает" : "остановлен").foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                StatusDot(ok: !s.zapretRunning, neutral: !s.zapretRunning)
                Text("zapret")
                Spacer()
                Text(s.zapretRunning ? "включён" : "выключен").foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                StatusDot(ok: s.internetState == .ok, neutral: s.internetState == .unknown)
                Text("Интернет")
                Spacer()
                Text(s.internetState.title).foregroundStyle(.secondary)
            }
        }
    }

    private func dnsCard(_ s: RouterStatus) -> some View {
        Card(title: "DNS") {
            let ru = s.dnsServers.filter { $0.hasPrefix("/") }
            let global = s.dnsServers.filter { !$0.hasPrefix("/") }
            row("Прямой доступ", ru.isEmpty ? "—" : "через провайдера")
            row("Остальное", global.isEmpty ? "—" : global.joined(separator: ", "))
            Button("Настроить DNS и блокировку рекламы…") { page = .dns }
                .buttonStyle(.link).font(.callout)
        }
    }

    private var nowCard: some View {
        Card(title: "Сейчас") {
            let last = service.rates.last
            row("Приём", last.map { Format.mbit($0.vpnDown + $0.directDown) } ?? "—")
            row("Отдача", last.map { Format.mbit($0.vpnUp + $0.directUp) } ?? "—")
            row("в сети", service.onlineCountText)
            #if os(macOS)
            Button("Графики и потребление…") { page = .traffic }
                .buttonStyle(.link).font(.callout)
            #endif
        }
    }

    private func probeText(_ t: TunnelStatus) -> String {
        if service.status?.tunnelProbePending(t.id) == true || !t.probeAnswered { return "зонд ещё не обновлён" }
        return t.probeOK ? "отвечает" : "молчит"
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).textSelection(.enabled).multilineTextAlignment(.trailing)
        }
        .font(.callout)
    }

    private var refreshedText: String? {
        var parts: [String] = []
        if service.statusFromCache { parts.append("из кэша, роутер ещё не подтвердил") }
        if let d = service.lastRefresh {
            parts.append("обновлено " + d.formatted(date: .omitted, time: .standard))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
