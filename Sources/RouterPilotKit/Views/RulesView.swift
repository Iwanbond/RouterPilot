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

/// Per-site rules that apply to every device, grouped by WAN/tunnel paths on the router.
struct RulesView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var directDraft: [String] = []
    @State private var vpnDraft: [String] = []
    @State private var newDirect = ""
    @State private var newVPN = ""
    @State private var domainError: String? = nil
    @State private var domainErrorStorage: RulePath.Storage?
    @State private var showLists = false
    @State private var showImport = false
    @State private var importTarget: TargetList = .direct
    @State private var expandedPaths: Set<String> = ["provider"]
    @State private var editing: PathEdit?
    @State private var editText = ""

    private struct RulePath: Identifiable, Hashable {
        enum Storage: Hashable { case direct, vpn }
        let id: String
        let interfaceLabel: String
        let caption: String
        let hint: String
        let storage: Storage
        let icon: String
        let tint: Color
    }

    private struct PathEdit: Equatable {
        let storage: RulePath.Storage
        let original: String
    }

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
                        Label(L("Импорт правил…"), systemImage: "arrow.down.doc")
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
                Text(L("Правило действует на все устройства сразу. Домен покрывает поддомены; можно добавить и адрес IPv4 или подсеть (например, 192.0.2.0/24). На Wi‑Fi роутере списки хранятся как «напрямую» и «через туннель» — ниже они привязаны к интерфейсу WAN или туннеля. Проверить путь для сайта можно в разделе «\(diagnosticsPlace)»."))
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
                            Label(L("Импорт правил…"), systemImage: "arrow.down.doc")
                        }
                        .buttonStyle(.bordered)
                    }
                    Card(title: L("Пути и правила"), trailing: L("\(directDraft.count + vpnDraft.count)")) {
                        ForEach(rulePaths) { path in
                            interfaceSection(path)
                            if path.id != rulePaths.last?.id {
                                Divider().padding(.vertical, 4)
                            }
                        }
                    }
                    ApplyBar(note: dirty ? L("Есть несохранённые изменения") : nil) {
                        Button(L("Отменить")) { directDraft = service.domains; vpnDraft = service.vpnDomains }
                            .cancelActionButtonStyle()
                            .disabled(!dirty)
                        Button(L("Сохранить")) {
                            let d = directDraft, v = vpnDraft
                            service.requestApply(description: L("Wi‑Fi Роутер сохранит списки доменов: напрямую \(d.count), через туннель \(v.count).")) {
                                await service.saveDomainLists(direct: d, vpn: v)
                            }
                        }
                        .primaryActionButtonStyle()
                        .disabled(!dirty || service.isBusy)
                    }
                    if isRulesEmpty {
                        Button(L("Свернуть списки")) {
                            showLists = false
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                }
                if !service.builtinDomains.isEmpty {
                    Card(title: L("Встроенные правила"), trailing: L("менять из приложения нельзя")) {
                        Text(service.settings?.mode == .full
                             ? L("Список на Wi‑Fi роутере остаётся (PlayStation Network). В режиме «Всё через туннель» эти имена тоже идут через туннель и снова работают напрямую в «Автоматически».")
                             : L("Эти имена идут напрямую в раздельном туннелировании — они прописаны в Wi‑Fi роутере отдельно (PlayStation Network, чтобы загрузки игр не упирались в туннель). В режиме «Всё через туннель» они тоже идут через туннель."))
                            .font(.callout).foregroundStyle(.secondary)
                        Text(service.builtinDomains.joined(separator: "  ·  "))
                            .font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
                AdaptiveStack {
                    Card(title: L("Что идёт напрямую само")) {
                        Bullet(L("Сети прямого доступа — список адресов обновляется каждую ночь. В режиме «Всё через туннель» они идут через туннель."))
                        Bullet(L("Почта: IMAP, POP3, SMTP (порты 143, 993, 995, 465, 587) — туннель эти порты не пропускает."))
                        Bullet(L("Устройства с переключателем «Напрямую» \(devicesPlace)."))
                        Bullet(service.settings?.mode == .full
                               ? L("Список «Через провайдера» и встроенные правила сохранены, но в режиме «Всё через туннель» не действуют.")
                               : L("Сайты из списка «Через провайдера» выше и встроенные правила — пока включено раздельное туннелирование."))
                        Bullet(L("Всё остальное идёт в активный туннель."))
                    }
                    Card(title: L("Как работает DNS")) {
                        Bullet(L("Местные доменные зоны резолвятся через серверы провайдера напрямую."))
                        Bullet(L("Остальные имена — через туннель сразу у нескольких служб; один мёртвый резолвер ничего не ломает."))
                        Bullet(L("Если туннели упали, все имена временно идут через серверы провайдера."))
                        Bullet(L("Серверы меняются в разделе «DNS и реклама»."))
                    }
                }
            }
            .padding(compact ? 16 : 20)
        }
        .screenRefreshable()
    }

    private var emptyStateCard: some View {
        Card(title: L("Правила маршрутизации")) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    Text(L("Пользовательские правила для отдельных сайтов пока не добавлены"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Импорт правил…")) {
                        showImport = true
                    }
                    .buttonStyle(.bordered)
                    Button(L("Добавить правило")) {
                        revealEditor()
                    }
                    .buttonStyle(.bordered)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("Пользовательские правила для отдельных сайтов пока не добавлены"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button(L("Импорт правил…")) {
                            showImport = true
                        }
                        .buttonStyle(.bordered)
                        Button(L("Добавить правило")) {
                            revealEditor()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private func revealEditor() {
        showLists = true
        expandedPaths.insert("provider")
    }

    private var rulePaths: [RulePath] {
        let wan = service.providerInterface.isEmpty ? "wan" : service.providerInterface
        let directHint = service.settings?.mode == .full
            ? L("Список сохранён, но в режиме «Всё через туннель» не действует. Верните «Автоматически» — раздельное туннелирование включится с этим же списком.")
            : L("Сайты и адреса, которые идут через WAN, минуя туннель (банки, маркетплейсы, региональный стриминг).")
        let vpnHint = L("Имена и адреса, которые принудительно отправляются через туннель, даже если попали бы в прямой доступ.")
        var paths: [RulePath] = [
            RulePath(
                id: "provider",
                interfaceLabel: wan,
                caption: L("Через провайдера"),
                hint: directHint,
                storage: .direct,
                icon: "arrow.up.right",
                tint: .orange
            )
        ]
        let tunnels = service.status?.tunnels ?? []
        if tunnels.isEmpty {
            paths.append(RulePath(
                id: "tunnel:default",
                interfaceLabel: L("туннель"),
                caption: L("Через туннель"),
                hint: vpnHint,
                storage: .vpn,
                icon: "lock.shield",
                tint: .green
            ))
        } else {
            for t in tunnels {
                let up = t.present ? L("поднят") : L("не поднят")
                paths.append(RulePath(
                    id: "tunnel:\(t.id)",
                    interfaceLabel: t.id,
                    caption: L("Через туннель · \(up)"),
                    hint: vpnHint,
                    storage: .vpn,
                    icon: "lock.shield",
                    tint: .green
                ))
            }
        }
        return paths
    }

    private var primaryVpnPathID: String? {
        rulePaths.first { $0.storage == .vpn }?.id
    }

    private func interfaceSection(_ path: RulePath) -> some View {
        let draft = draftBinding(for: path.storage)
        let field = fieldBinding(for: path.storage)
        let count = draft.wrappedValue.count
        let isExpanded = expandedPaths.contains(path.id)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if isExpanded {
                    expandedPaths.remove(path.id)
                } else {
                    expandedPaths.insert(path.id)
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: path.icon).foregroundStyle(path.tint).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(path.caption).font(.headline).foregroundStyle(.primary)
                        Text(path.interfaceLabel).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(count)").font(.subheadline.monospaced()).foregroundStyle(.secondary)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isExpanded {
                if path.storage == .vpn,
                   let primary = primaryVpnPathID,
                   primary != path.id {
                    Text(L("Общий список «через туннель» — тот же, что у интерфейса выше. Wi‑Fi роутер хранит один файл для всех туннелей."))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(L("Редактировать список")) {
                        expandedPaths.insert(primary)
                        importTarget = .vpn
                    }
                    .font(.callout)
                } else {
                    Text(path.hint).font(.caption).foregroundStyle(.secondary)
                    if path.storage == .vpn, (service.status?.tunnels.count ?? 0) > 1 {
                        Text(L("Изменения в этом списке действуют для каждого туннеля в режиме «Автоматически»."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        TextField("example.com", text: field)
                            .inputField(.domain)
                            .onSubmit { add(from: field, to: draft, storage: path.storage) }
                        Button(L("Добавить")) { add(from: field, to: draft, storage: path.storage) }
                            .disabled(field.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let domainError, domainErrorStorage == path.storage, !field.wrappedValue.isEmpty {
                        Text(domainError).font(.caption).foregroundStyle(.red)
                    }
                    if draft.wrappedValue.isEmpty {
                        Text(L("Список пуст.")).font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
                    }
                    ForEach(draft.wrappedValue, id: \.self) { entry in
                        entryRow(entry, path: path, draft: draft)
                    }
                    HStack {
                        Spacer()
                        Button {
                            importTarget = path.storage == .direct ? .direct : .vpn
                            showImport = true
                        } label: {
                            Label(L("Импорт в этот путь…"), systemImage: "arrow.down.doc")
                        }
                        .font(.callout)
                    }
                }
            }
        }
    }

    private func draftBinding(for storage: RulePath.Storage) -> Binding<[String]> {
        switch storage {
        case .direct: return $directDraft
        case .vpn: return $vpnDraft
        }
    }

    private func fieldBinding(for storage: RulePath.Storage) -> Binding<String> {
        switch storage {
        case .direct: return $newDirect
        case .vpn: return $newVPN
        }
    }

    private func entryRow(_ entry: String, path: RulePath, draft: Binding<[String]>) -> some View {
        let isEditing = editing == PathEdit(storage: path.storage, original: entry)
        return HStack(spacing: 8) {
            Image(systemName: path.icon).foregroundStyle(path.tint).frame(width: 16)
            if isEditing {
                TextField(entry, text: $editText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitEdit(path: path, draft: draft) }
                Button(L("Готово")) { commitEdit(path: path, draft: draft) }
                    .font(.callout)
            } else {
                Text(entry).monospaced().textSelection(.enabled)
                Spacer()
                Button {
                    editing = PathEdit(storage: path.storage, original: entry)
                    editText = entry
                    domainError = nil
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain)
                .help(L("Изменить"))
                Button {
                    if editing?.original == entry { editing = nil }
                    draft.wrappedValue.removeAll { $0 == entry }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
                .help(L("Убрать"))
            }
        }
        .padding(.vertical, 2)
    }

    #if os(iOS)
    private var diagnosticsPlace: String { L("Wi‑Fi Роутер → Диагностика") }
    private var devicesPlace: String { L("на экране устройства (вкладка «Сеть»)") }
    #else
    private var diagnosticsPlace: String { L("Диагностика") }
    private var devicesPlace: String { L("в разделе «Устройства»") }
    #endif

    private func add(from field: Binding<String>, to draft: Binding<[String]>, storage: RulePath.Storage) {
        let raw = field.wrappedValue
        if let err = RoutingRuleEntry.validationError(for: raw) {
            domainError = err
            domainErrorStorage = storage
            return
        }
        guard let token = RoutingRuleEntry.normalize(raw) else {
            domainError = RoutingRuleEntry.validationError(for: raw)
            domainErrorStorage = storage
            return
        }
        domainError = nil
        domainErrorStorage = nil
        guard !draft.wrappedValue.contains(token) else { field.wrappedValue = ""; return }
        switch storage {
        case .direct:
            vpnDraft.removeAll { $0 == token }
        case .vpn:
            directDraft.removeAll { $0 == token }
        }
        draft.wrappedValue.append(token)
        field.wrappedValue = ""
        editing = nil
    }

    private func commitEdit(path: RulePath, draft: Binding<[String]>) {
        guard let editing, editing.storage == path.storage else { return }
        if let err = RoutingRuleEntry.validationError(for: editText) {
            domainError = err
            domainErrorStorage = path.storage
            return
        }
        guard let token = RoutingRuleEntry.normalize(editText) else {
            domainError = RoutingRuleEntry.validationError(for: editText)
            domainErrorStorage = path.storage
            return
        }
        domainError = nil
        domainErrorStorage = nil
        guard let idx = draft.wrappedValue.firstIndex(of: editing.original) else {
            self.editing = nil
            return
        }
        if token != editing.original {
            guard !draft.wrappedValue.contains(token) else {
                domainError = L("Такая запись уже есть в списке.")
                domainErrorStorage = path.storage
                return
            }
            switch path.storage {
            case .direct:
                vpnDraft.removeAll { $0 == token }
            case .vpn:
                directDraft.removeAll { $0 == token }
            }
        }
        draft.wrappedValue[idx] = token
        self.editing = nil
        editText = ""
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
                Text(L("Интернет выключен по IP-адресу: \(list.map { "\($0.displayName) (\($0.ip))" }.joined(separator: ", "))"))
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.callout)
            Text(L("Такая блокировка слетит, если Wi‑Fi роутер выдаст устройству другой адрес. Блокировка по MAC держится за само устройство; при переводе интернет у них не появится ни на миг."))
                .font(.caption).foregroundStyle(.secondary)
            Button(L("Перевести на MAC…")) { confirm = true }
                .disabled(service.isBusy || service.connection != .connected)
                .accessibilityIdentifier("devices.migrateBlocks")
        }
        .confirmationDialog(list.count == 1 ? L("Перевести блокировку на MAC?") : L("Перевести блокировки на MAC?"),
                            isPresented: $confirm, titleVisibility: .visible) {
            Button(L("Перевести")) { Task { await service.migrateBlocks() } }
                .accessibilityIdentifier("devices.migrateBlocks.confirm")
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(Self.summary(list))
        }
    }

    static func summary(_ list: [LANDevice]) -> String {
        let lines = list.map { d in
            d.mac.isEmpty
                ? "• " + L("\(d.displayName) (\(d.ip)): MAC неизвестен, останется по IP")
                : "• \(d.displayName): \(d.ip) → \(d.mac)"
        }
        return L("Интернет останется выключенным, но Wi‑Fi роутер будет узнавать устройство по MAC-адресу, а не по IP:")
            + "\n\n"
            + lines.joined(separator: "\n")
            + "\n\n"
            + L("Включить интернет потом можно как обычно — переключателем «Интернет» у устройства.")
    }
}

extension LANDevice {
    /// What else goes away with the device, so nothing surprises later.
    var forgetWarning: String {
        var s = [L("Устройство пропадёт из списка. Если оно снова подключится, то появится как новое.")]
        if !alias.isEmpty { s.append(L("Ваше имя «\(alias)» будет удалено.")) }
        if !staticName.isEmpty {
            s.append(L("Закрепление адреса \(ip) («\(staticName)») будет удалено. Это изменение DHCP: его нужно будет подтвердить, иначе через \(RouterService.confirmSeconds) с Wi‑Fi роутер вернёт закрепление."))
        }
        if bypass {
            s.append(L("Адрес \(ip) уберётся из «напрямую»: устройство, которое потом получит этот адрес, пойдёт через туннель."))
        }
        if !mac.isEmpty {
            s.append(L("Если у устройства ещё осталась аренда адреса, Wi‑Fi роутер перезапустит DHCP и DNS — сеть потеряет DNS примерно на секунду."))
        }
        return s.joined(separator: "\n\n")
    }

    /// When the router tells the session length: "2 ч 5 мин, с 22:10".
    var sessionText: String? {
        guard online, let s = connectedSeconds, let since = connectedSince else { return nil }
        let day = Calendar.current.isDateInToday(since)
            ? since.formatted(date: .omitted, time: .shortened)
            : since.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        return L("\(Format.age(s)), с \(day)")
    }
}

extension RouterService {
    /// Checks a typed device name and saves it; an unchanged draft is a no-op.
    func rename(_ device: LANDevice, draft: String) {
        let n = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard n != device.alias, !(device.alias.isEmpty && n == device.name) else { return }
        guard n.count <= 32, !n.contains("|") else {
            lastError = L("Имя устройства: до 32 символов, без «|».")
            return
        }
        Task { await renameDevice(device, to: n) }
    }
}
