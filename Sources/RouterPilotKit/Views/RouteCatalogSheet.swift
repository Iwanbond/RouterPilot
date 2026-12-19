import SwiftUI

/// Two-step catalog: a source, then a human-named list. Search is optional.
struct RouteCatalogSheet: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss

    let target: String
    var onSelect: ((@escaping @MainActor () async -> Void) -> Void)? = nil

    @State private var items: [RouteCatalog.Item] = []
    @State private var query = ""
    @State private var failed = false
    @State private var loading = true

    private enum Step: Hashable {
        case source(RouteCatalog.Group)
        case letter(RouteCatalog.Group, String)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L("Это готовые списки адресов. Не службы и не программы."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(target == "vpn"
                         ? L("Список будет идти через VPN. Тот же файл на другой стороне будет заменён.")
                         : L("Список будет идти напрямую. Тот же файл на другой стороне будет заменён."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .themedListRowBackground()
                if service.dnsmasqSupportsNftset == false {
                    dnsmasqFullHintSection
                }
                if loading {
                    Text(L("Загружаю списки…"))
                        .foregroundStyle(.secondary)
                } else if failed {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Не удалось загрузить каталог списков."))
                            .foregroundStyle(.red)
                        Button(L("Повторить")) {
                            Task { await load() }
                        }
                    }
                } else {
                    ForEach(RouteCatalog.Group.allCases, id: \.self) { group in
                        NavigationLink(value: Step.source(group)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.sourceName)
                                    .font(.body.weight(.medium))
                                Text(group.sourceNote)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                        .disabled(rows(in: group).isEmpty && !loading)
                    }
                    .themedListRowBackground()
                }
            }
            .themedInsetGroupedList()
            .pageBackground()
            .reservedIconWidth()
            .navigationTitle(L("Добавить список"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .inlineToolbarTitleAlignment()
            #endif
            .navigationDestination(for: Step.self) { step in
                switch step {
                case .source(let group):
                    sourcePage(group)
                case .letter(let group, let letter):
                    letterPage(group, letter: letter)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена")) { dismiss() }
                }
            }
        }
        .task { await load() }
    }

    @ViewBuilder
    private var dnsmasqFullHintSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label(L("Для списков доменов нужен пакет dnsmasq-full"), systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(L("Установленный dnsmasq не поддерживает nftset. Списки доменов («Службы» и «Имена сайтов») заработают после установки dnsmasq-full."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    let service = self.service
                    let action: @MainActor () async -> Void = {
                        service.requestDnsmasqFullInstall()
                    }
                    if let onSelect {
                        onSelect(action)
                    } else {
                        dismiss()
                        Task { @MainActor in await action() }
                    }
                } label: {
                    Label(L("Установить dnsmasq-full"), systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(service.connection != .connected || service.isBusy)
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func sourcePage(_ group: RouteCatalog.Group) -> some View {
        let found = filtered(rows(in: group))
        List {
            if service.dnsmasqSupportsNftset == false && (group == .services || group == .names) {
                dnsmasqFullHintSection
            }
            Section {
                Text(group.sourceNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L("Найти список"), text: $query)
                    .inputField(.domain)
            }
            .themedListRowBackground()
            if found.isEmpty {
                Text(query.isEmpty
                     ? L("В этом источнике нет списков.")
                     : L("Ничего не найдено по запросу «\(query)»."))
                    .foregroundStyle(.secondary)
            } else if group == .services || found.count <= 30 {
                ForEach(found) { item in
                    pickRow(item)
                }
                .themedListRowBackground()
            } else {
                ForEach(letters(in: found), id: \.letter) { bucket in
                    NavigationLink(value: Step.letter(group, bucket.letter)) {
                        HStack {
                            Text(bucket.letter)
                            Spacer()
                            Text("\(bucket.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .themedListRowBackground()
            }
        }
        .themedInsetGroupedList()
        .pageBackground()
        .reservedIconWidth()
        .navigationTitle(group.sourceName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .inlineToolbarTitleAlignment()
        #endif
    }

    private func letterPage(_ group: RouteCatalog.Group, letter: String) -> some View {
        let found = filtered(rows(in: group)).filter {
            RouteCatalogLabels.sectionLetter(fileName: $0.fileName, displayTitle: $0.displayTitle) == letter
        }
        return List {
            ForEach(found) { item in
                pickRow(item)
            }
            .themedListRowBackground()
        }
        .themedInsetGroupedList()
        .pageBackground()
        .reservedIconWidth()
        .navigationTitle(letter)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .inlineToolbarTitleAlignment()
        #endif
    }

    private func pickRow(_ item: RouteCatalog.Item) -> some View {
        Button {
            let picked = item
            let target = self.target
            let service = self.service
            let action: @MainActor () async -> Void = {
                await service.installCatalogList(picked, target: target)
            }
            if let onSelect {
                onSelect(action)
            } else {
                dismiss()
                service.runCancellable(action)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundStyle(.secondary)
                Text(item.displayTitle)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(service.isBusy)
    }

    private func rows(in group: RouteCatalog.Group) -> [RouteCatalog.Item] {
        items.filter { $0.group == group }
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    private func filtered(_ rows: [RouteCatalog.Item]) -> [RouteCatalog.Item] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return rows }
        return rows.filter {
            $0.displayTitle.localizedStandardContains(needle) || $0.title.localizedStandardContains(needle)
        }
    }

    private func letters(in rows: [RouteCatalog.Item]) -> [(letter: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in rows {
            let letter = RouteCatalogLabels.sectionLetter(fileName: item.fileName, displayTitle: item.displayTitle)
            counts[letter, default: 0] += 1
        }
        return counts.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }.map { ($0, counts[$0] ?? 0) }
    }

    private func load() async {
        loading = true
        failed = false
        do {
            items = try await RouteCatalog.loadIndex()
            loading = false
        } catch {
            items = []
            loading = false
            failed = true
        }
    }
}
