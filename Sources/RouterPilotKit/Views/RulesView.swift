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

/// Routing rules editor: direct/provider, vpn, and editable router-level exceptions (#56).
struct RulesView: View {
    @Environment(RouterService.self) private var service
    @State private var directDraft: [String] = []
    @State private var vpnDraft: [String] = []
    @State private var builtinDraft: [String] = []
    @State private var sourcesDraft: [ImportedRuleSource] = []
    @State private var expandedSources: Set<String> = []
    @State private var newDirect = ""
    @State private var newVPN = ""
    @State private var newBuiltin = ""
    @State private var filterText = ""
    @State private var expandedLists: Set<RuleListKind> = [.direct, .vpn]
    @State private var showHowItWorks = false
    @State private var catalogRequest: CatalogRequest?
    @State private var editing: EntryEdit?
    @State private var editText = ""
    @State private var domainError: String?
    @State private var domainErrorList: RuleListKind?
    @State private var pendingSourceDelete: PendingSourceDelete?
    @State private var pendingZoneDelete: RouteListFile?
    @State private var zoneEditor: ZoneFileEditor?
    @State private var zoneLines: [String] = []
    @State private var zoneQuery = ""
    @State private var zoneDraft = ""
    @State private var zoneEditText = ""
    @State private var zoneLineEdit: String?
    @State private var zoneOpenGroups: Set<String> = []
    @State private var zoneGroupShown: [String: Int] = [:]
    @State private var pendingSheetAction: (@MainActor () async -> Void)?

    private struct CatalogRequest: Identifiable {
        let kind: RuleListKind
        var id: String { kind.rawValue }
    }

    private struct ZoneFileEditor: Identifiable {
        let name: String
        let target: String
        var id: String { name }
    }

    private struct PendingSourceDelete: Identifiable {
        let id = UUID()
        let source: ImportedRuleSource
        let list: RuleListKind
        let removedCount: Int
    }

    enum RuleListKind: String, CaseIterable, Hashable {
        case direct
        case vpn
        case builtin

        var title: String {
            switch self {
            case .direct: return L("Напрямую")
            case .vpn: return L("Через VPN")
            case .builtin: return L("Исключения на роутере")
            }
        }

        var icon: String {
            switch self {
            case .direct: return "globe"
            case .vpn: return "lock.shield"
            case .builtin: return "checklist"
            }
        }

        var tint: Color {
            switch self {
            case .direct: return .orange
            case .vpn: return .green
            case .builtin: return .blue
            }
        }

        var subtitle: String {
            switch self {
            case .direct:
                return L("Файлы списков, которые идут напрямую, минуя VPN.")
            case .vpn:
                return L("Файлы списков, которые идут через VPN.")
            case .builtin:
                return L("Встроенный список обхода VPN на Wi‑Fi роутере (direct-psn). Можно добавлять и убирать записи.")
            }
        }
    }

    private struct EntryEdit: Equatable {
        let list: RuleListKind
        let original: String
    }

    private var hasChanges: Bool {
        directDraft != service.domains
            || vpnDraft != service.vpnDomains
            || builtinDraft != service.builtinDomains
            || sourcesDraft != service.ruleSources
    }

    private var totalRulesCount: Int {
        directDraft.count + vpnDraft.count + builtinDraft.count
    }

    private var bypassDevices: [LANDevice] {
        service.devices.filter(\.bypass)
    }

    private var filteredSearch: String {
        filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        ScrollView {
            ThemedGlassContainer(spacing: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    if service.connection != .connected,
                       service.domains.isEmpty,
                       service.vpnDomains.isEmpty,
                       service.builtinDomains.isEmpty,
                       service.routingZoneFiles.isEmpty {
                        PagePlaceholder(icon: "list.bullet.rectangle")
                    } else {
                        modeContextCard
                        if service.status?.domainRulesDisabled == true {
                            DnsmasqDisabledBanner()
                        } else if service.dnsmasqSupportsNftset == false {
                            dnsmasqFullHintCard
                        }
                        if totalRulesCount >= 6 || !filteredSearch.isEmpty {
                            searchFieldCard
                        }
                        let vpnState = RouterStatus.vpnPresenceState(for: service.status, fromCache: service.statusFromCache)
                        ruleListCard(.direct, draft: $directDraft, field: $newDirect)
                        if vpnState == .raised {
                            ruleListCard(.vpn, draft: $vpnDraft, field: $newVPN)
                        } else {
                            vpnUnavailableCard(for: vpnState)
                        }
                        ruleListCard(.builtin, draft: $builtinDraft, field: $newBuiltin)
                        if !bypassDevices.isEmpty {
                            bypassDevicesCard
                        }
                        if hasChanges {
                            unsavedChangesCard
                        }
                        howItWorksCard
                    }
                }
                .pagePadding()
            }
        }
        .screenRefreshable()
        .loadWhenConnected { await service.loadSplit() }
        .onAppear(perform: syncFromService)
        .onChange(of: service.domains) { _, _ in
            if !hasChanges { syncFromService() }
        }
        .onChange(of: service.vpnDomains) { _, _ in
            if !hasChanges { syncFromService() }
        }
        .onChange(of: service.builtinDomains) { _, _ in
            if !hasChanges { syncFromService() }
        }
        .onChange(of: service.ruleSources) { _, _ in
            if !hasChanges { syncFromService() }
        }
        .sheet(item: $catalogRequest, onDismiss: {
            runPendingSheetAction()
        }) { request in
            RouteCatalogSheet(target: request.kind == .vpn ? "vpn" : "direct") { action in
                pendingSheetAction = action
                catalogRequest = nil
            }
        }
        .confirmationDialog(
            pendingZoneDelete.map { L("Удалить файл списка «\($0.name)»?") } ?? "",
            item: $pendingZoneDelete,
            titleVisibility: .visible
        ) { file in
            Button(L("Удалить"), role: .destructive) {
                Task { _ = await service.deleteRouteList(name: file.name) }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: { _ in
            Text(L("Файл списка и его правила будут удалены с Wi‑Fi роутера."))
        }
        .sheet(item: $zoneEditor, onDismiss: {
            runPendingSheetAction()
        }) { editor in
            zoneEditSheet(editor)
        }
        .confirmationDialog(
            pendingSourceDelete.map { L("Удалить «\($0.source.name)»?") } ?? "",
            item: $pendingSourceDelete,
            titleVisibility: .visible
        ) { item in
            Button(L("Удалить"), role: .destructive) {
                Task { await deleteImportedSourceNow(item) }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: { item in
            if item.removedCount == item.source.entries.count {
                Text(L("Будет удалено правил: \(item.removedCount). Изменения сразу отправятся на Wi‑Fi роутер."))
            } else {
                Text(L("Будет удалено правил: \(item.removedCount) из \(item.source.entries.count) (общие с другими списками сохранятся). Изменения сразу отправятся на Wi‑Fi роутер."))
            }
        }
    }

    // MARK: - Mode Context

    private func sectionCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .cardPadding()
        .glassCard()
    }

    @ViewBuilder
    private var modeContextCard: some View {
        let display = RouterStatus.rulesModeDisplay(for: service.status)
        sectionCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: modeIcon(for: display))
                    .foregroundStyle(modeTint(for: display))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    Text(modeTitle(for: display))
                        .font(.subheadline.weight(.semibold))
                    Text(modeExplanation(for: display))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var dnsmasqFullHintCard: some View {
        sectionCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "puzzlepiece.extension")
                    .foregroundStyle(.orange)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Для списков доменов нужен пакет dnsmasq-full"))
                        .font(.subheadline.weight(.semibold))
                    Text(L("Обычный dnsmasq не поддерживает nftset. Списки подсетей работают и так, а для доменных списков нужно установить dnsmasq-full на Wi‑Fi роутер."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
        }
    }

    private func modeIcon(for display: RouterStatus.RulesModeDisplay) -> String {
        switch display {
        case .notLoaded, .unknown:
            return "questionmark.circle"
        case .mode(let mode):
            switch mode {
            case .direct, .wan: return "network"
            case .auto: return "arrow.triangle.branch"
            case .full: return "lock.shield.fill"
            default: return "lock.shield"
            }
        }
    }

    private func modeTint(for display: RouterStatus.RulesModeDisplay) -> Color {
        switch display {
        case .notLoaded, .unknown:
            return .secondary
        case .mode(let mode):
            switch mode {
            case .direct, .wan: return .secondary
            case .auto: return .blue
            case .full: return .green
            default: return .green
            }
        }
    }

    private func modeTitle(for display: RouterStatus.RulesModeDisplay) -> String {
        switch display {
        case .notLoaded:
            return L("Режим маршрутизации ещё не загружен")
        case .unknown:
            return L("Режим маршрутизации не определён")
        case .mode(let mode):
            switch mode {
            case .direct, .wan: return L("Сейчас режим «Без VPN»")
            case .auto: return L("Сейчас режим «Автоматически»")
            case .full: return L("Сейчас режим «Всё через VPN»")
            default: return L("Сейчас режим «Через VPN»")
            }
        }
    }

    private func modeExplanation(for display: RouterStatus.RulesModeDisplay) -> String {
        switch display {
        case .notLoaded:
            return L("Статус Wi‑Fi роутера ещё загружается. Вы можете просматривать и редактировать правила — они хранятся на Wi‑Fi роутере.")
        case .unknown:
            return L("Вы можете просматривать и редактировать правила — они хранятся на Wi‑Fi роутере.")
        case .mode(let mode):
            switch mode {
            case .direct, .wan:
                return L("Весь трафик идёт напрямую через провайдера. Правила сохраняются на Wi‑Fi роутере и начнут действовать при включении режима «Автоматически».")
            case .auto:
                return L("Списки «Напрямую», «Через VPN» и «Исключения на роутере» применяются сразу после сохранения.")
            case .full:
                return L("Всё идёт через VPN; действуют только исключения отдельных устройств. Списки «Напрямую» и «Исключения на роутере» временно отключены.")
            default:
                return L("Трафик направлен через выбранный VPN. Списки «Напрямую», «Через VPN» и «Исключения на роутере» сохраняются на Wi‑Fi роутере.")
            }
        }
    }

    // MARK: - Search

    private var searchFieldCard: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(L("Поиск по домену, IP или подсети…"), text: $filterText)
                .textFieldStyle(.plain)
                #if os(iOS)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                #endif
            if !filterText.isEmpty {
                Button {
                    filterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Rule List Card

    private func ruleListCard(
        _ kind: RuleListKind,
        draft: Binding<[String]>,
        field: Binding<String>
    ) -> some View {
        let isExpanded = expandedLists.contains(kind)
        let entries = filteredEntries(draft.wrappedValue)
        let files = visibleRouteFiles(for: kind)
        let fullCount = draft.wrappedValue.count + files.count

        return sectionCard {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if isExpanded {
                            expandedLists.remove(kind)
                        } else {
                            expandedLists.insert(kind)
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: kind.icon)
                            .foregroundStyle(kind.tint)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.title)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            if !isExpanded {
                                Text(collapsedSubtitle(for: kind))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("\(fullCount)")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isExpanded {
                    Text(kind.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if kind == .vpn {
                        vpnPillsRow
                    }

                    if kind == .builtin {
                        HStack(spacing: 8) {
                            TextField("", text: field)
                                .inputField(.domain)
                                .onSubmit { add(from: field, to: draft, list: kind) }
                            Button(L("Добавить")) {
                                add(from: field, to: draft, list: kind)
                            }
                            .buttonStyle(.bordered)
                            .disabled(field.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if let domainError, domainErrorList == kind, !field.wrappedValue.isEmpty {
                            Text(domainError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    } else {
                        Button {
                            catalogRequest = CatalogRequest(kind: kind)
                        } label: {
                            Label(L("Добавить список…"), systemImage: "text.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .disabled(service.connection != .connected || service.isBusy)
                        .accessibilityIdentifier(kind == .direct ? "rules.addList.direct" : "rules.addList.vpn")
                    }

                    if !files.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("Файл на роутере"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(files) { file in
                                ZoneFileRow(
                                    file: file,
                                    tint: kind.tint,
                                    domainRulesInactive: domainRulesInactive,
                                    onDelete: { pendingZoneDelete = file },
                                    onEdit: { Task { await openZoneEditor(file) } },
                                    onReapply: {
                                        guard !service.isBusy else { return }
                                        let listName = file.name
                                        let listTarget = file.target
                                        service.runCancellable {
                                            _ = await service.reapplyRouteList(name: listName, target: listTarget)
                                        }
                                    },
                                    actionsEnabled: service.connection == .connected && !service.isBusy
                                )
                            }
                        }
                    }

                    let sourcesForList = sources(for: kind)
                    let sourceOwned = Set(sourcesForList.flatMap(\.entries))
                    let manualEntries = entries.filter { !sourceOwned.contains($0) }

                    if !sourcesForList.isEmpty {
                        importedSourcesSection(sourcesForList, targetKind: kind, draft: draft)
                    }

                    if draft.wrappedValue.isEmpty && files.isEmpty && sourcesForList.isEmpty {
                        Text(kind == .builtin
                             ? L("Список пуст — добавьте домен, IPv4 или подсеть.")
                             : L("Список пуст — добавьте список."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else if !manualEntries.isEmpty {
                        if !sourcesForList.isEmpty || !files.isEmpty {
                            Text(L("Отдельные записи"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(manualEntries.enumerated()), id: \.element) { idx, entry in
                                if idx > 0 {
                                    Divider()
                                }
                                entryRow(entry, list: kind, draft: draft)
                            }
                        }
                    } else if !filteredSearch.isEmpty && files.isEmpty && sourcesForList.allSatisfy({ filteredEntries($0.entries).isEmpty }) {
                        Text(L("Ничего не найдено по запросу «\(filterText)»."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    }

                }
            }
        }
    }

    @ViewBuilder
    private func vpnUnavailableCard(for state: RouterStatus.VPNPresenceState) -> some View {
        let message: String = {
            switch state {
            case .noneConfigured:
                return L("VPN не настроен. Группа «Через VPN» появится после настройки и запуска VPN-интерфейса.")
            case .configuredDown:
                return L("VPN настроен, но сейчас не поднят. Группа «Через VPN» появится, когда VPN-интерфейс будет поднят.")
            case .unknown, .raised:
                return L("Состояние VPN неизвестно. Группа «Через VPN» появится, когда статус роутера подтвердит поднятый VPN.")
            }
        }()
        sectionCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: state == .unknown ? "questionmark.circle" : "lock.shield.slash")
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private var vpnPillsRow: some View {
        let vpns = (service.status?.vpns ?? []).filter(\.present)
        if !vpns.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(vpns) { t in
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(t.alive ? Color.green : (t.present ? Color.orange : Color.secondary))
                                    .frame(width: 7, height: 7)
                                Text(t.id)
                                    .font(.caption.monospaced().weight(.medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.1), in: Capsule())
                        }
                    }
                }
                if vpns.count > 1 {
                    Text(L("Список общий для всех VPN роутера в режиме «Автоматически»."))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func entryRow(_ entry: String, list: RuleListKind, draft: Binding<[String]>) -> some View {
        let isEditing = editing == EntryEdit(list: list, original: entry)
        return HStack(spacing: 8) {
            if isEditing {
                TextField(entry, text: $editText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitEdit(list: list, draft: draft) }
                Button(L("Готово")) {
                    commitEdit(list: list, draft: draft)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button(L("Отмена")) {
                    editing = nil
                    editText = ""
                    domainError = nil
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                let inactive = domainRulesInactive && !RoutingRuleEntry.isPrefix(entry)
                Text(entry)
                    .font(.callout.monospaced())
                    .foregroundStyle(inactive ? .secondary : .primary)
                    .textSelection(.enabled)
                if inactive {
                    RulesInactiveBadge(text: L("неактивно"))
                }
                Spacer(minLength: 8)
                Button {
                    editing = EntryEdit(list: list, original: entry)
                    editText = entry
                    domainError = nil
                    domainErrorList = nil
                } label: {
                    Image(systemName: "pencil")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Изменить"))
                Button {
                    if editing == EntryEdit(list: list, original: entry) { editing = nil }
                    draft.wrappedValue.removeAll { $0 == entry }
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Убрать"))
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - Bypass Devices Card

    private var bypassDevicesCard: some View {
        sectionCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .foregroundStyle(.orange)
                        .frame(width: 22)
                    Text(L("Устройства напрямую"))
                        .font(.headline)
                    Spacer()
                    Text("\(bypassDevices.count)")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(L("Эти устройства идут мимо VPN даже в режиме «Всё через VPN». Переключатель находится на экране устройства."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(bypassDevices) { d in
                    HStack {
                        Text(d.displayName)
                            .font(.subheadline)
                        Spacer()
                        Text(d.ip)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .sensitiveAddress(d.ip)
                    }
                }
            }
        }
    }

    // MARK: - Save Bar & How It Works

    private var unsavedChangesCard: some View {
        sectionCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Есть несохранённые изменения в правилах"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.orange)
                HStack(spacing: 12) {
                    Button {
                        syncFromService()
                        domainError = nil
                        editing = nil
                    } label: {
                        Text(L("Отменить"))
                            .frame(maxWidth: .infinity)
                    }
                    .cancelActionButtonStyle()

                    Button {
                        let d = directDraft
                        let v = vpnDraft
                        let b = builtinDraft
                        let s = sourcesDraft
                        service.requestApply(description: L("Применить изменения в правилах маршрутизации")) {
                            await service.saveDomainLists(direct: d, vpn: v, builtin: b, sources: s)
                        }
                    } label: {
                        Text(L("Сохранить"))
                            .frame(maxWidth: .infinity)
                    }
                    .primaryActionButtonStyle()
                    .disabled(service.isBusy)
                }
            }
        }
    }

    private var howItWorksCard: some View {
        sectionCard {
            DisclosureGroup(isExpanded: $showHowItWorks) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("1. Исключения отдельных устройств действуют всегда, в любом режиме."))
                    Text(L("2. Списки «Напрямую» и «Через VPN» — это файлы. Выбранный список скачивается, делится на имена и подсети и сохраняется файлом, который можно изменить. «Исключения на роутере» остаются отдельными записями."))
                    Text(L("3. Остальной трафик следует общему режиму работы VPN на Wi‑Fi роутере."))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
            } label: {
                Label(L("Как работают правила"), systemImage: "questionmark.circle")
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    // MARK: - Actions & Sync

    private var domainRulesInactive: Bool {
        service.status?.domainRulesDisabled == true || service.dnsmasqSupportsNftset == false
    }

    private func syncFromService() {
        directDraft = service.domains
        vpnDraft = service.vpnDomains
        builtinDraft = service.builtinDomains
        sourcesDraft = service.ruleSources
    }

    private func routeFiles(for kind: RuleListKind) -> [RouteListFile] {
        let target: String
        switch kind {
        case .direct: target = "direct"
        case .vpn: target = "vpn"
        case .builtin: return []
        }
        return RouteListFile.merge(zones: service.routingZoneFiles, names: service.routingNameFiles, target: target)
    }

    private func visibleRouteFiles(for kind: RuleListKind) -> [RouteListFile] {
        routeFiles(for: kind).filter { file in
            filteredSearch.isEmpty
                || file.name.lowercased().contains(filteredSearch)
                || file.summary.lowercased().contains(filteredSearch)
                || RouteCatalogLabels.listTitle(file.name).lowercased().contains(filteredSearch)
        }
    }

    private func collapsedSubtitle(for kind: RuleListKind) -> String {
        let files = routeFiles(for: kind)
        guard let file = files.first else { return kind.subtitle }
        if files.count == 1 { return file.summary }
        return L("\(files.count) файла списков")
    }

    private struct RulesInactiveBadge: View {
        let text: String

        var body: some View {
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.14), in: Capsule())
        }
    }

    private struct ZoneFileRow: View {
        let file: RouteListFile
        let tint: Color
        let domainRulesInactive: Bool
        var onDelete: () -> Void
        var onEdit: () -> Void
        var onReapply: () -> Void
        var actionsEnabled: Bool

        private var isDomainDisabled: Bool {
            domainRulesInactive && file.nameCount > 0 && !file.nameActive
        }

        private var prefixMissing: Bool {
            file.prefixCount > 0 && !file.prefixActive
        }

        /// Names that are inactive because dnsmasq-full is missing stay on the existing banner.
        private var namesMissing: Bool {
            file.nameCount > 0 && !file.nameActive && !domainRulesInactive
        }

        private var reapplyNote: String? {
            if prefixMissing && file.nameCount > 0 && file.nameActive && !domainRulesInactive {
                return L("Имена сайтов на месте. Правила подсетей пропали из файрвола. Нажмите «Применить снова».")
            }
            if prefixMissing && namesMissing {
                return L("Часть списка не применена. Нажмите «Применить снова».")
            }
            if prefixMissing {
                return L("Правила подсетей пропали из файрвола. Нажмите «Применить снова».")
            }
            if namesMissing {
                return L("Имена сайтов не применены. Нажмите «Применить снова».")
            }
            return nil
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .foregroundStyle(isDomainDisabled && file.prefixCount == 0 ? .secondary : tint)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(RouteCatalogLabels.listTitle(file.name))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(isDomainDisabled && file.prefixCount == 0 ? .secondary : .primary)
                                .lineLimit(2)
                            if isDomainDisabled {
                                RulesInactiveBadge(text: file.prefixCount == 0 ? L("неактивно") : L("домены неактивны"))
                            }
                        }
                        Text(file.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button(action: onEdit) {
                        Image(systemName: "pencil")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                    .disabled(!actionsEnabled)
                    .accessibilityLabel(L("Изменить файл"))
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                    .disabled(!actionsEnabled)
                    .accessibilityLabel(L("Удалить файл списка"))
                }
                if let reapplyNote {
                    Text(reapplyNote)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L("Применить снова"), action: onReapply)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!actionsEnabled)
                        .accessibilityIdentifier("rules.reapply.\(file.name)")
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func runPendingSheetAction() {
        guard let action = pendingSheetAction else { return }
        pendingSheetAction = nil
        service.runCancellable(action)
    }

    private func openZoneEditor(_ file: RouteListFile) async {
        let lines = await service.loadRouteLines(name: file.name)
        guard !lines.isEmpty else { return }
        zoneLines = lines
        zoneQuery = ""
        zoneDraft = ""
        zoneEditText = ""
        zoneLineEdit = nil
        zoneOpenGroups = []
        zoneGroupShown = [:]
        zoneEditor = ZoneFileEditor(name: file.name, target: file.target)
    }

    @ViewBuilder
    private func zoneEditSheet(_ editor: ZoneFileEditor) -> some View {
        let query = zoneQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let groups = zoneGroups(query: query)
        let shownName = RouteCatalogLabels.listTitle(editor.name)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(shownName)
                        .font(.headline)
                    if shownName != editor.name {
                        Text(editor.name)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text(L("Строки собраны по группам. Нажмите группу, чтобы увидеть адреса."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(L("Найти строку"), text: $zoneQuery)
                        .inputField(.domain)
                    HStack(spacing: 8) {
                        TextField("", text: $zoneDraft)
                            .inputField(.domain)
                        Button(L("Добавить строку")) {
                            addZonePrefix()
                        }
                        .buttonStyle(.bordered)
                        .disabled(zoneDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let domainError, zoneLineEdit != nil || !zoneDraft.isEmpty {
                        Text(domainError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if groups.isEmpty {
                        Text(query.isEmpty
                             ? L("В этом списке нет строк.")
                             : L("Ничего не найдено по запросу «\(zoneQuery)»."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(groups) { group in
                            zoneGroupBlock(group, forceOpen: !query.isEmpty)
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle(L("Файл списка"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .inlineToolbarTitleAlignment()
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена")) { zoneEditor = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Group {
                        if #available(iOS 26.0, macOS 26.0, *) {
                            Button(role: .confirm) {
                                let savedName = editor.name
                                let savedTarget = editor.target
                                let savedLines = zoneLines
                                let service = self.service
                                pendingSheetAction = {
                                    _ = await service.saveRouteList(name: savedName, target: savedTarget, lines: savedLines)
                                }
                                zoneEditor = nil
                            }
                        } else {
                            Button(L("Сохранить")) {
                                let savedName = editor.name
                                let savedTarget = editor.target
                                let savedLines = zoneLines
                                let service = self.service
                                pendingSheetAction = {
                                    _ = await service.saveRouteList(name: savedName, target: savedTarget, lines: savedLines)
                                }
                                zoneEditor = nil
                            }
                            .primaryActionButtonStyle()
                        }
                    }
                    .disabled(zoneLines.isEmpty || service.isBusy)
                }
            }
        }
    }

    private func zoneGroups(query: String) -> [RouteCatalog.LineGroup] {
        let lines = query.isEmpty ? zoneLines : zoneLines.filter { $0.lowercased().contains(query) }
        return RouteCatalog.lineGroups(lines)
    }

    @ViewBuilder
    private func zoneGroupBlock(_ group: RouteCatalog.LineGroup, forceOpen: Bool) -> some View {
        let open = forceOpen || zoneOpenGroups.contains(group.id)
        let cap = zoneGroupShown[group.id] ?? 40
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if zoneOpenGroups.contains(group.id) {
                    zoneOpenGroups.remove(group.id)
                } else {
                    zoneOpenGroups.insert(group.id)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Text(group.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text("\(group.lines.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ForEach(Array(group.lines.prefix(cap)), id: \.self) { line in
                    zoneLineRow(line)
                }
                if group.lines.count > cap {
                    Button(L("Показать ещё")) {
                        zoneGroupShown[group.id] = cap + 40
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private func zoneLineRow(_ line: String) -> some View {
        HStack(spacing: 8) {
            if zoneLineEdit == line {
                TextField(line, text: $zoneEditText)
                    .inputField(.domain)
                Button(L("Готово")) { commitZoneLineEdit(line) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                let inactive = domainRulesInactive && !RoutingRuleEntry.isPrefix(line)
                Text(line)
                    .font(.caption.monospaced())
                    .foregroundStyle(inactive ? .secondary : .primary)
                if inactive {
                    RulesInactiveBadge(text: L("неактивно"))
                }
                Spacer(minLength: 8)
                Button {
                    zoneLineEdit = line
                    zoneEditText = line
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                Button {
                    zoneLines.removeAll { $0 == line }
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func addZonePrefix() {
        guard let token = RoutingRuleEntry.normalize(zoneDraft) else {
            domainError = RoutingRuleEntry.validationError(for: zoneDraft)
            return
        }
        domainError = nil
        if !zoneLines.contains(token) {
            zoneLines.append(token)
        }
        zoneDraft = ""
        zoneLineEdit = nil
    }

    private func commitZoneLineEdit(_ original: String) {
        guard let token = RoutingRuleEntry.normalize(zoneEditText) else {
            domainError = RoutingRuleEntry.validationError(for: zoneEditText)
            return
        }
        domainError = nil
        if token != original, zoneLines.contains(token) {
            domainError = L("Такая запись уже есть в списке.")
            return
        }
        if let idx = zoneLines.firstIndex(of: original) {
            zoneLines[idx] = token
        }
        zoneEditText = ""
        zoneLineEdit = nil
    }

    private func sources(for list: RuleListKind) -> [ImportedRuleSource] {
        switch list {
        case .direct: return sourcesDraft.filter { $0.target == "direct" }
        case .vpn: return sourcesDraft.filter { $0.target == "vpn" }
        case .builtin: return []
        }
    }

    private func applyImportedSource(_ source: ImportedRuleSource, mode: ImportMode) {
        sourcesDraft = ImportedRuleSource.applyImport(
            source,
            into: sourcesDraft,
            replaceTarget: mode == .replace
        )
    }

    private func requestDeleteImportedSource(_ src: ImportedRuleSource, list: RuleListKind) {
        let targetList = list == .direct ? directDraft : vpnDraft
        let updated = ImportedRuleSource.removeSource(
            src.id,
            from: sourcesDraft,
            list: targetList,
            target: src.target
        )
        let removedCount = max(0, targetList.count - updated.list.count)
        pendingSourceDelete = PendingSourceDelete(source: src, list: list, removedCount: removedCount)
    }

    @MainActor
    private func deleteImportedSourceNow(_ item: PendingSourceDelete) async {
        let targetList = item.list == .direct ? directDraft : vpnDraft
        let updated = ImportedRuleSource.removeSource(
            item.source.id,
            from: sourcesDraft,
            list: targetList,
            target: item.source.target
        )
        let nextDirect = item.list == .direct ? updated.list : directDraft
        let nextVPN = item.list == .vpn ? updated.list : vpnDraft
        let nextBuiltin = builtinDraft
        let nextSources = updated.sources

        let ok = await service.saveDomainLists(
            direct: nextDirect,
            vpn: nextVPN,
            builtin: nextBuiltin,
            sources: nextSources
        )
        if ok {
            sourcesDraft = nextSources
            if item.list == .direct {
                directDraft = updated.list
            } else {
                vpnDraft = updated.list
            }
            expandedSources.remove(item.source.id)
        }
    }

    @ViewBuilder
    private func importedSourcesSection(
        _ sourcesForList: [ImportedRuleSource],
        targetKind: RuleListKind,
        draft: Binding<[String]>
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Загруженные файлы и списки"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(sourcesForList) { src in
                let matched = filteredEntries(src.entries)
                let showEntries = expandedSources.contains(src.id) || (!filteredSearch.isEmpty && !matched.isEmpty)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if expandedSources.contains(src.id) {
                                    expandedSources.remove(src.id)
                                } else {
                                    expandedSources.insert(src.id)
                                }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: src.icon)
                                    .foregroundStyle(targetKind.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    let hasDomains = src.entries.contains { !RoutingRuleEntry.isPrefix($0) }
                                    let allDomains = hasDomains && !src.entries.contains { RoutingRuleEntry.isPrefix($0) }
                                    HStack(spacing: 6) {
                                        Text(src.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(domainRulesInactive && allDomains ? .secondary : .primary)
                                            .lineLimit(1)
                                        if domainRulesInactive && hasDomains {
                                            RulesInactiveBadge(text: allDomains ? L("неактивно") : L("домены неактивны"))
                                        }
                                    }
                                    Text(L("\(src.entries.count) правил · \(src.kindTitle)"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: showEntries ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button(role: .destructive) {
                            requestDeleteImportedSource(src, list: targetKind)
                        } label: {
                            Image(systemName: "trash")
                                .font(.callout)
                                .foregroundStyle(.red)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                        .disabled(service.connection != .connected || service.isBusy)
                        .accessibilityLabel(L("Удалить файл и его правила"))
                    }

                    if showEntries {
                        let shown = matched
                        if shown.isEmpty {
                            Text(L("Нет совпадений в этом файле."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                        } else {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(shown.prefix(60), id: \.self) { item in
                                    let inactive = domainRulesInactive && !RoutingRuleEntry.isPrefix(item)
                                    HStack(spacing: 6) {
                                        Text(item)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                        if inactive {
                                            RulesInactiveBadge(text: L("неактивно"))
                                        }
                                        Spacer()
                                        Button {
                                            draft.wrappedValue.removeAll { $0 == item }
                                            if let idx = sourcesDraft.firstIndex(where: { $0.id == src.id }) {
                                                sourcesDraft[idx].entries.removeAll { $0 == item }
                                                if sourcesDraft[idx].entries.isEmpty {
                                                    sourcesDraft.remove(at: idx)
                                                }
                                            }
                                        } label: {
                                            Image(systemName: "minus.circle")
                                                .font(.caption)
                                                .foregroundStyle(.red)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                if shown.count > 60 {
                                    Text(L("И ещё \(shown.count - 60) правил в этом файле…"))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.leading, 6)
                        }
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func filteredEntries(_ items: [String]) -> [String] {
        guard !filteredSearch.isEmpty else { return items }
        return items.filter { $0.lowercased().contains(filteredSearch) }
    }

    private func add(from field: Binding<String>, to draft: Binding<[String]>, list: RuleListKind) {
        let raw = field.wrappedValue
        if let err = RoutingRuleEntry.validationError(for: raw) {
            domainError = err
            domainErrorList = list
            return
        }
        guard let token = RoutingRuleEntry.normalize(raw) else {
            domainError = RoutingRuleEntry.validationError(for: raw)
            domainErrorList = list
            return
        }
        domainError = nil
        domainErrorList = nil
        guard !draft.wrappedValue.contains(token) else {
            field.wrappedValue = ""
            return
        }
        switch list {
        case .direct:
            vpnDraft.removeAll { $0 == token }
        case .vpn:
            directDraft.removeAll { $0 == token }
            builtinDraft.removeAll { $0 == token }
        case .builtin:
            vpnDraft.removeAll { $0 == token }
        }
        draft.wrappedValue.append(token)
        field.wrappedValue = ""
        editing = nil
    }

    private func commitEdit(list: RuleListKind, draft: Binding<[String]>) {
        guard let editing, editing.list == list else { return }
        if let err = RoutingRuleEntry.validationError(for: editText) {
            domainError = err
            domainErrorList = list
            return
        }
        guard let token = RoutingRuleEntry.normalize(editText) else {
            domainError = RoutingRuleEntry.validationError(for: editText)
            domainErrorList = list
            return
        }
        domainError = nil
        domainErrorList = nil
        guard let idx = draft.wrappedValue.firstIndex(of: editing.original) else {
            self.editing = nil
            return
        }
        if token != editing.original {
            guard !draft.wrappedValue.contains(token) else {
                domainError = L("Такая запись уже есть в списке.")
                domainErrorList = list
                return
            }
            switch list {
            case .direct:
                vpnDraft.removeAll { $0 == token }
            case .vpn:
                directDraft.removeAll { $0 == token }
                builtinDraft.removeAll { $0 == token }
            case .builtin:
                vpnDraft.removeAll { $0 == token }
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
    @AppStorage(AddressPrivacy.storageKey) private var hideAddresses = false
    @State private var confirm = false

    var body: some View {
        let list = service.devicesBlockedByIP
        VStack(alignment: .leading, spacing: 6) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Интернет выключен по IP-адресу:"))
                    FlowRow(spacing: 6) {
                        ForEach(list) { d in
                            HStack(spacing: 3) {
                                Text(d.displayName)
                                Text("(")
                                    .foregroundStyle(.secondary)
                                Text(d.ip)
                                    .monospacedDigit()
                                    .sensitiveAddress(d.ip)
                                Text(")")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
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
            Text(Self.summary(list, hideAddresses: hideAddresses))
        }
    }

    static func summary(_ list: [LANDevice], hideAddresses: Bool = false) -> String {
        let lines = list.map { d in
            if hideAddresses {
                return d.mac.isEmpty
                    ? "• " + L("\(d.displayName): MAC неизвестен, останется по IP")
                    : "• " + L("\(d.displayName): перевод на MAC")
            }
            return d.mac.isEmpty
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
            s.append(L("Адрес \(ip) уберётся из «напрямую»: устройство, которое потом получит этот адрес, пойдёт через VPN."))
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
