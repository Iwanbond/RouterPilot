import SwiftUI

/// How traffic leaves the house: path mode, the watchdog that picks the path
/// in automatic mode, and how touchy that watchdog is.
struct ModeView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var confirmMode: PathMode?

    var body: some View {
        ScrollView {
            if let s = service.settings {
                VStack(alignment: .leading, spacing: 16) {
                    modeCard(s)
                    AdaptiveStack {
                        guardCard(s)
                        WatchdogTuningCard(settings: s)
                    }
                }
                .padding(compact ? 16 : 20)
            } else {
                PagePlaceholder(icon: "point.3.connected.trianglepath.dotted")
            }
        }
        .loadWhenConnected { await service.loadSettings() }
        .confirmationDialog(
            confirmMode.map { "Включить режим «\($0.title)»?" } ?? "",
            isPresented: Binding(get: { confirmMode != nil }, set: { if !$0 { confirmMode = nil } }),
            titleVisibility: .visible
        ) {
            Button("Включить") {
                if let m = confirmMode { Task { await service.setMode(m) } }
                confirmMode = nil
            }
            Button("Отмена", role: .cancel) { confirmMode = nil }
        } message: {
            Text(confirmMode?.switchWarning(service.status) ?? "")
        }
    }

    // MARK: Mode

    private func modeCard(_ s: RouterSettings) -> some View {
        Card(title: "Куда пускать трафик") {
            Text("Обычно туннель выбирает сторож: в «Автоматически» и «Всё через VPN» он сам переходит на запасной туннель и обратно. Ручной режим нужен, когда надо принудительно проверить основной туннель, отключить VPN совсем или оставить только zapret.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(PathMode.allCases + (s.mode == .awg1 ? [.awg1] : [])) { m in
                    modeRow(m, selected: s.mode == m)
                }
            }
            if s.mode.isManual {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    Text("Ручной режим. Сторож ничего не переключает, пока вы не вернёте «Автоматически».")
                        .font(.callout)
                }
                .padding(.top, 4)
            }
        }
    }

    private func modeRow(_ m: PathMode, selected: Bool) -> some View {
        Button {
            if m == .auto {
                Task { await service.setMode(.auto) }
            } else {
                confirmMode = m
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { modeTitle(m, selected: selected) }
                        VStack(alignment: .leading, spacing: 2) { modeTitle(m, selected: selected) }
                    }
                    Text(m.detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(8)
            .background(selected ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(service.isBusy || selected)
    }

    @ViewBuilder
    private func modeTitle(_ m: PathMode, selected: Bool) -> some View {
        Text(m.title).fontWeight(selected ? .semibold : .regular)
        if let hint = m.tunnelHint(service.status) {
            Text(hint).font(.caption).foregroundStyle(hint.contains("не отвечает") ? .red : .secondary)
        }
    }

    // MARK: Watchdog

    private func guardCard(_ s: RouterSettings) -> some View {
        Card(title: "Сторож туннелей") {
            Toggle(isOn: Binding(
                get: { s.watchdogEnabled },
                set: { on in Task { await service.setWatchdogEnabled(on) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Сторож включён")
                    Text("Следит за туннелями и переключает путь. Выключать не стоит: без него упавший туннель никто не заменит.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(service.isBusy)
            HStack(spacing: 8) {
                StatusDot(ok: s.watchdogRunning)
                Text(s.watchdogRunning ? "Сейчас работает" : "Сейчас не работает")
                Spacer()
                Button("Перезапустить") { Task { await service.restartWatchdog() } }
                    .disabled(service.isBusy || !s.watchdogEnabled)
            }
            .font(.callout)
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    StatusDot(ok: s.zapretInstalled, neutral: true)
                    Text("zapret установлен").font(.callout)
                    Spacer()
                    zapretNote(s)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusDot(ok: s.zapretInstalled, neutral: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("zapret установлен").font(.callout)
                        zapretNote(s)
                    }
                }
            }
        }
    }

    private func zapretNote(_ s: RouterSettings) -> some View {
        Text(s.zapretInstalled ? "да, включается только когда оба туннеля мертвы" : "нет")
            .font(.caption).foregroundStyle(.secondary)
    }
}

extension PathMode {
    /// Live state of the tunnel this mode pins, if it pins one.
    func tunnelHint(_ status: RouterStatus?) -> String? {
        guard let st = status else { return nil }
        switch self {
        case .awg0, .awg1:
            guard let t = st.tunnels.first(where: { $0.id == rawValue }) else { return nil }
            return t.alive ? "сейчас живой" : "сейчас не отвечает"
        default:
            return nil
        }
    }

    /// What the confirmation before switching to this mode warns about.
    func switchWarning(_ status: RouterStatus?) -> String {
        let dead = tunnelHint(status)?.contains("не отвечает") == true
        switch self {
        case .wan:
            return "Все устройства пойдут напрямую через провайдера. Заблокированные сайты будет пробивать zapret, но не факт, что все. Это временный режим — не забудьте вернуть «Автоматически»."
        case .direct:
            return "VPN и zapret выключаются полностью. Заблокированные сайты и сервисы перестанут открываться на всех устройствах. Не забудьте вернуть «Автоматически»."
        case .full:
            return "Российские сайты пойдут через зарубежный туннель. Банки, госуслуги и магазины могут не пустить с зарубежного адреса — такие сайты добавьте в «Напрямую» в разделе «Маршруты». Почта и устройства с переключателем «Напрямую» не меняются, сторож работает как обычно. Уже открытые соединения доработают по прежнему пути."
        case .awg1 where dead:
            return "Запасной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        case .awg0 where dead:
            return "Основной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        default:
            return "Сторож перестанет переключать туннели. Если этот туннель упадёт, интернет за рубеж пропадёт, пока вы не вернёте «Автоматически»."
        }
    }
}

/// Interval and thresholds of the watchdog loop (variables in failover.sh).
private struct WatchdogTuningCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings
    @State private var interval = 20
    @State private var fails = 3
    @State private var oks = 3

    var body: some View {
        Card(title: "Политики сторожа") {
            Text("Пороги переключения пути. Режимы PathMode (Автоматически / вручную / всё через VPN) не меняются — здесь только то, как быстро сторож реагирует в автоматических режимах.")
                .font(.caption).foregroundStyle(.secondary)

            appliedBlock

            Stepper(value: $interval, in: 10...60, step: 5) {
                stepRow("Интервал проверки", "раз в \(interval) с",
                        hint: "Как часто пинговать туннели. Меньше — быстрее реакция и больше ложных срабатываний.")
            }
            Stepper(value: $fails, in: 2...6) {
                stepRow("Промахов до смены", "\(fails)",
                        hint: "Сколько подряд неудачных проверок нужно, чтобы уйти на запасной путь.")
            }
            Stepper(value: $oks, in: 2...6) {
                stepRow("Удач до возврата", "\(oks)",
                        hint: "Сколько подряд удачных проверок основного, чтобы вернуться с запасного.")
            }
            Text("Упавший туннель заменится примерно через \(interval * fails) с, ожившим основной станет через \(interval * oks) с.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("По умолчанию") { interval = 20; fails = 3; oks = 3 }
                    .disabled(interval == 20 && fails == 3 && oks == 3)
                Spacer()
                Button("Применить") {
                    Task { await service.setWatchdogParams(interval: interval, fails: fails, oks: oks) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!dirty || service.isBusy)
            }
        }
        .onAppear(perform: seed)
        .onChange(of: settings.watchdogInterval) { _, _ in seed() }
        .onChange(of: settings.watchdogFails) { _, _ in seed() }
        .onChange(of: settings.watchdogOKs) { _, _ in seed() }
    }

    private var appliedBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Сейчас на роутере")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("интервал \(settings.watchdogInterval) с · промахов \(settings.watchdogFails) · удач \(settings.watchdogOKs)")
                .font(.callout.monospacedDigit())
            Text(settings.watchdogEnabled
                 ? (settings.watchdogRunning ? "Сторож включён и работает." : "Сторож включён, но сейчас не запущен.")
                 : "Сторож выключен — пороги не применяются, пока его не включат.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityIdentifier("mode.watchdog.applied")
    }

    private var dirty: Bool {
        interval != settings.watchdogInterval || fails != settings.watchdogFails || oks != settings.watchdogOKs
    }

    private func seed() {
        interval = settings.watchdogInterval
        fails = settings.watchdogFails
        oks = settings.watchdogOKs
    }

    private func stepRow(_ k: String, _ v: String, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(k)
                    Spacer()
                    Text(v).foregroundStyle(.secondary).monospacedDigit()
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(k)
                    Text(v).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .font(.callout)
            Text(hint).font(.caption2).foregroundStyle(.tertiary)
        }
    }
}
