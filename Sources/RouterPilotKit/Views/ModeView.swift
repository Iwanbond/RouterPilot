import SwiftUI

/// Routing policy (PathMode).
struct ModeView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var confirmMode: PathMode?

    var body: some View {
        ScrollView {
            if let s = service.settings {
                VStack(alignment: .leading, spacing: 16) {
                    LegacyModeBanner()
                    modeCard(s)
                }
                .padding(compact ? 16 : 20)
            } else {
                PagePlaceholder(icon: "point.3.connected.trianglepath.dotted")
            }
        }
        .screenRefreshable()
        .loadWhenConnected { await service.loadSettings() }
        .confirmationDialog(
            confirmMode.map { L("Включить режим «\($0.title)»?") } ?? "",
            item: $confirmMode,
            titleVisibility: .visible
        ) { mode in
            Button(L("Включить")) {
                Task { await service.setMode(mode) }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: { mode in
            Text(mode.switchWarning(service.status))
        }
    }

    // MARK: Routing (PathMode)

    private func modeCard(_ s: RouterSettings) -> some View {
        let zapretInstalled = service.settings?.zapretInstalled ?? service.status?.zapretInstalled
        let modes = PathMode.availableModes(tunnels: service.status?.tunnels ?? [], zapretInstalled: zapretInstalled, current: s.mode)
        let card = service.status?.tunnelCardMode ?? .unknown
        let showNoTunnelsFallback = card != .visible && (s.mode == .full || s.mode.isTunnel || s.mode == .auto)

        return Card(title: L("Куда пускать трафик")) {
            if showNoTunnelsFallback {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(card == .unknown ? L("Состояние туннеля неизвестно") : L("Туннели остановлены"))
                            .font(.subheadline.weight(.semibold))
                    }
                    Text(L("Настроенный режим: \(s.mode.title)"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(L("Фактический путь: \(service.status?.actualPathSummary ?? L("Путь сейчас неизвестен"))"))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            } else if s.mode.isManual {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    Text(L("Путь закреплён вручную. Снимите закрепление («Автоматически» или «Всё через туннель»), если хотите вернуть обычный маршрут."))
                        .font(.callout)
                }
                .padding(.top, 4)
            }

            Text(L("Режим задаёт, куда идёт трафик: раздельно (прямой доступ через провайдера, остальное через туннель), всё через туннель или ручное закрепление пути."))
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(modes) { m in
                    modeRow(m, selected: s.mode == m)
                }
            }
        }
    }

    private func modeRow(_ m: PathMode, selected: Bool) -> some View {
        let zapretChecking = (m == .wan && (service.settings?.zapretInstalled ?? service.status?.zapretInstalled) == nil)
        return Button {
            if m == .auto {
                service.requestApply(description: L("Режим: \(PathMode.auto.title).")) { await service.setMode(.auto) }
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
        .disabled(service.isBusy || selected || zapretChecking)
    }

    @ViewBuilder
    private func modeTitle(_ m: PathMode, selected: Bool) -> some View {
        let card = service.status?.tunnelCardMode ?? .unknown
        Text(m.title).fontWeight(selected ? .semibold : .regular)
        if card == .unknown && selected && (m == .full || m.isTunnel || m == .auto) {
            Text(L("состояние туннеля неизвестно"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if card == .hidden && selected && (m == .full || m.isTunnel) {
            Text(L("не активен: туннели остановлены"))
                .font(.caption)
                .foregroundStyle(.orange)
        } else if card == .hidden && selected && m == .auto {
            Text(L("туннели остановлены"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if m == .wan && (service.settings?.zapretInstalled ?? service.status?.zapretInstalled) == nil {
            Text(L("проверяется…"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if m == .auto && card == .visible {
            Text(L("раздельно"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        if let hint = m.tunnelHint(service.status) {
            Text(hint).font(.caption).foregroundStyle(m.isTunnelHintDead(service.status) ? .red : .secondary)
        }
    }
}

/// Informs user when legacy force mode (awg0 / awg1) was migrated to auto mode.
struct LegacyModeBanner: View {
    @Environment(RouterService.self) private var service
    @AppStorage("dismissed_migration_awg0") private var dismissedAwg0 = false
    @AppStorage("dismissed_migration_awg1") private var dismissedAwg1 = false
    @State private var dismissedDynamic = false

    private func isDismissed(for key: String) -> Bool {
        if key == "awg0" { return dismissedAwg0 }
        if key == "awg1" { return dismissedAwg1 }
        return dismissedDynamic
    }

    private func dismissMigration(for key: String) {
        if key == "awg0" {
            dismissedAwg0 = true
        } else if key == "awg1" {
            dismissedAwg1 = true
        } else {
            UserDefaults.standard.set(true, forKey: "dismissed_migration_\(key)")
            dismissedDynamic = true
        }
    }

    private var activeMigratedFrom: String? {
        if let mf = service.status?.migratedFrom, !mf.isEmpty { return mf }
        if let mf = service.settings?.migratedFrom, !mf.isEmpty { return mf }
        return nil
    }

    var body: some View {
        if let migratedFrom = activeMigratedFrom,
           !isDismissed(for: migratedFrom) {
            let label = migratedFrom == "awg0" ? L("основной туннель") : L("запасной туннель")
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.blue)
                    Text(L("Режим «Только \(label)» устарел. Маршрутизация переведена в режим «Автоматически» (раздельное туннелирование). Все ваши туннели сохранены в разделе «Туннели»."))
                        .font(.callout)
                    Spacer()
                }
                HStack {
                    Spacer()
                    Button(L("Понятно")) {
                        dismissMigration(for: migratedFrom)
                        service.status?.migratedFrom = nil
                        service.settings?.migratedFrom = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .cardPadding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        }
    }
}

extension PathMode {
    private func pinnedTunnel(_ status: RouterStatus?) -> TunnelStatus? {
        guard let st = status, isTunnel else { return nil }
        let targetID: String = {
            if self == .awg0 { return st.tunnels.first?.id ?? rawValue }
            if self == .awg1 { return st.tunnels.count > 1 ? st.tunnels[1].id : rawValue }
            return rawValue
        }()
        return st.tunnels.first(where: { $0.id == targetID })
    }

    func isTunnelHintDead(_ status: RouterStatus?) -> Bool {
        guard let t = pinnedTunnel(status) else { return false }
        return !t.alive
    }

    /// Live state of the tunnel this mode pins, if it pins one.
    func tunnelHint(_ status: RouterStatus?) -> String? {
        guard let t = pinnedTunnel(status) else { return nil }
        return t.alive ? L("сейчас живой") : L("сейчас не отвечает")
    }

    /// What the confirmation before switching to this mode warns about.
    func switchWarning(_ status: RouterStatus?) -> String {
        let dead = isTunnelHintDead(status)
        switch self {
        case .wan:
            return L("Все устройства пойдут напрямую через провайдера. Заблокированные сайты будет пробивать zapret, но не факт, что все. Это временный закреплённый путь — когда закончите, вернитесь к «Автоматически» (раздельное туннелирование) или другому обычному режиму.")
        case .direct:
            return L("Туннель и zapret выключаются полностью. Заблокированные сайты и сервисы перестанут открываться на всех устройствах. Это закрепление пути — не забудьте вернуть «Автоматически» или другой обычный режим.")
        case .full:
            return L("Раздельное туннелирование выключится: весь трафик прямого доступа и сохранённый список «Через провайдера» пойдут через туннель. Список не удаляется — в «Автоматически» он снова работает. Почта и устройства с переключателем «Напрямую» не меняются. Уже открытые соединения доработают по прежнему пути.")
        default:
            if isTunnel {
                let tunnelName = (self == .awg0 ? L("Основной туннель") : L("Туннель \(rawValue)"))
                if dead {
                    return L("\(tunnelName) сейчас не отвечает. Трафик через туннель перестанет открываться, пока он не оживёт или вы не смените режим.")
                }
                return L("Путь будет закреплён вручную на туннель \(rawValue). Если этот туннель упадёт, связь через туннель пропадёт, пока вы не вернётесь к «Автоматически» / «Всё через туннель» или не смените путь.")
            }
            return ""
        }
    }
}
