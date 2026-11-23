import SwiftUI

#if os(iOS)
/// A phone reaches devices through the Network tab; this is its "all
/// devices" list with search. The Mac has `DesktopDevices`.
struct DevicesView: View {
    var body: some View {
        DeviceListScreen(group: .all)
    }
}
#endif

/// Per-site rules that apply to every device, and what goes direct on its own.
struct RulesView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var directDraft: [String] = []
    @State private var vpnDraft: [String] = []
    @State private var newDirect = ""
    @State private var newVPN = ""
    @State private var domainError: String? = nil
    @State private var showLists = false
    @State private var showImport = false
    @State private var importTarget: TargetList = .direct

    var body: some View {
        domains
            .loadWhenConnected { await reload() }
            .onChange(of: service.devicesRefreshedAt) { _, _ in
                if !dirty {
                    directDraft = service.domains
                    vpnDraft = service.vpnDomains
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showImport = true
                    } label: {
                        Label("Импорт правил…", systemImage: "arrow.down.doc")
                    }
                }
            }
            .sheet(isPresented: $showImport) {
                RulesImportSheet(
                    directCurrent: directDraft,
                    vpnCurrent: vpnDraft,
                    initialTarget: importTarget,
                    onApply: { updatedList, target in
                        showLists = true
                        switch target {
                        case .direct:
                            directDraft = updatedList
                        case .vpn:
                            vpnDraft = updatedList
                        }
                    }
                )
            }
    }

    private func reload() async {
        await service.loadSplit()
        directDraft = service.domains
        vpnDraft = service.vpnDomains
    }

    // MARK: Domains

    private var dirty: Bool { directDraft != service.domains || vpnDraft != service.vpnDomains }

    private var isRulesEmpty: Bool {
        directDraft.isEmpty && vpnDraft.isEmpty && service.domains.isEmpty && service.vpnDomains.isEmpty
    }

    private var domains: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Правило для сайта действует на все устройства сразу. Домен покрывает и все поддомены: «example.com» включает «www.example.com», «cdn.example.com» и т. д. Проверить, как сейчас открывается сайт, можно в разделе «\(diagnosticsPlace)».")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.trailing, compact ? 0 : 30)
                if isRulesEmpty && !showLists {
                    emptyStateCard
                } else {
                    HStack {
                        Spacer()
                        Button {
                            showImport = true
                        } label: {
                            Label("Импорт правил…", systemImage: "arrow.down.doc")
                        }
                        .buttonStyle(.bordered)
                    }
                    AdaptiveStack {
                        domainList(
                            title: "Список: Через провайдера",
                            icon: "arrow.up.right", tint: .orange,
                            hint: service.settings?.mode == .full
                                ? "Список сохранён, но в режиме «Всё через туннель» не действует: эти сайты идут через туннель. Верните «Автоматически» — раздельное туннелирование включится с этим же списком."
                                : "Для сервисов, которые не любят адрес туннеля: банки, маркетплейсы, стриминг с региональной подпиской. Действует в «Автоматически» и при закреплении туннеля.",
                            draft: $directDraft, field: $newDirect
                        )
                        domainList(
                            title: "Список: Через туннель",
                            icon: "lock.shield", tint: .green,
                            hint: "Для сайтов, которые по адресу попадают в список прямого доступа и идут напрямую через провайдера, хотя должны идти через туннель (например, если заблокированы провайдером).",
                            draft: $vpnDraft, field: $newVPN
                        )
                    }
                    ApplyBar(note: dirty ? "Есть несохранённые изменения" : nil) {
                        Button("Отменить") { directDraft = service.domains; vpnDraft = service.vpnDomains }
                            .disabled(!dirty)
                        Button("Сохранить на роутер") {
                            let d = directDraft, v = vpnDraft
                            service.requestApply(description: "Роутер сохранит списки доменов: напрямую \(d.count), через туннель \(v.count).") {
                                await service.saveDomainLists(direct: d, vpn: v)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!dirty || service.isBusy)
                    }
                    if isRulesEmpty {
                        Button("Свернуть списки") {
                            showLists = false
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                }
                if !service.builtinDomains.isEmpty {
                    Card(title: "Встроенные правила", trailing: "менять из приложения нельзя") {
                        Text(service.settings?.mode == .full
                             ? "Список на роутере остаётся (PlayStation Network). В режиме «Всё через туннель» эти имена тоже идут через туннель и снова работают напрямую в «Автоматически»."
                             : "Эти имена идут напрямую в раздельном туннелировании — они прописаны в роутере отдельно (PlayStation Network, чтобы загрузки игр не упирались в туннель). В режиме «Всё через туннель» они тоже идут через туннель.")
                            .font(.callout).foregroundStyle(.secondary)
                        Text(service.builtinDomains.joined(separator: "  ·  "))
                            .font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
                AdaptiveStack {
                    Card(title: "Что идёт напрямую само") {
                        Bullet("Сети прямого доступа — список адресов обновляется каждую ночь. В режиме «Всё через туннель» они идут через туннель.")
                        Bullet("Почта: IMAP, POP3, SMTP (порты 143, 993, 995, 465, 587) — туннель эти порты не пропускает.")
                        Bullet("Устройства с переключателем «Напрямую» \(devicesPlace).")
                        Bullet(service.settings?.mode == .full
                               ? "Список «Через провайдера» и встроенные правила сохранены, но в режиме «Всё через туннель» не действуют."
                               : "Сайты из списка «Через провайдера» выше и встроенные правила — пока включено раздельное туннелирование.")
                        Bullet("Всё остальное идёт в активный туннель.")
                    }
                    Card(title: "Как работает DNS") {
                        Bullet("Местные доменные зоны резолвятся через серверы провайдера напрямую.")
                        Bullet("Остальные имена — через туннель сразу у нескольких служб; один мёртвый резолвер ничего не ломает.")
                        Bullet("Если туннели упали, все имена временно идут через серверы провайдера.")
                        Bullet("Серверы меняются в разделе «DNS и реклама».")
                    }
                }
            }
            .padding(compact ? 16 : 20)
        }
        .screenRefreshable()
    }

    private var emptyStateCard: some View {
        Card(title: "Правила маршрутизации") {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    Text("Пользовательские правила для отдельных сайтов пока не добавлены")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Импорт правил…") {
                        showImport = true
                    }
                    .buttonStyle(.bordered)
                    Button("Добавить правило") {
                        showLists = true
                    }
                    .buttonStyle(.bordered)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Пользовательские правила для отдельных сайтов пока не добавлены")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Импорт правил…") {
                            showImport = true
                        }
                        .buttonStyle(.bordered)
                        Button("Добавить правило") {
                            showLists = true
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    #if os(iOS)
    private let diagnosticsPlace = "Роутер → Диагностика"
    private let devicesPlace = "на экране устройства (вкладка «Сеть»)"
    #else
    private let diagnosticsPlace = "Диагностика"
    private let devicesPlace = "в разделе «Устройства»"
    #endif

    private func domainList(title: String, icon: String, tint: Color, hint: String, draft: Binding<[String]>, field: Binding<String>) -> some View {
        Card(title: title, trailing: "\(draft.wrappedValue.count)") {
            Text(hint).font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("example.com", text: field)
                    .inputField(.domain)
                    .onSubmit { add(field, to: draft) }
                Button("Добавить") { add(field, to: draft) }
                    .disabled(field.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let domainError, !field.wrappedValue.isEmpty {
                Text(domainError).font(.caption).foregroundStyle(.red)
            }
            if draft.wrappedValue.isEmpty {
                Text("Список пуст.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            }
            ForEach(draft.wrappedValue, id: \.self) { d in
                HStack(spacing: 8) {
                    Image(systemName: icon).foregroundStyle(tint).frame(width: 16)
                    Text(d).monospaced()
                    Spacer()
                    Button {
                        draft.wrappedValue.removeAll { $0 == d }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .help("Убрать")
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func add(_ field: Binding<String>, to draft: Binding<[String]>) {
        var d = field.wrappedValue.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        d = d.split(separator: "/").first.map(String.init) ?? ""
        if d.hasPrefix("www.") { d = String(d.dropFirst(4)) }
        guard !d.isEmpty, d.range(of: "^[a-z0-9.-]+\\.[a-z0-9-]+$", options: .regularExpression) != nil else {
            domainError = "Введите домен вида example.com (латиница, без пути и протокола)."
            return
        }
        domainError = nil
        guard !draft.wrappedValue.contains(d) else { field.wrappedValue = ""; return }
        directDraft.removeAll { $0 == d }
        vpnDraft.removeAll { $0 == d }
        draft.wrappedValue.append(d)
        field.wrappedValue = ""
    }

}

/// Old blocks keyed by IP, and the button that moves them onto MACs.
struct BlockMigrationBanner: View {
    @Environment(RouterService.self) private var service
    @State private var confirm = false

    var body: some View {
        let list = service.devicesBlockedByIP
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text("Интернет выключен по IP-адресу: " + list.map { "\($0.displayName) (\($0.ip))" }.joined(separator: ", "))
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.callout)
            Text("Такая блокировка слетит, если роутер выдаст устройству другой адрес. Блокировка по MAC держится за само устройство; при переводе интернет у них не появится ни на миг.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Перевести на MAC…") { confirm = true }
                .disabled(service.isBusy || service.connection != .connected)
                .accessibilityIdentifier("devices.migrateBlocks")
        }
        .confirmationDialog(list.count == 1 ? "Перевести блокировку на MAC?" : "Перевести блокировки на MAC?",
                            isPresented: $confirm, titleVisibility: .visible) {
            Button("Перевести") { Task { await service.migrateBlocks() } }
                .accessibilityIdentifier("devices.migrateBlocks.confirm")
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(Self.summary(list))
        }
    }

    static func summary(_ list: [LANDevice]) -> String {
        let lines = list.map { d in
            d.mac.isEmpty
                ? "• \(d.displayName) (\(d.ip)): MAC неизвестен, останется по IP"
                : "• \(d.displayName): \(d.ip) → \(d.mac)"
        }
        return "Интернет останется выключенным, но роутер будет узнавать устройство по MAC-адресу, а не по IP:\n\n"
            + lines.joined(separator: "\n")
            + "\n\nВключить интернет потом можно как обычно — переключателем «Интернет» у устройства."
    }
}

extension LANDevice {
    /// What else goes away with the device, so nothing surprises later.
    var forgetWarning: String {
        var s = ["Устройство пропадёт из списка. Если оно снова подключится, то появится как новое."]
        if !alias.isEmpty { s.append("Ваше имя «\(alias)» будет удалено.") }
        if !staticName.isEmpty {
            s.append("Закрепление адреса \(ip) («\(staticName)») будет удалено. Это изменение DHCP: его нужно будет подтвердить, иначе через \(RouterService.confirmSeconds) с роутер вернёт закрепление.")
        }
        if bypass {
            s.append("Адрес \(ip) уберётся из «напрямую»: устройство, которое потом получит этот адрес, пойдёт через туннель.")
        }
        if !mac.isEmpty {
            s.append("Если у устройства ещё осталась аренда адреса, роутер перезапустит DHCP и DNS — сеть потеряет DNS примерно на секунду.")
        }
        return s.joined(separator: "\n\n")
    }

    /// When the router tells the session length: "2 ч 5 мин, с 22:10".
    var sessionText: String? {
        guard online, let s = connectedSeconds, let since = connectedSince else { return nil }
        let day = Calendar.current.isDateInToday(since)
            ? since.formatted(date: .omitted, time: .shortened)
            : since.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        return "\(Format.age(s)), с \(day)"
    }
}

extension RouterService {
    /// Checks a typed device name and saves it; an unchanged draft is a no-op.
    func rename(_ device: LANDevice, draft: String) {
        let n = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard n != device.alias, !(device.alias.isEmpty && n == device.name) else { return }
        guard n.count <= 32, !n.contains("|") else {
            lastError = "Имя устройства: до 32 символов, без «|»."
            return
        }
        Task { await renameDevice(device, to: n) }
    }
}
