#if os(iOS)
import SwiftUI

struct InternetRootView: View {
    @Environment(RouterService.self) private var service
    let open: (Page) -> Void
    @State private var confirmMode: PathMode?
    @State private var country: ExitCountry.Info?

    init(open: @escaping (Page) -> Void = { _ in }) {
        self.open = open
    }

    var body: some View {
        List {
            LegacyModeBanner()
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

            Section("Сейчас") {
                currentPath
                if service.status?.tunnelCardMode == .visible {
                    modeMenu
                } else {
                    NavigationLink(value: MobileRoute.page(.mode)) {
                        HStack {
                            Text("Режим работы")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(service.status?.tunnelCardMode == .unknown ? "Путь неизвестен" : "Сейчас: через провайдера")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("internet.modeLink")
                }
            }

            Section("Настройки") {
                HomeLink(
                    route: .page(.interfaces),
                    id: "internet.interfaces",
                    title: "Интерфейсы",
                    icon: Page.interfaces.icon,
                    detail: "WAN, LAN, туннели и порты"
                )
                HomeLink(
                    route: .page(.mode),
                    id: "internet.mode",
                    title: "Режим работы",
                    icon: Page.mode.icon,
                    detail: "Режим пути и раздельное туннелирование"
                )
                HomeLink(
                    route: .page(.tunnels),
                    id: "internet.tunnels",
                    title: "Туннели",
                    icon: Page.tunnels.icon,
                    detail: tunnelsSummary
                )
                HomeLink(
                    route: .page(.rules),
                    id: "internet.rules",
                    title: "Маршруты",
                    icon: Page.rules.icon,
                    detail: "Какие сайты идут напрямую, а какие через туннель"
                )
                HomeLink(
                    route: .page(.dns),
                    id: "internet.dns",
                    title: "DNS и реклама",
                    icon: Page.dns.icon,
                    detail: "Серверы имён и блокировка рекламы"
                )
                HomeLink(
                    route: .page(.lan),
                    id: "internet.dhcp",
                    title: "DHCP",
                    icon: Page.lan.icon,
                    detail: "Сервер и статические привязки"
                )
            }
        }
        .listStyle(.insetGrouped)
        .screenRefreshable()
        .loadWhenConnected {
            await service.loadSettings()
            if service.status == nil { await service.refresh() }
        }
        .task(id: service.status?.exitIP) {
            guard let ip = service.status?.exitIP else { return }
            country = ExitCountry.cached(ip)
            if let found = await ExitCountry.lookup(ip) { country = found }
        }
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

    @ViewBuilder private var currentPath: some View {
        if let s = service.status {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: s.isDirect ? "exclamationmark.shield" : "lock.shield")
                    .font(.title2)
                    .foregroundStyle(s.isDirect ? .orange : .green)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    if s.tunnelCardMode == .visible {
                        Text(s.cardHeadline(modeApply: service.modeApply)).font(.headline)
                        Text(s.cardPathLine(modeApply: service.modeApply))
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(s.externalAddressLine(countryName: country?.name, flag: country?.flag))
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if s.tunnelCardMode == .unknown {
                        Text("Состояние туннеля неизвестно").font(.headline)
                        Text("Интернет: \(s.internetState.title)")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("Интернет: \(s.internetState.title)").font(.headline)
                        Text("Сейчас: через провайдера")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if service.statusFromCache {
                        Text("из кэша, роутер ещё не подтвердил")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    if let note = service.linkNote {
                        Text(note).font(.footnote).foregroundStyle(.orange)
                    }
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("internet.currentPath")
        } else {
            Text(service.connection == .connected ? "Загружаю…" : "Нет связи с роутером")
                .foregroundStyle(.secondary)
        }
    }

    private var modeMenu: some View {
        let current = service.settings?.mode
        let zapretInstalled = service.settings?.zapretInstalled ?? service.status?.zapretInstalled
        let modes = PathMode.availableModes(tunnels: service.status?.tunnels ?? [], zapretInstalled: zapretInstalled, current: current)
        return Menu {
            ForEach(modes) { m in
                let checking = (m == .wan && zapretInstalled == nil)
                Button {
                    if m == .auto {
                        service.requestApply(description: "Режим: \(PathMode.auto.title).") { await service.setMode(.auto) }
                    } else {
                        confirmMode = m
                    }
                } label: {
                    if m == current {
                        Label(m.title, systemImage: "checkmark")
                    } else if checking {
                        Text("\(m.title) (проверяется…)")
                    } else {
                        Text(m.title)
                    }
                }
                .disabled(m == current || checking)
            }
        } label: {
            HStack {
                Text("Режим")
                    .foregroundStyle(.primary)
                Spacer()
                Text(current?.title ?? "—")
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote).foregroundStyle(.tertiary)
            }
        }
        .disabled(current == nil || service.isBusy || service.connection != .connected)
        .accessibilityIdentifier("internet.modeMenu")
    }

    private var tunnelsSummary: String {
        guard let s = service.status, !s.tunnels.isEmpty else { return "Конфигурации туннелей" }
        return s.tunnels.map { t in
            let state: String
            if !t.present {
                state = "не поднят"
            } else if s.tunnelAlive(t.id) {
                state = "живой"
            } else if s.tunnelProbePending(t.id) {
                state = "проверяется"
            } else {
                state = "не отвечает"
            }
            return "\(t.id): \(state)"
        }.joined(separator: " · ")
    }
}
#endif
