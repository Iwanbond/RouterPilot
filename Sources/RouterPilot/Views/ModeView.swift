import SwiftUI

/// How traffic leaves the house: path mode, the watchdog that picks the path
/// in automatic mode, and how touchy that watchdog is.
struct ModeView: View {
    @Environment(RouterService.self) private var service
    @State private var confirmMode: PathMode?

    var body: some View {
        ScrollView {
            if let s = service.settings {
                VStack(alignment: .leading, spacing: 16) {
                    modeCard(s)
                    HStack(alignment: .top, spacing: 16) {
                        guardCard(s)
                        WatchdogTuningCard(settings: s)
                    }
                }
                .padding(20)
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
            Text(modeWarning)
        }
    }

    // MARK: Mode

    private func modeCard(_ s: RouterSettings) -> some View {
        Card(title: "Куда пускать трафик") {
            Text("Обычно это решает сторож. Ручной режим нужен, когда надо принудительно проверить туннель, отключить VPN совсем или оставить только zapret.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(PathMode.allCases) { m in
                    modeRow(m, selected: s.mode == m)
                }
            }
            if s.mode != .auto {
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
                    HStack(spacing: 8) {
                        Text(m.title).fontWeight(selected ? .semibold : .regular)
                        if let hint = tunnelHint(for: m) {
                            Text(hint).font(.caption).foregroundStyle(hint.contains("не отвечает") ? .red : .secondary)
                        }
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

    private func tunnelHint(for m: PathMode) -> String? {
        guard let st = service.status else { return nil }
        switch m {
        case .awg0, .awg1:
            guard let t = st.tunnels.first(where: { $0.id == m.rawValue }) else { return nil }
            return t.alive ? "сейчас живой" : "сейчас не отвечает"
        default:
            return nil
        }
    }

    private var modeWarning: String {
        guard let m = confirmMode else { return "" }
        switch m {
        case .wan:
            return "Все устройства пойдут напрямую через провайдера. Заблокированные сайты будет пробивать zapret, но не факт, что все. Это временный режим — не забудьте вернуть «Автоматически»."
        case .direct:
            return "VPN и zapret выключаются полностью. Заблокированные сайты и сервисы перестанут открываться на всех устройствах. Не забудьте вернуть «Автоматически»."
        case .awg1 where tunnelHint(for: .awg1)?.contains("не отвечает") == true:
            return "Запасной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        case .awg0 where tunnelHint(for: .awg0)?.contains("не отвечает") == true:
            return "Основной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        default:
            return "Сторож перестанет переключать туннели. Если этот туннель упадёт, интернет за рубеж пропадёт, пока вы не вернёте «Автоматически»."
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
            HStack(spacing: 8) {
                StatusDot(ok: s.zapretInstalled, neutral: true)
                Text("zapret установлен").font(.callout)
                Spacer()
                Text(s.zapretInstalled ? "да, включается только когда оба туннеля мертвы" : "нет")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
        Card(title: "Чувствительность сторожа") {
            Stepper(value: $interval, in: 10...60, step: 5) {
                stepRow("Проверять туннели", "раз в \(interval) с")
            }
            Stepper(value: $fails, in: 2...6) {
                stepRow("Переключать после", "\(fails) промахов подряд")
            }
            Stepper(value: $oks, in: 2...6) {
                stepRow("Возвращать основной после", "\(oks) удачных проверок")
            }
            Text("Упавший туннель заменится примерно через \(interval * fails) с, ожившим основной станет через \(interval * oks) с. Чем меньше значения, тем быстрее реакция, но выше риск лишних переключений из‑за одного потерянного пакета.")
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

    private var dirty: Bool {
        interval != settings.watchdogInterval || fails != settings.watchdogFails || oks != settings.watchdogOKs
    }

    private func seed() {
        interval = settings.watchdogInterval
        fails = settings.watchdogFails
        oks = settings.watchdogOKs
    }

    private func stepRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
            Spacer()
            Text(v).foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.callout)
    }
}
