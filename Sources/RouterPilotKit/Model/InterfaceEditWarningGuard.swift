import Foundation

/// A specific dangerous configuration detected when manually editing an interface (#72).
public enum InterfaceEditWarning: Equatable, Sendable {
    /// Changing protocol on a VPN or tun interface to a dangerous or unsupported value.
    case vpnInvalidProto(interfaceName: String, proto: String)
    /// Placing a VPN/tun interface in the `wan` firewall zone.
    case vpnInWanZone(interfaceName: String)
    /// Removing a VPN/tun interface from the `vpn` firewall zone (breaking `lan -> vpn` forwarding).
    case vpnRemovedFromVpnZone(interfaceName: String, newZone: String?)
    /// IPv4 subnet of the edited interface overlaps with another interface on the router.
    case subnetOverlap(interfaceName: String, subnet: String, otherInterface: String, otherSubnet: String)
    /// Another interface on the same physical device already uses IPv4 `dhcp`.
    case duplicateDHCPv4(interfaceName: String, device: String, otherInterface: String)
    /// An IPv6-named interface (`wan6`, `lan6`, etc.) is configured with IPv4 `dhcp` instead of `dhcpv6`.
    case ipv6InterfaceUsesDHCPv4(interfaceName: String)
    /// A WAN / default-gateway change that may disconnect the router or interrupt internet access.
    case wanDisruptiveChange(interfaceName: String)
    /// Switching an interface with working IPv4 to an IPv6-only protocol (`dhcpv6`, etc.).
    case ipv6OnlyProtoDropsWorkingIPv4(interfaceName: String)

    /// Short Russian warning text explaining what is wrong and what it threatens.
    /// Never includes secrets, passwords, or keys.
    public var localizedDescription: String {
        switch self {
        case .vpnInvalidProto(let name, let proto):
            let shown = proto.isEmpty ? L("не задан") : proto
            return L("Протокол «\(shown)» не подходит для VPN-интерфейса «\(name)» — туннель перестанет работать.")
        case .vpnInWanZone(let name):
            return L("VPN-интерфейс «\(name)» окажется в зоне wan — маршрутизация VPN и пересылка lan → vpn сломаются.")
        case .vpnRemovedFromVpnZone(let name, let newZone):
            let shown = (newZone?.isEmpty == false) ? newZone! : L("не назначена")
            return L("VPN-интерфейс «\(name)» будет убран из зоны vpn (новая зона: \(shown)) — пропадёт пересылка трафика lan → vpn.")
        case .subnetOverlap(let name, let subnet, let other, let otherSubnet):
            return L("Подсеть интерфейса «\(name)» (\(subnet)) пересекается с «\(other)» (\(otherSubnet)) — возможна потеря связи и конфликт маршрутов.")
        case .duplicateDHCPv4(let name, let device, let other):
            return L("На устройстве «\(device)» уже есть DHCPv4-клиент «\(other)». Два DHCPv4 на одном устройстве для «\(name)» могут привести к потере адреса и шлюза.")
        case .ipv6InterfaceUsesDHCPv4(let name):
            return L("Для IPv6-интерфейса «\(name)» выбран протокол DHCP (IPv4) вместо DHCPv6 — адрес IPv4 может перехватить другой интерфейс.")
        case .wanDisruptiveChange(let name):
            return L("Изменение WAN-интерфейса «\(name)» может временно или полностью прервать доступ в интернет или связь с роутером. Если соединение пропадёт, роутер автоматически вернёт прежние настройки через 90 с.")
        case .ipv6OnlyProtoDropsWorkingIPv4(let name):
            return L("Интерфейс «\(name)» потеряет IPv4-адрес, и если провайдер не даёт IPv4 через IPv6, интернет по IPv4 пропадёт. IPv6 обычно настраивают отдельным интерфейсом вида wan6.")
        }
    }
}

/// Evaluation result for manual interface edits (#72).
public struct InterfaceEditWarningReport: Equatable, Sendable, Identifiable {
    public var id: String { interfaceName }
    public let interfaceName: String
    public let warnings: [InterfaceEditWarning]

    public var hasWarnings: Bool { !warnings.isEmpty }

    public var message: String {
        warnings.map(\.localizedDescription).joined(separator: "\n\n")
    }

    public init(interfaceName: String, warnings: [InterfaceEditWarning]) {
        self.interfaceName = interfaceName
        self.warnings = warnings
    }
}

/// Pure validator for dangerous combinations when manually editing any network interface (#72).
/// Produces warnings without false alarms on normal setups (dual NAT, bridge, private-subnet DHCP WAN,
/// or corrections such as moving a VPN interface from `wan` back to `vpn`).
public enum InterfaceEditWarningGuard {
    private static let vpnProtocols: Set<String> = [
        "amneziawg", "wireguard", "openvpn", "wg", "tun", "pptp", "l2tp"
    ]
    private static let dynamicOrNonVPNProtocols: Set<String> = [
        "dhcp", "dhcpv6", "pppoe"
    ]
    private static let ipv6OnlyProtocols: Set<String> = [
        "dhcpv6", "6in4", "6to4", "6rd", "dslite", "map"
    ]

    /// Returns true if the interface is a VPN or tun interface.
    public static func isVPNOrTun(_ interface: NetworkInterfaceInfo, originalProto: String) -> Bool {
        if interface.isVPN || interface.kind == .vpn || interface.resolvedVPNType == .xray {
            return true
        }
        let dev = (interface.device ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if dev.hasPrefix("tun") || dev.hasPrefix("xray") || dev.hasPrefix("awg") || dev.hasPrefix("wg") {
            return true
        }
        let origP = originalProto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return vpnProtocols.contains(origP)
    }

    /// Evaluates a manual edit to `interface` against the router's current `existingInterfaces`.
    public static func evaluate(
        interface: NetworkInterfaceInfo,
        originalProto: String,
        newProto: String,
        originalZone: String?,
        newZone: String?,
        ipAddress: String?,
        netmask: String?,
        existingInterfaces: [NetworkInterfaceInfo],
        device: String? = nil,
        isDisabling: Bool = false,
        wanParametersChanged: Bool = false,
        warnOnWANDisruption: Bool = false,
        ip6Address: String? = nil
    ) -> InterfaceEditWarningReport {
        var warnings: [InterfaceEditWarning] = []

        let origP = originalProto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let curP = newProto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let origZ = (originalZone ?? interface.zone ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let curZ = (newZone ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let vpnOrTun = isVPNOrTun(interface, originalProto: origP)

        // 1. Dangerous protocol on VPN/tun interfaces.
        if vpnOrTun {
            let dev = (interface.device ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isStaticTun = interface.resolvedVPNType == .xray || dev.hasPrefix("tun") || dev.hasPrefix("xray")

            if dynamicOrNonVPNProtocols.contains(curP) {
                warnings.append(.vpnInvalidProto(interfaceName: interface.name, proto: curP))
            } else if curP != origP {
                if isStaticTun {
                    // Changing a tun/Xray interface back to `static` is a fix, not a danger.
                    if curP != "static" {
                        warnings.append(.vpnInvalidProto(interfaceName: interface.name, proto: curP))
                    }
                } else if !vpnProtocols.contains(curP) {
                    warnings.append(.vpnInvalidProto(interfaceName: interface.name, proto: curP))
                }
            }
        }

        // 2. Dangerous firewall zone for VPN/tun interfaces.
        // Moving a VPN interface from `wan` (or unassigned) to `vpn` is a correction — no warning.
        if vpnOrTun {
            if curZ == "wan" {
                warnings.append(.vpnInWanZone(interfaceName: interface.name))
            } else if origZ == "vpn" && curZ != "vpn" {
                warnings.append(.vpnRemovedFromVpnZone(interfaceName: interface.name, newZone: curZ.isEmpty ? nil : curZ))
            }
        }

        // 3. IPv4 subnet overlap with any other interface (LAN, WAN, tun, additional LAN).
        // Only evaluated when the edited interface configures a static/explicit IPv4 address.
        // Private-subnet WAN via DHCP without overlap is normal (dual NAT / bridge) and stays quiet.
        if curP == "static" || vpnProtocols.contains(curP) {
            let rawIP = (ipAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawIP.isEmpty,
               let (candidateIP, candidatePrefix) = parseAddressAndPrefix(ip: rawIP, netmask: netmask),
               let candidateNum = XrayParameterGuard.parseIPv4(candidateIP) {
                for other in existingInterfaces {
                    if other.name == interface.name || other.name == "loopback" { continue }
                    guard let otherRawIP = other.ipAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !otherRawIP.isEmpty,
                          let (otherIP, otherPrefix) = parseAddressAndPrefix(ip: otherRawIP, netmask: other.netmask),
                          let otherNum = XrayParameterGuard.parseIPv4(otherIP) else {
                        continue
                    }
                    if XrayParameterGuard.subnetsOverlap(
                        ipA: candidateNum,
                        prefixA: candidatePrefix,
                        ipB: otherNum,
                        prefixB: otherPrefix
                    ) {
                        warnings.append(.subnetOverlap(
                            interfaceName: interface.name,
                            subnet: "\(candidateIP)/\(candidatePrefix)",
                            otherInterface: other.name,
                            otherSubnet: "\(otherIP)/\(otherPrefix)"
                        ))
                    }
                }
            }
        }

        // 4. Two IPv4 DHCP clients on the same device.
        let effectiveDev = (device ?? interface.device ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if curP == "dhcp", !effectiveDev.isEmpty {
            for other in existingInterfaces where other.name != interface.name && other.name != "loopback" {
                let otherProto = other.proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let otherDev = (other.device ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if otherProto == "dhcp", otherDev == effectiveDev {
                    warnings.append(.duplicateDHCPv4(
                        interfaceName: interface.name,
                        device: effectiveDev,
                        otherInterface: other.name
                    ))
                }
            }
        }

        // 5. `*6` interface (`wan6`, `lan6`, etc.) configured with IPv4 `dhcp`.
        if curP == "dhcp", NetworkInterfaceInfo.isIPv6NamedInterface(interface.name) {
            warnings.append(.ipv6InterfaceUsesDHCPv4(interfaceName: interface.name))
        }

        // 5b. Switching a non-`*6` interface with working IPv4 to an IPv6-only protocol.
        if !vpnOrTun,
           !NetworkInterfaceInfo.isIPv6NamedInterface(interface.name),
           curP != origP {
            let trimmedIP4 = (ipAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedIP6 = (ip6Address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let targetIsIPv6Only = ipv6OnlyProtocols.contains(curP)
                || (curP == "static" && trimmedIP4.isEmpty && !trimmedIP6.isEmpty)
            let hasRuntimeIPv4: Bool = {
                guard let raw = interface.ipAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty else { return false }
                let ipOnly = String(raw.split(separator: "/").first ?? Substring(raw))
                guard XrayParameterGuard.parseIPv4(ipOnly) != nil else { return false }
                return interface.isUp || !interface.isUpKnown
            }()
            let hasWorkingIPv4 = hasRuntimeIPv4 || interface.protection.isDefaultGateway
            if targetIsIPv6Only && hasWorkingIPv4 {
                warnings.append(.ipv6OnlyProtoDropsWorkingIPv4(interfaceName: interface.name))
            }
        }

        // 6. Disruptive WAN / default-gateway change warning.
        if warnOnWANDisruption && !vpnOrTun {
            let isWAN = origZ == "wan" || curZ == "wan"
                || interface.protection.isDefaultGateway
                || interface.name.lowercased() == "wan"
                || interface.name.lowercased() == "wan6"
            if isWAN && (curP != origP || curZ != origZ || isDisabling || wanParametersChanged) {
                warnings.append(.wanDisruptiveChange(interfaceName: interface.name))
            }
        }

        return InterfaceEditWarningReport(interfaceName: interface.name, warnings: warnings)
    }

    private static func parseAddressAndPrefix(ip: String, netmask: String?) -> (String, Int)? {
        let firstToken = ip.split(separator: " ").first.map(String.init) ?? ip
        if let slash = firstToken.firstIndex(of: "/") {
            let ipPart = String(firstToken[..<slash])
            guard XrayParameterGuard.parseIPv4(ipPart) != nil else { return nil }
            let pfxStr = String(firstToken[firstToken.index(after: slash)...])
            guard let pfx = Int(pfxStr), (0...32).contains(pfx) else { return nil }
            return (ipPart, pfx)
        }
        guard XrayParameterGuard.parseIPv4(firstToken) != nil else { return nil }
        if let mask = netmask?.trimmingCharacters(in: .whitespacesAndNewlines),
           !mask.isEmpty,
           let pfx = XrayParameterGuard.prefixLength(fromNetmask: mask) {
            return (firstToken, pfx)
        }
        return (firstToken, 32)
    }
}
