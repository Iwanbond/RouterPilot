import SwiftUI

/// Routing policy («Автоматически» = split) plus optional Сторож controls.
/// Auto ≠ Сторож: Auto is PathMode; Сторож is WatchdogCapability (failover.sh).
struct ModeView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var confirmMode: PathMode?

    var body: some View {
        ScrollView {
            if let s = service.settings {
                VStack(alignment: .leading, spacing: 16) {
                    VPNSupportBanner(status: service.vpnSupportStatus)
                    modeCard(s)
                    AdaptiveStack {
                        WatchdogCapabilityCard(
                            watchdog: liveWatchdog(s),
                            onToggle: liveWatchdog(s).present
                                ? { on in Task { await service.setWatchdogEnabled(on) } } : nil,
                            onRestart: liveWatchdog(s).present
                                ? { Task { await service.restartWatchdog() } } : nil,
                            isBusy: service.isBusy
                        )
                        if liveWatchdog(s).present {
                            WatchdogTuningCard(settings: s)
                        }
                    }
                    zapretRow(s)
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
        Card(title: "Политика маршрутизации") {
            Text("Режим задаёт, куда идёт трафик — это не Сторож. «Автоматически» = раздельное туннелирование; «Всё через VPN» = полный туннель. Сторож — отдельная программа на роутере (карточка ниже): при Auto/Full может переключать живой туннель; в ручных режимах — нет.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(PathMode.allCases + (s.mode == .awg1 ? [.awg1] : [])) { m in
                    modeRow(m, selected: s.mode == m)
                }
            }
            if s.mode.isManual {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    Text("Ручной режим. Сторож (если есть) не переключает туннели, пока вы не вернёте «Автоматически» или «Всё через VPN».")
                        .font(.callout)
                }
                .padding(.top, 4)
            }
        }
    }

    /// Caps decide presence; settings/status overlay live enabled/running.
    private func liveWatchdog(_ s: RouterSettings) -> WatchdogCapability {
        var w = service.capabilities?.watchdog ?? .absent
        guard w.present else { return .absent }
        w.enabled = s.watchdogEnabled
        w.running = s.watchdogRunning
        w.interval = s.watchdogInterval
        w.failsNeeded = s.watchdogFails
        w.oksNeeded = s.watchdogOKs
        return w
    }

    private func zapretRow(_ s: RouterSettings) -> some View {
        Card(title: "zapret") {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    StatusDot(ok: s.zapretInstalled, neutral: true)
                    Text("zapret установлен").font(.callout)
                    Spacer()
                    Text(s.zapretInstalled ? "да, включается только когда оба туннеля мертвы" : "нет")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusDot(ok: s.zapretInstalled, neutral: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("zapret установлен").font(.callout)
                        Text(s.zapretInstalled ? "да, включается только когда оба туннеля мертвы" : "нет")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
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
            return "Российские сайты пойдут через зарубежный туннель. Банки, госуслуги и магазины могут не пустить с зарубежного адреса — такие сайты добавьте в «Напрямую» в разделе «Маршруты». Почта и устройства с переключателем «Напрямую» не меняются. Политика full ортогональна Сторожу. Уже открытые соединения доработают по прежнему пути."
        case .awg1 where dead:
            return "Запасной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        case .awg0 where dead:
            return "Основной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        default:
            return "Путь будет закреплён вручную. Если на роутере есть Сторож, он перестанет переключать туннели. Если этот туннель упадёт, интернет за рубеж пропадёт, пока вы не вернёте «Автоматически»."
        }
    }
}

/// Interval and thresholds of Сторож (variables in failover.sh). Hidden when absent.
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
    }
}
