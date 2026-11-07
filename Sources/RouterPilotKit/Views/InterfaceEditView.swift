import SwiftUI

public struct InterfaceEditView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    public let interface: NetworkInterfaceInfo

    @State var protoValue: String
    @State var ipaddrValue: String
    @State var netmaskValue: String
    @State var gatewayValue: String
    @State var usernameValue: String
    @State var passwordValue: String
    @State public var passwordRevealed = false
    @State var mtuValue: String
    @State var enabledValue: Bool
    @State var dnsValue: String
    @State var macaddrValue: String
    @State var metricValue: String
    @State var zoneValue: String
    @State var mssfixValue: Bool
    @State var dhcpEnabledValue: Bool
    @State var dhcpStartValue: Int
    @State var dhcpLimitValue: Int
    @State var dhcpLeaseValue: String

    @State public var validationError: String?
    @State public var isSaving = false

    public var proto: String {
        get { protoValue }
        set { _protoValue = State(initialValue: newValue) }
    }
    public var ipaddr: String {
        get { ipaddrValue }
        set { _ipaddrValue = State(initialValue: newValue) }
    }
    public var netmask: String {
        get { netmaskValue }
        set { _netmaskValue = State(initialValue: newValue) }
    }
    public var gateway: String {
        get { gatewayValue }
        set { _gatewayValue = State(initialValue: newValue) }
    }
    public var username: String {
        get { usernameValue }
        set { _usernameValue = State(initialValue: newValue) }
    }
    public var password: String {
        get { passwordValue }
        set { _passwordValue = State(initialValue: newValue) }
    }
    public var mtu: String {
        get { mtuValue }
        set { _mtuValue = State(initialValue: newValue) }
    }
    public var enabled: Bool {
        get { enabledValue }
        set { _enabledValue = State(initialValue: newValue) }
    }
    public var dns: String {
        get { dnsValue }
        set { _dnsValue = State(initialValue: newValue) }
    }
    public var macaddr: String {
        get { macaddrValue }
        set { _macaddrValue = State(initialValue: newValue) }
    }
    public var metric: String {
        get { metricValue }
        set { _metricValue = State(initialValue: newValue) }
    }
    public var zone: String {
        get { zoneValue }
        set { _zoneValue = State(initialValue: newValue) }
    }
    public var mssfix: Bool {
        get { mssfixValue }
        set { _mssfixValue = State(initialValue: newValue) }
    }
    public var dhcpEnabled: Bool {
        get { dhcpEnabledValue }
        set { _dhcpEnabledValue = State(initialValue: newValue) }
    }
    public var dhcpStart: Int {
        get { dhcpStartValue }
        set { _dhcpStartValue = State(initialValue: newValue) }
    }
    public var dhcpLimit: Int {
        get { dhcpLimitValue }
        set { _dhcpLimitValue = State(initialValue: newValue) }
    }
    public var dhcpLease: String {
        get { dhcpLeaseValue }
        set { _dhcpLeaseValue = State(initialValue: newValue) }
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
        dhcpLease: String? = nil
    ) {
        self.interface = interface
        let rawProto = proto ?? interface.proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        _protoValue = State(initialValue: ["dhcp", "static", "pppoe"].contains(rawProto) ? rawProto : "dhcp")
        _ipaddrValue = State(initialValue: ipaddr ?? interface.ipAddress ?? "")
        _netmaskValue = State(initialValue: netmask ?? interface.netmask ?? "255.255.255.0")
        _gatewayValue = State(initialValue: gateway ?? interface.gateway ?? "")
        _usernameValue = State(initialValue: username ?? "")
        _passwordValue = State(initialValue: password ?? "")
        _mtuValue = State(initialValue: mtu ?? (interface.kind == .vpn ? "1280" : "1500"))
        _enabledValue = State(initialValue: enabled ?? interface.isUp)
        _dnsValue = State(initialValue: dns ?? interface.dnsServers.joined(separator: " "))
        _macaddrValue = State(initialValue: macaddr ?? "")
        _metricValue = State(initialValue: metric ?? "")
        _zoneValue = State(initialValue: zone ?? interface.zone ?? "")
        _mssfixValue = State(initialValue: mssfix ?? false)
        _dhcpEnabledValue = State(initialValue: dhcpEnabled ?? true)
        _dhcpStartValue = State(initialValue: dhcpStart ?? 100)
        _dhcpLimitValue = State(initialValue: dhcpLimit ?? 150)
        _dhcpLeaseValue = State(initialValue: dhcpLease ?? "12h")
    }

    public var isLAN: Bool {
        let z = zone.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return z == "lan" || interface.name.lowercased().contains("lan")
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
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
                    advancedSection
                    firewallSection

                    if isLAN {
                        dhcpSection
                    }
                }
                .pagePadding()
            }
            .navigationTitle("Настройки \(interface.name)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Применить") {
                        Task { await save() }
                    }
                    .disabled(isSaving)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
        .task {
            if passwordValue.isEmpty, let saved = service.interfacePassword(interface: interface.name) {
                passwordValue = saved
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
        #if os(iOS)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                passwordRevealed = false
            }
        }
        #endif
    }

    private func seedDHCP(from s: RouterSettings) {
        if let st = Int(s.dhcpStart), st >= 2, st <= 254 { dhcpStartValue = st }
        if let lm = Int(s.dhcpLimit), lm >= 1 { dhcpLimitValue = lm }
        if !s.dhcpLease.isEmpty { dhcpLeaseValue = s.dhcpLease }
    }

    // MARK: - Sections

    private var generalSection: some View {
        Card(title: "Общие настройки") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Имя интерфейса")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(interface.name)
                        .font(.body.weight(.medium))
                }

                Picker("Протокол", selection: $protoValue) {
                    Text("DHCP-клиент").tag("dhcp")
                    Text("Статический IP").tag("static")
                    Text("PPPoE").tag("pppoe")
                }
                .pickerStyle(.segmented)

                if proto == "static" {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("IPv4-адрес")
                        TextField("192.168.1.100", text: $ipaddrValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Маска подсети")
                        TextField("255.255.255.0", text: $netmaskValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Шлюз")
                        TextField("192.168.1.1", text: $gatewayValue)
                            .inputField(.address)
                    }
                } else if proto == "pppoe" {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Имя пользователя (логин)")
                        TextField("Логин провайдера", text: $usernameValue)
                            .inputField(.name)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Пароль")
                        SecretField(
                            prompt: "Пароль провайдера",
                            text: $passwordValue,
                            kind: .password,
                            revealed: $passwordRevealed,
                            id: "pppoe.password"
                        )
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("MTU (576–9200)")
                    TextField("1500", text: $mtuValue)
                        .inputField(.address)
                }

                Toggle("Включен", isOn: $enabledValue)
            }
        }
    }

    private var advancedSection: some View {
        Card(title: "Расширенные настройки") {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("DNS-серверы (IPv4 через пробел)")
                    TextField("77.88.8.8 1.1.1.1", text: $dnsValue)
                        .inputField(.address)
                }

                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Клонирование MAC-адреса")
                    TextField("AA:BB:CC:DD:EE:FF", text: $macaddrValue)
                        .inputField(.address)
                }

                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Метрика шлюза (0–65535)")
                    TextField("10", text: $metricValue)
                        .inputField(.address)
                }
            }
        }
    }

    private var firewallSection: some View {
        Card(title: "Брандмауэр") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Зона")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $zoneValue) {
                        Text("Не назначено").tag("")
                        Text("WAN").tag("wan")
                        Text("LAN").tag("lan")
                        Text("Туннель").tag("vpn")
                    }
                    .pickerStyle(.menu)
                }

                Toggle("MSS Clamping (mssfix)", isOn: $mssfixValue)
            }
        }
    }

    private var dhcpSection: some View {
        Card(title: "DHCP-сервер") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("DHCP-сервер", isOn: $dhcpEnabledValue)

                if dhcpEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Начало пула адресов (2–254)")
                        TextField("100", value: $dhcpStartValue, format: .number)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Лимит адресов (1–253)")
                        TextField("150", value: $dhcpLimitValue, format: .number)
                            .inputField(.address)
                    }

                    HStack {
                        Text("Время аренды")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $dhcpLeaseValue) {
                            Text("1 час").tag("1h")
                            Text("6 часов").tag("6h")
                            Text("12 часов").tag("12h")
                            Text("24 часа").tag("24h")
                            Text("7 дней").tag("7d")
                            Text("Бессрочно").tag("infinite")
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
            return "MTU должен быть в диапазоне 576–9200"
        }
        if proto == "static" {
            if !Self.isValidIPv4(ipaddr) {
                return "Некорректный IPv4-адрес"
            }
            if !Self.isValidIPv4(netmask) {
                return "Некорректная маска подсети"
            }
            let trimmedGW = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedGW.isEmpty && !Self.isValidIPv4(trimmedGW) {
                return "Некорректный шлюз"
            }
        } else if proto == "pppoe" {
            if !Self.isValidUsername(username) {
                return "Логин PPPoE может содержать только латинские буквы, цифры и символы . _ @ -"
            }
        }
        let trimmedMac = macaddr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMac.isEmpty && !Self.isValidMAC(trimmedMac) {
            return "Некорректный MAC-адрес (формат: AA:BB:CC:DD:EE:FF)"
        }
        let trimmedMetric = metric.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMetric.isEmpty && !Self.isValidMetric(trimmedMetric) {
            return "Метрика должна быть в диапазоне 0–65535"
        }
        let trimmedDNS = dns.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDNS.isEmpty && !Self.isValidDNSList(trimmedDNS) {
            return "Некорректный список DNS (укажите IPv4 через пробел)"
        }
        if isLAN && dhcpEnabled {
            if dhcpStart < 2 || dhcpStart > 254 {
                return "Начало пула должно быть в диапазоне 2..254"
            }
            if dhcpLimit < 1 || (dhcpStart + dhcpLimit - 1) > 254 {
                return "Пул адресов выходит за пределы .254"
            }
        }
        return nil
    }

    public func buildParams() -> [String: String] {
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
        } else if proto == "pppoe" {
            params["username"] = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !password.isEmpty { params["password"] = password }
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
        if let err = validate() {
            validationError = err
            return
        }
        validationError = nil
        isSaving = true

        let params = buildParams()
        let ok = await service.ifaceSet(interface.name, params: params)
        if ok {
            if isLAN && dhcpEnabled {
                await service.setDHCP(start: dhcpStart, limit: dhcpLimit, lease: dhcpLease)
            }
            isSaving = false
            dismiss()
        } else {
            isSaving = false
            validationError = service.lastError ?? "Не удалось применить настройки интерфейса"
        }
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

    public static func isValidDNSList(_ str: String) -> Bool {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let list = trimmed.split(separator: " ").map(String.init)
        return !list.isEmpty && list.allSatisfy { isValidIPv4($0) }
    }
}
