import SwiftUI

/// Collapsible Xray subscription card for the VPN tab: title from `profile-title`,
/// last update timestamp, manual refresh, server list with protocol summary,
/// and Cancel/Save confirmation before applying via Safe Apply.
struct XraySubscriptionCard: View {
    @Environment(RouterService.self) private var service
    let interfaceName: String
    let vpnStatus: VPNStatus

    @State private var expanded = true
    @State private var pendingProfileID: String?
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var showingAddSheet = false
    @State private var newURLText = ""
    @State private var xrayFixAudit: XrayParameterAudit?
    @State private var pendingProfileForFix: XrayProfile?
    @State private var pendingXrayFixAction: (@MainActor () async -> Void)?
    @State private var advancedExpanded = false
    @State private var customUserAgent = XraySubscriptionFetch.defaultUserAgent

    private var subscription: XraySubscription? {
        service.xraySubscriptions[interfaceName]
    }

    private var activeName: String? {
        service.activeXrayProfileName(for: interfaceName)
    }

    private var hasSavedURL: Bool {
        service.hasXraySubscription(for: interfaceName)
    }

    var body: some View {
        Card(title: subscription?.title ?? L("Подписка Xray"), trailing: interfaceName) {
            if !hasSavedURL && subscription == nil {
                emptySubscriptionView
            } else {
                subscriptionContentView
            }
        }
        .task(id: interfaceName) {
            await service.loadXrayHWID()
            await service.loadXrayUserAgent()
            customUserAgent = service.xrayUserAgent
            await autoRefreshIfNeeded()
        }
        .sheet(isPresented: $showingAddSheet) {
            addSubscriptionSheet
        }
        .sheet(item: $xrayFixAudit, onDismiss: {
            guard let action = pendingXrayFixAction else { return }
            pendingXrayFixAction = nil
            Task { await action() }
        }) { audit in
            XrayParameterFixSheet(
                audit: audit,
                onCancel: {
                    xrayFixAudit = nil
                    pendingProfileForFix = nil
                },
                onApply: { proposed in
                    let profile = pendingProfileForFix
                    xrayFixAudit = nil
                    pendingProfileForFix = nil
                    guard let profile else { return }
                    let service = self.service
                    let interfaceName = self.interfaceName
                    pendingXrayFixAction = {
                        await service.applyXrayProfile(
                            profile,
                            to: interfaceName,
                            repair: true,
                            ipAddress: proposed.ipaddr
                        )
                    }
                }
            )
        }
    }

    @ViewBuilder
    private var emptySubscriptionView: some View {
        Text(L("Подписка не добавлена"))
            .foregroundStyle(.secondary)
        Button {
            newURLText = ""
            customUserAgent = service.xrayUserAgent
            errorText = nil
            showingAddSheet = true
        } label: {
            Label(L("Добавить подписку"), systemImage: "plus.circle")
        }
        .disabled(service.connection != .connected || service.isBusy)
    }

    @ViewBuilder
    private var subscriptionContentView: some View {
        HStack(spacing: 12) {
            if let updated = service.lastXrayUpdateDate(for: interfaceName) {
                Text(L("Обновлено \(Format.age(max(0, Int(Date().timeIntervalSince(updated))))) назад"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(L("Список серверов не загружен"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await refresh() }
            } label: {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Label(L("Обновить"), systemImage: "arrow.clockwise")
                }
            }
            .disabled(isLoading || service.connection != .connected || service.isBusy)
        }

        if vpnStatus.serviceState == .stopped || vpnStatus.serviceState == .missing || !vpnStatus.present {
            Label(vpnStatus.handshakeText, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        }

        if let errorText {
            Text(errorText)
                .font(.caption)
                .foregroundStyle(.red)
        }

        if let sub = subscription {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(sub.profiles) { profile in
                        let isSelected = pendingProfileID == profile.id
                        let isCurrent = activeName == profile.displayName
                        Button {
                            pendingProfileID = profile.id
                        } label: {
                            HStack(spacing: 10) {
                                if let flag = profile.flag {
                                    Text(flag)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(profile.displayName)
                                            .fontWeight(isCurrent ? .semibold : .regular)
                                            .foregroundStyle(.primary)
                                        if isCurrent {
                                            Text(L("текущий"))
                                                .font(.caption2)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.green.opacity(0.15))
                                                .foregroundStyle(.green)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text(profile.protocolSummary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
                .padding(.top, 6)
            } label: {
                Text(L("Серверы (\(sub.profiles.count))"))
                    .fontWeight(.medium)
            }

            if let pendingID = pendingProfileID,
               let chosen = sub.profiles.first(where: { $0.id == pendingID }) {
                HStack {
                    Button(L("Отменить"), role: .cancel) {
                        pendingProfileID = nil
                    }
                    Spacer()
                    Button(L("Сохранить")) {
                        pendingProfileID = nil
                        Task {
                            let audit = await service.auditXrayForApply(interface: interfaceName)
                            if audit.needsCorrection {
                                pendingProfileForFix = chosen
                                xrayFixAudit = audit
                            } else {
                                await service.applyXrayProfile(chosen, to: interfaceName)
                            }
                        }
                    }
                    .primaryActionButtonStyle()
                    .disabled(service.connection != .connected || service.isBusy)
                }
                .padding(.top, 6)
            }
        }

        DisclosureGroup(L("Дополнительно"), isExpanded: $advancedExpanded) {
            userAgentFieldView
        }
    }

    @ViewBuilder
    private var userAgentFieldView: some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldLabel(L("User-Agent"))
            HStack(spacing: 8) {
                TextField("", text: $customUserAgent)
                    .inputField(.name)
                Button(L("Сбросить")) {
                    customUserAgent = XraySubscriptionFetch.defaultUserAgent
                }
                .disabled(customUserAgent == XraySubscriptionFetch.defaultUserAgent)
            }
            if !customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               XraySubscriptionFetch.validateUserAgent(customUserAgent) == nil {
                Text(L("Допустимы только печатные ASCII-символы (до 160), без кавычек и переносов строк."))
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                Text(L("По умолчанию: \(XraySubscriptionFetch.defaultUserAgent). Сохраняется на Wi‑Fi роутере и используется при обновлении подписки."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }

    private var addSubscriptionSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("Ссылка подписки (https://…)"), text: $newURLText)
                        .privacySensitive()
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    if let errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text(L("Подписка Xray"))
                }
                Section {
                    DisclosureGroup(L("Дополнительно"), isExpanded: $advancedExpanded) {
                        userAgentFieldView
                    }
                }
            }
            .navigationTitle(L("Добавить подписку"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .inlineToolbarTitleAlignment()
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена")) { showingAddSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Group {
                        if #available(iOS 26.0, macOS 26.0, *) {
                            Button(role: .confirm) {
                                Task {
                                    await fetchNewURL()
                                }
                            }
                        } else {
                            Button(L("Загрузить")) {
                                Task {
                                    await fetchNewURL()
                                }
                            }
                            .primaryActionButtonStyle()
                        }
                    }
                    .disabled(newURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
                }
            }
        }
    }

    private func autoRefreshIfNeeded() async {
        guard service.connection == .connected, hasSavedURL else { return }
        if subscription == nil {
            await refresh()
            return
        }
        if let hours = subscription?.updateIntervalHours, hours > 0,
           let last = service.lastXrayUpdateDate(for: interfaceName),
           Date().timeIntervalSince(last) >= TimeInterval(hours * 3600) {
            await refresh()
        }
    }

    private func refresh() async {
        errorText = nil
        isLoading = true
        defer { isLoading = false }
        do {
            _ = try await service.refreshXraySubscription(for: interfaceName, userAgent: customUserAgent)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func fetchNewURL() async {
        errorText = nil
        isLoading = true
        defer { isLoading = false }
        do {
            _ = try await service.fetchXraySubscription(url: newURLText, for: interfaceName, userAgent: customUserAgent)
            showingAddSheet = false
        } catch {
            errorText = error.localizedDescription
        }
    }
}
