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
        existingInterfaces: [NetworkInterfaceInfo]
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
