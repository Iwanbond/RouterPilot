import SwiftUI

public struct InterfacesListView: View {
    @Environment(RouterService.self) private var service
    @State private var expandedInterfaceID: String?
    @State private var editingTarget: InterfaceEditTarget?
    @State private var loadingInterfaceName: String?
    @State private var editingVPN: VPNTarget?
    @State private var restartingIface: String?

    struct InterfaceEditTarget: Identifiable {
        let id = UUID()
        let interface: NetworkInterfaceInfo
        let liveSeed: InterfaceEditorSeed
    }

    struct VPNTarget: Identifiable {
        let id: String
    }
    @State private var confirmingDown: NetworkInterfaceInfo?
    @State private var confirmingDelete: NetworkInterfaceInfo?
    @State private var showingCreateInterface = false
    @State private var pendingCreateAction: (@MainActor () async -> Void)?
    @State private var pendingEditAction: (@MainActor () async -> Void)?

    public init() {}

    private var interfaces: [NetworkInterfaceInfo] {
        service.status?.interfaces ?? []
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if service.status == nil && service.connection != .connected {
                    PagePlaceholder(icon: "rectangle.stack")
                } else if interfaces.isEmpty && service.isLoadingInterfaces {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(L("Загрузка интерфейсов…"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(40)
                } else if interfaces.isEmpty {
                    emptyState
                } else {
                    interfacesList
                }
            }
            .pagePadding()
        }
        .screenRefreshable()
        .loadWhenConnected {
            if service.status == nil {
                await service.refresh()
            } else {
                await service.loadInterfaces()
            }
        }
        .sheet(item: $editingTarget, onDismiss: {
            editingTarget = nil
            if let action = pendingEditAction {
                pendingEditAction = nil
                Task { @MainActor in
                    await action()
                }
            }
        }) { target in
            InterfaceEditView(
                interface: target.interface,
                liveSeed: target.liveSeed,
                onDismiss: {
                    editingTarget = nil
                },
                onSaveAction: { action in
                    pendingEditAction = action
                    editingTarget = nil
                }
            )
        }
        .onChange(of: service.connection) { _, newValue in
            if case .connected = newValue { return }
            editingTarget = nil
            loadingInterfaceName = nil
        }
        .onDisappear {
            loadingInterfaceName = nil
        }
        .sheet(item: $editingVPN) { vpn in
            VPNEditView(vpn: vpn.id)
        }
        .sheet(isPresented: $showingCreateInterface, onDismiss: {
            if let action = pendingCreateAction {
                pendingCreateAction = nil
                Task { @MainActor in
                    await action()
                }
            }
        }) {
            InterfaceCreateView { action in
                pendingCreateAction = action
                showingCreateInterface = false
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingCreateInterface = true
                } label: {
                    Label(L("Добавить интерфейс"), systemImage: "plus")
                }
                .disabled(service.connection != .connected || service.isBusy)
                .accessibilityIdentifier("interfaces.addButton")
            }
        }
    }

    @MainActor
    private func openInterfaceEditor(for iface: NetworkInterfaceInfo) async {
        guard loadingInterfaceName == nil,
              !service.interfaceEditIsLocked(iface.name),
              service.commandDialog() == nil,
              service.pendingActionFailure == nil else { return }
        loadingInterfaceName = iface.name
        defer { loadingInterfaceName = nil }
        guard let live = await service.readLiveInterface(router: service.host, port: iface.name) else {
            if service.connection == .connected {
                service.reportInterfaceLiveLoadError(port: iface.name)
            }
            return
        }
        guard !Task.isCancelled, !service.interfaceEditIsLocked(iface.name) else { return }
        if let lastTransition = service.lastAlertTransitionAt {
            let remaining = CommandDialog.switchGapInterval - Date().timeIntervalSince(lastTransition)
            if remaining > 0.005 {
                try? await Task.sleep(for: .milliseconds(Int((remaining * 1000).rounded(.up))))
            }
        }
        guard !Task.isCancelled,
              !service.interfaceEditIsLocked(iface.name),
              service.commandDialog() == nil,
              service.pendingActionFailure == nil else { return }
        editingTarget = InterfaceEditTarget(interface: iface, liveSeed: InterfaceEditorSeed(live: live))
    }

    private var emptyState: some View {
        ContentUnavailableView(
            L("Интерфейсы не найдены"),
            systemImage: "rectangle.stack",
            description: Text(service.connection == .connected ? L("Wi‑Fi Роутер не сообщил о сетевых интерфейсах.") : PagePlaceholder.connectHint)
        )
        .padding(40)
    }

    private var interfacesList: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(InterfaceKind.allCases, id: \.self) { kind in
                let items = interfaces.filter { $0.kind == kind }
                if !items.isEmpty {
                    Card(title: kind.sectionTitle) {
                        VStack(spacing: 12) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, iface in
                                VStack(spacing: 12) {
                                    if index > 0 {
                                        Divider()
                                    }
                                    interfaceItemView(iface)
                                }
                            }
                        }
                    }
                }
            }
        }
        .reservedIconWidth()
    }

    @ViewBuilder
    private func interfaceItemView(_ iface: NetworkInterfaceInfo) -> some View {
        let isConfirmingDown = Binding<Bool>(
            get: { confirmingDown?.name == iface.name },
            set: { if !$0 && confirmingDown?.name == iface.name { confirmingDown = nil } }
        )
        let isConfirmingDelete = Binding<Bool>(
            get: { confirmingDelete?.name == iface.name },
            set: { if !$0 && confirmingDelete?.name == iface.name { confirmingDelete = nil } }
        )

        let isRoutingVPN = iface.kind == .vpn && (
            iface.protection.isDefaultGateway ||
            service.status?.shownVPN?.id == iface.name ||
            service.status?.activePath == iface.name ||
            service.settings?.mode == .full
        )
        let stopMessage = isRoutingVPN
            ? L("Трафик будет переключён на провайдера. Соединение через этот интерфейс будет разорвано.")
            : L("Соединение через этот интерфейс будет разорвано.")

        expandableRowContent(iface)
            .contextMenu { contextMenuItems(for: iface) }
        .confirmationDialog(
            L("Остановить интерфейс \(iface.name)?"),
            isPresented: isConfirmingDown,
            titleVisibility: .visible
        ) {
            Button(L("Остановить интерфейс"), role: .destructive) {
                Task {
                    await service.ifaceDown(iface.name)
                }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(stopMessage)
        }
        .confirmationDialog(
            L("Удалить интерфейс \(iface.name)?"),
            isPresented: isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button(L("Удалить интерфейс"), role: .destructive) {
                Task {
                    await service.ifaceDelete(iface.name)
                }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(L("Конфигурация интерфейса будет безвозвратно удалена."))
        }
    }

    @ViewBuilder
    private func expandableRowContent(_ iface: NetworkInterfaceInfo) -> some View {
        let isExpanded = expandedInterfaceID == iface.id
        VStack(alignment: .leading, spacing: 8) {
            // Keep expandedDetails outside the expand/collapse Button so «Редактировать интерфейс»
            // is never a Button nested inside another Button (#26).
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expandedInterfaceID == iface.id {
                        expandedInterfaceID = nil
                    } else {
                        expandedInterfaceID = iface.id
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    interfaceRowHeader(iface, isExpanded: isExpanded)
                    if !isExpanded {
                        collapsedSummary(iface)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                expandedDetails(for: iface)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func interfaceRowHeader(_ iface: NetworkInterfaceInfo, isExpanded: Bool) -> some View {
        let isRestarting = restartingIface == iface.name
        let state = service.status?.interfaceState(for: iface) ?? iface.offlineState
        HStack(alignment: .center, spacing: 8) {
            if let mark = service.interfaceApplyMark(for: iface.name) {
                switch mark {
                case .spinning:
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(L("Выполняю…"))
                case .ready:
                    Text(L("Готово"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                case .failed(let message):
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .accessibilityLabel(message)
                }
            } else if isRestarting {
                ProgressView()
                    .controlSize(.small)
            } else if state == .notAnswering {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .accessibilityLabel(state.title)
            } else {
                StatusDot(ok: state.isOk, neutral: state.isNeutral)
                    .accessibilityLabel(state.title)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(iface.name)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    if let dev = iface.device, !dev.isEmpty, dev != iface.name {
                        Text("\(dev) · \(iface.displayProtocolTitle)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(iface.displayProtocolTitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if iface.isStale {
                        Text(L("данные устарели"))
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.quaternary))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(state.title)
                    .font(.caption)
                    .foregroundStyle(stateColor(for: state))
                if case .failed(let message) = service.interfaceApplyMark(for: iface.name) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Spacer()

            protectionBadges(for: iface)

            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
    }

    private func stateColor(for state: InterfaceOperationalState) -> Color {
        switch state {
        case .working: return .secondary
        case .stopped: return .secondary
        case .notAnswering: return .red
        case .checking: return .orange
        case .unknown: return .secondary
        }
    }

    @ViewBuilder
    private func collapsedSummary(_ iface: NetworkInterfaceInfo) -> some View {
        let allInterfaces = service.status?.interfaces ?? []
        VStack(alignment: .leading, spacing: 4) {
            if let cfgError = iface.configurationError(among: allInterfaces) {
                Label(cfgError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if !iface.isUp, let errText = iface.errorDisplayText {
                Text(errText)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if let ip = iface.ipAddress, !ip.isEmpty {
                let formatted = Self.formatCIDR(ip: ip, netmask: iface.netmask)
                let label = iface.kind == .vpn ? L("Адрес в VPN:") : L("IP:")
                HStack(spacing: 4) {
                    Text(label)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(formatted)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .sensitiveAddress(formatted)
                }
            } else if iface.hasMissingRuntimeAddress {
                let label = iface.kind == .vpn ? L("Адрес в VPN:") : L("IP:")
                HStack(spacing: 4) {
                    Text(label)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(L("Адрес не получен"))
                        .font(.footnote)
                        .foregroundStyle(!(iface.uciIpAddress ?? "").isEmpty ? .red : .orange)
                }
            }

            if iface.rxBytes != nil || iface.txBytes != nil {
                let rx = iface.rxBytes.map { Format.bytes($0) } ?? Format.bytes(0)
                let tx = iface.txBytes.map { Format.bytes($0) } ?? Format.bytes(0)
                HStack(spacing: 4) {
                    Text(L("Трафик:"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("↓ \(rx)  ↑ \(tx)")
                        .font(.footnote)
                        .foregroundStyle(.primary)
                }
            }
        }
    }

    @ViewBuilder
    private func expandedDetails(for iface: NetworkInterfaceInfo) -> some View {
        let allInterfaces = service.status?.interfaces ?? []
        VStack(alignment: .leading, spacing: 6) {
            if let cfgError = iface.configurationError(among: allInterfaces) {
                Label(cfgError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if !iface.isUp, let errText = iface.errorDisplayText {
                Text(errText)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if let ip = iface.ipAddress, !ip.isEmpty {
                let formatted = Self.formatCIDR(ip: ip, netmask: iface.netmask)
                let label = iface.kind == .vpn ? L("Адрес в VPN") : L("IP-адрес")
                InfoRow(label, formatted, monospaced: true, sensitive: true)
            } else if iface.hasMissingRuntimeAddress {
                let label = iface.kind == .vpn ? L("Адрес в VPN") : L("IP-адрес")
                InfoRow(label, L("Адрес не получен"))
            }
            if let gw = iface.gateway, !gw.isEmpty {
                InfoRow(L("Шлюз"), gw, monospaced: true, sensitive: true)
            }
            if !iface.dnsServers.isEmpty {
                InfoRow("DNS", iface.dnsServers.joined(separator: ", "), monospaced: true, sensitive: true)
            }
            if iface.rxBytes != nil || iface.txBytes != nil {
                let rx = iface.rxBytes.map { Format.bytes($0) } ?? Format.bytes(0)
                let tx = iface.txBytes.map { Format.bytes($0) } ?? Format.bytes(0)
                InfoRow(L("Трафик"), "↓ \(rx)  ↑ \(tx)")
            }
            if let uptime = iface.uptime, uptime > 0 {
                InfoRow(L("Время работы"), Format.age(Int(uptime)))
            }
            if let zone = iface.zone, !zone.isEmpty {
                InfoRow(L("Зона"), zone)
            }
            if iface.isStale {
                InfoRow(L("Состояние данных"), L("данные устарели"))
            }

            expandedActionButtons(for: iface)
            .padding(.top, 4)
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private func protectionBadges(for iface: NetworkInterfaceInfo) -> some View {
        HStack(spacing: 4) {
            if iface.protection.isActiveSession {
                badge(L("SSH-сессия"), color: .orange)
            }
            if iface.protection.isDefaultGateway {
                badge(L("Шлюз"), color: .blue)
            }
            if iface.protection.isSystemCore {
                badge(L("Система"), color: .secondary)
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    public static func isExpandableRow(_ iface: NetworkInterfaceInfo) -> Bool {
        true
    }

    public static func expandedActions(for iface: NetworkInterfaceInfo, statusConfirmed: Bool = true) -> [InterfaceAction] {
        iface.availableActions(statusConfirmed: statusConfirmed)
    }

    @ViewBuilder
    private func expandedActionButtons(for iface: NetworkInterfaceInfo) -> some View {
        let actions = Self.expandedActions(for: iface, statusConfirmed: service.status != nil)

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                actionButtonsContent(for: iface, actions: actions, compact: false, fillWidth: false)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)

            HStack(spacing: 6) {
                actionButtonsContent(for: iface, actions: actions, compact: true, fillWidth: false)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)

            VStack(alignment: .trailing, spacing: 6) {
                actionButtonsContent(for: iface, actions: actions, compact: false, fillWidth: true)
            }
        }
    }

    @ViewBuilder
    private func actionButtonsContent(
        for iface: NetworkInterfaceInfo,
        actions: [InterfaceAction],
        compact: Bool,
        fillWidth: Bool
    ) -> some View {
        let restartDisabled = Self.isStartRestartDisabled(
            iface: iface,
            restartingName: restartingIface,
            isBusy: service.isBusy,
            editLocked: service.interfaceEditIsLocked(iface.name)
        )
        let stopDisabled = Self.isStopDisabled(
            iface: iface,
            isBusy: service.isBusy,
            editLocked: service.interfaceEditIsLocked(iface.name)
        )

        if actions.contains(.editInterface) {
            editActionButton(
                for: iface,
                title: L("Изменить"),
                compact: compact,
                fillWidth: fillWidth
            )
            .fixedSize(horizontal: !fillWidth, vertical: true)
        }

        if actions.contains(.editVPN) {
            editVPNActionButton(
                for: iface,
                compact: compact,
                fillWidth: fillWidth
            )
            .fixedSize(horizontal: !fillWidth, vertical: true)
        }

        if actions.contains(.restart) {
            restartActionButton(
                for: iface,
                showStart: false,
                title: compact ? L("Перезапуск") : L("Перезапустить"),
                disabled: restartDisabled,
                compact: compact,
                fillWidth: fillWidth
            )
            .fixedSize(horizontal: !fillWidth, vertical: true)
        } else if actions.contains(.start) {
            restartActionButton(
                for: iface,
                showStart: true,
                title: L("Запустить"),
                disabled: restartDisabled,
                compact: compact,
                fillWidth: fillWidth
            )
            .fixedSize(horizontal: !fillWidth, vertical: true)
        }

        if actions.contains(.stop) {
            stopActionButton(
                for: iface,
                title: compact ? L("Стоп") : L("Остановить"),
                disabled: stopDisabled,
                compact: compact,
                fillWidth: fillWidth
            )
            .fixedSize(horizontal: !fillWidth, vertical: true)
        }

        if actions.contains(.delete) {
            deleteActionButton(
                for: iface,
                compact: compact,
                fillWidth: fillWidth
            )
            .fixedSize(horizontal: !fillWidth, vertical: true)
        }
    }

    @ViewBuilder
    private func editVPNActionButton(
        for iface: NetworkInterfaceInfo,
        compact: Bool,
        fillWidth: Bool = false
    ) -> some View {
        Button {
            editingVPN = VPNTarget(id: iface.name)
        } label: {
            Label(L("Изменить VPN"), systemImage: "gearshape")
                .lineLimit(1)
                .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
                .frame(maxWidth: fillWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .accessibilityLabel(L("Изменить VPN"))
        .disabled(service.interfaceEditIsLocked(iface.name))
    }

    @ViewBuilder
    private func deleteActionButton(
        for iface: NetworkInterfaceInfo,
        compact: Bool,
        fillWidth: Bool = false
    ) -> some View {
        Button(role: .destructive) {
            confirmingDelete = iface
        } label: {
            Label(L("Удалить"), systemImage: "trash")
                .lineLimit(1)
                .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
                .frame(maxWidth: fillWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .tint(.red)
        .accessibilityLabel(L("Удалить интерфейс"))
        .disabled(service.isBusy || service.interfaceEditIsLocked(iface.name))
    }

    @ViewBuilder
    private func editActionButton(
        for iface: NetworkInterfaceInfo,
        title: String,
        compact: Bool,
        fillWidth: Bool = false
    ) -> some View {
        Button {
            Task { await openInterfaceEditor(for: iface) }
        } label: {
            Group {
                if loadingInterfaceName == iface.name {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(L("Загрузка…"))
                            .lineLimit(1)
                    }
                } else {
                    Label(title, systemImage: "pencil")
                        .lineLimit(1)
                }
            }
            .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
            .frame(maxWidth: fillWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .accessibilityLabel(L("Редактировать интерфейс"))
        .disabled(service.interfaceEditIsLocked(iface.name) || loadingInterfaceName != nil)
    }

    @ViewBuilder
    private func restartActionButton(
        for iface: NetworkInterfaceInfo,
        showStart: Bool,
        title: String,
        disabled: Bool,
        compact: Bool,
        fillWidth: Bool = false
    ) -> some View {
        Button {
            Task { await restartOrStartInterface(iface) }
        } label: {
            Label(
                title,
                systemImage: showStart ? "play.circle" : "arrow.clockwise"
            )
            .lineLimit(1)
            .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
            .frame(maxWidth: fillWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .tint(.yellow)
        .accessibilityLabel(showStart ? L("Запустить интерфейс") : L("Перезапустить интерфейс"))
        .disabled(disabled)
    }

    @ViewBuilder
    private func stopActionButton(
        for iface: NetworkInterfaceInfo,
        title: String,
        disabled: Bool,
        compact: Bool,
        fillWidth: Bool = false
    ) -> some View {
        Button {
            confirmingDown = iface
        } label: {
            Label(title, systemImage: "stop.circle")
                .lineLimit(1)
                .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
                .frame(maxWidth: fillWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .tint(.red)
        .accessibilityLabel(L("Остановить интерфейс"))
        .disabled(disabled)
    }

    private func restartOrStartInterface(_ iface: NetworkInterfaceInfo) async {
        let msg = iface.isUp
            ? L("Интерфейс \(iface.name) будет перезапущен.")
            : L("Интерфейс \(iface.name) будет запущен.")
        guard await service.askToApply(description: msg) else { return }
        restartingIface = iface.name
        await service.ifaceUp(iface.name)
        restartingIface = nil
    }

    static func isStartRestartDisabled(
        iface: NetworkInterfaceInfo,
        restartingName: String?,
        isBusy: Bool,
        editLocked: Bool
    ) -> Bool {
        restartingName != nil || isBusy || editLocked
    }

    static func isStopDisabled(
        iface: NetworkInterfaceInfo,
        isBusy: Bool,
        editLocked: Bool
    ) -> Bool {
        !iface.protection.canDown || iface.protection.isActiveSession || isBusy || editLocked
    }

    @ViewBuilder
    private func contextMenuItems(for iface: NetworkInterfaceInfo) -> some View {
        if service.status == nil {
            Text(L("Состояние интерфейса не подтверждено"))
        }

        if iface.upState == false {
            Button {
                Task { await restartOrStartInterface(iface) }
            } label: {
                Label(L("Запустить интерфейс"), systemImage: "play.circle")
            }
            .disabled(Self.isStartRestartDisabled(
                iface: iface,
                restartingName: restartingIface,
                isBusy: service.isBusy,
                editLocked: service.interfaceEditIsLocked(iface.name)
            ))
        } else {
            Button {
                Task { await restartOrStartInterface(iface) }
            } label: {
                Label(L("Перезапустить интерфейс"), systemImage: "arrow.clockwise")
            }
            .disabled(Self.isStartRestartDisabled(
                iface: iface,
                restartingName: restartingIface,
                isBusy: service.isBusy,
                editLocked: service.interfaceEditIsLocked(iface.name)
            ))

            Button {
                confirmingDown = iface
            } label: {
                Label(L("Остановить интерфейс"), systemImage: "stop.circle")
            }
            .disabled(Self.isStopDisabled(
                iface: iface,
                isBusy: service.isBusy,
                editLocked: service.interfaceEditIsLocked(iface.name)
            ))
        }

        Button {
            Task { await openInterfaceEditor(for: iface) }
        } label: {
            Label(L("Редактировать интерфейс"), systemImage: "pencil")
        }
        .disabled(service.interfaceEditIsLocked(iface.name) || loadingInterfaceName != nil)

        if iface.kind == .vpn {
            Button {
                editingVPN = VPNTarget(id: iface.name)
            } label: {
                Label(L("Редактировать VPN"), systemImage: "gearshape")
            }
        }

        Button(role: .destructive) {
            confirmingDelete = iface
        } label: {
            Label(L("Удалить интерфейс"), systemImage: "trash")
        }
        .disabled(!iface.protection.canDelete || iface.protection.isActiveSession || iface.upState != false)
    }

    /// Standardizes IP address formatting to consistent CIDR `/prefix` notation.
    public static func formatCIDR(ip: String, netmask: String?) -> String {
        let trimmedIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIP.isEmpty else { return "" }
        if trimmedIP.contains("/") {
            return trimmedIP
        }
        guard let nm = netmask?.trimmingCharacters(in: .whitespacesAndNewlines), !nm.isEmpty else {
            return trimmedIP
        }
        if let prefix = Int(nm.hasPrefix("/") ? String(nm.dropFirst()) : nm), (0...128).contains(prefix) {
            return "\(trimmedIP)/\(prefix)"
        }
        let parts = nm.split(separator: ".")
        if parts.count == 4 {
            var bits = 0
            for part in parts {
                guard let byte = UInt8(part) else { return "\(trimmedIP) / \(nm)" }
                bits += byte.nonzeroBitCount
            }
            return "\(trimmedIP)/\(bits)"
        }
        return "\(trimmedIP) / \(nm)"
    }
}
