import SwiftUI

public struct InterfaceEditView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isCompactWidth) private var compact
    @AppStorage(AddressPrivacy.storageKey) private var hideAddresses = false
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    public let interface: NetworkInterfaceInfo
    private let onDismiss: () -> Void
    private let onSaveAction: ((@escaping @MainActor () async -> Void) -> Void)?

    @State private var protoValue: String
    @State private var ipaddrValue: String
    @State private var netmaskValue: String
    @State private var gatewayValue: String
    @State private var usernameValue: String
    @State private var passwordValue: String
    @State private var passwordRevealed = false
    @State private var mtuValue: String
    @State private var enabledValue: Bool
    /// False while up/down has not been read from the router (#34).
    @State private var upStateKnown: Bool
    @State private var dnsAddresses: [String]
    @State private var dnsDraft = ""
    @State private var macaddrValue: String
    @State private var metricValue: String
    @State private var zoneValue: String
    @State private var mssfixValue: Bool
    @State private var dhcpEnabledValue: Bool
    @State private var dhcpStartValue: Int
    @State private var dhcpLimitValue: Int
    @State private var dhcpLeaseValue: String
    @State private var reqprefixValue: String
    @State private var broadcastValue: String
    @State private var ip6addrValue: String
    @State private var ip6gwValue: String
    @State private var ip6prefixValue: String

    private struct Baseline: Equatable {
        var proto: String
        var ipaddr: String
        var netmask: String
        var gateway: String
        var broadcast: String
        var ip6addr: String
        var ip6gw: String
        var ip6prefix: String
        var username: String
        var password: String
        var mtu: String
        var enabled: Bool
        var dns: String
        var macaddr: String
        var metric: String
        var zone: String
        var mssfix: Bool
        var reqprefix: String
        var dhcpEnabled: Bool
        var dhcpStart: Int
        var dhcpLimit: Int
        var dhcpLease: String
    }

    @State private var baseline: Baseline

    @State private var validationError: String?
    @State private var isSaving = false
    @State private var isClosing = false
    @State private var liveLoaded: Bool
    @State private var showProviderRequirements = false
    @State private var showOpenWrtAdvanced = false
    @State private var xrayFixAudit: XrayParameterAudit?
    @State private var pendingXrayFixAction: (@MainActor () async -> Void)?
    @State private var dangerousEditWarning: InterfaceEditWarningReport?

    public static let supportedProtocols: Set<String> = ["dhcp", "dhcpv6", "static", "pppoe"]
    /// Shown when this port carries the current SSH session. Apply does not send.
    public static var sessionCarryMessage: String { L("Этот интерфейс несёт текущую SSH-сессию. Изменить его нельзя.") }
    public var isSupportedProto: Bool { Self.supportedProtocols.contains(protoValue) }

    public var proto: String { protoValue }
    public var ipaddr: String { ipaddrValue }
    public var netmask: String { netmaskValue }
    public var gateway: String { gatewayValue }
    public var broadcast: String { broadcastValue }
    public var ip6addr: String { ip6addrValue }
    public var ip6gw: String { ip6gwValue }
    public var ip6prefix: String { ip6prefixValue }
    public var username: String { usernameValue }
    public var password: String { passwordValue }
    public var mtu: String { mtuValue }
    public var enabled: Bool { enabledValue }
    /// Space-joined `network.<if>.dns` value. The editor edits one address at a time.
    public var dns: String { Self.joinedDNSList(dnsAddresses) }
    /// Addresses in the order they will be saved.
    public var dnsAddressList: [String] { dnsAddresses }
    public static let maxDNSAddresses = 10
    public var macaddr: String { macaddrValue }
    public var metric: String { metricValue }
    public var zone: String { zoneValue }
    public var mssfix: Bool { mssfixValue }
    public var dhcpEnabled: Bool { dhcpEnabledValue }
    public var dhcpStart: Int { dhcpStartValue }
    public var dhcpLimit: Int { dhcpLimitValue }
    public var dhcpLease: String { dhcpLeaseValue }
    public var reqprefix: String { reqprefixValue }
    public var canSubmit: Bool { Self.canSubmitChanges(isSaving: isSaving, carriesSession: carriesSession, hasChanges: hasChanges, liveLoaded: liveLoaded) }

    public static func canSubmitChanges(isSaving: Bool, carriesSession: Bool, hasChanges: Bool, liveLoaded: Bool) -> Bool {
        !isSaving && !carriesSession && hasChanges && liveLoaded
    }

    private static func splitIPv4AndMask(ip raw: String, explicitMask: String?, fallbackMask: String) -> (ip: String, mask: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var outIP = trimmed
        var outMask = explicitMask?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                outIP = parts[0]
                if outMask.isEmpty {
                    if Self.isValidIPv4(parts[1]) {
                        outMask = parts[1]
                    } else if let prefix = Int(parts[1]), let calc = Self.cidrToNetmask(prefix) {
                        outMask = calc
                    }
                }
            }
        }
        if outMask.isEmpty {
            outMask = fallbackMask
        }
        return (outIP, outMask)
    }

    internal init(
        interface: NetworkInterfaceInfo,
        liveSeed: InterfaceEditorSeed,
        onDismiss: @escaping () -> Void = {},
        onSaveAction: ((@escaping @MainActor () async -> Void) -> Void)? = nil
    ) {
        let seedProto = liveSeed.proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let seedDNS = Self.splitDNSList(liveSeed.dns)
        let seedJoinedDNS = Self.joinedDNSList(seedDNS)
        let fallbackMask = interface.netmask ?? "255.255.255.0"
        let (seedIP, seedMask) = Self.splitIPv4AndMask(
            ip: liveSeed.ipaddr,
            explicitMask: liveSeed.netmask.isEmpty ? nil : liveSeed.netmask,
            fallbackMask: fallbackMask
        )
        let seedMtu = liveSeed.mtu.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedMtu = seedMtu.isEmpty ? (interface.kind == .vpn ? "1280" : "1500") : seedMtu
        let resolvedEnabled = liveSeed.upStateKnown ? liveSeed.enabled : interface.isUp
        let resolvedUpKnown = liveSeed.upStateKnown || interface.isUpKnown
        let resolvedZone = liveSeed.zone.isEmpty ? (interface.zone ?? "") : liveSeed.zone
        let resolvedReqprefix = liveSeed.reqprefix.isEmpty ? "auto" : liveSeed.reqprefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let seedGw = liveSeed.gateway.trimmingCharacters(in: .whitespacesAndNewlines)
        let seedBcast = liveSeed.broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
        let seedIp6 = liveSeed.ip6addr.trimmingCharacters(in: .whitespacesAndNewlines)
        let seedIp6gw = liveSeed.ip6gw.trimmingCharacters(in: .whitespacesAndNewlines)
        let seedIp6prefix = liveSeed.ip6prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let seedUser = liveSeed.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let seedMac = liveSeed.macaddr.trimmingCharacters(in: .whitespacesAndNewlines)
        let seedMetric = liveSeed.metric.trimmingCharacters(in: .whitespacesAndNewlines)

        self.interface = interface
        self.onDismiss = onDismiss
        self.onSaveAction = onSaveAction
        _liveLoaded = State(initialValue: true)
        _protoValue = State(initialValue: seedProto)
        _reqprefixValue = State(initialValue: resolvedReqprefix)
        _ipaddrValue = State(initialValue: seedIP)
        _netmaskValue = State(initialValue: seedMask)
        _gatewayValue = State(initialValue: seedGw)
        _broadcastValue = State(initialValue: seedBcast)
        _ip6addrValue = State(initialValue: seedIp6)
        _ip6gwValue = State(initialValue: seedIp6gw)
        _ip6prefixValue = State(initialValue: seedIp6prefix)
        _usernameValue = State(initialValue: seedUser)
        _passwordValue = State(initialValue: "")
        _mtuValue = State(initialValue: resolvedMtu)
        _enabledValue = State(initialValue: resolvedEnabled)
        _upStateKnown = State(initialValue: resolvedUpKnown)
        _dnsAddresses = State(initialValue: seedDNS)
        _macaddrValue = State(initialValue: seedMac)
        _metricValue = State(initialValue: seedMetric)
        _zoneValue = State(initialValue: resolvedZone)
        _mssfixValue = State(initialValue: liveSeed.mssfix)
        _dhcpEnabledValue = State(initialValue: true)
        _dhcpStartValue = State(initialValue: 100)
        _dhcpLimitValue = State(initialValue: 150)
        _dhcpLeaseValue = State(initialValue: "12h")
        _baseline = State(initialValue: Baseline(
            proto: seedProto,
            ipaddr: seedIP,
            netmask: seedMask,
            gateway: seedGw,
            broadcast: seedBcast,
            ip6addr: seedIp6,
            ip6gw: seedIp6gw,
            ip6prefix: seedIp6prefix,
            username: seedUser,
            password: "",
            mtu: resolvedMtu,
            enabled: resolvedEnabled,
            dns: seedJoinedDNS,
            macaddr: seedMac,
            metric: seedMetric,
            zone: resolvedZone,
            mssfix: liveSeed.mssfix,
            reqprefix: resolvedReqprefix,
            dhcpEnabled: true,
            dhcpStart: 100,
            dhcpLimit: 150,
            dhcpLease: "12h"
        ))
    }

    public init(
        interface: NetworkInterfaceInfo,
        proto: String? = nil,
        ipaddr: String? = nil,
        netmask: String? = nil,
        gateway: String? = nil,
        username: String? = nil,
        password: String? = nil,
        mtu: String? = nil,
        enabled: Bool? = nil,
        dns: String? = nil,
        macaddr: String? = nil,
        metric: String? = nil,
        zone: String? = nil,
        mssfix: Bool? = nil,
        dhcpEnabled: Bool? = nil,
        dhcpStart: Int? = nil,
        dhcpLimit: Int? = nil,
        dhcpLease: String? = nil,
        reqprefix: String? = nil,
        broadcast: String? = nil,
        ip6addr: String? = nil,
        ip6gw: String? = nil,
        ip6prefix: String? = nil,
        onDismiss: @escaping () -> Void = {},
        onSaveAction: ((@escaping @MainActor () async -> Void) -> Void)? = nil
    ) {
        self.interface = interface
        self.onDismiss = onDismiss
        self.onSaveAction = onSaveAction
        _liveLoaded = State(initialValue: false)
        let rawProto = (proto ?? interface.proto).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        _protoValue = State(initialValue: rawProto)
        _reqprefixValue = State(initialValue: reqprefix ?? interface.reqprefix ?? "auto")

        let rawIP = (ipaddr ?? interface.ipAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var initialIP = rawIP
        var initialNetmask = netmask ?? interface.netmask ?? "255.255.255.0"
        if rawIP.contains("/") {
            let parts = rawIP.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                initialIP = parts[0]
                if netmask == nil && interface.netmask == nil {
                    if Self.isValidIPv4(parts[1]) {
                        initialNetmask = parts[1]
                    } else if let prefix = Int(parts[1]), let calc = Self.cidrToNetmask(prefix) {
                        initialNetmask = calc
                    }
                }
            }
        }
        _ipaddrValue = State(initialValue: initialIP)
        _netmaskValue = State(initialValue: initialNetmask)
        _gatewayValue = State(initialValue: gateway ?? interface.gateway ?? "")
        _broadcastValue = State(initialValue: broadcast ?? interface.broadcast ?? "")
        _ip6addrValue = State(initialValue: ip6addr ?? interface.ip6Address ?? "")
        _ip6gwValue = State(initialValue: ip6gw ?? interface.ip6Gateway ?? "")
        _ip6prefixValue = State(initialValue: ip6prefix ?? interface.ip6Prefix ?? "")

        _usernameValue = State(initialValue: username ?? "")
        _passwordValue = State(initialValue: password ?? "")
        _mtuValue = State(initialValue: mtu ?? (interface.kind == .vpn ? "1280" : "1500"))
        // Unknown up/down is not seeded as enabled (#34); the toggle then
        // stays off and is sent only if the user changes it.
        _enabledValue = State(initialValue: enabled ?? interface.isUp)
        _upStateKnown = State(initialValue: enabled != nil || interface.isUpKnown)
        _dnsAddresses = State(initialValue: dns.map(Self.splitDNSList) ?? NetworkInterfaceInfo.interfaceDNS(interface.dnsServers))
        _macaddrValue = State(initialValue: macaddr ?? "")
        _metricValue = State(initialValue: metric ?? "")
        _zoneValue = State(initialValue: zone ?? interface.zone ?? "")
        _mssfixValue = State(initialValue: mssfix ?? false)
        _dhcpEnabledValue = State(initialValue: dhcpEnabled ?? true)
        _dhcpStartValue = State(initialValue: dhcpStart ?? 100)
        _dhcpLimitValue = State(initialValue: dhcpLimit ?? 150)
        _dhcpLeaseValue = State(initialValue: dhcpLease ?? "12h")

        // Baseline reflects the original interface state before user edits
        let ifaceRawProto = interface.proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ifaceRawIP = (interface.ipAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var ifaceIP = ifaceRawIP
        var ifaceNetmask = interface.netmask ?? "255.255.255.0"
        if ifaceRawIP.contains("/") {
            let parts = ifaceRawIP.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                ifaceIP = parts[0]
                if interface.netmask == nil {
                    if Self.isValidIPv4(parts[1]) {
                        ifaceNetmask = parts[1]
                    } else if let prefix = Int(parts[1]), let calc = Self.cidrToNetmask(prefix) {
                        ifaceNetmask = calc
                    }
                }
            }
        }

        _baseline = State(initialValue: Baseline(
            proto: ifaceRawProto,
            ipaddr: ifaceIP,
            netmask: ifaceNetmask,
            gateway: interface.gateway ?? "",
            broadcast: interface.broadcast ?? "",
            ip6addr: interface.ip6Address ?? "",
            ip6gw: interface.ip6Gateway ?? "",
            ip6prefix: interface.ip6Prefix ?? "",
            username: "",
            password: "",
            mtu: interface.kind == .vpn ? "1280" : "1500",
            enabled: interface.isUp,
            dns: Self.joinedDNSList(interface.dnsServers),
            macaddr: "",
            metric: "",
            zone: interface.zone ?? "",
            mssfix: false,
            reqprefix: interface.reqprefix ?? "auto",
            dhcpEnabled: true,
            dhcpStart: 100,
            dhcpLimit: 150,
            dhcpLease: "12h"
        ))
    }

    public var isLAN: Bool {
        interface.kind == .lan || zone.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "lan"
    }

    /// The port that carries this SSH session. Apply does not send.
    private var carriesSession: Bool {
        interface.protection.isActiveSession || service.interfaceCarriesSession(interface.name)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if carriesSession {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(.orange)
                            Text(Self.sessionCarryMessage)
                                .font(.callout)
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if let err = validationError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(err)
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                        .padding(10)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }

                    generalSection
                    providerRequirementsCard
                    openWrtAdvancedCard

                    if isLAN {
                        dhcpSection
                    }
                }
                .pagePadding()
            }
            .pageBackground()
            .navigationTitle(L("Настройки \(interface.name)"))
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена")) {
                        closeEditor()
                    }
                    .tint(.red)
                    .disabled(isClosing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Group {
                        if #available(iOS 26.0, macOS 26.0, *) {
                            Button(role: .confirm) {
                                Task { await save() }
                            }
                        } else {
                            Button(L("Применить")) {
                                Task { await save() }
                            }
                            .primaryActionButtonStyle()
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
        .task {
            // One port's live config, not iface-list: ifstatus blocks during a reload.
            if !liveLoaded, let live = await service.readLiveInterface(router: service.host, port: interface.name) {
                applyLiveSeed(InterfaceEditorSeed(live: live))
            }
            if passwordValue.isEmpty, let saved = service.interfacePassword(interface: interface.name) {
                passwordValue = saved
                baseline.password = saved
            }
            if let s = service.settings {
                seedDHCP(from: s)
            } else {
                await service.loadSettings()
                if let s = service.settings {
                    seedDHCP(from: s)
                }
            }
        }
        .onAppear {
            updateDisclosureDefaults()
        }
        .onChange(of: protoValue) { oldProto, newProto in
            applyProtocolSwitchCleanup(from: oldProto, to: newProto)
        }
        #if os(iOS)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                passwordRevealed = false
            }
        }
        #endif
        .onChange(of: service.connection) { _, newValue in
            guard isSaving else { return }
            if case .connected = newValue { return }
            closeEditor()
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
                },
                onApply: { proposed in
                    if let onSaveAction {
                        xrayFixAudit = nil
                        isClosing = true
                        onSaveAction { [interfaceName = interface.name, dev = proposed.device, ip = proposed.ipaddr, service] in
                            _ = await service.repairXrayInterface(
                                name: interfaceName,
                                device: dev,
                                ipAddress: ip
                            )
                        }
                        return
                    }
                    pendingXrayFixAction = {
                        isSaving = true
                        let ok = await service.repairXrayInterface(
                            name: interface.name,
                            device: proposed.device,
                            ipAddress: proposed.ipaddr
                        )
                        let sessionLost: Bool = {
                            if case .connected = service.connection { return false }
                            return true
                        }()
                        if Self.shouldCloseEditor(applySucceeded: ok, sessionConnected: !sessionLost) {
                            closeEditor()
                        } else {
                            isSaving = false
                            validationError = service.lastError ?? L("Не удалось применить настройки интерфейса")
                        }
                    }
                    xrayFixAudit = nil
                }
            )
        }
        .alert(
            L("Предупреждение перед применением"),
            isPresented: Binding(
                get: { dangerousEditWarning != nil },
                set: { if !$0 { dangerousEditWarning = nil } }
            ),
            presenting: dangerousEditWarning
        ) { _ in
            Button(L("Отмена"), role: .cancel) {
                dangerousEditWarning = nil
            }
            Button(L("Всё равно применить"), role: .destructive) {
                dangerousEditWarning = nil
                Task { await commitSave() }
            }
        } message: { report in
            Text(report.message)
        }
        .interactiveDismissDisabled(isSaving || isClosing)
        .commandStatusAlerts(
            inSheet: true,
            deferConfirm: isSaving || isClosing,
            isClosing: isClosing,
            onReadyToDismiss: {
                onDismiss()
                dismiss()
            }
        )
    }

    private func closeEditor() {
        guard !isClosing else { return }
        isSaving = false
        isClosing = true
    }

    /// Shows this port's live config, so the protocol tab matches the router (dhcp, static, …).
    func applyLiveSeed(_ seed: InterfaceEditorSeed) {
        liveLoaded = true
        protoValue = seed.proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let (ip, mask) = Self.splitIPv4AndMask(
            ip: seed.ipaddr,
            explicitMask: seed.netmask.isEmpty ? nil : seed.netmask,
            fallbackMask: netmaskValue
        )
        ipaddrValue = ip
        if !seed.netmask.isEmpty || seed.ipaddr.contains("/") || protoValue == "static" {
            netmaskValue = mask
        }
        gatewayValue = seed.gateway.trimmingCharacters(in: .whitespacesAndNewlines)
        broadcastValue = seed.broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
        usernameValue = seed.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if seed.upStateKnown {
            enabledValue = seed.enabled
            upStateKnown = true
        }
        dnsAddresses = Self.splitDNSList(seed.dns)
        macaddrValue = seed.macaddr.trimmingCharacters(in: .whitespacesAndNewlines)
        metricValue = seed.metric.trimmingCharacters(in: .whitespacesAndNewlines)
        if !seed.zone.isEmpty { zoneValue = seed.zone }
        mssfixValue = seed.mssfix
        let rp = seed.reqprefix.trimmingCharacters(in: .whitespacesAndNewlines)
        reqprefixValue = rp.isEmpty ? "auto" : rp
        ip6addrValue = seed.ip6addr.trimmingCharacters(in: .whitespacesAndNewlines)
        ip6gwValue = seed.ip6gw.trimmingCharacters(in: .whitespacesAndNewlines)
        ip6prefixValue = seed.ip6prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let m = seed.mtu.trimmingCharacters(in: .whitespacesAndNewlines)
        if !m.isEmpty {
            mtuValue = m
        }
        baseline.proto = protoValue
        baseline.ipaddr = ipaddrValue
        baseline.netmask = netmaskValue
        baseline.gateway = gatewayValue
        baseline.broadcast = broadcastValue
        baseline.username = usernameValue
        baseline.enabled = enabledValue
        baseline.dns = Self.joinedDNSList(dnsAddresses)
        baseline.macaddr = macaddrValue
        baseline.metric = metricValue
        baseline.zone = zoneValue
        baseline.mssfix = mssfixValue
        baseline.reqprefix = reqprefixValue
        baseline.ip6addr = ip6addrValue
        baseline.ip6gw = ip6gwValue
        baseline.ip6prefix = ip6prefixValue
        baseline.mtu = mtuValue
        updateDisclosureDefaults()
    }

    private func updateDisclosureDefaults() {
        let defaultMtu = interface.kind == .vpn ? "1280" : "1500"
        if !dnsAddresses.isEmpty || !macaddrValue.isEmpty || mtuValue != defaultMtu {
            showProviderRequirements = true
        }
        if !broadcastValue.isEmpty || !metricValue.isEmpty || !ip6addrValue.isEmpty || !ip6gwValue.isEmpty || !ip6prefixValue.isEmpty || mssfixValue {
            showOpenWrtAdvanced = true
        }
    }

    private func seedDHCP(from s: RouterSettings) {
        if let st = Int(s.dhcpStart), st >= 2, st <= 254 {
            dhcpStartValue = st
            baseline.dhcpStart = st
        }
        if let lm = Int(s.dhcpLimit), lm >= 1 {
            dhcpLimitValue = lm
            baseline.dhcpLimit = lm
        }
        if !s.dhcpLease.isEmpty {
            dhcpLeaseValue = s.dhcpLease
            baseline.dhcpLease = s.dhcpLease
        }
    }

    // MARK: - Sections

    private var generalSection: some View {
        Card(title: L("Основное")) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("Имя интерфейса"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(interface.name)
                        .font(.body.weight(.medium))
                }

                if isSupportedProto {
                    Picker(L("Протокол"), selection: $protoValue) {
                        Text(L("Автоматически (DHCP)")).tag("dhcp")
                        Text(L("DHCPv6-клиент")).tag("dhcpv6")
                        Text(L("Статический IP")).tag("static")
                        Text("PPPoE").tag("pppoe")
                    }
                    .pickerStyle(.segmented)
                    if NetworkInterfaceInfo.isIPv6NamedInterface(interface.name) && proto == "dhcp" {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(L("Для интерфейса \(interface.name) рекомендуется протокол DHCPv6 вместо DHCP (IPv4)."), systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                            Button(L("Выбрать DHCPv6")) {
                                protoValue = "dhcpv6"
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    if interface.hasMissingRuntimeAddress {
                        Label(
                            !(interface.uciIpAddress ?? "").isEmpty
                                ? L("В конфигурации роутера остался адрес \(interface.uciIpAddress!), но фактически адрес не получен.")
                                : L("Адрес не получен"),
                            systemImage: "exclamationmark.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }
                } else {
                    HStack {
                        Text(L("Протокол"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(protoValue)
                            .font(.body.weight(.medium))
                    }
                    Text(L("Протокол «\(protoValue)» не поддерживается для изменения. Параметры протокола доступны только для чтения."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if proto == "static" {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("IPv4-адрес"))
                        TextField("", text: $ipaddrValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Маска подсети"))
                        TextField("", text: $netmaskValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Шлюз"))
                        TextField("", text: $gatewayValue)
                            .inputField(.address)
                    }
                } else if proto == "pppoe" {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Имя пользователя"))
                        TextField("", text: $usernameValue)
                            .inputField(.name)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Пароль"))
                        SecretField(
                            prompt: "",
                            text: $passwordValue,
                            kind: .password,
                            revealed: $passwordRevealed,
                            id: "pppoe.password"
                        )
                    }
                } else if proto == "dhcpv6" {
                    HStack {
                        Text(L("Запрос IPv6-префикса"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $reqprefixValue) {
                            Text(L("Автоматически (auto)")).tag("auto")
                            Text(L("Отключено (no)")).tag("no")
                            Text("/64").tag("64")
                            Text("/56").tag("56")
                            Text("/60").tag("60")
                            Text("/48").tag("48")
                            if !["auto", "no", "64", "56", "60", "48", ""].contains(reqprefixValue) {
                                Text("/\(reqprefixValue)").tag(reqprefixValue)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                }

                Toggle(L("Включен"), isOn: $enabledValue)
                if !upStateKnown && enabledValue == baseline.enabled {
                    Text(L("Состояние интерфейса не прочитано с Wi‑Fi роутера."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var dnsEditor: some View {
        let ipv6 = proto == "dhcpv6"
        let atLimit = dnsAddresses.count >= Self.maxDNSAddresses
        return VStack(alignment: .leading, spacing: 6) {
            FieldLabel(L("DNS-серверы"))
            FlowRow(spacing: 6) {
                ForEach(dnsAddresses, id: \.self) { ip in
                    HStack(spacing: 4) {
                        Text(ip).font(.callout.monospaced()).sensitiveAddress(ip)
                        Button {
                            dnsAddresses.removeAll { $0 == ip }
                        } label: {
                            Image(systemName: "xmark.circle.fill").font(.caption)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel(hideAddresses ? L("Удалить DNS-сервер") : L("Удалить \(ip)"))
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                }
            }
            if compact {
                HStack {
                    dnsDraftField(ipv6: ipv6)
                    dnsAddButton(atLimit: atLimit)
                }
            } else {
                HStack {
                    dnsDraftField(ipv6: ipv6).frame(maxWidth: 220)
                    dnsAddButton(atLimit: atLimit)
                }
            }
            if atLimit {
                Text(L("Можно сохранить не больше 10 адресов."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func dnsDraftField(ipv6: Bool) -> some View {
        TextField("", text: $dnsDraft)
            .inputField(.address)
            .onSubmit { commitDNSDraft() }
    }

    private func dnsAddButton(atLimit: Bool) -> some View {
        Button(L("Добавить")) { commitDNSDraft() }
            .disabled(dnsDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || atLimit)
    }

    private func commitDNSDraft() {
        switch Self.addDNSAddress(dnsDraft, to: &dnsAddresses, isIPv6: proto == "dhcpv6") {
        case .added:
            dnsDraft = ""
            validationError = nil
        case .invalid:
            validationError = proto == "dhcpv6" ? L("Нужен один IPv6-адрес.") : L("Нужен один IPv4-адрес.")
        case .empty, .duplicate, .full:
            break
        }
    }

    private var providerSummary: String {
        var parts: [String] = []
        if !dnsAddresses.isEmpty { parts.append(L("DNS: \(dnsAddresses.count)")) }
        parts.append("MTU \(mtuValue)")
        if !macaddrValue.isEmpty { parts.append(L("свой MAC")) }
        return parts.joined(separator: " · ")
    }

    private var openWrtSummary: String {
        let z = zoneValue.isEmpty ? L("не назначена") : zoneValue.uppercased()
        return L("Зона: \(z)")
    }

    private var providerRequirementsCard: some View {
        DisclosureGroup(isExpanded: $showProviderRequirements) {
            VStack(alignment: .leading, spacing: 12) {
                dnsEditor
                Text(L("Используются вместо или вместе с DNS провайдера."))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel(L("MTU (576–9200)"))
                    TextField("", text: $mtuValue)
                        .inputField(.address)
                    Text(L("Обычно 1500 для Ethernet и 1492 для PPPoE. Меняйте только по требованию провайдера."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel(L("Клонирование MAC-адреса"))
                    TextField("", text: $macaddrValue)
                        .inputField(.address)
                    Text(L("Нужно, если провайдер привязывает доступ к MAC-адресу старого роутера."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 10)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Требования провайдера"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                if !showProviderRequirements {
                    Text(providerSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .cardPadding()
        .glassCard()
    }

    private var openWrtAdvancedCard: some View {
        DisclosureGroup(isExpanded: $showOpenWrtAdvanced) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("Зона файрвола"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $zoneValue) {
                        Text(L("Не назначена")).tag("")
                        Text("WAN").tag("wan")
                        Text("LAN").tag("lan")
                        Text(L("VPN")).tag("vpn")
                    }
                    .pickerStyle(.menu)
                }
                Text(L("Определяет правила доступа и NAT (обычно WAN для интернета, LAN для домашней сети)."))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(L("MSS Clamping (mssfix)"), isOn: $mssfixValue)

                if proto != "dhcpv6" {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Широковещательный адрес (Broadcast)"))
                        TextField(L("Автоматически"), text: $broadcastValue)
                            .inputField(.address)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel(L("Метрика шлюза (0–65535)"))
                    TextField("", text: $metricValue)
                        .inputField(.address)
                }

                if proto != "dhcpv6" {
                    Divider()
                    Text(L("Статический IPv6"))
                        .font(.subheadline.weight(.medium))

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("IPv6-адрес (с префиксом)"))
                        TextField("", text: $ip6addrValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("IPv6-шлюз"))
                        TextField("", text: $ip6gwValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Пользовательский IPv6-префикс"))
                        TextField("", text: $ip6prefixValue)
                            .inputField(.address)
                    }
                }
            }
            .padding(.top, 10)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Параметры OpenWrt"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                if !showOpenWrtAdvanced {
                    Text(openWrtSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .cardPadding()
        .glassCard()
    }

    private var dhcpSection: some View {
        Card(title: L("DHCP-сервер")) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(L("DHCP-сервер"), isOn: $dhcpEnabledValue)

                if dhcpEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Начало пула адресов (2–254)"))
                        TextField("", value: $dhcpStartValue, format: .number)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Лимит адресов (1–253)"))
                        TextField("", value: $dhcpLimitValue, format: .number)
                            .inputField(.address)
                    }

                    HStack {
                        Text(L("Время аренды"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $dhcpLeaseValue) {
                            Text(L("1 час")).tag("1h")
                            Text(L("6 часов")).tag("6h")
                            Text(L("12 часов")).tag("12h")
                            Text(L("24 часа")).tag("24h")
                            Text(L("7 дней")).tag("7d")
                            Text(L("Бессрочно")).tag("infinite")
                        }
                        .pickerStyle(.menu)
                    }
                }
            }
        }
    }

    // MARK: - Validation & Saving

    public func validate() -> String? {
        let trimmedMtu = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMtu.isEmpty && !Self.isValidMTU(trimmedMtu) {
            return L("MTU должен быть в диапазоне 576–9200")
        }
        if proto == "static" {
            if !Self.isValidIPv4(ipaddr) {
                return L("Некорректный IPv4-адрес")
            }
            if !Self.isValidIPv4(netmask) {
                return L("Некорректная маска подсети")
            }
            let trimmedGW = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedGW.isEmpty && !Self.isValidIPv4(trimmedGW) {
                return L("Некорректный шлюз")
            }
        } else if proto == "pppoe" {
            if !Self.isValidUsername(username) {
                return L("Логин PPPoE может содержать только латинские буквы, цифры и символы . _ @ -")
            }
        } else if proto == "dhcpv6" {
            let trimmedReqPrefix = reqprefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedReqPrefix.isEmpty && !Self.isValidReqPrefix(trimmedReqPrefix) {
                return L("Некорректный запрос IPv6-префикса (auto, no или 1–64)")
            }
        }
        let trimmedBcast = broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBcast.isEmpty && !Self.isValidBroadcast(trimmedBcast) {
            return L("Некорректный широковещательный адрес (IPv4)")
        }
        let trimmedIP6 = ip6addr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIP6.isEmpty && !Self.isValidIPv6CIDR(trimmedIP6) {
            return L("Некорректный статический IPv6-адрес")
        }
        let trimmedIP6GW = ip6gw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIP6GW.isEmpty && !Self.isValidIPv6(trimmedIP6GW) {
            return L("Некорректный IPv6-шлюз")
        }
        let trimmedIP6Prefix = ip6prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIP6Prefix.isEmpty && !Self.isValidIPv6Prefix(trimmedIP6Prefix) {
            return L("Некорректный пользовательский IPv6-префикс")
        }
        let trimmedMac = macaddr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMac.isEmpty && !Self.isValidMAC(trimmedMac) {
            return L("Некорректный MAC-адрес (формат: AA:BB:CC:DD:EE:FF)")
        }
        let trimmedMetric = metric.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMetric.isEmpty && !Self.isValidMetric(trimmedMetric) {
            return L("Метрика должна быть в диапазоне 0–65535")
        }
        if dnsAddresses.count > Self.maxDNSAddresses {
            return L("Можно сохранить не больше 10 DNS-адресов")
        }
        let trimmedDNS = dns.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDNS.isEmpty && !Self.isValidDNSList(trimmedDNS, isIPv6: proto == "dhcpv6") {
            return proto == "dhcpv6" ? L("Некорректный список DNS (нужны адреса IPv6)") : L("Некорректный список DNS (нужны адреса IPv4)")
        }
        if isLAN && dhcpEnabled {
            if dhcpStart < 2 || dhcpStart > 254 {
                return L("Начало пула должно быть в диапазоне 2..254")
            }
            if dhcpLimit < 1 || (dhcpStart + dhcpLimit - 1) > 254 {
                return L("Пул адресов выходит за пределы .254")
            }
        }
        return nil
    }

    public var hasChanges: Bool {
        protoValue != baseline.proto ||
        enabledValue != baseline.enabled ||
        mtuValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.mtu ||
        ipaddrValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.ipaddr ||
        netmaskValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.netmask ||
        gatewayValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.gateway ||
        broadcastValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.broadcast ||
        ip6addrValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.ip6addr ||
        ip6gwValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.ip6gw ||
        ip6prefixValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.ip6prefix ||
        usernameValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.username ||
        passwordValue != baseline.password ||
        Self.joinedDNSList(dnsAddresses) != baseline.dns ||
        macaddrValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.macaddr ||
        metricValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.metric ||
        zoneValue != baseline.zone ||
        mssfixValue != baseline.mssfix ||
        reqprefixValue.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.reqprefix ||
        (isLAN && hasDHCPChanges)
    }

    public var hasDHCPChanges: Bool {
        dhcpEnabledValue != baseline.dhcpEnabled ||
        dhcpStartValue != baseline.dhcpStart ||
        dhcpLimitValue != baseline.dhcpLimit ||
        dhcpLeaseValue != baseline.dhcpLease
    }

    public func buildChangedParams() -> [String: String] {
        var params: [String: String] = [:]

        if protoValue != baseline.proto {
            params["proto"] = protoValue
            for key in InterfaceProtocolFields.extraneousKeys(for: protoValue) {
                params[key] = ""
            }
        }

        if enabledValue != baseline.enabled {
            params["enabled"] = enabledValue ? "1" : "0"
        }

        let trimmedMtu = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedMtu != baseline.mtu {
            params["mtu"] = trimmedMtu
        }

        if proto == "static" {
            let curIP = ipaddr.trimmingCharacters(in: .whitespacesAndNewlines)
            if protoValue != baseline.proto || curIP != baseline.ipaddr {
                params["ipaddr"] = curIP
            }

            let curMask = netmask.trimmingCharacters(in: .whitespacesAndNewlines)
            if protoValue != baseline.proto || curMask != baseline.netmask {
                params["netmask"] = curMask
            }

            let curGW = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
            if protoValue != baseline.proto || curGW != baseline.gateway {
                params["gateway"] = curGW
            }

            let curBcast = broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
            if protoValue != baseline.proto || curBcast != baseline.broadcast {
                params["broadcast"] = curBcast
            }
        } else if proto == "pppoe" {
            let curUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if protoValue != baseline.proto || curUser != baseline.username {
                params["username"] = curUser
            }
            if !password.isEmpty && password != baseline.password {
                params["password"] = password
            }
        } else if proto == "dhcpv6" {
            let curRP = reqprefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if protoValue != baseline.proto || curRP != baseline.reqprefix {
                params["reqprefix"] = curRP
            }
        }

        if proto != "dhcpv6" {
            let curIP6 = ip6addr.trimmingCharacters(in: .whitespacesAndNewlines)
            if curIP6 != baseline.ip6addr {
                params["ip6addr"] = curIP6
            }

            let curIP6GW = ip6gw.trimmingCharacters(in: .whitespacesAndNewlines)
            if curIP6GW != baseline.ip6gw {
                params["ip6gw"] = curIP6GW
            }

            let curIP6Prefix = ip6prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if curIP6Prefix != baseline.ip6prefix {
                params["ip6prefix"] = curIP6Prefix
            }
        }

        let curDNS = dns.trimmingCharacters(in: .whitespacesAndNewlines)
        if curDNS != baseline.dns {
            params["dns"] = curDNS
        } else if protoValue != baseline.proto && !curDNS.isEmpty {
            params["dns"] = ""
        }

        let curMac = macaddr.trimmingCharacters(in: .whitespacesAndNewlines)
        if curMac != baseline.macaddr {
            params["macaddr"] = curMac
        }

        let curMetric = metric.trimmingCharacters(in: .whitespacesAndNewlines)
        if curMetric != baseline.metric {
            params["metric"] = curMetric
        }

        if zoneValue != baseline.zone {
            params["zone"] = zoneValue
        }

        if mssfixValue != baseline.mssfix {
            params["mssfix"] = mssfixValue ? "1" : "0"
        }

        return params
    }

    public func buildParams(onlyChanges: Bool = false) -> [String: String] {
        if onlyChanges {
            return buildChangedParams()
        }
        var params: [String: String] = [:]
        params["proto"] = proto
        params["enabled"] = enabled ? "1" : "0"
        let trimmedMtu = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMtu.isEmpty { params["mtu"] = trimmedMtu }

        if proto == "static" {
            params["ipaddr"] = ipaddr.trimmingCharacters(in: .whitespacesAndNewlines)
            params["netmask"] = netmask.trimmingCharacters(in: .whitespacesAndNewlines)
            let gw = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
            if !gw.isEmpty { params["gateway"] = gw }
            let bcast = broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
            if !bcast.isEmpty { params["broadcast"] = bcast }
        } else if proto == "pppoe" {
            params["username"] = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !password.isEmpty { params["password"] = password }
        } else if proto == "dhcpv6" {
            let rp = reqprefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rp.isEmpty { params["reqprefix"] = rp }
        }

        if proto != "dhcpv6" {
            let ip6 = ip6addr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ip6.isEmpty { params["ip6addr"] = ip6 }
            let ip6g = ip6gw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ip6g.isEmpty { params["ip6gw"] = ip6g }
            let ip6p = ip6prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ip6p.isEmpty { params["ip6prefix"] = ip6p }
        }

        let trimmedDns = dns.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDns.isEmpty { params["dns"] = trimmedDns }

        let trimmedMac = macaddr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMac.isEmpty { params["macaddr"] = trimmedMac }

        let trimmedMetric = metric.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMetric.isEmpty { params["metric"] = trimmedMetric }

        if !zone.isEmpty { params["zone"] = zone }
        params["mssfix"] = mssfix ? "1" : "0"

        return params
    }

    public func save() async {
        if carriesSession || service.interfaceEditIsLocked(interface.name) || !liveLoaded {
            return
        }
        if !hasChanges {
            closeEditor()
            return
        }
        if let err = validate() {
            validationError = err
            return
        }
        validationError = nil

        if interface.resolvedVPNType == .xray {
            let audit = XrayParameterGuard.evaluate(
                interfaceName: interface.name,
                proto: proto,
                device: interface.device ?? XrayCorrectParameters.defaultDevice,
                ipAddress: ipaddr,
                netmask: netmask,
                gateway: gateway,
                zone: zone.isEmpty ? nil : zone,
                existingInterfaces: service.status?.interfaces ?? []
            )
            if audit.needsCorrection {
                xrayFixAudit = audit
                return
            }
        }

        let changed = buildChangedParams()
        let wanKeys: Set<String> = ["proto", "enabled", "ipaddr", "netmask", "gateway", "device", "zone", "dns", "macaddr", "mtu", "username", "password"]
        let wanChanged = changed.keys.contains(where: { wanKeys.contains($0) })
        let warningReport = InterfaceEditWarningGuard.evaluate(
            interface: interface,
            originalProto: baseline.proto,
            newProto: proto,
            originalZone: baseline.zone,
            newZone: zone,
            ipAddress: ipaddr,
            netmask: netmask,
            existingInterfaces: service.status?.interfaces ?? [],
            device: interface.device,
            isDisabling: !enabledValue && baseline.enabled,
            wanParametersChanged: wanChanged,
            warnOnWANDisruption: true,
            ip6Address: ip6addr
        )
        if warningReport.hasWarnings {
            dangerousEditWarning = warningReport
            return
        }

        await commitSave()
    }

    private func applyProtocolSwitchCleanup(from oldProto: String, to newProto: String) {
        let oldNorm = oldProto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let newNorm = newProto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard oldNorm != newNorm else { return }
        for key in InterfaceProtocolFields.keysToClearOnSwitch(from: oldNorm, to: newNorm) {
            switch key {
            case "ipaddr": ipaddrValue = ""
            case "netmask": netmaskValue = ""
            case "gateway": gatewayValue = ""
            case "broadcast": broadcastValue = ""
            case "username": usernameValue = ""
            case "password": passwordValue = ""
            case "reqprefix": reqprefixValue = "auto"
            case "ip6addr": ip6addrValue = ""
            case "ip6gw": ip6gwValue = ""
            case "ip6prefix": ip6prefixValue = ""
            case "dns": dnsAddresses = []
            default: break
            }
        }
        if newNorm == "static" && netmaskValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            netmaskValue = "255.255.255.0"
        }
    }

    private func commitSave() async {
        let changedParams = buildChangedParams()
        let withDHCP = isLAN && dhcpEnabled && hasDHCPChanges
        if let onSaveAction {
            isClosing = true
            onSaveAction { [interfaceName = interface.name, hasChanges, liveLoaded, carriesSession, dhcpStart, dhcpLimit, dhcpLease, service] in
                _ = await Self.performSave(
                    interfaceName: interfaceName,
                    hasChanges: hasChanges,
                    liveLoaded: liveLoaded,
                    carriesSession: carriesSession,
                    changedParams: changedParams,
                    withDHCP: withDHCP,
                    dhcpStart: dhcpStart,
                    dhcpLimit: dhcpLimit,
                    dhcpLease: dhcpLease,
                    service: service
                )
            }
            return
        }
        isSaving = true

        let outcome = await Self.performSave(
            interfaceName: interface.name,
            hasChanges: hasChanges,
            liveLoaded: liveLoaded,
            carriesSession: carriesSession,
            changedParams: changedParams,
            withDHCP: withDHCP,
            dhcpStart: dhcpStart,
            dhcpLimit: dhcpLimit,
            dhcpLease: dhcpLease,
            service: service
        )
        if let seed = outcome.correction {
            // The file did not match the port. Show the live protocol tab and leave «Выполняю…».
            applyLiveSeed(seed)
            isSaving = false
            return
        }
        let sessionLost: Bool = {
            if case .connected = service.connection { return false }
            return true
        }()
        if Self.shouldCloseEditor(applySucceeded: outcome.ok, sessionConnected: !sessionLost) {
            closeEditor()
        } else {
            isSaving = false
            validationError = service.lastError ?? L("Не удалось применить настройки интерфейса")
        }
    }

    @MainActor
    static func performSave(
        interfaceName: String,
        hasChanges: Bool,
        liveLoaded: Bool,
        carriesSession: Bool,
        changedParams: [String: String],
        withDHCP: Bool,
        dhcpStart: Int,
        dhcpLimit: Int,
        dhcpLease: String,
        service: RouterService
    ) async -> (ok: Bool, correction: InterfaceEditorSeed?) {
        guard hasChanges, liveLoaded, !carriesSession, !service.interfaceEditIsLocked(interfaceName) else {
            return (true, nil)
        }
        // Ask before anything is sent; «Отменить» keeps the editor open with the draft.
        if !changedParams.isEmpty || withDHCP {
            let asked = await service.askToApply(
                description: L("Интерфейс \(interfaceName): новые параметры. \(service.applyRollbackNote)")
            )
            guard asked else {
                return (false, nil)
            }
        }
        let ok = changedParams.isEmpty ? true : await service.ifaceSet(interfaceName, params: changedParams)
        if let seed = service.takeInterfaceLiveCorrection(for: interfaceName) {
            return (false, seed)
        }
        if ok, withDHCP {
            let dhcpOK = await service.setDHCP(start: dhcpStart, limit: dhcpLimit, lease: dhcpLease)
            if !dhcpOK {
                if !changedParams.isEmpty, service.connection == .connected, service.pendingConfirm != nil {
                    await service.revertPending()
                }
                return (false, nil)
            }
        }
        return (ok, nil)
    }

    /// Apply closes the editor. A dropped session closes it too, so the next screen is not trapped under the sheet. A failed apply while the session is still up stays open.
    public static func shouldCloseEditor(applySucceeded: Bool, sessionConnected: Bool) -> Bool {
        applySucceeded || !sessionConnected
    }

    // MARK: - Validation Helpers

    public static func isValidIPv4(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isNumber }),
                  let num = Int(part), (0...255).contains(num) else { return false }
            if part.count > 1 && part.hasPrefix("0") { return false }
            return true
        }
    }

    public static func isValidMAC(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let pattern = #"^([0-9A-Fa-f]{2}[:-]){5}([0-9A-Fa-f]{2})$"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    public static func isValidUsername(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^[a-zA-Z0-9_.@-]{1,64}$"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    public static func isValidMTU(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let val = Int(trimmed) else { return false }
        return (576...9200).contains(val)
    }

    public static func isValidMetric(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        guard let val = Int(trimmed) else { return false }
        return (0...65535).contains(val)
    }

    public static func isValidIPv6(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(":") else { return false }
        var sin6 = in6_addr()
        return trimmed.withCString { inet_pton(AF_INET6, $0, &sin6) } == 1
    }

    public static func isValidReqPrefix(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == "auto" || trimmed == "no" { return true }
        guard let num = Int(trimmed) else { return false }
        return (1...64).contains(num)
    }

    /// Result of adding one DNS address from the interface editor field.
    public enum DNSAddressAdd: Equatable {
        case added
        case empty
        case invalid
        case duplicate
        case full
    }

    /// Loads a saved `network.<if>.dns` value. Spaces separate stored addresses; the editor does not accept that as input.
    public static func splitDNSList(_ raw: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        let parts = raw.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
        for address in NetworkInterfaceInfo.interfaceDNS(parts) {
            if seen.insert(address).inserted { out.append(address) }
        }
        return out
    }

    /// Never yields a dnsmasq forward such as `/ru/77.88.8.8` (#34).
    public static func joinedDNSList(_ addresses: [String]) -> String {
        NetworkInterfaceInfo.interfaceDNS(addresses).joined(separator: " ")
    }

    /// Appends a single address. Space-, comma-, or slash-joined text is rejected.
    @discardableResult
    public static func addDNSAddress(_ raw: String, to list: inout [String], isIPv6: Bool, limit: Int = maxDNSAddresses) -> DNSAddressAdd {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        if list.count >= limit { return .full }
        if trimmed.contains(where: { $0 == " " || $0 == "," || $0 == "/" || $0 == "\n" || $0 == "\t" }) {
            return .invalid
        }
        let ok = isIPv6 ? isValidIPv6(trimmed) : isValidIPv4(trimmed)
        guard ok else { return .invalid }
        if list.contains(trimmed) { return .duplicate }
        list.append(trimmed)
        return .added
    }

    public static func isValidDNSList(_ str: String, isIPv6: Bool = false) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let list = trimmed.split(separator: " ").map(String.init)
        if isIPv6 {
            return !list.isEmpty && list.allSatisfy { isValidIPv6($0) }
        } else {
            return !list.isEmpty && list.allSatisfy { isValidIPv4($0) }
        }
    }

    public static func isValidBroadcast(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        return isValidIPv4(trimmed)
    }

    public static func isValidIPv6CIDR(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2, let pfx = Int(parts[1]), (1...128).contains(pfx) else {
                return false
            }
            return isValidIPv6(parts[0])
        }
        return isValidIPv6(trimmed)
    }

    public static func isValidIPv6Prefix(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2, let pfx = Int(parts[1]), (1...128).contains(pfx) else {
                return false
            }
            return isValidIPv6(parts[0])
        }
        return isValidIPv6(trimmed)
    }

    public static func cidrToNetmask(_ prefix: Int) -> String? {
        guard (0...32).contains(prefix) else { return nil }
        let mask: UInt32 = prefix == 0 ? 0 : (~UInt32(0) << (32 - prefix))
        let o1 = (mask >> 24) & 0xff
        let o2 = (mask >> 16) & 0xff
        let o3 = (mask >> 8) & 0xff
        let o4 = mask & 0xff
        return "\(o1).\(o2).\(o3).\(o4)"
    }
}
