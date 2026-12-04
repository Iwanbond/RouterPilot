import SwiftUI
import UniformTypeIdentifiers

/// LuCI-faithful interface creation sheet backed by real router protocol/device/zone discovery (#55),
/// supporting standard L2/L3 interfaces as well as AmneziaWG/WireGuard tunnels with inline config import.
public struct InterfaceCreateView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss

    enum TunnelConfigMode: String, CaseIterable, Identifiable {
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
    @State private var mtu = ""
    @State private var reqprefix = "auto"
    @State private var enabled = true
    @State private var zone = ""

    // AmneziaWG tunnel config state
    @State private var tunnelMode: TunnelConfigMode = .file
    @State private var pickingConfFile = false
    @State private var pickedConfName = ""
    @State private var parsedConf: AWGConfig?
    @State private var pastedConfText = ""
    @State private var showPasteConf = false
    @State private var confReadError: String?
    @State private var selectedSavedKeyID = ""

    @State private var options: InterfaceCreateOptions?
    @State private var isLoadingOptions = false
    @State private var isSaving = false
    @State private var waitingForPendingDecision = false

    private let reqprefixChoices = ["auto", "56", "60", "64", "no"]

    public init() {}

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

    private var compatibleDevices: [InterfaceCreateOptions.DeviceOption] {
        InterfaceCreateRule.compatibleDevices(from: effectiveOptions.devices, proto: proto)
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
            username: username
        ) {
            return base
        }
        if proto == "amneziawg" {
            switch tunnelMode {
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
        return nil
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        proto == "amneziawg" || proto == "wireguard"
                            ? L("Например: awg2 или vpn0")
                            : L("Например: wan2 или dmz"),
                        text: $name
                    )
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif

                    Picker(L("Протокол"), selection: $proto) {
                        ForEach(availableProtocols, id: \.self) { p in
                            Text(InterfaceCreateRule.protocolTitle(p)).tag(p)
                        }
                    }

                    Text(InterfaceCreateRule.protocolSubtitle(proto))
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

                deviceSection

                protocolParametersSection

                Section(L("Зона межсетевого экрана")) {
                    Picker(L("Зона (Firewall)"), selection: $zone) {
                        Text(L("Не назначена")).tag("")
                        ForEach(effectiveOptions.zones, id: \.self) { z in
                            Text(z).tag(z)
                        }
                    }
                }

                if let validationError, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        Label(validationError, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle(L("Новый интерфейс"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отменить")) { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Создать")) {
                        Task { await create() }
                    }
                    .primaryActionButtonStyle()
                    .disabled(validationError != nil || isSaving || service.isBusy)
                }
            }
            .fileImporter(isPresented: $pickingConfFile, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url):
                    readConfFile(url)
                case .failure(let err):
                    confReadError = err.localizedDescription
                }
            }
            .task {
                await loadOptions()
            }
            .onChange(of: proto) { _, newProto in
                reconcileProtocolSelection(for: newProto)
            }
            .onChange(of: service.pendingConfirm) { _, newPending in
                if waitingForPendingDecision, newPending == nil {
                    waitingForPendingDecision = false
                    dismiss()
                }
            }
            .onChange(of: service.connection) { _, newValue in
                guard isSaving || waitingForPendingDecision else { return }
                if case .connected = newValue { return }
                waitingForPendingDecision = false
                dismiss()
            }
        }
        .commandStatusAlerts(inSheet: true, deferConfirm: isSaving)
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 580)
        #endif
    }

    @ViewBuilder
    private var deviceSection: some View {
        Section {
            if !InterfaceCreateRule.usesDevice(proto: proto) {
                Label(
                    L("Устройство создаётся самим туннелем — выбор физического порта для этого протокола недоступен."),
                    systemImage: "network.badge.shield.half.filled"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Picker(L("Устройство"), selection: devicePickerBinding) {
                    if !InterfaceCreateRule.requiresDevice(proto: proto) {
                        Text(L("Не выбрано")).tag("")
                    }
                    ForEach(compatibleDevices) { dev in
                        Text(deviceLabel(dev)).tag(dev.name)
                    }
                    Text(L("Другое устройство…")).tag("__custom__")
                }

                if useCustomDevice {
                    TextField(L("Например: eth0.10 или br-lan"), text: $customDevice)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
            }
        } header: {
            Text(L("Устройство"))
        } footer: {
            if InterfaceCreateRule.requiresDevice(proto: proto) {
                Text(L("PPPoE требует физический порт, мост или VLAN — псевдонимы @интерфейс и туннели несовместимы."))
            } else if InterfaceCreateRule.usesDevice(proto: proto) {
                Text(L("Несовместимые с выбранным протоколом устройства скрыты автоматически."))
            }
        }
    }

    @ViewBuilder
    private var protocolParametersSection: some View {
        switch proto {
        case "amneziawg":
            amneziawgSection
        case "wireguard":
            Section {
                TextField(L("MTU (необязательно)"), text: $mtu)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                Toggle(L("Автозапуск при старте"), isOn: $enabled)
            } header: {
                Text(L("Параметры туннеля"))
            } footer: {
                Text(L("Ключи и пиры WireGuard настраиваются после создания в параметрах интерфейса."))
            }
        case "static":
            Section(L("Параметры статического IPv4")) {
                TextField(L("IPv4-адрес (192.168.2.1)"), text: $ipaddr)
                    .autocorrectionDisabled()
                TextField(L("Маска (255.255.255.0)"), text: $netmask)
                    .autocorrectionDisabled()
                TextField(L("Шлюз (необязательно)"), text: $gateway)
                    .autocorrectionDisabled()
                TextField(L("DNS через пробел (необязательно)"), text: $dns)
                    .autocorrectionDisabled()
                Toggle(L("Автозапуск при старте"), isOn: $enabled)
            }
        case "pppoe":
            Section(L("Параметры PPPoE")) {
                TextField(L("Имя пользователя"), text: $username)
                    .autocorrectionDisabled()
                SecureField(L("Пароль"), text: $password)
                TextField(L("MTU (по умолчанию 1492)"), text: $mtu)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                Toggle(L("Автозапуск при старте"), isOn: $enabled)
            }
        case "dhcpv6":
            Section(L("Параметры DHCPv6")) {
                Picker(L("Запрос префикса IPv6"), selection: $reqprefix) {
                    ForEach(reqprefixChoices, id: \.self) { val in
                        Text(val == "auto" ? L("Авто") : (val == "no" ? L("Отключён") : "/\(val)")).tag(val)
                    }
                }
                Toggle(L("Автозапуск при старте"), isOn: $enabled)
            }
        case "none":
            Section(L("Параметры")) {
                Toggle(L("Поднимать устройство при старте"), isOn: $enabled)
            }
        default:
            Section(L("Параметры DHCP")) {
                TextField(L("DNS через пробел (необязательно)"), text: $dns)
                    .autocorrectionDisabled()
                Toggle(L("Автозапуск при старте"), isOn: $enabled)
            }
        }
    }

    @ViewBuilder
    private var amneziawgSection: some View {
        Section {
            Picker(L("Ключ и конфигурация"), selection: $tunnelMode) {
                ForEach(TunnelConfigMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            switch tunnelMode {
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
                    LabeledContent(L("Сервер"), value: parsedConf.endpoint)
                        .font(.caption)
                    LabeledContent(L("Адрес в туннеле"), value: parsedConf.address)
                        .font(.caption)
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
                        LabeledContent(L("Адрес в туннеле"), value: selectedSavedKey.address)
                            .font(.caption)
                    }
                }

            case .later:
                TextField(L("MTU (необязательно)"), text: $mtu)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                Toggle(L("Автозапуск при старте"), isOn: $enabled)
                Text(L("Создаст интерфейс AmneziaWG без ключей — файл .conf можно назначить позже на экране «Туннели»."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L("Конфигурация туннеля"))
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

    private func deviceLabel(_ dev: InterfaceCreateOptions.DeviceOption) -> String {
        if dev.usedBy.isEmpty {
            return "\(dev.name) · \(dev.kindTitle)"
        }
        return "\(dev.name) · \(dev.kindTitle) (\(dev.usedBy.joined(separator: ", ")))"
    }

    private func loadOptions() async {
        isLoadingOptions = true
        defer { isLoadingOptions = false }
        async let optsLoad = service.loadInterfaceCreateOptions()
        await service.loadKeys()
        if let loaded = await optsLoad {
            options = loaded
            if !availableProtocols.contains(proto), let first = availableProtocols.first {
                proto = first
            }
            reconcileProtocolSelection(for: proto)
        }
        if selectedSavedKeyID.isEmpty, let firstKey = service.savedKeys.first {
            selectedSavedKeyID = firstKey.id
        }
    }

    private func reconcileProtocolSelection(for targetProto: String) {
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
        let validNames = Set(InterfaceCreateRule.compatibleDevices(from: effectiveOptions.devices, proto: targetProto).map(\.name))
        if !useCustomDevice && !selectedDevice.isEmpty && !validNames.contains(selectedDevice) {
            selectedDevice = ""
        }
        if InterfaceCreateRule.requiresDevice(proto: targetProto) && !useCustomDevice && selectedDevice.isEmpty {
            selectedDevice = compatibleDevices.first?.name ?? ""
        }
    }

    private func readConfFile(_ url: URL) {
        confReadError = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let text = AWGConfig.decodeText(from: data) else {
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
            name = "awg\(idx)"
        }
    }

    private func create() async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validationError == nil else { return }

        isSaving = true
        defer { isSaving = false }

        if proto == "amneziawg", tunnelMode == .file, let parsedConf {
            let fileName = pickedConfName.isEmpty ? "\(trimmed).conf" : pickedConfName
            let ok = await service.createAmneziaWGInterface(
                name: trimmed,
                config: parsedConf,
                originalName: fileName,
                zone: zone
            )
            if ok {
                finishCreateAfterApply()
            }
            return
        }

        if proto == "amneziawg", tunnelMode == .saved, let selectedSavedKey {
            let ok = await service.createAmneziaWGInterface(
                name: trimmed,
                savedKey: selectedSavedKey,
                zone: zone
            )
            if ok {
                finishCreateAfterApply()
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
        case "static":
            let ipClean = ipaddr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ipClean.isEmpty { params["ipaddr"] = ipClean }
            let maskClean = netmask.trimmingCharacters(in: .whitespacesAndNewlines)
            if !maskClean.isEmpty && !ipClean.contains("/") { params["netmask"] = maskClean }
            let gwClean = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
            if !gwClean.isEmpty { params["gateway"] = gwClean }
            let dnsClean = dns.trimmingCharacters(in: .whitespacesAndNewlines)
            if !dnsClean.isEmpty { params["dns"] = dnsClean }
        case "pppoe":
            params["username"] = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !password.isEmpty { params["password"] = password }
            let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
            if !mtuClean.isEmpty { params["mtu"] = mtuClean }
        case "dhcpv6":
            params["reqprefix"] = reqprefix
        case "amneziawg", "wireguard":
            let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
            if !mtuClean.isEmpty { params["mtu"] = mtuClean }
        case "dhcp":
            let dnsClean = dns.trimmingCharacters(in: .whitespacesAndNewlines)
            if !dnsClean.isEmpty { params["dns"] = dnsClean }
        default:
            break
        }

        if !zone.isEmpty {
            params["zone"] = zone
        }

        let ok = await service.createInterface(name: trimmed, params: params)
        if ok {
            finishCreateAfterApply()
        }
    }

    private func finishCreateAfterApply() {
        if service.pendingConfirm != nil {
            // Stay open so `.commandStatusAlerts(inSheet: true)` transitions directly from
            // progress to Safe Apply confirm inside the create sheet with the full 90 s countdown.
            waitingForPendingDecision = true
        } else {
            dismiss()
        }
    }
}
