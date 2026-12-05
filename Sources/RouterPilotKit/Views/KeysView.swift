import SwiftUI
import UniformTypeIdentifiers

/// VPN page: both vpns, the configs stored on the router, and switching
/// between them. A config file is read once, sent to the router and stays
/// there; the app itself keeps nothing.
struct KeysView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var importing = false
    @State private var importMode: ImportMode = .store
    @State private var pending: PendingImport?
    @State private var readError: String?
    @State private var confirmUse: PendingUse?
    @State private var confirmDelete: SavedKey?
    @State private var confirmDeleteAssigned: SavedKey?
    @State private var loaded = false

    struct PendingImport: Identifiable {
        let id = UUID()
        let config: AWGConfig
        let name: String
    }

    struct PendingUse: Identifiable {
        let id = UUID()
        let key: SavedKey
        let iface: String
    }

    enum ImportMode {
        case apply(String)   // put on this vpn right away
        case store           // just save on the router
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let mode = service.status?.vpnTabDisplayMode ?? .none
                let visibleVPNs = service.status?.vpnTabCards ?? []
                let showXray = mode == .xray || mode == .mixed
                let showAWG = (mode == .awg || mode == .mixed) && visibleVPNs.contains { $0.type.isAWGOrWireGuard }

                AdaptiveStack {
                    if visibleVPNs.isEmpty {
                        let vpnState = RouterStatus.vpnPresenceState(for: service.status, fromCache: service.statusFromCache)
                        Card(title: L("VPN")) {
                            switch vpnState {
                            case .noneConfigured:
                                Text(L("VPN не настроены"))
                                    .foregroundStyle(.secondary)
                            case .configuredDown:
                                Text(L("VPN настроен, но сейчас не поднят"))
                                    .foregroundStyle(.secondary)
                            case .unknown, .raised:
                                Text(L("Состояние VPN неизвестно"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        ForEach(visibleVPNs) { t in
                            if t.type == .xray {
                                xrayVPNCard(t)
                            } else {
                                vpnCard(t)
                            }
                        }
                    }
                }

                if showXray {
                    ForEach(visibleVPNs.filter { $0.type == .xray }) { t in
                        XraySubscriptionCard(
                            interfaceName: t.uciInterface ?? t.id,
                            vpnStatus: t
                        )
                    }
                }

                if showAWG {
                    savedCard
                }

                if let readError {
                    Label(readError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .pagePadding()
        }
        .screenRefreshable()
        .task {
            if service.connection == .connected, !loaded { await service.loadKeys(); loaded = true }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, !loaded { Task { await service.loadKeys(); loaded = true } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url): readConfig(url)
            case .failure(let e): readError = e.localizedDescription
            }
        }
        .sheet(item: $pending) { p in
            switch importMode {
            case .apply(let iface):
                let vpn = L("\(ifaceName(iface)) VPN")
                ConfirmKeySheet(
                    title: L("Поставить эту конфигурацию на \(vpn)?"),
                    rows: rows(for: p.config, file: p.name),
                    isPrimary: isPrimary(iface),
                    vpnName: vpn,
                    action: L("Поставить")
                ) {
                    let cfg = p.config, name = p.name
                    pending = nil
                    Task { await service.applyKey(cfg, to: iface, originalName: name) }
                } cancel: { pending = nil }
            case .store:
                ConfirmKeySheet(
                    title: L("Сохранить конфигурацию на Wi‑Fi роутере?"),
                    rows: rows(for: p.config, file: p.name),
                    isPrimary: false,
                    action: L("Сохранить")
                ) {
                    let cfg = p.config, name = p.name
                    pending = nil
                    Task { await service.saveKeyOnly(cfg, originalName: name) }
                } cancel: { pending = nil }
            }
        }
        .sheet(item: $confirmUse) { c in
            let vpn = L("\(ifaceName(c.iface)) VPN")
            ConfirmKeySheet(
                title: L("Переключить \(vpn) на «\(c.key.title)»?"),
                rows: [(L("Сервер"), c.key.endpoint), (L("Адрес в VPN"), c.key.address)],
                isPrimary: isPrimary(c.iface),
                vpnName: vpn,
                action: L("Переключить")
            ) {
                let k = c.key, i = c.iface
                confirmUse = nil
                Task { await service.useKey(k, on: i) }
            } cancel: { confirmUse = nil }
        }
        .confirmationDialog(
            confirmDelete.map { L("Удалить «\($0.title)» с Wi‑Fi роутера?") } ?? "",
            item: $confirmDelete,
            titleVisibility: .visible
        ) { k in
            Button(L("Удалить"), role: .destructive) {
                Task { await service.deleteKey(k) }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: { _ in
            Text(L("Файл конфигурации будет удалён. Если понадобится снова — придётся добавить его заново."))
        }
        .sheet(item: $confirmDeleteAssigned) { key in
            ConfirmDeleteAssignedKeySheet(
                key: key,
                assignment: key.slotAssignment(in: service.status),
                replacements: key.replacementCandidates(in: service.savedKeys),
                ifaceLabel: ifaceName
            ) { replacement in
                confirmDeleteAssigned = nil
                Task { await service.deleteKey(key, replacement: replacement) }
            } cancel: {
                confirmDeleteAssigned = nil
            }
        }
    }

    // MARK: Cards

    private func xrayVPNCard(_ t: VPNStatus) -> some View {
        let ifaceName = t.uciInterface ?? t.id
        let alive = service.status?.vpnAlive(t.id) ?? t.alive
        let pending = service.status?.vpnProbePending(t.id) == true
        let stopped = t.serviceState == .stopped || t.serviceState == .missing || !t.present
        let unknown = t.serviceState == .unknown || (!alive && !pending && !stopped && !t.probeAnswered)
        let statusLabel: String = {
            if stopped { return t.handshakeText }
            if alive { return L("Живой") }
            if pending { return L("Проверяется") }
            if unknown { return L("Состояние неизвестно") }
            return L("Сервер не отвечает")
        }()
        return Card(title: L("\(t.role) VPN"), trailing: ifaceName) {
            HStack(spacing: 8) {
                StatusDot(ok: alive, neutral: stopped || pending || unknown)
                Text(statusLabel).fontWeight(.medium)
                Spacer()
            }
            row(L("Сервер"), service.activeXrayProfileName(for: ifaceName) ?? L("не выбран"))
            if !t.address.isEmpty {
                row(L("Адрес в VPN"), t.address)
            }
            row(L("Сервис"), t.handshakeText)
            if let hwid = service.xrayHWIDMasked, !hwid.isEmpty {
                row("HWID", hwid)
            }
            HStack {
                Button {
                    service.requestApply(description: L("VPN \(ifaceName) будет перезапущен.")) {
                        await service.restartVPN(ifaceName)
                    }
                } label: {
                    Label(L("Перезапустить"), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(service.connection != .connected || service.isBusy)
            }
            .padding(.top, 4)
        }
    }

    private func vpnCard(_ t: VPNStatus) -> some View {
        let current = service.savedKeys.first {
            SavedKey.resolvedActiveInterfaces(for: $0, in: service.savedKeys, status: service.status).contains(t.id)
        }
        let alive = service.status?.vpnAlive(t.id) ?? t.alive
        let pending = service.status?.vpnProbePending(t.id) == true
        return Card(title: L("\(t.role) VPN"), trailing: t.id) {
            if t.present {
                HStack(spacing: 8) {
                    StatusDot(ok: alive, neutral: pending)
                    Text(alive ? L("Живой") : (pending ? L("Проверяется") : L("Не отвечает"))).fontWeight(.medium)
                    Spacer()
                }
                row(L("Конфигурация"), current?.title ?? L("не из сохранённых"))
                row(L("Сервер"), t.endpoint)
                row(L("Адрес"), t.address)
                row(L("Рукопожатие"), t.handshakeAge.map { L("\(Format.age($0)) назад") } ?? L("не было"))
            } else {
                Text(L("Не настроен")).foregroundStyle(.secondary)
            }
            HStack {
                Button {
                    importMode = .apply(t.id)
                    importing = true
                } label: {
                    Label(L("Из файла…"), systemImage: "doc.badge.plus")
                }
                Button {
                    service.requestApply(description: L("VPN \(t.id) будет перезапущен.")) {
                        await service.restartVPN(t.id)
                    }
                } label: {
                    Label(L("Перезапустить"), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(!t.present)
            }
            .disabled(service.connection != .connected || service.isBusy)
            .padding(.top, 4)
        }
    }

    private var savedCard: some View {
        Card(title: L("Сохранённые конфигурации"), trailing: L("на Wi‑Fi роутере, /etc/vpnsplit/secrets")) {
            Text(L("«Добавить конфигурацию…» только сохраняет файл на роутере — VPN сам не поднимется. Чтобы интерфейс заработал, назначьте конфигурацию кнопкой → у нужного VPN."))
                .font(.callout).foregroundStyle(.secondary)
            Text(L("Текущая конфигурация VPN перед заменой сохраняется автоматически. Если VPN «Не отвечает», проверьте рукопожатие и зону интерфейса; маршруты — в разделе «Правила»."))
                .font(.callout).foregroundStyle(.secondary)
            if service.savedKeys.isEmpty {
                Text(loaded ? L("Пока ничего не сохранено.") : L("Загружаю…")).foregroundStyle(.secondary)
            } else if (service.status?.vpns ?? []).isEmpty {
                Text(L("На Wi‑Fi роутере пока нет VPN интерфейсов — создайте или настройте его в разделе «Интерфейсы», затем назначьте конфигурацию кнопкой →, выберите зону firewall и настройте «Режим интернета» и «Правила»."))
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            ForEach(service.savedKeys) { k in
                Group {
                    if compact {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) { keyIcon(k); keyInfo(k) }
                            HStack(spacing: 10) { keyActions(k) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .padding(.leading, 30)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            keyIcon(k)
                            keyInfo(k)
                            Spacer()
                            keyActions(k)
                        }
                    }
                }
                .disabled(service.connection != .connected || service.isBusy)
                .padding(.vertical, 3)
                Divider()
            }
            Button {
                importMode = .store
                importing = true
            } label: {
                Label(L("Добавить конфигурацию…"), systemImage: "plus")
            }
            .disabled(service.connection != .connected || service.isBusy)
        }
    }

    private func resolvedActiveOn(_ k: SavedKey) -> [String] {
        SavedKey.resolvedActiveInterfaces(for: k, in: service.savedKeys, status: service.status)
    }

    private func keyIcon(_ k: SavedKey) -> some View {
        let active = resolvedActiveOn(k)
        return Image(systemName: active.isEmpty ? "doc.text" : "checkmark.seal.fill")
            .foregroundStyle(active.isEmpty ? Color.secondary : Color.green)
            .frame(width: 18)
    }

    private func keyInfo(_ k: SavedKey) -> some View {
        let active = resolvedActiveOn(k)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(k.title).fontWeight(.medium)
                if active.isEmpty {
                    Text(L("Сохранена, не назначена"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                } else {
                    ForEach(active, id: \.self) { i in
                        Text(ifaceName(i))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.green.opacity(0.18), in: Capsule())
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                Text("\(k.endpoint)  ·  \(k.address)").fixedSize()
                VStack(alignment: .leading, spacing: 1) {
                    Text(k.endpoint)
                    Text(k.address)
                }
            }
            .font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func keyActions(_ k: SavedKey) -> some View {
        let vpns = service.status?.vpns ?? []
        let active = resolvedActiveOn(k)
        ForEach(vpns) { t in
            Button("→ \(t.role.lowercased())") { confirmUse = PendingUse(key: k, iface: t.id) }
                .disabled(active.contains(t.id))
        }
        Button {
            if !active.isEmpty {
                confirmDeleteAssigned = k
            } else {
                confirmDelete = k
            }
        } label: {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .help(L("Удалить с Wi‑Fi роутера"))
    }

    // MARK: Helpers

    private func isPrimary(_ iface: String?) -> Bool {
        guard let iface else { return false }
        return service.status?.vpns.first?.id == iface
    }

    private func readConfig(_ url: URL) {
        readError = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let text = AWGConfig.decodeText(from: data) else {
            readError = L("Не удалось прочитать файл.")
            return
        }
        let cfg = AWGConfig.parse(text)
        guard cfg.isComplete else {
            readError = L("Это не похоже на конфиг AmneziaWG: \(cfg.problems.joined(separator: ", ")).")
            return
        }
        pending = PendingImport(config: cfg, name: url.lastPathComponent)
    }

    private func rows(for c: AWGConfig, file: String) -> [(String, String)] {
        var r: [(String, String)] = [
            (L("Файл"), file),
            (L("Сервер"), c.endpoint),
            (L("Адрес в VPN"), c.address),
        ]
        if !c.paramsSummary.isEmpty {
            r.append((L("Параметры AWG"), c.paramsSummary))
        }
        r.append((L("Ключи"), c.keysSummary))
        return r
    }

    private func ifaceName(_ i: String) -> String {
        if let t = service.status?.vpns.first(where: { $0.id == i }) {
            return t.role.lowercased()
        }
        return i
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).textSelection(.enabled).multilineTextAlignment(.trailing)
        }
        .font(.callout)
    }
}

private struct ConfirmDeleteAssignedKeySheet: View {
    let key: SavedKey
    let assignment: SavedKey.SlotAssignment
    let replacements: [SavedKey]
    let ifaceLabel: (String) -> String
    let confirm: (SavedKey?) -> Void
    let cancel: () -> Void

    @State private var selectedReplacementID: String = ""

    private var selectedReplacement: SavedKey? {
        replacements.first { $0.file == selectedReplacementID }
    }

    private var slotDescription: String {
        assignment.assignedIfaces.map { iface in
            let role = ifaceLabel(iface)
            return assignment.activeSlotIfaces.contains(iface)
                ? "\(role) (\(iface), активный)"
                : "\(role) (\(iface), запасной)"
        }.joined(separator: ", ")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label {
                        Text(
                            assignment.hasActiveSlot
                                ? L("Конфигурация сейчас используется на активном VPN.")
                                : L("Конфигурация назначена на запасной VPN-слот.")
                        )
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }

                    LabeledContent(L("Конфигурация"), value: key.title)
                    LabeledContent(L("Назначена на слот"), value: slotDescription)

                    Text(
                        selectedReplacement == nil
                            ? L("После подтверждения конфигурация будет снята со слота \(slotDescription), ключ и пир на интерфейсе будут очищены, а файл конфигурации удалён с Wi‑Fi роутера.")
                            : L("Перед удалением слот \(slotDescription) будет переключён на выбранную конфигурацию, а затем файл «\(key.title)» будет удалён с Wi‑Fi роутера.")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                if !replacements.isEmpty {
                    Section(L("Замена на слоте")) {
                        Picker(L("После снятия поставить"), selection: $selectedReplacementID) {
                            Text(L("Не заменять (снять со слота)")).tag("")
                            ForEach(replacements) { candidate in
                                Text("\(candidate.title) (\(candidate.endpoint))").tag(candidate.file)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("Удалить конфигурацию?"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена"), action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        selectedReplacement == nil ? L("Снять и удалить") : L("Заменить и удалить"),
                        role: .destructive
                    ) {
                        confirm(selectedReplacement)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 300)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }
}
