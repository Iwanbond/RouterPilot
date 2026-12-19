import SwiftUI

/// Routing policy (PathMode).
struct ModeView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    var openRules: () -> Void = {}
    @State private var confirmMode: PathMode?

    var body: some View {
        ScrollView {
            if let s = service.settings {
                ThemedGlassContainer(spacing: 16) {
                    VStack(alignment: .leading, spacing: 16) {
                        LegacyModeBanner()
                        CustomScriptsBanner()
                        DnsmasqDisabledBanner()
                        modeCard(s)
                    }
                    .padding(compact ? 16 : 20)
                }
            } else {
                PagePlaceholder(icon: "point.3.connected.trianglepath.dotted")
            }
        }
        .screenRefreshable()
        .loadWhenConnected {
            async let settings: Void = service.loadSettings()
            async let split: Void = service.domainsLoaded ? () : service.loadSplit()
            _ = await (settings, split)
        }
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
        let modes = PathMode.availableModes(vpns: service.status?.vpns ?? [], zapretInstalled: zapretInstalled, current: s.mode)
        let card = service.status?.vpnCardMode ?? .unknown
        let showNoVPNsFallback = card != .visible && (s.mode == .full || s.mode.isVPN || s.mode == .auto)

        return Card(title: L("Куда пускать трафик")) {
            if showNoVPNsFallback {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(card == .unknown ? L("Состояние VPN неизвестно") : L("VPN остановлены"))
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
                    Text(L("Путь закреплён вручную. Снимите закрепление («Автоматически» или «Всё через VPN»), если хотите вернуть обычный маршрут."))
                        .font(.callout)
                }
                .padding(.top, 4)
            }

            Text(L("Режим задаёт, куда идёт трафик: раздельно (прямой доступ через провайдера, остальное через VPN), всё через VPN или ручное закрепление пути."))
                .font(.callout).foregroundStyle(.secondary)
            if let vpnName = service.unconfiguredSplitRoutesVPNName {
                UnconfiguredSplitRoutesHint(vpnName: vpnName, openRules: openRules)
            }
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
        let card = service.status?.vpnCardMode ?? .unknown
        Text(m.title).fontWeight(selected ? .semibold : .regular)
        if card == .unknown && selected && (m == .full || m.isVPN || m == .auto) {
            Text(L("состояние VPN неизвестно"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if card == .hidden && selected && (m == .full || m.isVPN) {
            Text(L("не активен: VPN остановлены"))
                .font(.caption)
                .foregroundStyle(.orange)
        } else if card == .hidden && selected && m == .auto {
            Text(L("VPN остановлены"))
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
        if let hint = m.vpnHint(service.status) {
            Text(hint).font(.caption).foregroundStyle(m.isVPNHintDead(service.status) ? .red : .secondary)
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
            let label = migratedFrom == "awg0" ? L("основной VPN") : L("запасной VPN")
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.blue)
                    Text(L("Режим «Только \(label)» устарел. Маршрутизация переведена в режим «Автоматически» (разделение через VPN). Все ваши VPN сохранены в разделе «VPN»."))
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

/// Warns the user when one or more managed routing scripts on the router
/// were edited manually or foreign and therefore left untouched during updates.
struct CustomScriptsBanner: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        let scripts = service.visibleCustomRoutingScripts
        if !scripts.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Пользовательский скрипт маршрутизации сохранён без изменений"))
                            .font(.callout.weight(.medium))
                        Text(L("Файлы \(scripts.joined(separator: ", ")) отличаются от стандартных и не были перезаписаны при обновлении."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            bannerActions
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            bannerActions
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .cardPadding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
            .accessibilityIdentifier("banner.customScripts")
        }
    }

    @ViewBuilder
    private var bannerActions: some View {
        Button(L("Обновить")) {
            service.requestUpgradeCustomScripts()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(service.connection != .connected || service.isBusy)
        .accessibilityIdentifier("banner.customScripts.upgrade")

        Button(L("Оставить мои")) {
            service.dismissCustomRoutingScriptsBanner()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("banner.customScripts.keep")
    }
}

/// Warns when `dnsmasq-full` was removed or rolled back and domain lists were temporarily moved aside.
struct DnsmasqDisabledBanner: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        if service.status?.domainRulesDisabled == true {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("dnsmasq-full удалён. Списки по доменам отключены, списки по IP продолжают работать"))
                        .font(.callout.weight(.medium))
                    Button {
                        service.requestDnsmasqFullInstall()
                    } label: {
                        Label(L("Установить dnsmasq-full"), systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(service.connection != .connected || service.isBusy)
                }
                Spacer(minLength: 0)
            }
            .cardPadding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
            .accessibilityIdentifier("banner.dnsmasqDisabled")
        }
    }
}

extension PathMode {
    private func pinnedVPN(_ status: RouterStatus?) -> VPNStatus? {
        guard let st = status, isVPN else { return nil }
        let targetID: String = {
            if self == .awg0 { return st.vpns.first?.id ?? rawValue }
            if self == .awg1 { return st.vpns.count > 1 ? st.vpns[1].id : rawValue }
            return rawValue
        }()
        return st.vpns.first(where: { $0.id == targetID })
    }

    func isVPNHintDead(_ status: RouterStatus?) -> Bool {
        guard let t = pinnedVPN(status) else { return false }
        return !t.alive
    }

    /// Live state of the vpn this mode pins, if it pins one.
    func vpnHint(_ status: RouterStatus?) -> String? {
        guard let t = pinnedVPN(status) else { return nil }
        return t.alive ? L("сейчас живой") : L("сейчас не отвечает")
    }

    /// What the confirmation before switching to this mode warns about.
    func switchWarning(_ status: RouterStatus?) -> String {
        let dead = isVPNHintDead(status)
        switch self {
        case .wan:
            return L("Все устройства пойдут напрямую через провайдера. Заблокированные сайты будет пробивать zapret, но не факт, что все. Это временный закреплённый путь — когда закончите, вернитесь к «Автоматически» (разделение через VPN) или другому обычному режиму.")
        case .direct:
            return L("VPN и zapret выключаются полностью. Заблокированные сайты и сервисы перестанут открываться на всех устройствах. Это закрепление пути — не забудьте вернуть «Автоматически» или другой обычный режим.")
        case .full:
            return L("Разделение через VPN выключится: весь трафик прямого доступа и сохранённый список «Через провайдера» пойдут через VPN. Список не удаляется — в «Автоматически» он снова работает. Почта и устройства с переключателем «Напрямую» не меняются. Уже открытые соединения доработают по прежнему пути.")
        default:
            if isVPN {
                let vpnName = (self == .awg0 ? L("Основной VPN") : L("VPN \(rawValue)"))
                if dead {
                    return L("\(vpnName) сейчас не отвечает. Трафик через VPN перестанет открываться, пока он не оживёт или вы не смените режим.")
                }
                return L("Путь будет закреплён вручную на VPN \(rawValue). Если этот VPN упадёт, связь через VPN пропадёт, пока вы не вернётесь к «Автоматически» / «Всё через VPN» или не смените путь.")
            }
            return ""
        }
    }
}

/// Native secondary-text hint shown when split mode is active with a live VPN and no route lists.
struct UnconfiguredSplitRoutesHint: View {
    let vpnName: String
    let openRules: () -> Void

    static func message(for vpnName: String) -> String {
        L("Списки маршрутов не настроены — весь трафик идёт через \(vpnName). Добавьте списки, чтобы часть сайтов шла напрямую через провайдера.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.message(for: vpnName))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("Настроить маршруты")) {
                openRules()
            }
            .buttonStyle(.link)
            .font(.footnote)
        }
        .padding(.top, 2)
    }
}
