import Foundation

/// Describes a `/30` subnet collision between an Xray interface and another interface on the router.
public struct XraySubnetOverlap: Equatable, Sendable {
    public let xrayInterface: String
    public let otherInterface: String
    public let xraySubnet: String
    public let otherSubnet: String

    public init(xrayInterface: String, otherInterface: String, xraySubnet: String, otherSubnet: String) {
        self.xrayInterface = xrayInterface
        self.otherInterface = otherInterface
        self.xraySubnet = xraySubnet
        self.otherSubnet = otherSubnet
    }
}

/// Specific parameter mismatches that prevent an Xray interface from working properly.
public enum XrayParameterIssue: Equatable, Sendable {
    case invalidProto(String)
    case missingDevice
    case invalidSubnet(String?)
    case gatewayNotAllowed(String)
    case invalidZone(String?)
    case defaultRouteEnabled
    case peerDNSEnabled
    case missingTable100
    case missingFirewallMasqOrMtuFix
    case missingLanToVpnForwarding
    case subnetOverlap(XraySubnetOverlap)

    public var localizedDescription: String {
        switch self {
        case .invalidProto(let value):
            let shown = value.isEmpty ? L("не задан") : value
            return L("Протокол «\(shown)» не подходит — требуется static.")
        case .missingDevice:
            return L("Не указано tun-устройство (например, xray0).")
        case .invalidSubnet(let value):
            if let value, !value.isEmpty {
                return L("Адрес «\(value)» не из подсети /30.")
            }
            return L("Не задан адрес из подсети /30.")
        case .gatewayNotAllowed(let gw):
            return L("Шлюз «\(gw)» не должен указываться в UCI для Xray.")
        case .invalidZone(let zone):
            let shown = (zone?.isEmpty == false) ? zone! : L("не задана")
            return L("Зона файрвола «\(shown)» не подходит — требуется зона vpn.")
        case .defaultRouteEnabled:
            return L("Параметр defaultroute должен быть отключён (0).")
        case .peerDNSEnabled:
            return L("Параметр peerdns должен быть отключён (0).")
        case .missingTable100:
            return L("Отсутствует маршрут или правило маршрутизации для таблицы 100.")
        case .missingFirewallMasqOrMtuFix:
            return L("В зоне vpn должны быть включены masq и mtu_fix.")
        case .missingLanToVpnForwarding:
            return L("Отсутствует пересылка трафика lan → vpn.")
        case .subnetOverlap(let overlap):
            return L("Подсеть /30 (\(overlap.xraySubnet)) интерфейса «\(overlap.xrayInterface)» пересекается с интерфейсом «\(overlap.otherInterface)» (\(overlap.otherSubnet)).")
        }
    }
}

/// Canonical working UCI parameters for an Xray interface on OpenWrt.
public struct XrayCorrectParameters: Equatable, Sendable {
    public static let defaultDevice = "xray0"
    public static let defaultIP = "172.19.0.1"
    public static let defaultNetmask = "255.255.255.252"
    public static let defaultZone = "vpn"
    public static let routingTable = 100

    public let proto: String
    public let device: String
    public let ipaddr: String
    public let netmask: String
    public let defaultroute: String
    public let peerdns: String
    public let table: Int
    public let zone: String

    public var cidr: String { "\(ipaddr)/30" }

    public init(
        device: String = defaultDevice,
        ipaddr: String = defaultIP,
        netmask: String = defaultNetmask,
        zone: String = defaultZone
    ) {
        self.proto = "static"
        self.device = device.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.defaultDevice : device
        self.ipaddr = ipaddr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.defaultIP : ipaddr
        self.netmask = netmask
        self.defaultroute = "0"
        self.peerdns = "0"
        self.table = Self.routingTable
        self.zone = zone
    }
}

/// Result of auditing an Xray interface's proposed or live parameters.
public struct XrayParameterAudit: Equatable, Sendable, Identifiable {
    public var id: String { interfaceName }
    public let interfaceName: String
    public let issues: [XrayParameterIssue]
    public let overlap: XraySubnetOverlap?
    public let proposed: XrayCorrectParameters

    public var needsCorrection: Bool {
        !issues.isEmpty || overlap != nil
    }

    public init(
        interfaceName: String,
        issues: [XrayParameterIssue],
        overlap: XraySubnetOverlap?,
        proposed: XrayCorrectParameters
    ) {
        self.interfaceName = interfaceName
        self.issues = issues
        self.overlap = overlap
        self.proposed = proposed
    }
}

/// Pure validator and decision engine for Xray interface parameters (#71).
public enum XrayParameterGuard {
    /// Evaluates whether an Xray interface's parameters are valid or require showing
    /// the correction sheet before applying via Safe Apply.
    public static func evaluate(
        interfaceName: String,
        proto: String,
        device: String?,
        ipAddress: String?,
        netmask: String?,
        gateway: String?,
        defaultroute: String? = nil,
        peerdns: String? = nil,
        zone: String?,
        existingInterfaces: [NetworkInterfaceInfo],
        routerDriftReasons: [String] = [],
        routerOverlap: String? = nil
    ) -> XrayParameterAudit {
        var issues: [XrayParameterIssue] = []

        let cleanProto = proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleanProto != "static" {
            issues.append(.invalidProto(cleanProto))
        }

        let cleanDevice = (device ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanDevice.isEmpty {
            issues.append(.missingDevice)
        }

        let rawIP = (ipAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawMask = (netmask ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedIP30 = extractSlash30HostIP(ipAddress: rawIP, netmask: rawMask)
        if parsedIP30 == nil {
            issues.append(.invalidSubnet(rawIP.isEmpty ? nil : rawIP))
        }

        let cleanGW = (gateway ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanGW.isEmpty {
            issues.append(.gatewayNotAllowed(cleanGW))
        }

        if let dr = defaultroute?.trimmingCharacters(in: .whitespacesAndNewlines), !dr.isEmpty, dr != "0" {
            issues.append(.defaultRouteEnabled)
        }
        if let pd = peerdns?.trimmingCharacters(in: .whitespacesAndNewlines), !pd.isEmpty, pd != "0" {
            issues.append(.peerDNSEnabled)
        }

        let cleanZone = (zone ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanZone != XrayCorrectParameters.defaultZone {
            issues.append(.invalidZone(cleanZone.isEmpty ? nil : cleanZone))
        }

        // Merge router-side drift reasons (from `xray-check` / `xray-apply`).
        for reason in routerDriftReasons {
            switch reason {
            case "proto":
                if !issues.contains(where: { if case .invalidProto = $0 { return true }; return false }) {
                    issues.append(.invalidProto(cleanProto))
                }
            case "device":
                if !issues.contains(.missingDevice) {
                    issues.append(.missingDevice)
                }
            case "subnet":
                if !issues.contains(where: { if case .invalidSubnet = $0 { return true }; return false }) {
                    issues.append(.invalidSubnet(rawIP.isEmpty ? nil : rawIP))
                }
            case "gateway":
                if !issues.contains(where: { if case .gatewayNotAllowed = $0 { return true }; return false }) {
                    issues.append(.gatewayNotAllowed(cleanGW))
                }
            case "defaultroute":
                if !issues.contains(.defaultRouteEnabled) {
                    issues.append(.defaultRouteEnabled)
                }
            case "peerdns":
                if !issues.contains(.peerDNSEnabled) {
                    issues.append(.peerDNSEnabled)
                }
            case "table100":
                if !issues.contains(.missingTable100) {
                    issues.append(.missingTable100)
                }
            case "zone":
                if !issues.contains(where: { if case .invalidZone = $0 { return true }; return false }) {
                    issues.append(.invalidZone(cleanZone.isEmpty ? nil : cleanZone))
                }
            case "zone_masq":
                if !issues.contains(.missingFirewallMasqOrMtuFix) {
                    issues.append(.missingFirewallMasqOrMtuFix)
                }
            case "forwarding":
                if !issues.contains(.missingLanToVpnForwarding) {
                    issues.append(.missingLanToVpnForwarding)
                }
            default:
                break
            }
        }

        // Check /30 subnet overlap against other interfaces.
        let candidateIP = parsedIP30 ?? XrayCorrectParameters.defaultIP
        var overlap = findOverlap(
            interfaceName: interfaceName,
            candidateIP: candidateIP,
            candidatePrefix: 30,
            existingInterfaces: existingInterfaces
        )
        if overlap == nil, let rawOverlap = routerOverlap, !rawOverlap.isEmpty {
            let parts = rawOverlap.split(separator: "|", maxSplits: 1).map(String.init)
            if let otherIf = parts.first, !otherIf.isEmpty {
                let otherCIDR = parts.count > 1 ? parts[1] : ""
                overlap = XraySubnetOverlap(
                    xrayInterface: interfaceName,
                    otherInterface: otherIf,
                    xraySubnet: "\(candidateIP)/30",
                    otherSubnet: otherCIDR
                )
            }
        }
        if let overlap {
            issues.append(.subnetOverlap(overlap))
        }

        let proposedDevice = cleanDevice.isEmpty ? XrayCorrectParameters.defaultDevice : cleanDevice
        let proposedIP = pickNonOverlappingIP(
            interfaceName: interfaceName,
            preferredIP: candidateIP,
            existingInterfaces: existingInterfaces
        )
        let proposed = XrayCorrectParameters(
            device: proposedDevice,
            ipaddr: proposedIP,
            netmask: XrayCorrectParameters.defaultNetmask,
            zone: XrayCorrectParameters.defaultZone
        )

        return XrayParameterAudit(
            interfaceName: interfaceName,
            issues: issues,
            overlap: overlap,
            proposed: proposed
        )
    }

    /// Parses a dotted-quad IPv4 string into a 32-bit unsigned integer.
    public static func parseIPv4(_ text: String) -> UInt32? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard let byte = UInt32(part), byte <= 255, String(byte) == part else { return nil }
            result = (result << 8) | byte
        }
        return result
    }

    /// Converts a dotted-quad IPv4 netmask (e.g. `255.255.255.252`) to a CIDR prefix length.
    public static func prefixLength(fromNetmask mask: String) -> Int? {
        guard let num = parseIPv4(mask) else { return nil }
        var prefix = 0
        var bit: UInt32 = 1 << 31
        while bit > 0, (num & bit) != 0 {
            prefix += 1
            bit >>= 1
        }
        // Ensure no stray 1-bits after the first 0-bit.
        let expected: UInt32 = prefix == 0 ? 0 : (~UInt32(0) << (32 - prefix))
        return num == expected ? prefix : nil
    }

    /// Returns true if two IPv4 subnets overlap.
    public static func subnetsOverlap(ipA: UInt32, prefixA: Int, ipB: UInt32, prefixB: Int) -> Bool {
        let minPrefix = max(0, min(32, min(prefixA, prefixB)))
        if minPrefix == 0 { return true }
        let mask: UInt32 = ~UInt32(0) << (32 - minPrefix)
        return (ipA & mask) == (ipB & mask)
    }

    /// Returns the first overlapping interface for `candidateIP/candidatePrefix`, excluding `interfaceName` and `loopback`.
    public static func findOverlap(
        interfaceName: String,
        candidateIP: String,
        candidatePrefix: Int = 30,
        existingInterfaces: [NetworkInterfaceInfo]
    ) -> XraySubnetOverlap? {
        guard let targetNum = parseIPv4(candidateIP) else { return nil }
        for other in existingInterfaces {
            if other.name == interfaceName || other.name == "loopback" { continue }
            guard let otherRawIP = other.ipAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !otherRawIP.isEmpty else { continue }
            let (otherIPStr, otherPrefix) = parseAddressAndPrefix(ip: otherRawIP, netmask: other.netmask)
            guard let otherNum = parseIPv4(otherIPStr) else { continue }
            if subnetsOverlap(ipA: targetNum, prefixA: candidatePrefix, ipB: otherNum, prefixB: otherPrefix) {
                return XraySubnetOverlap(
                    xrayInterface: interfaceName,
                    otherInterface: other.name,
                    xraySubnet: "\(candidateIP)/\(candidatePrefix)",
                    otherSubnet: "\(otherIPStr)/\(otherPrefix)"
                )
            }
        }
        return nil
    }

    /// Picks a non-overlapping `/30` host IP, preferring `preferredIP` if it does not collide.
    public static func pickNonOverlappingIP(
        interfaceName: String,
        preferredIP: String,
        existingInterfaces: [NetworkInterfaceInfo]
    ) -> String {
        if parseIPv4(preferredIP) != nil,
           findOverlap(interfaceName: interfaceName, candidateIP: preferredIP, candidatePrefix: 30, existingInterfaces: existingInterfaces) == nil {
            return preferredIP
        }
        // Scan 172.19.0.1/30, 172.19.0.5/30, ..., 172.19.15.253/30 for a free /30.
        for third in 0..<16 {
            var fourth = 1
            while fourth < 254 {
                let candidate = "172.19.\(third).\(fourth)"
                if findOverlap(interfaceName: interfaceName, candidateIP: candidate, candidatePrefix: 30, existingInterfaces: existingInterfaces) == nil {
                    return candidate
                }
                fourth += 4
            }
        }
        return preferredIP
    }

    private static func extractSlash30HostIP(ipAddress: String, netmask: String) -> String? {
        guard !ipAddress.isEmpty else { return nil }
        if let slash = ipAddress.firstIndex(of: "/") {
            let ipPart = String(ipAddress[..<slash])
            let pfxPart = String(ipAddress[ipAddress.index(after: slash)...])
            guard pfxPart == "30", parseIPv4(ipPart) != nil else { return nil }
            return ipPart
        }
        guard netmask == XrayCorrectParameters.defaultNetmask, parseIPv4(ipAddress) != nil else {
            return nil
        }
        return ipAddress
    }

    private static func parseAddressAndPrefix(ip: String, netmask: String?) -> (String, Int) {
        let firstToken = ip.split(separator: " ").first.map(String.init) ?? ip
        if let slash = firstToken.firstIndex(of: "/") {
            let ipPart = String(firstToken[..<slash])
            let pfx = Int(firstToken[firstToken.index(after: slash)...]) ?? 32
            return (ipPart, max(0, min(32, pfx)))
        }
        if let mask = netmask?.trimmingCharacters(in: .whitespacesAndNewlines),
           !mask.isEmpty,
           let pfx = prefixLength(fromNetmask: mask) {
            return (firstToken, pfx)
        }
        return (firstToken, 32)
    }
}
