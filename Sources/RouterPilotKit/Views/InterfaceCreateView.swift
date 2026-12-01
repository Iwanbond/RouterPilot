import SwiftUI

/// LuCI-faithful interface creation sheet backed by real router protocol/device/zone discovery (#55).
public struct InterfaceCreateView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss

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

    @State private var options: InterfaceCreateOptions?
    @State private var isLoadingOptions = false
    @State private var isSaving = false

    private let reqprefixChoices = ["auto", "56", "60", "64", "no"]

    public init() {}

    /// Basic structural validation preserving protocol & zone compatibility rules.
    public static func canCreate(name: String, proto: String, zone: String, existingNames: Set<String>) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard InterfaceStateRow.isOnePort(trimmed),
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

    private var validationError: String? {
        InterfaceCreateRule.validate(
            name: name,
            proto: proto,
            device: effectiveDevice,
            existingNames: existingNames,
            zone: zone,
            ipaddr: ipaddr,
            netmask: netmask,
            username: username
        )
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("Например: wan2 или dmz"), text: $name)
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
                    } else if options?.protocols.contains(where: { $0 == "amneziawg" || $0 == "wireguard" }) == true {
                        Text(L("Для добавления нового туннеля с ключами используйте раздел ключей в настройках."))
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
            .task {
                await loadOptions()
            }
            .onChange(of: proto) { _, newProto in
                reconcileDeviceSelection(for: newProto)
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 540)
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
        case "amneziawg", "wireguard":
            Section(L("Параметры туннеля")) {
                TextField(L("MTU (необязательно)"), text: $mtu)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                Toggle(L("Автозапуск при старте"), isOn: $enabled)
            }
        default:
            Section(L("Параметры DHCP")) {
                TextField(L("DNS через пробел (необязательно)"), text: $dns)
                    .autocorrectionDisabled()
                Toggle(L("Автозапуск при старте"), isOn: $enabled)
            }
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
        if let loaded = await service.loadInterfaceCreateOptions() {
            options = loaded
            if !availableProtocols.contains(proto), let first = availableProtocols.first {
                proto = first
            }
            reconcileDeviceSelection(for: proto)
        }
    }

    private func reconcileDeviceSelection(for targetProto: String) {
        if !InterfaceCreateRule.usesDevice(proto: targetProto) {
            selectedDevice = ""
            useCustomDevice = false
            customDevice = ""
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

    private func create() async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validationError == nil else { return }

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

        isSaving = true
        let ok = await service.createInterface(name: trimmed, params: params)
        isSaving = false
        if ok {
            dismiss()
        }
    }
}
