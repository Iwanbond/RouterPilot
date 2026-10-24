import SwiftUI

/// Routing policy (PathMode) and, separately, the custom watchdog program
/// that can fail over tunnels when the path is not pinned.
struct ModeView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var confirmMode: PathMode?

    var body: some View {
        ScrollView {
            if service.capabilities?.routing == .available, let s = service.settings {
                VStack(alignment: .leading, spacing: 16) {
                    modeCard(s)
                    if service.capabilities?.watchdog == .available { watchdogBlock(s) }
                }
                .padding(compact ? 16 : 20)
            } else if service.capabilities?.routing == .unavailable {
                ContentUnavailableView("Режимы RouterPilot не установлены", systemImage: "point.3.connected.trianglepath.dotted")
            } else {
                PagePlaceholder(icon: "point.3.connected.trianglepath.dotted")
            }
        }
        .loadWhenConnected { if service.helperReady { await service.loadSettings() } }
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
            Text(confirmMode?.switchWarning(service.status, watchdogInstalled: service.capabilities?.watchdog == .available) ?? "")
        }
    }

    // MARK: Routing (PathMode) — not the watchdog

    private func modeCard(_ s: RouterSettings) -> some View {
        Card(title: "Куда пускать трафик") {
            Text(service.capabilities?.watchdog == .available
                 ? "Режим задаёт путь трафика. Сторож ниже — отдельная программа: она меняет туннель при сбое в режимах «Автоматически» и «Всё через VPN»."
                 : "Режим задаёт путь трафика: раздельно, всё через VPN или ручное закрепление.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(PathMode.allCases + (s.mode == .awg1 ? [.awg1] : [])) { m in
                    modeRow(m, selected: s.mode == m)
                }
            }
            if s.mode.isManual, service.capabilities?.watchdog == .available {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    Text("Путь закреплён вручную. Сторож при этом не переключает туннель — снимите закрепление («Автоматически» или «Всё через VPN»), если снова нужно его переключение.")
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
        if m == .auto {
            Text("раздельно")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        if let hint = m.tunnelHint(service.status) {
            Text(hint).font(.caption).foregroundStyle(hint.contains("не отвечает") ? .red : .secondary)
        }
    }

    // MARK: Watchdog — custom program, not PathMode «Авто»

    private func watchdogBlock(_ s: RouterSettings) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Сторож")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Это не режим «Автоматически». Отдельная программа на роутере (не часть OpenWrt), вкл/выкл независимо от режима пути. В «Автоматически» и «Всё через VPN» может сменить туннель (основной → запасной → напрямую с zapret); в ручном режиме путь не трогает.")
                .font(.callout).foregroundStyle(.secondary)
            AdaptiveStack {
                WatchdogStatusCard(settings: s)
                WatchdogTuningCard(settings: s)
            }
        }
    }
}

private struct WatchdogStatusCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings

    var body: some View {
        let s = settings
        Card(title: "Сторож туннелей") {
            Toggle(isOn: Binding(
                get: { s.watchdogEnabled },
                set: { on in Task { await service.setWatchdogEnabled(on) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Сторож включён")
                    Text("Работает отдельно от режима пути. Включение сторожа не делает режим «Автоматически» и не меняет split/full/ручной пин.")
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
            if let mode = service.settings?.mode, mode.isManual, s.watchdogEnabled {
                Text("Ручной режим: сторож может быть включён, но путь не переключает, пока есть закрепление.")
                    .font(.caption).foregroundStyle(.orange)
            }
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
        Text(s.zapretInstalled
             ? "да; сторож может включить его, когда оба туннеля мертвы"
             : "нет")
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
    func switchWarning(_ status: RouterStatus?, watchdogInstalled: Bool = false) -> String {
        let dead = tunnelHint(status)?.contains("не отвечает") == true
        switch self {
        case .wan:
            return "Все устройства пойдут напрямую через провайдера. Заблокированные сайты будет пробивать zapret, но не факт, что все. Это временный закреплённый путь — когда закончите, вернитесь к «Автоматически» (раздельное туннелирование) или другому обычному режиму."
        case .direct:
            return "VPN и zapret выключаются полностью. Заблокированные сайты и сервисы перестанут открываться на всех устройствах. Это закрепление пути — не забудьте вернуть «Автоматически» или другой обычный режим."
        case .full:
            return "Российские сайты пойдут через зарубежный туннель. Банки, госуслуги и магазины могут не пустить с зарубежного адреса — такие сайты добавьте в «Напрямую» в разделе «Маршруты». Почта и устройства с переключателем «Напрямую» не меняются. Уже открытые соединения доработают по прежнему пути." + (watchdogInstalled ? " Сторож может сменить живой туннель." : "")
        case .awg1 where dead:
            return "Запасной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        case .awg0 where dead:
            return "Основной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        case .awg0, .awg1:
            return "Путь будет закреплён вручную. Если этот туннель упадёт, зарубежный интернет пропадёт, пока вы не вернётесь к «Автоматически» / «Всё через VPN» или не смените путь." + (watchdogInstalled ? " Сторож может остаться включённым, но закреплённый путь не переключит." : "")
        default:
            return ""
        }
    }
}

/// Interval and thresholds of the custom watchdog (failover.sh), not PathMode.
private struct WatchdogTuningCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings
    @State private var interval = 20
    @State private var fails = 3
    @State private var oks = 3

    var body: some View {
        Card(title: "Чувствительность сторожа") {
            Text("Пороги программы-сторожа. Это не режим «Авто»: split / full / ручной пин здесь не меняются.")
                .font(.caption).foregroundStyle(.secondary)

            appliedBlock

            Stepper(value: $interval, in: 10...60, step: 5) {
                stepRow("Интервал проверки", "раз в \(interval) с",
                        hint: "Как часто сторож пингует туннели. Меньше — быстрее реакция и больше ложных срабатываний.")
            }
            Stepper(value: $fails, in: 2...6) {
                stepRow("Промахов до смены", "\(fails)",
                        hint: "Сколько подряд неудачных проверок нужно сторожу, чтобы уйти на запасной путь.")
            }
            Stepper(value: $oks, in: 2...6) {
                stepRow("Удач до возврата", "\(oks)",
                        hint: "Сколько подряд удачных проверок основного, чтобы сторож вернул основной туннель.")
            }
            Text("Упавший туннель сторож заменит примерно через \(interval * fails) с, ожившим основной станет через \(interval * oks) с.")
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
                 ? (settings.watchdogRunning ? "Программа-сторож включена и работает." : "Программа-сторож включена, но сейчас не запущена.")
                 : "Программа-сторож выключена — пороги не применяются, пока её не включат.")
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
