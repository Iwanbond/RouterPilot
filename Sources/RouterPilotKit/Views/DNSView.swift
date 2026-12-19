import SwiftUI

/// Name resolution for the house: which resolvers answer, and the DNS-level
/// ad blocker in front of them.
struct DNSView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact

    var body: some View {
        ScrollView {
            ThemedGlassContainer(spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    DNSCard()
                    AdblockCard()
                }
                .padding(compact ? 16 : 20)
            }
        }
        .screenRefreshable()
        .task(id: service.connection) {
            // Reload on every visit. A once-only load kept a list from earlier
            // in the same session and hid a server that was already on the router.
            guard service.connection == .connected else { return }
            async let d: Void = service.loadDNS()
            async let a: Void = service.loadAdblock()
            _ = await (d, a)
        }
    }
}

/// Upstream resolvers: direct zones go to the provider list through the ISP,
/// everything else to the global list through the vpn.
private struct DNSCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var ru: [String] = []
    @State private var global: [String] = []
    @State private var newRU = ""
    @State private var newGlobal = ""
    @State private var redirect53 = false
    @State private var localError: String? = nil
    /// Last lists taken from the router. Edits are unsaved only when the fields differ from this.
    @State private var adoptedRU: [String] = []
    @State private var adoptedGlobal: [String] = []
    @State private var adoptedRedirect = false
    @State private var hasAdopted = false

    var body: some View {
        Card(title: L("DNS-серверы"), trailing: service.dns?.currentPathBadge(vpnUp: vpnUp, routingPolicy: service.status?.routingPolicy)) {
            if service.dns == nil {
                HStack { ProgressView().controlSize(.small); Text(L("Загружаю…")).foregroundStyle(.secondary) }
            } else {
                AdaptiveStack(spacing: compact ? 16 : 24) {
                    list(title: L("Провайдерские / Локальные DNS"),
                         subtitle: L("Местные доменные зоны — прямые резолверы"),
                         items: $ru, field: $newRU, presets: DNSSettings.ruPresets)
                    Divider()
                    list(title: L("Резолверы через VPN"),
                         subtitle: L("Глобальные резолверы"),
                         items: $global, field: $newGlobal, presets: DNSSettings.globalPresets)
                }
                Text(L("Несколько адресов в каждом списке — страховка: если один резолвер не отвечает, остальные сработают. Когда VPN недоступны, все имена временно идут через серверы провайдера."))
                    .font(.caption).foregroundStyle(.secondary)

                Divider().padding(.vertical, 6)

                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $redirect53) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Перехват DNS-запросов (Port 53 redirect)"))
                            Text(L("Заворачивать сторонние DNS-запросы устройств локальной сети на локальный резолвер Wi‑Fi роутера, исключая утечки DNS мимо настроенных серверов."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                }
                .padding(12)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                ApplyBar(note: applyNote) {
                    Button(L("Отменить")) { seed() }
                        .cancelActionButtonStyle()
                        .disabled(!dirty)
                    Button(L("Применить")) {
                        let provider = ru
                        let vpn = global
                        let redirect = redirect53
                        Task {
                            guard await service.askToApply(description: L("Wi‑Fi Роутер применит новые DNS-серверы и перезапустит dnsmasq.")) else { return }
                            await service.saveDNS(ru: provider, global: vpn, redirect53: redirect)
                            if service.lastError == nil {
                                adopt(service.dns)
                            }
                        }
                    }
                    .primaryActionButtonStyle()
                    .disabled(!dirty || listsIncomplete || service.isBusy)
                }
            }
        }
        .onAppear { if !dirty { adopt(service.dns) } }
        .onChange(of: routerDNSToken) { _, _ in
            if !dirty { adopt(service.dns) }
        }
    }

    private var routerDNSToken: String {
        guard let d = service.dns else { return "" }
        return d.ru.joined(separator: " ") + "\n" + d.global.joined(separator: " ") + "\n" + (d.redirect53 ? "1" : "0") + "\n" + d.mode
    }

    /// Nil until a fresh status says whether a vpn is up. A cached status is not that.
    private var vpnUp: Bool? {
        guard let status = service.status, !service.statusFromCache else { return nil }
        return status.confirmedVPNUp
    }

    private var listsIncomplete: Bool {
        DNSSettings.applyUnavailableReason(provider: ru, vpn: global) != nil
    }

    private var applyNote: String? {
        if let reason = DNSSettings.applyUnavailableReason(provider: ru, vpn: global) {
            return reason
        }
        return dirty ? L("Есть несохранённые изменения") : nil
    }

    private var dirty: Bool {
        guard hasAdopted else { return false }
        return !DNSSettings.shouldReplaceEditor(
            localProvider: ru,
            localVPN: global,
            localRedirect: redirect53,
            adoptedProvider: adoptedRU,
            adoptedVPN: adoptedGlobal,
            adoptedRedirect: adoptedRedirect,
            hasAdopted: hasAdopted
        )
    }

    private func seed() {
        adopt(service.dns)
    }

    private func adopt(_ settings: DNSSettings?) {
        guard let settings else { return }
        ru = settings.ru
        global = settings.global
        redirect53 = settings.redirect53
        adoptedRU = settings.ru
        adoptedGlobal = settings.global
        adoptedRedirect = settings.redirect53
        hasAdopted = true
    }

    private func list(title: String, subtitle: String? = nil, items: Binding<[String]>, field: Binding<String>, presets: [DNSSettings.Preset]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).fontWeight(.medium)
            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            FlowRow(spacing: 6) {
                ForEach(items.wrappedValue, id: \.self) { ip in
                    HStack(spacing: 4) {
                        Text(ip).font(.callout.monospaced()).sensitiveAddress(ip)
                        Button {
                            items.wrappedValue.removeAll { $0 == ip }
                        } label: {
                            Image(systemName: "xmark.circle.fill").font(.caption)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                }
            }
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        addressField(field, items)
                        addButton(field, items)
                    }
                    presetsMenu(items, presets)
                    if let localError, !field.wrappedValue.isEmpty {
                        Text(localError).font(.caption).foregroundStyle(.red)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        addressField(field, items).frame(maxWidth: 180)
                        addButton(field, items)
                        presetsMenu(items, presets).frame(maxWidth: 110)
                    }
                    if let localError, !field.wrappedValue.isEmpty {
                        Text(localError).font(.caption).foregroundStyle(.red)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func addressField(_ field: Binding<String>, _ items: Binding<[String]>) -> some View {
        TextField("", text: field)
            .inputField(.address)
            .onSubmit { add(field, items) }
    }

    private func addButton(_ field: Binding<String>, _ items: Binding<[String]>) -> some View {
        Button(L("Добавить")) { add(field, items) }
            .disabled(field.wrappedValue.isEmpty)
    }

    private func presetsMenu(_ items: Binding<[String]>, _ presets: [DNSSettings.Preset]) -> some View {
        Menu(L("Готовые")) {
            ForEach(presets) { p in
                Button("\(p.name) — \(p.servers.joined(separator: ", "))") {
                    for s in p.servers where !items.wrappedValue.contains(s) { items.wrappedValue.append(s) }
                }
            }
        }
    }

    private func add(_ field: Binding<String>, _ items: Binding<[String]>) {
        let v = field.wrappedValue.trimmingCharacters(in: .whitespaces)
        let parts = v.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ Int($0).map { (0...255).contains($0) } ?? false }) else {
            localError = L("Нужен IPv4-адрес вида 1.1.1.1.")
            return
        }
        localError = nil
        if !items.wrappedValue.contains(v) { items.wrappedValue.append(v) }
        field.wrappedValue = ""
    }
}

/// adblock-fast: on/off and which block lists are used.
private struct AdblockCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var enabled = false
    @State private var picked: Set<Int> = []

    var body: some View {
        Card(title: L("Блокировка рекламы"), trailing: trailing) {
            if let a = service.adblock {
                if !a.installed {
                    Text(L("На Wi‑Fi роутере не установлен adblock-fast.")).foregroundStyle(.secondary)
                } else {
                    Toggle(isOn: $enabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Блокировать рекламу и трекеры для всей сети"))
                            Text(L("Wi‑Fi Роутер не отвечает на запросы к рекламным доменам, поэтому реклама пропадает на всех устройствах сразу, без программ на них. Ролики внутри YouTube так не убрать: они идут с тех же адресов, что и видео."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)

                    if enabled {
                        Text(L("Списки блокировки")).font(.callout.weight(.medium)).padding(.top, 4)
                        Text(L("Чем больше списков, тем больше блокируется, но тем выше шанс, что сломается нужный сайт. Для начала хватит одного‑двух."))
                            .font(.caption).foregroundStyle(.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: compact ? 1 : 2), spacing: compact ? 10 : 6) {
                            ForEach(a.lists) { l in
                                Toggle(l.name, isOn: Binding(
                                    get: { picked.contains(l.index) },
                                    set: { on in if on { picked.insert(l.index) } else { picked.remove(l.index) } }
                                ))
                                .toggleStyle(.checkbox)
                                .font(.callout)
                            }
                        }
                    }
                    ApplyBar(note: enabled && picked.isEmpty ? L("Выберите хотя бы один список.") : nil) {
                        Button(L("Отменить")) { seed() }
                            .cancelActionButtonStyle()
                            .disabled(!dirty)
                        Button(L("Применить")) {
                            let e = enabled, p = picked
                            service.requestApply(description: e ? L("Wi‑Fi Роутер скачает списки и перезапустит DNS.") : L("Блокировка рекламы будет выключена.")) {
                                await service.saveAdblock(enabled: e, lists: p)
                            }
                        }
                        .primaryActionButtonStyle()
                        .disabled(!dirty || (enabled && picked.isEmpty) || service.isBusy)
                    }
                    if dirty, enabled {
                        Text(L("Wi‑Fi Роутер скачает списки заново и перезапустит DNS: на несколько секунд сайты могут не открываться."))
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text(L("Загружаю…")).foregroundStyle(.secondary) }
            }
        }
        .onAppear(perform: seed)
        .onChange(of: service.adblock?.enabled) { _, _ in if !dirty { seed() } }
        .onChange(of: service.adblock?.lists) { _, _ in if !dirty { seed() } }
    }

    private var trailing: String? {
        guard let a = service.adblock, a.installed else { return nil }
        if !a.enabled { return L("выключена") }
        return a.entries.map { L("блокируется доменов: \($0.formatted())") } ?? L("включена")
    }

    private var dirty: Bool {
        guard let a = service.adblock else { return false }
        return enabled != a.enabled || picked != Set(a.lists.filter(\.enabled).map(\.index))
    }

    private func seed() {
        guard let a = service.adblock else { return }
        enabled = a.enabled
        picked = Set(a.lists.filter(\.enabled).map(\.index))
    }
}
