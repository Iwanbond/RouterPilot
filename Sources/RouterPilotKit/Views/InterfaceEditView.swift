import SwiftUI

public struct InterfaceEditView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    public let interface: NetworkInterfaceInfo

    @State private var protoValue: String
    @State private var ipaddrValue: String
    @State private var netmaskValue: String
    @State private var gatewayValue: String
    @State private var usernameValue: String
    @State private var passwordValue: String
    @State private var passwordRevealed = false
    @State private var mtuValue: String
    @State private var enabledValue: Bool
    @State private var dnsValue: String
    @State private var macaddrValue: String
    @State private var metricValue: String
    @State private var zoneValue: String
    @State private var mssfixValue: Bool
    @State private var dhcpEnabledValue: Bool
    @State private var dhcpStartValue: Int
    @State private var dhcpLimitValue: Int
    @State private var dhcpLeaseValue: String
    @State private var reqprefixValue: String

    @State private var validationError: String?
    @State private var isSaving = false

    public static let supportedProtocols: Set<String> = ["dhcp", "dhcpv6", "static", "pppoe"]
    public var isSupportedProto: Bool { Self.supportedProtocols.contains(protoValue) }

    public var proto: String { protoValue }
    public var ipaddr: String { ipaddrValue }
    public var netmask: String { netmaskValue }
    public var gateway: String { gatewayValue }
    public var username: String { usernameValue }
    public var password: String { passwordValue }
    public var mtu: String { mtuValue }
    public var enabled: Bool { enabledValue }
    public var dns: String { dnsValue }
    public var macaddr: String { macaddrValue }
    public var metric: String { metricValue }
    public var zone: String { zoneValue }
    public var mssfix: Bool { mssfixValue }
    public var dhcpEnabled: Bool { dhcpEnabledValue }
    public var dhcpStart: Int { dhcpStartValue }
    public var dhcpLimit: Int { dhcpLimitValue }
    public var dhcpLease: String { dhcpLeaseValue }
    public var reqprefix: String { reqprefixValue }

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
        reqprefix: String? = nil
    ) {
        self.interface = interface
        let rawProto = proto ?? interface.proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        _protoValue = State(initialValue: rawProto)
        _reqprefixValue = State(initialValue: reqprefix ?? interface.reqprefix ?? "auto")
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
        interface.kind == .lan || zone.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "lan"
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
            .toolbarTitleDisplayMode(.inline)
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
            // Opening editor always re-reads fresh data from the router
            await service.loadInterfaces()
            if let fresh = service.status?.interfaces.first(where: { $0.name == interface.name }), !fresh.isStale {
                let rawProto = fresh.proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                protoValue = rawProto
                if let rp = fresh.reqprefix, !rp.isEmpty { reqprefixValue = rp }
                if let ip = fresh.ipAddress, !ip.isEmpty { ipaddrValue = ip }
                if let mask = fresh.netmask, !mask.isEmpty { netmaskValue = mask }
                if let gw = fresh.gateway, !gw.isEmpty { gatewayValue = gw }
                enabledValue = fresh.isUp
                if !fresh.dnsServers.isEmpty { dnsValue = fresh.dnsServers.joined(separator: " ") }
                if let z = fresh.zone, !z.isEmpty { zoneValue = z }
            }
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

                if isSupportedProto {
                    Picker("Протокол", selection: $protoValue) {
                        Text("DHCP-клиент").tag("dhcp")
                        Text("DHCPv6-клиент").tag("dhcpv6")
                        Text("Статический IP").tag("static")
                        Text("PPPoE").tag("pppoe")
                    }
                    .pickerStyle(.segmented)
                } else {
                    HStack {
                        Text("Протокол")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(protoValue)
                            .font(.body.weight(.medium))
                    }
                    Text("Протокол «\(protoValue)» не поддерживается для изменения. Параметры протокола доступны только для чтения.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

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
                } else if proto == "dhcpv6" {
                    HStack {
                        Text("Запрос IPv6-префикса")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $reqprefixValue) {
                            Text("Автоматически (auto)").tag("auto")
                            Text("Отключено (no)").tag("no")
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
                    FieldLabel(proto == "dhcpv6" ? "DNS-серверы (IPv6 через пробел)" : "DNS-серверы (IPv4 через пробел)")
                    TextField(proto == "dhcpv6" ? "2001:4860:4860::8888 2606:4700:4700::1111" : "77.88.8.8 1.1.1.1", text: $dnsValue)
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
        } else if proto == "dhcpv6" {
            let trimmedReqPrefix = reqprefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedReqPrefix.isEmpty && !Self.isValidReqPrefix(trimmedReqPrefix) {
                return "Некорректный запрос IPv6-префикса (auto, no или 1–64)"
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
        if !trimmedDNS.isEmpty && !Self.isValidDNSList(trimmedDNS, isIPv6: proto == "dhcpv6") {
            return proto == "dhcpv6" ? "Некорректный список DNS (укажите IPv6 через пробел)" : "Некорректный список DNS (укажите IPv4 через пробел)"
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
        } else if proto == "dhcpv6" {
            let rp = reqprefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rp.isEmpty { params["reqprefix"] = rp }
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

        // Applying changes re-reads fresh data from the router; writing from cached data is prohibited
        await service.loadInterfaces()
        if let current = service.status?.interfaces.first(where: { $0.name == interface.name }), current.isStale {
            isSaving = false
            validationError = "Данные интерфейса устарели. Проверьте соединение с роутером перед сохранением."
            return
        }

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
}
