import SwiftUI
import UniformTypeIdentifiers

/// LuCI-faithful interface creation sheet backed by real router protocol/device/zone discovery (#55),
/// supporting standard L2/L3 interfaces as well as AmneziaWG/WireGuard vpns with inline config import.
public struct InterfaceCreateView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss

    enum VPNConfigMode: String, CaseIterable, Identifiable {
        case file
        case saved
        case later

        var id: String { rawValue }

        var title: String {
            switch self {
            case .file: return L("Файл .conf")
            case .saved: return L("Сохранённый")
            case .later: return L("Позже")
            }
        }
    }

    @State private var preset: InterfaceCreatePreset = .internet
    @State private var name = ""
    @State private var proto = "dhcp"
    @State private var selectedDevice = ""
    @State private var useCustomDevice = false
    @State private var customDevice = ""

    @State private var ipaddr = ""
    @State private var netmask = "255.255.255.0"
    @State private var gateway = ""
    @State private var dns = ""
    @State private var username = ""
    @State private var password = ""
    @State private var server = ""
    @State private var uplink = ""
    @State private var autoGre = true
    @State private var pptpEncryption: PPTPEncryptionMode = .required128
    @State private var mtu = ""
    @State private var reqprefix = "auto"
    @State private var enabled = true
    @State private var zone = ""
    @State private var allowWithoutZone = false

    @State private var userEditedName = false
    @State private var userEditedZone = false
    @State private var userEditedProto = false
    @State private var lastSuggestedName = ""
    @State private var showAdvancedDevices = false
    @State private var showAdvancedSection = false

    // AmneziaWG vpn config state
    @State private var vpnMode: VPNConfigMode = .file
    @State private var pickingConfFile = false
    @State private var pickedConfName = ""
    @State private var parsedConf: AWGConfig?
    @State private var pastedConfText = ""
    @State private var showPasteConf = false
    @State private var confReadError: String?
    @State private var selectedSavedKeyID = ""

    @State private var xrayURLText = ""
    @State private var xraySubscription: XraySubscription?
    @State private var xraySelectedProfileID: String?
    @State private var xrayFetchError: String?
    @State private var isFetchingXray = false
    @State private var xrayFixAudit: XrayParameterAudit?
    @State private var pendingXrayFixAction: (@MainActor () async -> Void)?
    @State private var xrayAdvancedExpanded = false
    @State private var xrayUserAgent = XraySubscriptionFetch.defaultUserAgent

    @State private var options: InterfaceCreateOptions?
    @State private var isLoadingOptions = false
    @State private var isSaving = false
    @State private var isClosing = false
    @State private var confReadTask: Task<Void, Never>?
    @State private var pendingCreateAction: (@MainActor () async -> Void)?
    @State private var dangerousCreateWarning: InterfaceEditWarningReport?
    @State private var pendingCreateConfirmation: (() -> Void)?

    private let onSubmitCreate: ((@escaping @MainActor () async -> Void) -> Void)?
    private let reqprefixChoices = ["auto", "56", "60", "64", "no"]

    public init(onSubmitCreate: ((@escaping @MainActor () async -> Void) -> Void)? = nil) {
        self.onSubmitCreate = onSubmitCreate
    }

    /// Basic structural validation preserving protocol & zone compatibility rules.
    public static func canCreate(name: String, proto: String, zone: String, existingNames: Set<String>) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("-"),
              InterfaceStateRow.isOnePort(trimmed),
              !InterfaceCreateRule.reservedNames.contains(trimmed.lowercased()),
              !existingNames.contains(trimmed),
              InterfaceCreateRule.supportedProtocols.contains(proto),
              InterfaceCreateRule.isValidZone(zone) else {
            return false
        }
        return true
    }

    private var effectiveOptions: InterfaceCreateOptions {
        options ?? InterfaceCreateOptions.fallback(interfaces: service.status?.interfaces ?? [])
    }

    private var availableProtocols: [String] {
        InterfaceCreateRule.availableProtocols(from: options)
    }

    private var presetProtocols: [String] {
        preset.allowedProtocols(from: availableProtocols)
    }

    private var compatibleDevices: [InterfaceCreateOptions.DeviceOption] {
        InterfaceCreateRule.compatibleDevices(from: effectiveOptions.devices, proto: proto)
    }

    private var recommendedDevices: [InterfaceCreateOptions.DeviceOption] {
        preset.recommendedDevices(from: compatibleDevices, proto: proto)
    }

    private var visibleDevices: [InterfaceCreateOptions.DeviceOption] {
        if showAdvancedDevices {
            return compatibleDevices
        }
        var filtered = recommendedDevices
        if !selectedDevice.isEmpty,
           !filtered.contains(where: { $0.name == selectedDevice }),
           let match = compatibleDevices.first(where: { $0.name == selectedDevice }) {
            filtered.append(match)
        }
        return filtered.isEmpty ? compatibleDevices : filtered
    }

    private var effectiveDevice: String {
        guard InterfaceCreateRule.usesDevice(proto: proto) else { return "" }
        return useCustomDevice ? customDevice.trimmingCharacters(in: .whitespacesAndNewlines) : selectedDevice
    }

    private var existingNames: Set<String> {
        Set((service.status?.interfaces ?? []).map(\.name))
    }

    private var selectedSavedKey: SavedKey? {
        service.savedKeys.first { $0.id == selectedSavedKeyID }
    }

    private var validationError: String? {
        if let base = InterfaceCreateRule.validate(
            name: name,
            proto: proto,
            device: effectiveDevice,
            existingNames: existingNames,
            zone: zone,
            ipaddr: ipaddr,
            netmask: netmask,
            username: username,
            server: server,
            password: password
        ) {
            return base
        }
        if proto != "dhcpv6" && proto != "none",
           let mtuError = InterfaceCreateRule.isValidMTU(mtu) {
            return mtuError
        }
        if let zoneError = InterfaceCreateRule.zoneValidationError(
            zone: zone,
            proto: proto,
            availableZones: effectiveOptions.zones,
            optionsLoaded: options != nil,
            allowWithoutZone: allowWithoutZone
        ) {
            return zoneError
        }
        if proto == "amneziawg" {
            switch vpnMode {
            case .file:
                if let parsedConf {
                    if !parsedConf.isComplete {
                        return L("В конфиге не хватает полей: \(parsedConf.problems.joined(separator: ", ")).")
                    }
                } else {
                    return L("Выберите файл .conf, вставьте текст конфига или переключитесь на «Позже».")
                }
            case .saved:
                if selectedSavedKey == nil {
                    return L("Выберите сохранённую конфигурацию на Wi‑Fi роутере.")
                }
            case .later:
                break
            }
        }
        if proto == "xray" {
            let trimmedURL = xrayURLText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let sub = xraySubscription {
                if xraySelectedProfileID == nil || !sub.profiles.contains(where: { $0.id == xraySelectedProfileID }) {
                    return L("Выберите сервер из списка подписки.")
                }
            } else if !trimmedURL.isEmpty {
                return L("Нажмите «Загрузить список» и выберите сервер, либо очистите ссылку.")
            }
        }
        return nil
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("Сценарий"), selection: $preset) {
                        ForEach(InterfaceCreatePreset.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Text(preset.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text(L("Сценарий"))
                }
                .themedListRowBackground()

                Section {
                    TextField(L("Имя интерфейса"), text: $name)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif

                    Picker(L("Протокол"), selection: protoBinding) {
                        ForEach(presetProtocols, id: \.self) { p in
                            Text(InterfaceCreateRule.protocolTitle(p)).tag(p)
                        }
                    }

                    Text(InterfaceCreateRule.protocolSubtitle(proto))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if NetworkInterfaceInfo.isIPv6NamedInterface(name) && proto == "dhcp" {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(L("Для интерфейса \(name.trimmingCharacters(in: .whitespacesAndNewlines)) рекомендуется протокол DHCPv6 вместо DHCP (IPv4)."), systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                            if presetProtocols.contains("dhcpv6") {
                                Button(L("Выбрать DHCPv6")) {
                                    userEditedProto = true
                                    proto = "dhcpv6"
                                    reconcileProtocolSelection(for: "dhcpv6")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                } header: {
                    Text(L("Основное"))
                } footer: {
                    if isLoadingOptions {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(L("Загрузка протоколов, устройств и зон с Wi‑Fi роутера…"))
                        }
                    }
                }
                .themedListRowBackground()

                deviceSection
                    .themedListRowBackground()

                protocolParametersSection
                    .themedListRowBackground()

                firewallZoneSection
                    .themedListRowBackground()

                advancedOpenWrtSection
                    .themedListRowBackground()

                if let validationError, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(validationError)
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .themedListRowBackground()
                }
            }
            .themedInsetGroupedList()
            .pageBackground()
            .navigationTitle(L("Новый интерфейс"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .inlineToolbarTitleAlignment()
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена")) { requestDismiss() }
                        .disabled(isSaving || isClosing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Group {
                        if #available(iOS 26.0, macOS 26.0, *) {
                            Button(role: .confirm) {
                                create()
                            }
                        } else {
                            Button(L("Создать")) {
                                create()
                            }
                            .primaryActionButtonStyle()
                        }
                    }
                    .disabled(validationError != nil || isSaving || isClosing || service.isBusy)
                }
            }
            .fileCopyImporter(isPresented: $pickingConfFile, allowedContentTypes: FileImportContentTypes.awgConfig) { result in
                switch result {
                case .success(let url):
                    readConfFile(url)
                case .failure(let err):
                    confReadError = err.localizedDescription
                }
            }
            .sheet(item: $xrayFixAudit, onDismiss: {
                guard let action = pendingXrayFixAction else { return }
                pendingXrayFixAction = nil
                scheduleCreateAfterDismiss(action)
            }) { audit in
                XrayParameterFixSheet(
                    audit: audit,
                    onCancel: {
                        xrayFixAudit = nil
                    },
                    onApply: { proposed in
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let selectedProfile = xraySubscription?.profiles.first { $0.id == xraySelectedProfileID }
                        let service = self.service
                        pendingXrayFixAction = {
                            _ = await service.createXrayInterface(
                                name: trimmed,
                                zone: proposed.zone,
                                profile: selectedProfile,
                                ipAddress: proposed.ipaddr
                            )
                        }
                        xrayFixAudit = nil
                    }
                )
            }
            .task {
                applyPresetDefaults(forceName: true, forceZone: true)
                await loadOptions()
            }
            .onDisappear {
                confReadTask?.cancel()
                confReadTask = nil
            }
            .onChange(of: name) { _, newValue in
                if newValue != lastSuggestedName {
                    userEditedName = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                if !userEditedProto && NetworkInterfaceInfo.isIPv6NamedInterface(newValue) && presetProtocols.contains("dhcpv6") && proto != "dhcpv6" {
                    proto = "dhcpv6"
                    reconcileProtocolSelection(for: "dhcpv6")
                }
            }
            .alert(
                L("Предупреждение перед созданием"),
                isPresented: Binding(
                    get: { dangerousCreateWarning != nil },
                    set: { if !$0 { dangerousCreateWarning = nil; pendingCreateConfirmation = nil } }
                ),
                presenting: dangerousCreateWarning
            ) { _ in
                Button(L("Отмена"), role: .cancel) {
                    dangerousCreateWarning = nil
                    pendingCreateConfirmation = nil
                }
                Button(L("Всё равно создать"), role: .destructive) {
                    let proceed = pendingCreateConfirmation
                    dangerousCreateWarning = nil
                    pendingCreateConfirmation = nil
                    proceed?()
                }
            } message: { report in
                Text(report.message)
            }
            .onChange(of: preset) { _, newPreset in
                applyPresetChange(newPreset)
            }
            .onChange(of: proto) { _, newProto in
                reconcileProtocolSelection(for: newProto)
            }
            .onChange(of: service.connection) { _, newValue in
                guard isSaving else { return }
                if case .connected = newValue { return }
                requestDismiss()
            }
        }
        .interactiveDismissDisabled(isSaving || isClosing)
        .commandStatusAlerts(
            inSheet: true,
            deferConfirm: isSaving || isClosing,
            isClosing: isClosing,
            onReadyToDismiss: { dismiss() },
            onAfterDisappear: {
                if let action = pendingCreateAction {
                    pendingCreateAction = nil
                    Task { @MainActor in
                        await action()
                    }
                }
            }
        )
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 580)
        #endif
    }

    @ViewBuilder
    private var deviceSection: some View {
        Section {
            if !InterfaceCreateRule.usesDevice(proto: proto) {
                Label(
                    L("Устройство создаётся самим VPN — выбор физического порта для этого протокола недоступен."),
                    systemImage: "network.badge.shield.half.filled"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Picker(L("Устройство"), selection: devicePickerBinding) {
                    if !InterfaceCreateRule.requiresDevice(proto: proto) {
                        Text(L("Не выбрано")).tag("")
                    }
                    ForEach(visibleDevices) { dev in
                        Text(dev.displayTitle).tag(dev.name)
                    }
                    if showAdvancedDevices || useCustomDevice {
                        Text(L("Другое устройство…")).tag("__custom__")
                    }
                }

                if useCustomDevice {
                    TextField(L("Имя устройства"), text: $customDevice)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }

                if compatibleDevices.count > recommendedDevices.count || compatibleDevices.contains(where: \.isAdvanced) || useCustomDevice {
                    Toggle(L("Показать системные устройства и псевдонимы"), isOn: $showAdvancedDevices)
                }
            }
        } header: {
            Text(L("Устройство"))
        } footer: {
            if InterfaceCreateRule.requiresDevice(proto: proto) {
                Text(L("PPPoE требует физический порт, мост или VLAN — псевдонимы @интерфейс и VPN несовместимы."))
            } else if InterfaceCreateRule.usesDevice(proto: proto) {
                Text(showAdvancedDevices
                    ? L("Несовместимые с выбранным протоколом устройства скрыты автоматически.")
                    : L("Показаны устройства, подходящие для выбранного сценария."))
            }
        }
    }

    @ViewBuilder
    private var protocolParametersSection: some View {
        switch proto {
        case "amneziawg":
            amneziawgSection
        case "xray":
            xraySection
        case "wireguard":
            Section {
                Text(L("Ключи и пиры WireGuard настраиваются после создания в параметрах интерфейса."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text(L("Параметры VPN"))
            }
        case "static":
            Section(L("Параметры статического IPv4")) {
                TextField(L("IPv4-адрес"), text: $ipaddr)
                    .autocorrectionDisabled()
                TextField(L("Маска подсети"), text: $netmask)
                    .autocorrectionDisabled()
                TextField(L("Шлюз (необязательно)"), text: $gateway)
                    .autocorrectionDisabled()
                TextField(L("DNS через пробел (необязательно)"), text: $dns)
                    .autocorrectionDisabled()
            }
        case "pppoe":
            Section(L("Параметры PPPoE")) {
                TextField(L("Имя пользователя"), text: $username)
                    .autocorrectionDisabled()
                SecureField(L("Пароль"), text: $password)
                    .privacySensitive()
            }
        case "pptp", "l2tp":
            Section {
                TextField(L("Сервер (IP или домен)"), text: $server)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                TextField(L("Имя пользователя"), text: $username)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField(L("Пароль"), text: $password)
                    .privacySensitive()
                let uplinks = VPNUplinkOption.available(from: service.status?.interfaces ?? [])
                Picker(L("Подключение (аплинк)"), selection: $uplink) {
                    Text(L("Автоматически (основной маршрут)")).tag("")
                    ForEach(uplinks) { opt in
                        Text(opt.title).tag(opt.name)
                    }
                }
                if proto == "pptp" {
                    Picker(L("Шифрование"), selection: $pptpEncryption) {
                        ForEach(PPTPEncryptionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Toggle(L("Разрешить GRE автоматически"), isOn: $autoGre)
                    Text(L("PPTP передаёт данные через протокол GRE. Приложение откроет его в файрволе для выбранного подключения. Выключайте, только если правила файрвола настраиваете сами или GRE уже разрешён."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !missingPPTPPackages.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(
                                L("Не установлены пакеты: \(missingPPTPPackages.joined(separator: ", ")). Без них VPN PPTP/GRE может не подняться."),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            if service.packageManager != "none" {
                                Button(L("Установить недостающие пакеты")) {
                                    let pkgs = missingPPTPPackages
                                    Task { await service.installPackages(pkgs) }
                                }
                                .font(.footnote.weight(.medium))
                            }
                        }
                    }
                } else if proto == "l2tp" && !missingL2TPPackages.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(
                            L("Не установлен пакет xl2tpd. Без него L2TP не поднимется."),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        if service.packageManager != "none" {
                            Button(L("Установить xl2tpd")) {
                                Task { await service.installPackages(["xl2tpd"]) }
                            }
                            .font(.footnote.weight(.medium))
                        }
                    }
                }
            } header: {
                Text(proto == "pptp" ? L("Параметры PPTP") : L("Параметры L2TP"))
            }
        case "none":
            Section(L("Параметры")) {
                Toggle(L("Поднимать устройство при старте"), isOn: $enabled)
            }
        default:
            EmptyView()
        }
    }

    private var advancedSummary: String {
        var parts: [String] = []
        let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mtuClean.isEmpty {
            parts.append("MTU \(mtuClean)")
        } else if proto == "amneziawg" {
            let confMTU = (vpnMode == .file ? parsedConf?.mtu : nil) ?? ""
            parts.append(confMTU.isEmpty ? "MTU 1280" : "MTU \(confMTU)")
        }
        parts.append(enabled ? L("автозапуск") : L("без автозапуска"))
        return parts.joined(separator: " · ")
    }

    private var protoBinding: Binding<String> {
        Binding(
            get: { proto },
            set: { newValue in
                proto = newValue
                userEditedProto = true
                allowWithoutZone = false
            }
        )
    }

    private var zoneBinding: Binding<String> {
        Binding(
            get: { zone },
            set: { newValue in
                zone = newValue
                userEditedZone = true
                if !newValue.isEmpty {
                    allowWithoutZone = false
                }
            }
        )
    }

    private var firewallZoneSection: some View {
        Section {
            Picker(L("Зона"), selection: zoneBinding) {
                Text(L("Не назначена")).tag("")
                if !zone.isEmpty, !effectiveOptions.zones.contains(zone) {
                    Text(zone).tag(zone)
                }
                ForEach(effectiveOptions.zones, id: \.self) { z in
                    Text(z).tag(z)
                }
            }

            if let fallbackNotice = InterfaceCreateRule.zoneFallbackNotice(
                preset: preset,
                zone: zone,
                availableZones: effectiveOptions.zones,
                optionsLoaded: options != nil
            ) {
                Text(fallbackNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if zone.isEmpty, proto != "none", options != nil {
                Toggle(L("Создать без зоны файрвола"), isOn: $allowWithoutZone)
            }
        } header: {
            Text(L("Зона файрвола"))
        } footer: {
            Text(L("Определяет правила доступа и NAT: для интернета и VPN обычно «wan» или «vpn», для домашней сети — «lan»."))
        }
    }

    private var advancedOpenWrtSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showAdvancedSection) {
                if proto == "dhcpv6" {
                    Picker(L("Запрос IPv6-префикса"), selection: $reqprefix) {
                        ForEach(reqprefixChoices, id: \.self) { val in
                            Text(val == "auto" ? L("Автоматически (auto)") : (val == "no" ? L("Отключено (no)") : "/\(val)")).tag(val)
                        }
                    }
                }

                if proto == "dhcp" {
                    TextField(L("DNS через пробел (необязательно)"), text: $dns)
                        .autocorrectionDisabled()
                }

                if proto != "dhcpv6" && proto != "none" {
                    TextField(
                        proto == "pppoe"
                            ? L("MTU (по умолчанию 1492)")
                            : (proto == "amneziawg" ? L("MTU (из .conf, формы или 1280)") : L("MTU (необязательно)")),
                        text: $mtu
                    )
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                }

                if proto != "none" {
                    Toggle(L("Включен"), isOn: $enabled)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Расширенные параметры (OpenWrt)"))
                    if !showAdvancedSection {
                        Text(advancedSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var amneziawgSection: some View {
        Section {
            Picker(L("Ключ и конфигурация"), selection: $vpnMode) {
                ForEach(VPNConfigMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            switch vpnMode {
            case .file:
                Button {
                    pickingConfFile = true
                } label: {
                    Label(
                        pickedConfName.isEmpty ? L("Выбрать файл .conf…") : L("Заменить: \(pickedConfName)"),
                        systemImage: "doc.badge.plus"
                    )
                }
                Toggle(L("Вставить конфиг текстом"), isOn: $showPasteConf)
                if showPasteConf {
                    TextEditor(text: $pastedConfText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 110, maxHeight: 160)
                        .privacySensitive()
                        .onChange(of: pastedConfText) { _, newText in
                            let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else {
                                if pickedConfName == "pasted.conf" {
                                    parsedConf = nil
                                    pickedConfName = ""
                                }
                                return
                            }
                            let cfg = AWGConfig.parse(trimmed)
                            parsedConf = cfg
                            pickedConfName = "pasted.conf"
                            confReadError = cfg.isComplete ? nil : L("Это не похоже на конфиг AmneziaWG: \(cfg.problems.joined(separator: ", ")).")
                        }
                }
                if let confReadError {
                    Text(confReadError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if let parsedConf, parsedConf.isComplete {
                    LabeledContent(L("Сервер")) {
                        Text(parsedConf.endpoint)
                            .monospacedDigit()
                            .sensitiveAddress(parsedConf.endpoint)
                    }
                    .font(.caption)
                    LabeledContent(L("Адрес в VPN")) {
                        Text(parsedConf.address)
                            .monospacedDigit()
                            .sensitiveAddress(parsedConf.address)
                    }
                    .font(.caption)
                    if !parsedConf.mtu.isEmpty {
                        LabeledContent(L("MTU"), value: parsedConf.mtu)
                            .font(.caption)
                    }
                    if !parsedConf.listenPort.isEmpty {
                        LabeledContent(L("Порт прослушивания"), value: parsedConf.listenPort)
                            .font(.caption)
                    }
                    if !parsedConf.dns.isEmpty {
                        LabeledContent(L("DNS")) {
                            Text(parsedConf.dns)
                                .monospacedDigit()
                                .sensitiveAddress(parsedConf.dns)
                        }
                        .font(.caption)
                    }
                }

            case .saved:
                if service.savedKeys.isEmpty {
                    Text(L("На Wi‑Fi роутере пока нет сохранённых конфигураций. Выберите файл .conf или «Позже»."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker(L("Конфигурация"), selection: $selectedSavedKeyID) {
                        ForEach(service.savedKeys) { k in
                            Text("\(k.title) (\(k.endpoint))").tag(k.id)
                        }
                    }
                    if let selectedSavedKey {
                        LabeledContent(L("Адрес в VPN")) {
                            Text(selectedSavedKey.address)
                                .monospacedDigit()
                                .sensitiveAddress(selectedSavedKey.address)
                        }
                        .font(.caption)
                    }
                }

            case .later:
                Text(L("Создаст интерфейс AmneziaWG без ключей — файл .conf можно назначить позже на экране «VPN»."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L("Конфигурация VPN"))
        }
    }

    @ViewBuilder
    private var xraySection: some View {
        Section {
            TextField(L("Ссылка подписки (https://…)"), text: $xrayURLText)
                .privacySensitive()
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif

            Button {
                Task { await fetchXraySubscription() }
            } label: {
                HStack {
                    Label(L("Загрузить список серверов"), systemImage: "arrow.down.circle")
                    if isFetchingXray {
                        Spacer()
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(xrayURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isFetchingXray || isSaving)

            if let xrayFetchError {
                Label(xrayFetchError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let sub = xraySubscription {
                if sub.profiles.isEmpty {
                    Label(L("Подписка добавлена, но получено 0 серверов."), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Label(L("Подписка добавлена, получено серверов: \(sub.profiles.count)"), systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if let title = sub.title, !title.isEmpty {
                    LabeledContent(L("Подписка"), value: title)
                        .font(.caption)
                }
                ForEach(sub.profiles) { profile in
                    Button {
                        xraySelectedProfileID = profile.id
                    } label: {
                        HStack(spacing: 10) {
                            if let flag = profile.flag {
                                Text(flag)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.displayName)
                                    .foregroundStyle(.primary)
                                Text(profile.protocolSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if xraySelectedProfileID == profile.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } else if xrayURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(L("Можно оставить пустым и добавить подписку позже на вкладке «VPN»."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            DisclosureGroup(L("Дополнительно"), isExpanded: $xrayAdvancedExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    FieldLabel(L("User-Agent"))
                    HStack(spacing: 8) {
                        TextField("", text: $xrayUserAgent)
                            .inputField(.name)
                        Button(L("Сбросить")) {
                            xrayUserAgent = XraySubscriptionFetch.defaultUserAgent
                        }
                        .disabled(xrayUserAgent == XraySubscriptionFetch.defaultUserAgent)
                    }
                    if !xrayUserAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       XraySubscriptionFetch.validateUserAgent(xrayUserAgent) == nil {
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
        } header: {
            Text(L("Подписка Xray"))
        }
    }

    private func fetchXraySubscription() async {
        xrayFetchError = nil
        xraySelectedProfileID = nil
        isFetchingXray = true
        defer { isFetchingXray = false }
        let targetName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "xray" : name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let sub = try await service.fetchXraySubscription(url: xrayURLText, for: targetName, userAgent: xrayUserAgent)
            xraySubscription = sub
            if sub.profiles.count == 1 {
                xraySelectedProfileID = sub.profiles.first?.id
            }
        } catch {
            xraySubscription = nil
            xrayFetchError = error.localizedDescription
        }
    }

    private var devicePickerBinding: Binding<String> {
        Binding(
            get: { useCustomDevice ? "__custom__" : selectedDevice },
            set: { val in
                if val == "__custom__" {
                    useCustomDevice = true
                } else {
                    useCustomDevice = false
                    selectedDevice = val
                }
            }
        )
    }

    private var missingPPTPPackages: [String] {
        guard !service.packageReports.isEmpty else { return [] }
        return PPTPEncryptionMode.requiredPackages.filter { pkg in
            service.packageReports.first(where: { $0.name == pkg })?.installed == false
        }
    }

    private var missingL2TPPackages: [String] {
        guard !service.packageReports.isEmpty else { return [] }
        return service.packageReports.first(where: { $0.name == "xl2tpd" })?.installed == false ? ["xl2tpd"] : []
    }

    private func loadOptions() async {
        isLoadingOptions = true
        defer { isLoadingOptions = false }
        async let optsLoad = service.loadInterfaceCreateOptions()
        await service.loadKeys()
        await service.loadPackages()
        await service.loadXrayUserAgent()
        xrayUserAgent = service.xrayUserAgent
        if let loaded = await optsLoad {
            options = loaded
            let allowed = presetProtocols
            if !userEditedProto || !allowed.contains(proto), let first = allowed.first {
                proto = first
            }
            applyPresetDefaults(forceName: !userEditedName, forceZone: !userEditedZone)
            reconcileProtocolSelection(for: proto)
        }
        if selectedSavedKeyID.isEmpty, let firstKey = service.savedKeys.first {
            selectedSavedKeyID = firstKey.id
        }
    }

    private func applyPresetChange(_ target: InterfaceCreatePreset) {
        userEditedProto = false
        allowWithoutZone = false
        let allowed = target.allowedProtocols(from: availableProtocols)
        if let first = allowed.first {
            proto = first
        }
        showAdvancedDevices = false
        selectedDevice = ""
        useCustomDevice = false
        customDevice = ""
        applyPresetDefaults(forceName: !userEditedName, forceZone: !userEditedZone)
        reconcileProtocolSelection(for: proto)
    }

    private func applyPresetDefaults(forceName: Bool, forceZone: Bool) {
        if forceZone {
            zone = preset.defaultZone(from: effectiveOptions.zones)
        }
        if forceName || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let suggested = preset.suggestedName(existing: existingNames, proto: proto)
            lastSuggestedName = suggested
            name = suggested
            userEditedName = false
        }
    }

    private func reconcileProtocolSelection(for targetProto: String) {
        if !userEditedName {
            applyPresetDefaults(forceName: true, forceZone: false)
        }
        if !InterfaceCreateRule.usesDevice(proto: targetProto) {
            selectedDevice = ""
            useCustomDevice = false
            customDevice = ""
            if targetProto == "amneziawg",
               selectedSavedKeyID.isEmpty,
               let firstKey = service.savedKeys.first {
                selectedSavedKeyID = firstKey.id
            }
            return
        }
        let validNames: Set<String>
        if showAdvancedDevices {
            validNames = Set(InterfaceCreateRule.compatibleDevices(from: effectiveOptions.devices, proto: targetProto).map(\.name))
        } else {
            validNames = Set(recommendedDevices.map(\.name))
        }
        if !useCustomDevice && !selectedDevice.isEmpty && !validNames.contains(selectedDevice) {
            selectedDevice = ""
        }
        if InterfaceCreateRule.requiresDevice(proto: targetProto) && !useCustomDevice && selectedDevice.isEmpty {
            selectedDevice = visibleDevices.first?.name ?? compatibleDevices.first?.name ?? ""
        }
    }

    private func readConfFile(_ url: URL) {
        confReadError = nil
        confReadTask?.cancel()
        confReadTask = Task { @MainActor in
            defer { confReadTask = nil }
            let data: Data
            do {
                data = try await ImportedFileReader.readData(
                    from: url,
                    maxBytes: ImportedFileReader.maxConfigBytes
                )
            } catch is CancellationError {
                return
            } catch {
                parsedConf = nil
                pickedConfName = url.lastPathComponent
                confReadError = error.localizedDescription
                return
            }
            guard !Task.isCancelled else { return }
            guard let text = AWGConfig.decodeText(from: data) else {
                confReadError = L("Не удалось прочитать файл.")
                return
            }
            let cfg = AWGConfig.parse(text)
            guard cfg.isComplete else {
                parsedConf = nil
                pickedConfName = url.lastPathComponent
                confReadError = L("Это не похоже на конфиг AmneziaWG: \(cfg.problems.joined(separator: ", ")).")
                return
            }
            parsedConf = cfg
            pickedConfName = url.lastPathComponent
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var idx = 0
                while existingNames.contains("awg\(idx)") { idx += 1 }
                let suggested = "awg\(idx)"
                lastSuggestedName = suggested
                name = suggested
                userEditedName = false
            }
        }
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validationError == nil else { return }

        let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = self.service

        if proto == "amneziawg", vpnMode == .file, let parsedConf {
            let fileName = pickedConfName.isEmpty ? "\(trimmed).conf" : pickedConfName
            let targetZone = zone
            scheduleCreateAfterDismiss {
                _ = await service.createAmneziaWGInterface(
                    name: trimmed,
                    config: parsedConf,
                    originalName: fileName,
                    zone: targetZone,
                    mtu: mtuClean
                )
            }
            return
        }

        if proto == "amneziawg", vpnMode == .saved, let selectedSavedKey {
            let targetZone = zone
            scheduleCreateAfterDismiss {
                _ = await service.createAmneziaWGInterface(
                    name: trimmed,
                    savedKey: selectedSavedKey,
                    zone: targetZone,
                    mtu: mtuClean
                )
            }
            return
        }

        if proto == "xray" {
            let selectedProfile = xraySubscription?.profiles.first { $0.id == xraySelectedProfileID }
            if let selectedProfile {
                let audit = XrayParameterGuard.evaluate(
                    interfaceName: trimmed,
                    proto: "static",
                    device: XrayCorrectParameters.defaultDevice,
                    ipAddress: XrayCorrectParameters.defaultIP,
                    netmask: XrayCorrectParameters.defaultNetmask,
                    gateway: nil,
                    zone: zone.isEmpty ? nil : zone,
                    existingInterfaces: service.status?.interfaces ?? []
                )
                if audit.needsCorrection {
                    xrayFixAudit = audit
                    return
                }
                scheduleCreateAfterDismiss {
                    _ = await service.createXrayInterface(
                        name: trimmed,
                        zone: audit.proposed.zone,
                        profile: selectedProfile,
                        ipAddress: audit.proposed.ipaddr
                    )
                }
            } else {
                let targetZone = zone
                scheduleCreateAfterDismiss {
                    _ = await service.createXrayInterface(
                        name: trimmed,
                        zone: targetZone,
                        profile: nil
                    )
                }
            }
            return
        }

        var params: [String: String] = [
            "proto": proto,
            "enabled": enabled ? "1" : "0",
        ]
        if InterfaceCreateRule.usesDevice(proto: proto) && !effectiveDevice.isEmpty {
            params["device"] = effectiveDevice
        }

        switch proto {
        case "dhcp":
            let dnsClean = dns.trimmingCharacters(in: .whitespacesAndNewlines)
            if !dnsClean.isEmpty { params["dns"] = dnsClean }
            let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
            if !mtuClean.isEmpty { params["mtu"] = mtuClean }
        case "static":
            let ipClean = ipaddr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ipClean.isEmpty { params["ipaddr"] = ipClean }
            let maskClean = netmask.trimmingCharacters(in: .whitespacesAndNewlines)
            if !maskClean.isEmpty && !ipClean.contains("/") { params["netmask"] = maskClean }
            let gwClean = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
            if !gwClean.isEmpty { params["gateway"] = gwClean }
            let dnsClean = dns.trimmingCharacters(in: .whitespacesAndNewlines)
            if !dnsClean.isEmpty { params["dns"] = dnsClean }
            let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
            if !mtuClean.isEmpty { params["mtu"] = mtuClean }
        case "pppoe":
            params["username"] = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !password.isEmpty { params["password"] = password }
            let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
            if !mtuClean.isEmpty { params["mtu"] = mtuClean }
        case "pptp", "l2tp":
            params["server"] = server.trimmingCharacters(in: .whitespacesAndNewlines)
            params["username"] = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !password.isEmpty { params["password"] = password }
            params["uplink"] = uplink
            if proto == "pptp" {
                params["pppd_options"] = pptpEncryption.pppdOptions
                params["auto_gre"] = autoGre ? "1" : "0"
            }
            let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
            if !mtuClean.isEmpty { params["mtu"] = mtuClean }
        case "dhcpv6":
            params["reqprefix"] = reqprefix
        case "amneziawg", "wireguard":
            let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
            if !mtuClean.isEmpty { params["mtu"] = mtuClean }
        default:
            break
        }

        if !zone.isEmpty {
            params["zone"] = zone
        }

        let finalParams = params
        let candidate = NetworkInterfaceInfo(
            name: trimmed,
            device: effectiveDevice.isEmpty ? nil : effectiveDevice,
            proto: proto,
            zone: zone.isEmpty ? nil : zone
        )
        let warningReport = InterfaceEditWarningGuard.evaluate(
            interface: candidate,
            originalProto: proto,
            newProto: proto,
            originalZone: zone,
            newZone: zone,
            ipAddress: ipaddr,
            netmask: netmask,
            existingInterfaces: service.status?.interfaces ?? [],
            device: effectiveDevice.isEmpty ? nil : effectiveDevice,
            warnOnWANDisruption: false
        )
        if warningReport.hasWarnings {
            dangerousCreateWarning = warningReport
            pendingCreateConfirmation = {
                scheduleCreateAfterDismiss {
                    _ = await service.createInterface(name: trimmed, params: finalParams)
                }
            }
            return
        }
        scheduleCreateAfterDismiss {
            _ = await service.createInterface(name: trimmed, params: finalParams)
        }
    }

    private func scheduleCreateAfterDismiss(_ action: @escaping @MainActor () async -> Void) {
        if let onSubmitCreate {
            isClosing = true
            onSubmitCreate(action)
        } else {
            pendingCreateAction = action
            requestDismiss()
        }
    }

    private func requestDismiss() {
        guard !isClosing else { return }
        isClosing = true
    }
}
