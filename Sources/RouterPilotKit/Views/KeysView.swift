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
    @State private var importHandoff = ImportSheetHandoff<PendingImport>()
    @State private var readTask: Task<Void, Never>?
    @State private var activeSheet: ActiveSheet?
    @State private var readError: String?
    @State private var confirmDelete: SavedKey?
    @State private var pendingSheetAction: (@MainActor () async -> Void)?
    @State private var loaded = false

    enum ActiveSheet: Identifiable {
        case confirmImport(PendingImport)
        case confirmUse(PendingUse)
        case confirmDeleteAssigned(SavedKey)

        var id: String {
            switch self {
            case .confirmImport(let p): return "import-\(p.id.uuidString)"
            case .confirmUse(let c): return "use-\(c.id.uuidString)"
            case .confirmDeleteAssigned(let k): return "delete-\(k.id)"
            }
        }
    }

    struct PendingImport: Identifiable {
        let id = UUID()
        let config: AWGConfig
        let name: String
        let mode: ImportMode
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
        ScrollViewReader { scrollProxy in
            ScrollView {
                ThemedGlassContainer(spacing: 16) {
                    VStack(alignment: .leading, spacing: 16) {
                    if let readError {
                        readErrorBanner(readError)
                            .id("keys.readError")
                    }

                    let mode = service.status?.vpnTabDisplayMode ?? .none
                    let tunnelIfaces = (service.status?.interfaces ?? []).filter { iface in
                        let p = iface.proto.lowercased()
                        return p == "pptp" || p == "l2tp" || (p == "none" && iface.error?.uppercased() == "NO_DEVICE")
                    }
                    let tunnelIDs = Set(tunnelIfaces.map(\.name))
                    let visibleVPNs = (service.status?.vpnTabCards ?? []).filter {
                        !tunnelIDs.contains($0.uciInterface ?? $0.id) && $0.type != .pptp && $0.type != .l2tp
                    }
                    let showXray = mode == .xray || mode == .mixed
                    let showAWG = (mode == .awg || mode == .mixed) && visibleVPNs.contains { $0.type.isAWGOrWireGuard }

                    AdaptiveStack {
                        if visibleVPNs.isEmpty && tunnelIfaces.isEmpty {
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
                            ForEach(tunnelIfaces) { iface in
                                TunnelVPNCard(iface: iface)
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
                    }
                    .pagePadding()
                }
            }
            .onChange(of: readError) { _, newValue in
                if newValue != nil {
                    withAnimation {
                        scrollProxy.scrollTo("keys.readError", anchor: .top)
                    }
                }
            }
        }
        .screenRefreshable()
        .task {
            if service.connection == .connected, !loaded {
                await service.loadKeys()
                await service.loadPackages()
                loaded = true
            }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, !loaded {
                Task {
                    await service.loadKeys()
                    await service.loadPackages()
                    loaded = true
                }
            }
        }
        .fileCopyImporter(
            isPresented: $importing,
            allowedContentTypes: FileImportContentTypes.awgConfig,
            onDismiss: {
                if let item = importHandoff.pickerDidDismiss(hasActiveSheet: activeSheet != nil) {
                    activeSheet = .confirmImport(item)
                }
            }
        ) { result in
            switch result {
            case .success(let url): readConfig(url)
            case .failure(let e):
                importHandoff.cancel()
                readError = e.localizedDescription
            }
        }
        .onDisappear {
            readTask?.cancel()
            readTask = nil
            importHandoff.cancel()
        }
        .sheet(item: $activeSheet, onDismiss: { runPendingSheetAction() }) { sheet in
            switch sheet {
            case .confirmImport(let p):
                switch p.mode {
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
                        let service = self.service
                        pendingSheetAction = { await service.applyKey(cfg, to: iface, originalName: name) }
                        activeSheet = nil
                    } cancel: { activeSheet = nil }
                case .store:
                    ConfirmKeySheet(
                        title: L("Сохранить конфигурацию на Wi‑Fi роутере?"),
                        rows: rows(for: p.config, file: p.name),
                        isPrimary: false,
                        action: L("Сохранить")
                    ) {
                        let cfg = p.config, name = p.name
                        let service = self.service
                        pendingSheetAction = { await service.saveKeyOnly(cfg, originalName: name) }
                        activeSheet = nil
                    } cancel: { activeSheet = nil }
                }
            case .confirmUse(let c):
                let vpn = L("\(ifaceName(c.iface)) VPN")
                ConfirmKeySheet(
                    title: L("Переключить \(vpn) на «\(c.key.title)»?"),
                    rows: [(L("Сервер"), c.key.endpoint), (L("Адрес в VPN"), c.key.address)],
                    isPrimary: isPrimary(c.iface),
                    vpnName: vpn,
                    action: L("Переключить")
                ) {
                    let k = c.key, i = c.iface
                    let service = self.service
                    pendingSheetAction = { await service.useKey(k, on: i) }
                    activeSheet = nil
                } cancel: { activeSheet = nil }
            case .confirmDeleteAssigned(let key):
                ConfirmDeleteAssignedKeySheet(
                    key: key,
                    assignment: key.slotAssignment(in: service.status),
                    replacements: key.replacementCandidates(in: service.savedKeys),
                    ifaceLabel: ifaceName
                ) { replacement in
                    let service = self.service
                    pendingSheetAction = { await service.deleteKey(key, replacement: replacement) }
                    activeSheet = nil
                } cancel: {
                    activeSheet = nil
                }
            }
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
    }

    private func readErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                readError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Закрыть"))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.75)
        )
    }

    private func runPendingSheetAction() {
        guard let action = pendingSheetAction else { return }
        pendingSheetAction = nil
        Task { await action() }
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
                row(L("Адрес в VPN"), t.address, sensitive: true)
            }
            row(L("Сервис"), t.handshakeText)
            if let hwid = service.xrayHWIDMasked, !hwid.isEmpty {
                row("HWID", hwid)
                    .privacySensitive()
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
                row(L("Сервер"), t.endpoint, sensitive: true)
                row(L("Адрес"), t.address, sensitive: true)
                row(L("Рукопожатие"), t.handshakeAge.map { L("\(Format.age($0)) назад") } ?? L("не было"))
            } else {
                Text(L("Не настроен")).foregroundStyle(.secondary)
            }
            HStack {
                Button {
                    importMode = .apply(t.id)
                    importHandoff.beginPick()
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
                importHandoff.beginPick()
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
                HStack(spacing: 4) {
                    Text(k.endpoint).sensitiveAddress(k.endpoint)
                    Text("·")
                    Text(k.address).sensitiveAddress(k.address)
                }
                .fixedSize()
                VStack(alignment: .leading, spacing: 1) {
                    Text(k.endpoint).sensitiveAddress(k.endpoint)
                    Text(k.address).sensitiveAddress(k.address)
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
            Button("→ \(t.role.lowercased())") { activeSheet = .confirmUse(PendingUse(key: k, iface: t.id)) }
                .disabled(active.contains(t.id))
        }
        Button {
            if !active.isEmpty {
                activeSheet = .confirmDeleteAssigned(k)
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
        readTask?.cancel()
        let selectedMode = importMode
        readTask = Task { @MainActor in
            defer { readTask = nil }
            let data: Data
            do {
                data = try await ImportedFileReader.readData(
                    from: url,
                    maxBytes: ImportedFileReader.maxConfigBytes
                )
            } catch is CancellationError {
                return
            } catch {
                importHandoff.cancel()
                readError = error.localizedDescription
                return
            }
            guard !Task.isCancelled else { return }
            guard let text = AWGConfig.decodeText(from: data) else {
                importHandoff.cancel()
                readError = L("Не удалось прочитать файл.")
                return
            }
            let cfg = AWGConfig.parse(text)
            guard cfg.isComplete else {
                importHandoff.cancel()
                readError = L("Это не похоже на конфиг AmneziaWG: \(cfg.problems.joined(separator: ", ")).")
                return
            }
            let item = PendingImport(config: cfg, name: url.lastPathComponent, mode: selectedMode)
            if let ready = importHandoff.deliver(item, hasActiveSheet: activeSheet != nil) {
                activeSheet = .confirmImport(ready)
            }
        }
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

    private func row(_ k: String, _ v: String, sensitive: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            if sensitive {
                Text(v).multilineTextAlignment(.trailing).sensitiveAddress(v)
            } else {
                Text(v).textSelection(.enabled).multilineTextAlignment(.trailing)
            }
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

    @AppStorage(AddressPrivacy.storageKey) private var hideAddresses = false
    @State private var selectedReplacementID: String = ""

    private var selectedReplacement: SavedKey? {
        replacements.first { $0.file == selectedReplacementID }
    }

    private var slotDescription: String {
        assignment.assignedIfaces.map { iface in
            let role = ifaceLabel(iface)
            return assignment.activeSlotIfaces.contains(iface)
                ? L("\(role) (\(iface), активный)")
                : L("\(role) (\(iface), запасной)")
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
                                Text(hideAddresses ? candidate.title : "\(candidate.title) (\(candidate.endpoint))")
                                    .tag(candidate.file)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("Удалить конфигурацию?"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .inlineToolbarTitleAlignment()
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

private struct TunnelVPNCard: View {
    @Environment(RouterService.self) private var service
    let iface: NetworkInterfaceInfo

    @State private var isEditing = false
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var uplink = ""
    @State private var encryption: PPTPEncryptionMode = .required128
    @State private var autoGre = true
    @State private var confirmingDelete = false
    @State private var confirmingNetworkRestart = false
    @State private var localError: String?

    private var protoLower: String { iface.proto.lowercased() }
    private var isPPTP: Bool { protoLower == "pptp" }
    private var protoTitle: String {
        switch protoLower {
        case "pptp": return "PPTP VPN"
        case "l2tp": return "L2TP VPN"
        default: return "VPN"
        }
    }

    private var operationalState: InterfaceOperationalState? {
        service.status?.interfaceState(for: iface)
    }

    private var statusText: String {
        if iface.isUp {
            if let op = operationalState, op != .unknown {
                return op.title
            }
            return L("Подключён")
        }
        if let err = iface.errorDisplayText { return err }
        if iface.upState == false { return L("Отключён") }
        if !iface.isUpKnown { return L("Состояние неизвестно") }
        return L("Подключение…")
    }

    private var dotOK: Bool {
        if iface.isUp {
            if let op = operationalState { return op.isOk }
            return true
        }
        return false
    }

    private var dotNeutral: Bool {
        if iface.isUp {
            if let op = operationalState { return op.isNeutral }
            return false
        }
        return !iface.isUpKnown || iface.errorDisplayText == nil
    }

    private var statusTextColor: Color {
        if iface.isUp {
            return operationalState == .notAnswering ? .red : .primary
        }
        return iface.errorDisplayText != nil ? .red : .primary
    }

    private var needsNetworkRestartForProto: Bool {
        guard iface.error?.uppercased() == "NO_DEVICE" else { return false }
        let pkgName = isPPTP ? "ppp-mod-pptp" : "xl2tpd"
        return service.packageReports.first(where: { $0.name == pkgName })?.installed == true
    }

    private var missingPackageName: String? {
        guard !service.packageReports.isEmpty else { return nil }
        let pkgName = isPPTP ? "ppp-mod-pptp" : "xl2tpd"
        if service.packageReports.first(where: { $0.name == pkgName })?.installed == false {
            return pkgName
        }
        return nil
    }

    var body: some View {
        let uplinks = VPNUplinkOption.available(from: service.status?.interfaces ?? [], excluding: iface.name)
        Card(title: protoTitle, trailing: iface.name) {
            HStack(spacing: 8) {
                StatusDot(ok: dotOK, neutral: dotNeutral)
                Text(statusText)
                    .fontWeight(.medium)
                    .foregroundStyle(statusTextColor)
                Spacer()
            }

            if let missing = missingPackageName {
                VStack(alignment: .leading, spacing: 6) {
                    Label(L("Не установлен пакет протокола: \(missing)."), systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    if service.packageManager != "none" {
                        Button(L("Установить \(missing)")) {
                            Task { await service.installPackages([missing]) }
                        }
                        .font(.footnote.weight(.medium))
                        .disabled(service.connection != .connected || service.isBusy)
                    }
                }
            } else if needsNetworkRestartForProto {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Пакет протокола установлен, но netifd ещё не подхватил его. Перезапустите сеть роутера."))
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    Button(L("Перезапустить сеть")) {
                        confirmingNetworkRestart = true
                    }
                    .font(.footnote.weight(.medium))
                    .disabled(service.connection != .connected || service.isBusy)
                }
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 10) {
                    TextField(L("Сервер (IP или домен)"), text: $server)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif

                    TextField(L("Имя пользователя"), text: $username)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif

                    SecureField(L("Новый пароль (пусто — оставить прежний)"), text: $password)
                        .textFieldStyle(.roundedBorder)
                        .privacySensitive()

                    Picker(L("Подключение (аплинк)"), selection: $uplink) {
                        Text(L("Автоматически (основной маршрут)")).tag("")
                        ForEach(uplinks) { opt in
                            Text(opt.title).tag(opt.name)
                        }
                    }

                    if isPPTP {
                        Picker(L("Шифрование"), selection: $encryption) {
                            ForEach(PPTPEncryptionMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        Toggle(L("Разрешить GRE автоматически"), isOn: $autoGre)
                        Text(L("PPTP передаёт данные через протокол GRE. Приложение откроет его в файрволе для выбранного подключения. Выключайте, только если правила файрвола настраиваете сами или GRE уже разрешён."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if let localError {
                        Text(localError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    HStack {
                        Button(L("Отмена")) {
                            resetFields()
                            isEditing = false
                        }
                        .tint(.red)

                        Spacer()

                        Button(L("Сохранить")) {
                            Task { await saveEdits() }
                        }
                        .primaryActionButtonStyle()
                        .disabled(service.connection != .connected || service.isBusy)
                    }
                    .padding(.top, 4)
                }
            } else {
                if let ip = iface.ipAddress, !ip.isEmpty {
                    let cidr = InterfacesListView.formatCIDR(ip: ip, netmask: iface.netmask)
                    rowView(L("Адрес в VPN"), cidr, sensitive: true)
                }
                if let srv = iface.server, !srv.isEmpty {
                    rowView(L("Сервер"), srv, sensitive: true)
                }
                if let usr = iface.username, !usr.isEmpty {
                    rowView(L("Логин"), usr)
                        .privacySensitive()
                }
                let uplinkLabel = uplinks.first(where: { $0.name == iface.uplink })?.title
                    ?? (iface.uplink?.isEmpty == false ? iface.uplink! : L("Автоматически (основной маршрут)"))
                rowView(L("Подключение"), uplinkLabel)
                if isPPTP {
                    rowView(L("Шифрование"), PPTPEncryptionMode.from(pppdOptions: iface.pppdOptions).title)
                    rowView(L("Авто-GRE"), iface.autoGre ? L("Включено") : L("Выключено"))
                }

                HStack(spacing: 10) {
                    Button {
                        Task {
                            if iface.isUp {
                                await service.ifaceDown(iface.name)
                            } else {
                                await service.ifaceUp(iface.name)
                            }
                        }
                    } label: {
                        Label(
                            iface.isUp ? L("Выключить") : L("Включить"),
                            systemImage: iface.isUp ? "pause.circle" : "play.circle"
                        )
                    }

                    Button {
                        resetFields()
                        isEditing = true
                    } label: {
                        Label(L("Редактировать"), systemImage: "pencil")
                    }

                    Spacer()

                    Button(role: .destructive) {
                        confirmingDelete = true
                    } label: {
                        Label(L("Удалить"), systemImage: "trash")
                    }
                }
                .disabled(service.connection != .connected || service.isBusy)
                .padding(.top, 4)
            }
        }
        .onAppear { resetFields() }
        .confirmationDialog(
            L("Удалить интерфейс \(iface.name)?"),
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button(L("Удалить"), role: .destructive) {
                Task { await service.ifaceDelete(iface.name) }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(L("Конфигурация интерфейса, маршрут аплинка и правило GRE будут удалены."))
        }
        .confirmationDialog(
            L("Перезапустить сеть роутера?"),
            isPresented: $confirmingNetworkRestart,
            titleVisibility: .visible
        ) {
            Button(L("Перезапустить сеть"), role: .destructive) {
                Task { await service.restartNetwork() }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(L("Соединение с роутером кратковременно прервётся на несколько секунд, пока netifd перезапускает интерфейсы."))
        }
    }

    private func rowView(_ label: String, _ value: String, sensitive: Bool = false) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            if sensitive {
                Text(value).sensitiveAddress(value)
            } else {
                Text(value).textSelection(.enabled)
            }
        }
        .font(.callout)
    }

    private func resetFields() {
        server = iface.server ?? ""
        username = iface.username ?? ""
        password = ""
        uplink = iface.uplink ?? ""
        encryption = PPTPEncryptionMode.from(pppdOptions: iface.pppdOptions)
        autoGre = iface.autoGre
        localError = nil
    }

    private func saveEdits() async {
        let srv = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let usr = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if srv.isEmpty {
            localError = L("Укажите адрес или домен сервера.")
            return
        }
        if usr.isEmpty {
            localError = L("Укажите имя пользователя.")
            return
        }
        localError = nil
        var params: [String: String] = [
            "proto": protoLower,
            "server": srv,
            "username": usr,
            "uplink": uplink,
        ]
        if !password.isEmpty {
            params["password"] = password
        }
        if isPPTP {
            params["pppd_options"] = encryption.pppdOptions
            params["auto_gre"] = autoGre ? "1" : "0"
        }
        let ok = await service.ifaceSet(iface.name, params: params)
        if ok {
            password = ""
            isEditing = false
        }
    }
}
