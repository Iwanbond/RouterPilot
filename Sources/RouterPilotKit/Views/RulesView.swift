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

/// Routing rules editor: direct/provider, tunnel, and editable router-level exceptions (#56).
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
    @State private var showImport = false
    @State private var importTarget: TargetList = .direct
    @State private var editing: EntryEdit?
    @State private var editText = ""
    @State private var domainError: String?
    @State private var domainErrorList: RuleListKind?
    @State private var pendingSourceDelete: PendingSourceDelete?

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
            case .direct: return L("Напрямую (через провайдера)")
            case .vpn: return L("Через туннель")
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
                return L("Эти домены, IP-адреса и подсети всегда идут напрямую, минуя туннель.")
            case .vpn:
                return L("Эти домены, IP-адреса и подсети всегда направляются через активный туннель.")
            case .builtin:
                return L("Встроенный список обхода туннеля на Wi‑Fi роутере (direct-psn). Можно добавлять и убирать записи.")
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
            VStack(alignment: .leading, spacing: 14) {
                if service.connection != .connected,
                   service.domains.isEmpty,
                   service.vpnDomains.isEmpty,
                   service.builtinDomains.isEmpty {
                    PagePlaceholder(icon: "list.bullet.rectangle")
                } else {
                    modeContextCard
                    if totalRulesCount >= 6 || !filteredSearch.isEmpty {
                        searchFieldCard
                    }
                    ruleListCard(.direct, draft: $directDraft, field: $newDirect)
                    ruleListCard(.vpn, draft: $vpnDraft, field: $newVPN)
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
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    importTarget = .direct
                    showImport = true
                } label: {
                    Label(L("Импорт"), systemImage: "square.and.arrow.down")
                }
                .disabled(service.connection != .connected || service.isBusy)
                .accessibilityIdentifier("rules.importButton")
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
        .sheet(isPresented: $showImport) {
            RulesImportSheet(
                directCurrent: directDraft,
                vpnCurrent: vpnDraft,
                initialTarget: importTarget,
                onApply: { merged, target in
                    switch target {
                    case .direct:
                        directDraft = merged
                        vpnDraft.removeAll { merged.contains($0) }
                        expandedLists.insert(.direct)
                    case .vpn:
                        vpnDraft = merged
                        directDraft.removeAll { merged.contains($0) }
                        expandedLists.insert(.vpn)
                    }
                },
                onApplySource: { source, mode in
                    applyImportedSource(source, mode: mode)
                }
            )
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
        let mode = service.status?.routingPolicy
        sectionCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: modeIcon(for: mode))
                    .foregroundStyle(modeTint(for: mode))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    Text(modeTitle(for: mode))
                        .font(.subheadline.weight(.semibold))
                    Text(modeExplanation(for: mode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func modeIcon(for mode: PathMode?) -> String {
        switch mode {
        case .direct, .wan: return "network"
        case .auto: return "arrow.triangle.branch"
        case .full: return "lock.shield.fill"
        case nil: return "questionmark.circle"
        default: return "lock.shield"
        }
    }

    private func modeTint(for mode: PathMode?) -> Color {
        switch mode {
        case .direct, .wan: return .secondary
        case .auto: return .blue
        case .full: return .green
        case nil: return .secondary
        default: return .green
        }
    }

    private func modeTitle(for mode: PathMode?) -> String {
        switch mode {
        case .direct, .wan: return L("Сейчас режим «Без туннеля»")
        case .auto: return L("Сейчас режим «Автоматически»")
        case .full: return L("Сейчас режим «Всё через туннель»")
        case nil: return L("Режим маршрутизации не определён")
        default: return L("Сейчас режим «Через туннель»")
        }
    }

    private func modeExplanation(for mode: PathMode?) -> String {
        switch mode {
        case .direct, .wan:
            return L("Весь трафик идёт напрямую через провайдера. Правила сохраняются на роутере и начнут действовать при включении режима «Автоматически».")
        case .auto:
            return L("Списки «Напрямую», «Через туннель» и «Исключения на роутере» применяются сразу после сохранения.")
        case .full:
            return L("Всё идёт через туннель; действуют только исключения отдельных устройств. Списки «Напрямую» и «Исключения на роутере» временно отключены.")
        case nil:
            return L("Вы можете просматривать и редактировать правила — они хранятся на Wi‑Fi роутере.")
        default:
            return L("Трафик направлен через выбранный туннель. Списки «Напрямую», «Через туннель» и «Исключения на роутере» сохраняются на роутере.")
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
        let fullCount = draft.wrappedValue.count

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
                                Text(kind.subtitle)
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
                        tunnelPillsRow
                    }

                    HStack(spacing: 8) {
                        TextField(L("example.com или 192.0.2.0/24"), text: field)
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

                    let sourcesForList = sources(for: kind)
                    let sourceOwned = Set(sourcesForList.flatMap(\.entries))
                    let manualEntries = entries.filter { !sourceOwned.contains($0) }

                    if !sourcesForList.isEmpty {
                        importedSourcesSection(sourcesForList, targetKind: kind, draft: draft)
                    }

                    if draft.wrappedValue.isEmpty {
                        Text(L("Список пуст — добавьте домен, IPv4 или подсеть."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else if manualEntries.isEmpty && sourcesForList.isEmpty {
                        Text(L("Ничего не найдено по запросу «\(filterText)»."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else if !manualEntries.isEmpty {
                        if !sourcesForList.isEmpty {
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
                    } else if !filteredSearch.isEmpty && sourcesForList.allSatisfy({ filteredEntries($0.entries).isEmpty }) {
                        Text(L("Ничего не найдено по запросу «\(filterText)»."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    }

                    if kind != .builtin {
                        HStack {
                            Spacer()
                            Button {
                                importTarget = kind == .direct ? .direct : .vpn
                                showImport = true
                            } label: {
                                Label(L("Импорт в этот список…"), systemImage: "arrow.down.doc")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var tunnelPillsRow: some View {
        let tunnels = service.status?.tunnels ?? []
        if !tunnels.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tunnels) { t in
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
                if tunnels.count > 1 {
                    Text(L("Список общий для всех туннелей роутера в режиме «Автоматически»."))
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
                Text(entry)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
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
                Text(L("Эти устройства идут мимо туннеля даже в режиме «Всё через туннель». Переключатель находится на экране устройства."))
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
                    Text(L("2. Пользовательские списки «Напрямую», «Через туннель» и «Исключения на роутере» определяют маршрут для доменов, IP-адресов и подсетей."))
                    Text(L("3. Остальной трафик следует общему режиму работы туннеля на Wi‑Fi роутере."))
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

    private func syncFromService() {
        directDraft = service.domains
        vpnDraft = service.vpnDomains
        builtinDraft = service.builtinDomains
        sourcesDraft = service.ruleSources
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
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(src.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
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
                                    HStack {
                                        Text(item)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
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
