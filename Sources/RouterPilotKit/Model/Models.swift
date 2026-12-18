import Foundation
import os

private let landeviceLogger = Logger(subsystem: "com.routerpilot", category: "LANDevice")
private let vpnLogger = Logger(subsystem: "com.routerpilot", category: "vpns")

public enum InternetState: String, Equatable, Sendable {
    case ok = "ok"
    case ispOnly = "isp_only"
    case noISP = "no_isp"
    case down = "down"
    case unknown = "unknown"

    public var title: String {
        switch self {
        case .ok: return L("есть")
        case .ispOnly: return L("провайдер есть, внешка молчит")
        case .noISP: return L("нет связи с провайдером")
        case .down: return L("нет интернета")
        case .unknown: return L("неизвестно")
        }
    }

    public var isDown: Bool {
        switch self {
        case .ispOnly, .noISP, .down: return true
        case .ok, .unknown: return false
        }
    }
}

public enum VPNType: String, Codable, Sendable, Equatable, CaseIterable {
    case awg
    case wireguard
    case xray
    case pptp
    case l2tp
    case tun
    case other

    public init(rawHelper: String) {
        switch rawHelper.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "awg", "amneziawg": self = .awg
        case "wg", "wireguard": self = .wireguard
        case "xray": self = .xray
        case "pptp": self = .pptp
        case "l2tp": self = .l2tp
        case "tun", "openvpn": self = .tun
        default: self = .other
        }
    }

    public var isAWGOrWireGuard: Bool {
        self == .awg || self == .wireguard
    }

    public var title: String {
        switch self {
        case .awg: return "AmneziaWG"
        case .wireguard: return "WireGuard"
        case .xray: return "Xray"
        case .pptp: return "PPTP"
        case .l2tp: return "L2TP"
        case .tun: return "TUN"
        case .other: return "VPN"
        }
    }
}

public enum XrayServiceState: String, Codable, Sendable, Equatable {
    case running
    case stopped
    case missing
    case unknown

    public init(rawHelper: String) {
        switch rawHelper.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running": self = .running
        case "stopped": self = .stopped
        case "missing": self = .missing
        default: self = .unknown
        }
    }
}

public enum VPNTabDisplayMode: Equatable, Sendable {
    case xray
    case awg
    case mixed
    case none
}

struct VPNStatus: Identifiable, Equatable {
    static let maxHandshakeAge = 180

    let id: String
    let role: String
    let present: Bool
    let endpoint: String
    let address: String
    var peerPublicKey: String = ""
    let handshakeAge: Int?
    let probeOK: Bool
    /// The helper reported a probe result. Missing is not the same as a failed probe.
    let probeAnswered: Bool
    /// Round-trip ms from the last status probe, if the helper reported it.
    let pingMs: Int?
    let rx: String
    let tx: String
    var type: VPNType = .awg
    var serviceState: XrayServiceState? = nil
    var uciInterface: String? = nil
    var device: String? = nil

    init(
        id: String,
        role: String,
        present: Bool,
        endpoint: String,
        address: String,
        peerPublicKey: String = "",
        handshakeAge: Int?,
        probeOK: Bool,
        probeAnswered: Bool,
        pingMs: Int?,
        rx: String,
        tx: String,
        type: VPNType = .awg,
        serviceState: XrayServiceState? = nil,
        uciInterface: String? = nil,
        device: String? = nil
    ) {
        self.id = id
        self.role = role
        self.present = present
        self.endpoint = endpoint
        self.address = address
        self.peerPublicKey = peerPublicKey
        self.handshakeAge = handshakeAge
        self.probeOK = probeOK
        self.probeAnswered = probeAnswered
        self.pingMs = pingMs
        self.rx = rx
        self.tx = tx
        self.type = type
        self.serviceState = serviceState
        self.uciInterface = uciInterface
        self.device = device
    }

    /// Whether this VPN is operationally active (not stopped or missing),
    /// covering working, checking, and not-answering states.
    var isOperationallyActive: Bool {
        if type == .xray {
            return present && serviceState != .stopped && serviceState != .missing
        }
        return present
    }

    /// Probe succeeded through this vpn.
    public var answering: Bool {
        probeAnswered && probeOK
    }

    /// Alive means a fresh handshake (for WireGuard/AWG), running Xray service + tun device,
    /// or present tunnel (for PPTP/L2TP/TUN) and an answering probe through the vpn.
    /// A stale or missing probe is not alive.
    var alive: Bool {
        if type == .xray {
            return serviceState == .running && present && probeOK && probeAnswered
        }
        if type.isAWGOrWireGuard {
            guard let age = handshakeAge else { return false }
            return age < Self.maxHandshakeAge && probeOK && probeAnswered
        }
        return present && probeOK && probeAnswered
    }

    var handshakeText: String {
        if type == .xray {
            switch serviceState ?? .unknown {
            case .running: return present ? L("Сервис работает") : L("Нет устройства TUN")
            case .stopped: return L("Сервис остановлен")
            case .missing: return L("Сервис не найден")
            case .unknown: return L("Статус сервиса неизвестен")
            }
        }
        if !type.isAWGOrWireGuard {
            return present ? L("VPN поднят") : L("VPN отключён")
        }
        guard let age = handshakeAge else { return L("рукопожатия не было") }
        return L("рукопожатие \(Format.age(age)) назад")
    }

    var pingText: String? {
        guard let pingMs else { return nil }
        return L("\(pingMs) мс")
    }
}

/// Where the house is sending traffic right now. An empty active path file is
/// `.unknown`, never the main vpn.
public enum CapabilityState: String, Sendable, Equatable {
    case unknown
    case installed
    case notInstalled

    public var isInstalled: Bool { self == .installed }
    public var isUnknown: Bool { self == .unknown }
    public var boolValue: Bool? {
        switch self {
        case .installed: return true
        case .notInstalled: return false
        case .unknown: return nil
        }
    }
}

enum HousePath: Equatable {
    case vpn(String)
    case direct(String)
    case unknown

    var name: String {
        switch self {
        case .vpn(let n), .direct(let n): return n
        case .unknown: return ""
        }
    }
}

/// Card text while a mode change has been written but the active path has
/// not caught up. A dead vpn is not reported as a failed command.
enum ModeApply: Equatable {
    case none
    case applying
    case recordedVPNIdle
    /// The command was refused because the router has no vpns.
    case noVPNs
}

struct RouterStatus: Equatable {
    static let maxProbeAge = 120

    /// Names that may be substituted into a shell command.
    /// A leading dash is rejected: OpenWrt `ifup`/`ifdown` treat it as a flag.
    static func isValidVPNName(_ raw: String) -> Bool {
        guard let first = raw.first, first != "-" else { return false }
        return raw.range(of: "^[A-Za-z0-9_.-]{1,15}$", options: .regularExpression) != nil
    }

    static func noteInvalidVPNName(_ raw: String) {
        vpnLogger.error("skip invalid vpn name: \(raw, privacy: .public)")
    }

    var hostname = ""
    var uptimeSeconds = 0
    var memAvailKB = 0
    var tempC: Int?
    /// Active path file (/tmp/vpnsplit.active). Empty means the file was empty — not `awg0`.
    var activePath = ""
    /// Non-empty when the user pinned the path by hand (awg0 | awg1 | wan | direct).
    var forcedMode = ""
    /// Records legacy mode when migrated from awg0 / awg1.
    var migratedFrom: String?
    /// Mode «Всё через VPN»: local sites take the vpn too.
    var fullVPN = false
    var defaultDevice = ""
    var watchdogRunning = false
    var zapretRunning = false
    var zapretInstalled: Bool? = nil
    var zapretCapability: CapabilityState {
        switch zapretInstalled {
        case .some(true): return .installed
        case .some(false): return .notInstalled
        case .none: return .unknown
        }
    }
    var cronRunning = true
    var dnsServers: [String] = []
    var exitIP = ""
    var ruReachable = false
    var internetState: InternetState = .unknown
    var wanDevice = ""
    var wanGateway = ""
    var probeGWOK: Bool?
    var vpns: [VPNStatus] = []
    var interfaces: [NetworkInterfaceInfo] = []
    /// Age of `/tmp/pilot-probe` in seconds. Nil when this reading had no probe file.
    var probeAge: Int?
    /// mtime of that file. The same stamp must not be counted as a new probe.
    var probeMtime: Int?
    var probeRUOK: Bool?
    var probeRUAddress = ""
    var probeVPN = ""
    var probeVPNOK: Bool?
    /// The helper looked and found no vpn interfaces. An empty list is this state, not a quiet success.
    var vpnsMissing = false
    /// Managed routing scripts that were modified manually or belong to another tool and were kept untouched.
    var customRoutingScripts: [String] = []
    /// Content/path digest of `customRoutingScripts` emitted by the helper (`custom_scripts_sig=`).
    var customRoutingScriptsSignature = ""
    /// Standard dnsmasq is running without nftset support while domain rule lists exist on flash.
    var domainRulesDisabled = false

    /// Stable signature used to remember per-router banner dismissal until the files change.
    var customRoutingScriptsEffectiveSignature: String {
        let joined = customRoutingScripts.sorted().joined(separator: ",")
        return customRoutingScriptsSignature.isEmpty ? joined : "\(joined)|\(customRoutingScriptsSignature)"
    }

    var vpnsMissingTitle: String { L("VPN не найдены") }

    public var isProbeFresh: Bool {
        guard let age = probeAge else { return false }
        return age >= 0 && age <= Self.maxProbeAge
    }

    /// Route the screens should show. When the active path and the default
    /// route both name a path and disagree, the route wins.
    var reading: (shown: HousePath, mismatchNote: String?) {
        let watch = Self.named(activePath, vpns: vpns, isRoute: false)
        let route = Self.named(defaultDevice, vpns: vpns, isRoute: true)
        if let watch, let route {
            let watchDirect = watch == "wan" || watch == "direct"
            let routeDirect = route == "wan" || route == "direct"
            if watchDirect && routeDirect {
                return (Self.house(watch), nil)
            }
            if !watchDirect && routeDirect {
                // In full vpn mode, all traffic must go through VPN; if route is WAN/direct, route wins.
                if fullVPN {
                    return (Self.house(route), L("маршрут и VPN не совпали"))
                }
                // When default route is explicitly "direct" (no-VPN policy), it disagrees with the vpn.
                if route == "direct" {
                    return (Self.house(route), L("маршрут и VPN не совпали"))
                }
                // In split routing (auto), default route on physical WAN is normal for non-VPN traffic.
                // The active path names the active vpn for split domains.
                // It is NOT a route mismatch.
                if forcedMode.isEmpty || forcedMode == watch {
                    return (Self.house(watch), nil)
                }
                return (Self.house(route), L("маршрут и VPN не совпали"))
            }
            if watchDirect && !routeDirect {
                // Active path says direct, but kernel default route points to a vpn.
                return (Self.house(route), L("маршрут и VPN не совпали"))
            }
            if watch != route {
                // Two different vpns.
                return (Self.house(route), L("маршрут и VPN не совпали"))
            }
            return (Self.house(route), nil)
        }
        if let route {
            if let f = Self.named(forcedMode, vpns: vpns, isRoute: false) {
                let fDirect = f == "wan" || f == "direct"
                let routeDirect = route == "wan" || route == "direct"
                if !fDirect && routeDirect && fullVPN {
                    return (Self.house(route), L("маршрут и VPN не совпали"))
                }
                if !fDirect && routeDirect && !fullVPN {
                    return (Self.house(f), nil)
                }
                if fDirect && routeDirect {
                    return (Self.house(f), nil)
                }
            }
            return (Self.house(route), nil)
        }
        if let watch { return (Self.house(watch), nil) }
        return (.unknown, nil)
    }

    var pathTitle: String {
        switch reading.shown {
        case .vpn(let name):
            let role = vpns.first { $0.id == name }?.role.lowercased()
            let suffix = role != nil ? " · \(role!)" : " · \(name)"
            return fullVPN ? L("Всё через VPN\(suffix)") : L("Раздельно\(suffix)")
        case .direct("wan"): return zapretRunning ? L("Напрямую + zapret") : L("Напрямую (zapret выключен)")
        case .direct("direct"): return L("Напрямую, без VPN")
        case .direct(let name): return name
        case .unknown: return L("путь неизвестен")
        }
    }

    /// Big line on the router card. A mode that is still catching up replaces the old path.
    func cardHeadline(modeApply: ModeApply) -> String {
        switch modeApply {
        case .applying: return L("применяю режим")
        case .recordedVPNIdle: return L("режим записан, VPN не активен")
        case .noVPNs: return L("режим не применён: VPN нет")
        case .none: return glanceHeadline
        }
    }

    /// Path line under the headline. The route wins when it disagrees with the active path file.
    func cardPathLine(modeApply: ModeApply) -> String {
        switch modeApply {
        case .applying: return L("применяю режим")
        case .recordedVPNIdle: return L("режим записан, VPN не активен")
        case .noVPNs: return L("режим не применён: VPN нет")
        case .none:
            var line = pathTitle
            if !forcedMode.isEmpty { line += " · " + L("вручную") }
            if let note = reading.mismatchNote { line += " · \(note)" }
            return line
        }
    }

    /// VPN the screens should talk about: the path actually shown, not a stale active path name.
    var shownVPN: VPNStatus? {
        guard case .vpn(let id) = reading.shown else { return nil }
        return vpns.first { $0.id == id }
    }

    /// Short vpn line shared by the router card and the widget.
    var glanceHeadline: String {
        switch reading.shown {
        case .unknown: return L("путь неизвестен")
        case .direct: return L("VPN отключён")
        case .vpn(let id):
            if vpnAlive(id) { return L("VPN работает") }
            if vpnProbePending(id) { return L("зонд ещё не обновлён") }
            guard let t = vpns.first(where: { $0.id == id }) else { return L("VPN отключён") }
            if t.probeAnswered && !t.probeOK { return L("VPN не отвечает") }
            return L("состояние неизвестно")
        }
    }

    var isDirect: Bool {
        if case .direct = reading.shown { return true }
        return false
    }

    public var hasUpVPNs: Bool {
        vpns.contains { $0.present }
    }

    /// Whether the router card should show vpn state.
    /// `.hidden` is confirmed: no vpn exists, none is configured, or every vpn is down.
    /// `.unknown` means this reading does not say. An up vpn that does not answer stays `.visible`.
    public var vpnCardMode: VPNCardMode {
        if vpns.contains(where: { $0.present }) { return .visible }
        if vpnsMissing || !vpns.isEmpty { return .hidden }
        if case .unknown = reading.shown { return .unknown }
        return .hidden
    }

    /// Policy this status reading confirms. An empty or missing force is not
    /// «Автоматически»: charts treat that as unknown. `full=1` is confirmed
    /// full even when the force file is empty. An unreadable force name is unknown.
    var routingPolicy: PathMode? {
        if fullVPN { return .full }
        switch forcedMode {
        case "": return nil
        case "auto": return .auto
        case "direct": return .direct
        case "wan": return .wan
        case "full": return .full
        default:
            guard Self.isValidVPNName(forcedMode) else { return nil }
            return PathMode(rawValue: forcedMode)
        }
    }

    /// UI display state for the Rules screen mode card. Unlike `routingPolicy` (kept nil for
    /// empty `force` so traffic charts stay conservative), a loaded status with `full=0` and
    /// empty/auto `force` is `.mode(.auto)`, missing status is `.notLoaded`, and a corrupt
    /// `force` value is `.unknown`.
    public enum RulesModeDisplay: Equatable, Sendable {
        case notLoaded
        case mode(PathMode)
        case unknown
    }

    public static func rulesModeDisplay(for status: RouterStatus?) -> RulesModeDisplay {
        guard let status else { return .notLoaded }
        if status.fullVPN { return .mode(.full) }
        switch status.forcedMode {
        case "", "auto": return .mode(.auto)
        case "direct": return .mode(.direct)
        case "wan": return .mode(.wan)
        case "full": return .mode(.full)
        default:
            guard isValidVPNName(status.forcedMode),
                  let mode = PathMode(rawValue: status.forcedMode) else { return .unknown }
            return .mode(mode)
        }
    }

    /// «Внешний» with the address, where it came from, and when it was checked.
    public func externalAddressLine(countryName: String? = nil, flag: String? = nil) -> String {
        let when: String
        if let age = probeAge, age >= 0 {
            when = L("проверка Wi‑Fi роутера, \(Format.age(age)) назад")
        } else {
            when = L("время проверки неизвестно")
        }
        if exitIP.isEmpty {
            return L("Внешний: неизвестно · \(when)")
        }
        if let countryName, let flag {
            return L("Внешний: \(flag) \(countryName) · \(exitIP) · \(when)")
        }
        return L("Внешний: \(exitIP) · \(when)")
    }

    /// Actual path of traffic taking into account vpn presence
    public var actualPathSummary: String {
        switch vpnCardMode {
        case .unknown:
            return L("Путь сейчас неизвестен")
        case .hidden:
            return L("Через провайдера (VPN остановлены)")
        case .visible:
            if isDirect { return L("Через провайдера") }
            if fullVPN { return L("Всё через VPN") }
            return L("Раздельно через VPN")
        }
    }

    public func vpn(named id: String) -> VPNStatus? {
        vpns.first { $0.id == id || $0.uciInterface == id || $0.device == id }
    }

    /// Primary and backup slots hold one VPN family at a time: AWG and Xray
    /// never occupy Основной and Запасной simultaneously.
    public var slotVPNs: [VPNStatus] {
        guard let first = vpns.first else { return [] }
        let sameFamily: (VPNStatus) -> Bool = { candidate in
            if first.type == .xray { return candidate.type == .xray }
            return candidate.type != .xray
        }
        return Array(vpns.filter(sameFamily).prefix(2))
    }

    /// Which VPN UI family the VPN tab should display based on operational state.
    public var vpnTabDisplayMode: VPNTabDisplayMode {
        guard !vpns.isEmpty else { return .none }
        let active = vpns.filter(\.isOperationallyActive)
        let activeXray = active.contains { $0.type == .xray }
        let activeAWG = active.contains { $0.type.isAWGOrWireGuard }
        if activeXray && activeAWG { return .mixed }
        if activeXray { return .xray }
        if activeAWG { return .awg }
        let hasXray = vpns.contains { $0.type == .xray }
        let hasAWG = vpns.contains { $0.type.isAWGOrWireGuard }
        if hasXray && hasAWG { return .mixed }
        if hasXray { return .xray }
        if hasAWG { return .awg }
        return .mixed
    }

    /// VPN cards visible on the VPN tab for the current operational display mode.
    public var vpnTabCards: [VPNStatus] {
        switch vpnTabDisplayMode {
        case .none:
            return []
        case .xray:
            return vpns.filter { $0.type == .xray }
        case .awg:
            return vpns.filter { $0.type != .xray }
        case .mixed:
            return vpns
        }
    }

    func vpnAlive(_ id: String) -> Bool {
        guard let t = vpn(named: id) else { return false }
        return t.alive
    }

    /// Handshake is young (or non-handshake tunnel is present), and the probe is missing or stale.
    func vpnProbePending(_ id: String) -> Bool {
        guard let t = vpn(named: id) else { return false }
        if t.alive { return false }
        if t.probeAnswered && !t.probeOK { return false }
        if t.type == .xray {
            return t.serviceState == .running && t.present && !t.probeAnswered
        }
        if !t.type.isAWGOrWireGuard {
            return t.present && !t.probeAnswered
        }
        guard let age = t.handshakeAge, age < VPNStatus.maxHandshakeAge else { return false }
        return !t.probeAnswered
    }

    var anyVPNAlive: Bool { vpns.contains { vpnAlive($0.id) } }

    /// Whether the router has a raised VPN, a configured-but-down VPN, no VPN, or unknown state.
    public enum VPNPresenceState: Equatable, Sendable {
        case unknown
        case noneConfigured
        case configuredDown
        case raised
    }

    public static func vpnPresenceState(for status: RouterStatus?, fromCache: Bool = false) -> VPNPresenceState {
        guard let status, !fromCache else { return .unknown }
        if status.vpns.contains(where: \.present) { return .raised }
        if !status.vpns.isEmpty { return .configuredDown }
        if status.vpnsMissing { return .noneConfigured }
        return .unknown
    }

    /// Whether a vpn is confirmed up. Nil when this reading does not say.
    /// Stopped, missing, and not-yet-loaded are different: only the first two are `false`.
    var confirmedVPNUp: Bool? {
        if anyVPNAlive { return true }
        if vpnsMissing { return false }
        if !vpns.isEmpty { return false }
        return nil
    }

    /// The active path matches the mode the user asked for.
    func settled(for mode: PathMode) -> Bool {
        if reading.mismatchNote != nil { return false }
        let onAnyVPN: Bool = {
            if case .vpn = reading.shown { return true }
            return false
        }()
        switch mode {
        case .full:
            return fullVPN && onAnyVPN && !vpns.isEmpty
        case .auto:
            let fellBack = isDirect && !anyVPNAlive
            return !fullVPN && forcedMode.isEmpty && (onAnyVPN || fellBack)
        case .wan: return isDirect && zapretRunning
        case .direct: return isDirect && !zapretRunning
        default:
            if mode == .awg0, let id = vpns.first?.id {
                return reading.shown == .vpn(id)
            }
            if mode == .awg1, vpns.count > 1 {
                return reading.shown == .vpn(vpns[1].id)
            }
            if mode.isVPN {
                return reading.shown == .vpn(mode.rawValue)
            }
            return false
        }
    }

    func modeApply(for mode: PathMode) -> ModeApply {
        if mode == .full && vpns.isEmpty { return .noVPNs }
        if settled(for: mode) { return .none }
        let wantsVPN = mode == .auto || mode == .full || mode.isVPN
        if wantsVPN && !anyVPNAlive && (vpns.isEmpty || vpns.contains(where: { ($0.handshakeAge ?? 0) >= VPNStatus.maxHandshakeAge || ($0.probeAnswered && !$0.probeOK) })) {
            return .recordedVPNIdle
        }
        return .applying
    }

    private static func named(_ raw: String, vpns: [VPNStatus] = [], isRoute: Bool = false) -> String? {
        switch raw {
        case "wan", "direct": return raw
        default:
            if let match = vpns.first(where: {
                $0.id == raw
                || $0.uciInterface == raw
                || $0.device == raw
                || (isRoute && $0.type == .pptp && raw == "pptp-\($0.id)")
                || (isRoute && $0.type == .l2tp && raw == "l2tp-\($0.id)")
            }) {
                return match.id
            }
            if isRoute && isValidVPNName(raw) { return "wan" }
            return nil
        }
    }

    /// VPN ids present in this reading. A missing `vpns=` line is not awg0 plus awg1.
    static func discoveredVPNIDs(_ kv: [String: String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        func add(_ raw: String) {
            guard isValidVPNName(raw), raw != "wan", raw != "direct", raw != "auto", raw != "full",
                  seen.insert(raw).inserted else { return }
            out.append(raw)
        }
        let suffixes = ["_present", "_hs_age", "_endpoint", "_addr", "_probe", "_type", "_svc", "_iface", "_dev"]
        for key in kv.keys.sorted() {
            for suffix in suffixes where key.hasSuffix(suffix) {
                let candidate = String(key.dropLast(suffix.count))
                if suffix == "_dev" && candidate == "default" { continue }
                add(candidate)
            }
        }
        for key in ["state", "force", "probe_vpn"] {
            if let raw = kv[key] { add(raw) }
        }
        return out
    }

    private static func house(_ name: String) -> HousePath {
        name == "wan" || name == "direct" ? .direct(name) : .vpn(name)
    }

    static func parseKeyValues(_ text: String) -> [String: String] {
        var kv: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        return kv
    }

    static func parse(_ text: String, existingInterfaces: [NetworkInterfaceInfo] = []) -> RouterStatus {
        parse(parseKeyValues(text), existingInterfaces: existingInterfaces)
    }

    static func parse(_ kv: [String: String], existingInterfaces: [NetworkInterfaceInfo] = []) -> RouterStatus {
        var s = RouterStatus()
        s.hostname = kv["hostname"] ?? ""
        s.uptimeSeconds = Int(kv["uptime_s"] ?? "") ?? 0
        s.memAvailKB = Int(kv["mem_avail_kb"] ?? "") ?? 0
        if let mc = Int(kv["temp_mc"] ?? "") { s.tempC = mc / 1000 }
        // An empty watchdog file stays empty. It is not the main vpn.
        s.activePath = kv["state"] ?? ""
        s.forcedMode = kv["force"] ?? ""
        s.fullVPN = kv["full"] == "1"
        if let mf = kv["migrated_from"], !mf.isEmpty {
            s.migratedFrom = mf
        }
        s.defaultDevice = kv["default_dev"] ?? ""
        s.watchdogRunning = (Int(kv["watchdog"] ?? "") ?? 0) > 0
        s.zapretRunning = (Int(kv["zapret"] ?? "") ?? 0) > 0
        if let inst = kv["zapret_installed"], !inst.isEmpty {
            s.zapretInstalled = inst == "1"
        }
        if let cron = kv["cron"], !cron.isEmpty { s.cronRunning = cron == "1" }
        s.dnsServers = (kv["dns"] ?? "").split(separator: " ").map(String.init)
        s.exitIP = kv["exit_ip"] ?? ""
        if let age = Int(kv["probe_age"] ?? "") { s.probeAge = age }
        if let stamp = Int(kv["probe_mtime"] ?? "") { s.probeMtime = stamp }
        s.wanDevice = kv["wan_dev"] ?? ""
        s.wanGateway = kv["wan_gw"] ?? ""
        if let gw = kv["probe_gw"], !gw.isEmpty { s.probeGWOK = gw == "1" }
        if let addr = kv["probe_ru_addr"] ?? kv["ru_probe_addr"], !addr.isEmpty { s.probeRUAddress = addr }

        let fresh = s.isProbeFresh || kv["ru_probe"] != nil
        if !fresh {
            s.internetState = .unknown
            s.probeRUOK = nil
        } else {
            if let ru = kv["probe_ru"] ?? kv["ru_probe"], !ru.isEmpty { s.probeRUOK = ru == "1" }
            if let rawState = kv["wan_state"], let parsed = InternetState(rawValue: rawState) {
                s.internetState = parsed
            } else if kv["ru_probe"] == "1" || kv["probe_ru"] == "1" {
                s.internetState = .ok
            } else if kv["ru_probe"] == "0" || kv["probe_ru"] == "0" {
                if s.probeGWOK == true {
                    s.internetState = .ispOnly
                } else if s.probeGWOK == false {
                    s.internetState = .noISP
                } else {
                    s.internetState = .down
                }
            } else {
                s.internetState = .unknown
            }
        }
        s.ruReachable = (s.internetState == .ok)

        s.probeVPN = kv["probe_vpn"] ?? ""
        if let ok = kv["probe_vpn_ok"], !ok.isEmpty, ok != "unknown" { s.probeVPNOK = ok == "1" }
        s.customRoutingScripts = (kv["custom_scripts"] ?? "")
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        s.customRoutingScriptsSignature = (kv["custom_scripts_sig"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        s.domainRulesDisabled = (kv["domain_rules_disabled"] == "1")

        var vpnIDs: [String] = {
            if let list = kv["vpns"] {
                var seen = Set<String>()
                var out: [String] = []
                for raw in list.split(separator: " ").map(String.init) where !raw.isEmpty {
                    guard Self.isValidVPNName(raw) else {
                        Self.noteInvalidVPNName(raw)
                        continue
                    }
                    if seen.insert(raw).inserted { out.append(raw) }
                }
                return out
            }
            return Self.discoveredVPNIDs(kv)
        }()
        if vpnIDs.isEmpty {
            // UCI listed nothing, but the same reading still shows real awg interfaces.
            var seen = Set<String>()
            for key in kv.keys {
                guard key.hasSuffix("_present"), let name = key.split(separator: "_").first.map(String.init),
                      name.hasPrefix("awg"), Self.isValidVPNName(name), seen.insert(name).inserted else { continue }
                vpnIDs.append(name)
            }
            vpnIDs.sort()
        }
        if vpnIDs.isEmpty {
            s.vpnsMissing = true
        }

        var primaryType: VPNType?
        var backupAssigned = false
        for (idx, dev) in vpnIDs.enumerated() {
            let vpnType: VPNType = {
                if let raw = kv["\(dev)_type"], !raw.isEmpty {
                    let parsed = VPNType(rawHelper: raw)
                    if parsed != .other { return parsed }
                }
                if let ifaceProto = existingInterfaces.first(where: { $0.name == dev || $0.device == dev })?.proto.lowercased() {
                    let fromProto = VPNType(rawHelper: ifaceProto)
                    if fromProto != .other { return fromProto }
                }
                if kv["\(dev)_svc"] != nil || dev.hasPrefix("xray") {
                    return .xray
                }
                if dev.hasPrefix("wg") {
                    return .wireguard
                }
                if dev.hasPrefix("pptp") {
                    return .pptp
                }
                if dev.hasPrefix("l2tp") {
                    return .l2tp
                }
                return .awg
            }()
            if idx == 0 { primaryType = vpnType }
            let sameSlotFamily: Bool = {
                guard let primaryType else { return true }
                if primaryType == .xray { return vpnType == .xray }
                return vpnType != .xray
            }()
            let role: String
            if idx == 0 {
                role = L("Основной")
            } else if !backupAssigned && sameSlotFamily {
                backupAssigned = true
                role = L("Запасной")
            } else {
                role = L("VPN \(dev)")
            }
            let serviceState = kv["\(dev)_svc"].map(XrayServiceState.init(rawHelper:))
            let uciIface = kv["\(dev)_iface"]
            let present = kv["\(dev)_present"] == "1"
            let ageRaw = Int(kv["\(dev)_hs_age"] ?? "") ?? -1
            let pingRaw = Int(Double(kv["\(dev)_ping_ms"] ?? "") ?? -1)
            let pingKey = kv["\(dev)_probe"]
            // A probe file older than the freshness window (or older than the
            // current handshake) is not a live answer. A ping in this same
            // status command (`awg0_probe`) still is.
            let fileFresh = s.probeAge.map { $0 >= 0 && $0 <= Self.maxProbeAge } ?? true
            let handshakeNotNewer = vpnType.isAWGOrWireGuard
                ? ((ageRaw >= 0 && s.probeAge != nil) ? (s.probeAge! <= ageRaw + 5) : true)
                : true
            let probeAnswerRaw = kv["probe_\(dev)_ok"] ?? (s.probeVPN == dev ? kv["probe_vpn_ok"] : nil)
            let perVPNOK: Bool? = {
                guard let raw = probeAnswerRaw, !raw.isEmpty, raw != "unknown" else { return nil }
                return raw == "1"
            }()
            let directProbeOK: Bool? = {
                guard let raw = pingKey, !raw.isEmpty, raw != "unknown" else { return nil }
                return raw == "1"
            }()
            let fileForThis = fileFresh && handshakeNotNewer && perVPNOK != nil
            let answered = (directProbeOK != nil && fileFresh) || fileForThis
            let ok = fileForThis ? (perVPNOK == true) : (directProbeOK == true)
            let peerPk = kv["\(dev)_peer_pk"] ?? ""
            let kdev = kv["\(dev)_dev"].flatMap { $0.isEmpty ? nil : $0 }
            s.vpns.append(VPNStatus(
                id: dev,
                role: role,
                present: present,
                endpoint: kv["\(dev)_endpoint"] ?? "",
                address: kv["\(dev)_addr"] ?? "",
                peerPublicKey: peerPk,
                handshakeAge: vpnType.isAWGOrWireGuard ? (ageRaw >= 0 ? ageRaw : nil) : nil,
                probeOK: ok,
                probeAnswered: answered,
                pingMs: pingRaw >= 0 ? pingRaw : nil,
                rx: kv["\(dev)_rx"] ?? "",
                tx: kv["\(dev)_tx"] ?? "",
                type: vpnType,
                serviceState: serviceState,
                uciInterface: uciIface,
                device: kdev
            ))
        }

        if let jsonString = kv["interfaces_json"], !jsonString.isEmpty,
           let data = jsonString.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([NetworkInterfaceInfo].self, from: data) {
            if existingInterfaces.isEmpty {
                s.interfaces = decoded
            } else {
                s.interfaces = mergeInterfaces(existing: existingInterfaces, incoming: decoded, isFullList: true)
            }
        }

        if s.interfaces.isEmpty {
            // No iface-list in this answer: keep the last real list as it is.
            // A status poll neither confirms nor refutes it; the cache and a
            // failed iface-list mark it stale. Nothing is synthesized from
            // status fields (#34): the global DNS forwards and the WAN
            // gateway are not an interface.
            s.interfaces = existingInterfaces
        }

        return s
    }

    public static func mergeInterfaces(
        existing: [NetworkInterfaceInfo],
        incoming: [NetworkInterfaceInfo],
        isFullList: Bool
    ) -> [NetworkInterfaceInfo] {
        if incoming.isEmpty {
            return existing.map {
                var item = $0
                item.isStale = true
                return item
            }
        }

        if isFullList {
            return incoming.map { inc in
                var item = inc
                item.isStale = false
                item.lastConfirmedAt = Date()
                return item
            }
        } else {
            var result: [NetworkInterfaceInfo] = []
            var seenNames = Set<String>()

            for old in existing {
                // Match by interface name only. wan and wan6 share the wan
                // zone but are different interfaces and must never merge (#34).
                if let fresh = incoming.first(where: { $0.name == old.name }) {
                    seenNames.insert(fresh.name)
                    result.append(NetworkInterfaceInfo(
                        name: old.name,
                        device: fresh.device ?? old.device,
                        isUp: fresh.upState,
                        proto: fresh.proto.isEmpty ? old.proto : fresh.proto,
                        ipAddress: fresh.ipAddress ?? old.ipAddress,
                        uciIpAddress: fresh.uciIpAddress ?? old.uciIpAddress,
                        netmask: fresh.netmask ?? old.netmask,
                        gateway: fresh.gateway ?? old.gateway,
                        broadcast: fresh.broadcast ?? old.broadcast,
                        dnsServers: !fresh.dnsServers.isEmpty ? fresh.dnsServers : old.dnsServers,
                        zone: fresh.zone ?? old.zone,
                        isVPN: fresh.isVPN || old.isVPN,
                        rxBytes: fresh.rxBytes ?? old.rxBytes,
                        txBytes: fresh.txBytes ?? old.txBytes,
                        uptime: fresh.uptime ?? old.uptime,
                        protection: fresh.protection != InterfaceProtection() ? fresh.protection : old.protection,
                        reqprefix: fresh.reqprefix ?? old.reqprefix,
                        ip6Address: fresh.ip6Address ?? old.ip6Address,
                        ip6Gateway: fresh.ip6Gateway ?? old.ip6Gateway,
                        ip6Prefix: fresh.ip6Prefix ?? old.ip6Prefix,
                        isStale: false,
                        lastConfirmedAt: Date()
                    ))
                } else {
                    var stale = old
                    stale.isStale = true
                    result.append(stale)
                }
            }

            for fresh in incoming where !seenNames.contains(fresh.name) {
                var item = fresh
                item.isStale = false
                item.lastConfirmedAt = Date()
                result.append(item)
            }

            return result
        }
    }
}

/// What one device is actually doing. A device exception wins over full-VPN mode.
enum DevicePath {
    static func sentence(device: LANDevice, status: RouterStatus?, modeApply: ModeApply) -> String {
        if device.blocked { return L("интернета нет") }
        if device.bypass { return L("напрямую, исключение устройства") }
        guard let status else { return L("путь неизвестен") }
        switch modeApply {
        case .applying: return L("применяю режим")
        case .recordedVPNIdle: return L("режим записан, VPN не активен")
        case .noVPNs: return L("режим не применён: VPN нет")
        case .none: break
        }
        switch status.reading.shown {
        case .unknown:
            return L("путь неизвестен")
        case .direct:
            return L("напрямую, так настроен Wi‑Fi роутер")
        case .vpn(let id):
            if status.vpnAlive(id) {
                return status.fullVPN
                    ? L("почти всё через VPN; список «Напрямую» не действует, напрямую почта и исключения устройств")
                    : L("через VPN, кроме прямого доступа, почты и списка «Напрямую»")
            }
            if status.vpnProbePending(id) { return L("VPN выбран, зонд ещё не обновлён") }
            return L("VPN не отвечает")
        }
    }
}

struct LANDevice: Identifiable, Hashable {
    /// Address when the router knows one. A bridge entry with no address uses the MAC.
    var id: String { ip.isEmpty ? "mac:\(mac.lowercased())" : ip }
    let ip: String
    var mac: String
    /// Name the device sent with its DHCP request.
    var hostname = ""
    /// Name given in the app; kept on the router by MAC.
    var alias = ""
    /// Name of the DHCP reservation.
    var staticName = ""
    /// Name the device announces over mDNS (Bonjour).
    var mdnsName = ""
    var bypass: Bool
    var blocked: Bool
    /// "mac" or "ip": what the internet block is keyed on.
    var blockedBy = ""
    var online: Bool
    /// wifi2 | wifi5 | wifi6 | lan port name | "" when unknown.
    var link = ""
    /// Seconds associated to Wi‑Fi as of `seenAt`; nil for cable and offline.
    var connectedSeconds: Int?
    var signal: Int?
    /// Router interface it is attached to: phyN-ap0 for Wi‑Fi radio N, or a
    /// LAN port such as lan3.
    var iface = ""
    /// Mbit/s: current Wi‑Fi transmit rate, or the LAN port's link speed.
    var rateMbps: Int?
    var seenAt = Date()

    /// `WiFiRadio.id` of the radio it is associated to.
    var radioID: Int? {
        guard iface.hasPrefix("phy"), let dash = iface.firstIndex(of: "-") else { return nil }
        return Int(iface[iface.index(iface.startIndex, offsetBy: 3)..<dash])
    }

    enum NameSource { case alias, reservation, dhcp, mdns }

    var name: String { nameWithSource?.0 ?? "" }

    var nameWithSource: (String, NameSource)? {
        if !alias.isEmpty { return (alias, .alias) }
        if !staticName.isEmpty { return (staticName, .reservation) }
        if !hostname.isEmpty, hostname != "*" { return (hostname, .dhcp) }
        if !mdnsName.isEmpty { return (mdnsName, .mdns) }
        return nil
    }

    var displayName: String {
        if ip.isEmpty { return name.isEmpty ? L("без адреса") : L("\(name) · без адреса") }
        return name.isEmpty ? L("Без имени") : name
    }

    /// Where the shown name comes from, for anything but the app's own name.
    var nameOrigin: String? {
        switch nameWithSource?.1 {
        case .reservation: return L("имя из закрепления адреса")
        case .dhcp: return L("имя, которое сообщило устройство")
        case .mdns: return L("имя из Bonjour")
        default: return nil
        }
    }

    /// Phones and laptops make up a "private" address per network. The
    /// locally administered bit is set in such addresses.
    var randomMAC: Bool {
        let hex = mac.replacingOccurrences(of: ":", with: "")
        guard hex.count == 12, let first = UInt8(hex.prefix(2), radix: 16) else { return false }
        return first & 0x02 != 0
    }

    var linkTitle: String? {
        switch link {
        case "": return nil
        case "wifi2": return L("Wi‑Fi 2,4 ГГц")
        case "wifi5": return L("Wi‑Fi 5 ГГц")
        case "wifi6": return L("Wi‑Fi 6 ГГц")
        default:
            let port = link.uppercased().replacingOccurrences(of: "LAN", with: "LAN ")
            return L("кабель, порт \(port)")
        }
    }

    var isWired: Bool { !link.isEmpty && !link.hasPrefix("wifi") }

    var connectedSince: Date? {
        connectedSeconds.map { seenAt.addingTimeInterval(-TimeInterval($0)) }
    }

    static func malformedLineLogSummary(fieldCount: Int, lineLength: Int) -> String {
        "Discarded malformed LANDevice line (fields=\(fieldCount), length=\(lineLength))"
    }

    static func parse(_ text: String, at now: Date = Date()) -> [LANDevice] {
        var byID: [String: LANDevice] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("port|") { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            var f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 6, !f[0].isEmpty || !f[1].isEmpty else {
                landeviceLogger.warning("\(Self.malformedLineLogSummary(fieldCount: f.count, lineLength: line.count), privacy: .public)")
                continue
            }
            let key = f[0].isEmpty ? "mac:\(f[1].lowercased())" : f[0]
            guard byID[key] == nil else { continue }
            if f.count < 15 { f += Array(repeating: "", count: 15 - f.count) }
            byID[key] = LANDevice(
                ip: f[0], mac: f[1], hostname: f[2],
                alias: f[6], staticName: f[7], mdnsName: f[8],
                bypass: f[3] == "1",
                blocked: f[4] == "1",
                blockedBy: f[12],
                online: f[5] == "1",
                link: f[9],
                connectedSeconds: Int(f[10]),
                signal: Int(f[11]),
                iface: f[13],
                rateMbps: Int(f[14]),
                seenAt: now
            )
        }
        return byID.values.sorted { lhs, rhs in
            if lhs.ip.isEmpty != rhs.ip.isEmpty { return !lhs.ip.isEmpty }
            return lastOctet(lhs.ip) < lastOctet(rhs.ip)
        }
    }

    private static func lastOctet(_ ip: String) -> Int {
        Int(ip.split(separator: ".").last ?? "") ?? 0
    }
}

/// User-facing interpretation for per-device traffic scope and partial-accounting reasons.
public enum ClientTrafficAccuracy {
    public static func scopeLabel(scope: String?, source: String?) -> String {
        if scope == "internet" || source == "conntrack" || source == "CT" {
            return L("Только интернет")
        }
        return L("Весь трафик")
    }

    public static func speedFooter(scope: String?, source: String?) -> String {
        if scope == "internet" || source == "conntrack" || source == "CT" {
            return L("Скорость — по conntrack (только интернет, обновление ~3 с).")
        }
        switch source {
        case "wifi", "W":
            return L("Скорость — по счётчикам Wi‑Fi (весь трафик, обновление ~3 с).")
        case "port":
            return L("Скорость — по счётчику LAN‑порта (весь трафик, обновление ~3 с).")
        case "netdev", "N":
            return L("Скорость — по счётчикам сетевого интерфейса (весь трафик, обновление ~3 с).")
        default:
            if let source, source.hasPrefix("E:") {
                return L("Скорость — по счётчику LAN‑порта (весь трафик, обновление ~3 с).")
            }
            return L("Скорость — по данным роутера (обновление ~3 с).")
        }
    }

    public static func accuracyNote(reason: String?, wired: Bool?) -> String {
        switch reason {
        case "wifi_nss_offload":
            return L("Часть трафика идёт через аппаратный NSS Wi‑Fi мимо драйвера.")
        case "wifi_wed_offload":
            return L("Часть трафика идёт через WED мимо драйвера Wi‑Fi.")
        case "idle_port_offload":
            return L("Устройство в простое; при активном offload трафик может не учитываться.")
        case "conntrack_acct_disabled":
            return L("Поток идёт мимо счётчиков (offload), а nf_conntrack_acct отключён.")
        case "no_netdev_egress_no_acct":
            return L("Ядро без поддержки netdev egress, а nf_conntrack_acct отключён.")
        case "no_netdev_egress":
            return L("Ядро роутера не поддерживает перехват egress для таблицы устройств.")
        case "offload_br_lan_fallback":
            return L("На общем порту или бридже с flow_offloading часть трафика не видна драйверу.")
        case "wan_mismatch":
            return L("Сумма по клиентам заметно ниже трафика WAN (менее 65%).")
        case "no_counters":
            return L("Нет активных счётчиков драйвера или conntrack для этого устройства.")
        default:
            return wired == true
                ? L("На общем порту свитча (br-lan) ускоренный трафик (flow_offloading) не учитывается.")
                : L("Часть трафика не видна драйверу или данные за базовый день ещё собираются.")
        }
    }
}

/// Real-time traffic rate for a LAN device, computed from byte counter deltas.
public struct DeviceRate: Identifiable, Sendable, Codable, Equatable {
    public var id: String { mac.isEmpty ? (ip.isEmpty ? UUID().uuidString : ip) : mac.lowercased() }
    public let mac: String
    public let ip: String
    /// Download rate in bytes per second (nil if measurement unsupported/missing).
    public let rxRate: Double?
    /// Upload rate in bytes per second (nil if measurement unsupported/missing).
    public let txRate: Double?
    public let timestamp: Date
    public let isStale: Bool
    public let source: String?
    public let scope: String?
    public let isPartial: Bool
    public let accuracyReason: String?

    public var hasActiveTraffic: Bool {
        (rxRate ?? 0) > 0 || (txRate ?? 0) > 0
    }

    public var isZeroTraffic: Bool {
        rxRate == 0 && txRate == 0
    }

    public var isUnsupported: Bool {
        rxRate == nil && txRate == nil
    }

    public var scopeLabel: String {
        ClientTrafficAccuracy.scopeLabel(scope: scope, source: source)
    }

    public var speedFooter: String {
        ClientTrafficAccuracy.speedFooter(scope: scope, source: source)
    }

    public var accuracyNote: String? {
        guard isPartial else { return nil }
        return ClientTrafficAccuracy.accuracyNote(reason: accuracyReason, wired: nil)
    }

    public var formattedRxRate: String {
        formattedRxRate(unit: SpeedDisplayUnit.current)
    }

    public var formattedTxRate: String {
        formattedTxRate(unit: SpeedDisplayUnit.current)
    }

    public func formattedRxRate(unit: SpeedDisplayUnit) -> String {
        guard let rxRate else { return "—" }
        return Format.speed(bytesPerSecond: rxRate, unit: unit)
    }

    public func formattedTxRate(unit: SpeedDisplayUnit) -> String {
        guard let txRate else { return "—" }
        return Format.speed(bytesPerSecond: txRate, unit: unit)
    }

    public init(
        mac: String,
        ip: String,
        rxRate: Double?,
        txRate: Double?,
        timestamp: Date,
        isStale: Bool = false,
        source: String? = nil,
        scope: String? = nil,
        isPartial: Bool = false,
        accuracyReason: String? = nil
    ) {
        self.mac = mac
        self.ip = ip
        self.rxRate = rxRate
        self.txRate = txRate
        self.timestamp = timestamp
        self.isStale = isStale
        self.source = source
        self.scope = scope
        self.isPartial = isPartial
        self.accuracyReason = accuracyReason
    }
}

/// A point in the per-device rate history for sparkline / chart rendering.
public struct DeviceRatePoint: Identifiable, Sendable, Codable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let rxRate: Double?
    public let txRate: Double?
    /// Changes across offline gaps or counter resets so sparklines do not bridge discontinuous samples.
    public let segment: Int

    public init(id: UUID = UUID(), timestamp: Date, rxRate: Double?, txRate: Double?, segment: Int = 0) {
        self.id = id
        self.timestamp = timestamp
        self.rxRate = rxRate
        self.txRate = txRate
        self.segment = segment
    }
}

/// Per-device daily and monthly usage from helper `client-usage` (Wi‑Fi station + LAN port / `pilot_usage` netdev).
public struct ClientUsageResponse: Codable, Sendable, Equatable {
    public struct DayPoint: Codable, Sendable, Equatable {
        public let day: String
        public let rx_total: UInt64
        public let tx_total: UInt64
    }

    public struct MonthPoint: Codable, Sendable, Equatable {
        public let month: String
        public let ip: String?
        public let rx_total: UInt64
        public let tx_total: UInt64
    }

    public let day: String
    public let mac: String?
    public let updated_at: Int?
    public let rx_total: UInt64?
    public let tx_total: UInt64?
    public let wired: Bool?
    public let partial: Bool?
    public let source: String?
    public let scope: String?
    public let accuracy_reason: String?
    public let history: [DayPoint]
    public let monthly: [MonthPoint]

    enum CodingKeys: String, CodingKey {
        case day, mac, updated_at, rx_total, tx_total, wired, partial, source, scope, accuracy_reason, history, monthly
    }

    public var scopeLabel: String {
        ClientTrafficAccuracy.scopeLabel(scope: scope, source: source)
    }

    public var speedFooter: String {
        ClientTrafficAccuracy.speedFooter(scope: scope, source: source)
    }

    public var accuracyNote: String? {
        guard partial == true else { return nil }
        return ClientTrafficAccuracy.accuracyNote(reason: accuracy_reason, wired: wired)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        mac = try c.decodeIfPresent(String.self, forKey: .mac)
        updated_at = try c.decodeIfPresent(Int.self, forKey: .updated_at)
        if let n = try? c.decode(UInt64.self, forKey: .rx_total) { rx_total = n }
        else if (try? c.decodeNil(forKey: .rx_total)) == true { rx_total = nil }
        else { rx_total = nil }
        if let n = try? c.decode(UInt64.self, forKey: .tx_total) { tx_total = n }
        else if (try? c.decodeNil(forKey: .tx_total)) == true { tx_total = nil }
        else { tx_total = nil }
        wired = try c.decodeIfPresent(Bool.self, forKey: .wired)
        partial = try c.decodeIfPresent(Bool.self, forKey: .partial)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        scope = try c.decodeIfPresent(String.self, forKey: .scope)
        accuracy_reason = try c.decodeIfPresent(String.self, forKey: .accuracy_reason)
        history = (try? c.decode([DayPoint].self, forKey: .history)) ?? []
        monthly = (try? c.decode([MonthPoint].self, forKey: .monthly)) ?? []
    }

    public static func parse(_ text: String) -> ClientUsageResponse? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ClientUsageResponse.self, from: data)
    }
}

/// Time-series builder for per-device daily and monthly usage charts (#53).
public enum DeviceUsageDirection: String, CaseIterable, Identifiable, Sendable {
    case both
    case download
    case upload

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .both: return L("Приём и отдача")
        case .download: return L("Только приём")
        case .upload: return L("Только отдача")
        }
    }

    public var shortTitle: String {
        switch self {
        case .both: return L("Приём и отдача")
        case .download: return L("Приём")
        case .upload: return L("Отдача")
        }
    }

    public var showsDownload: Bool { self != .upload }
    public var showsUpload: Bool { self != .download }
}

public struct DeviceUsageSeries: Sendable, Equatable {
    public struct PeriodItem: Identifiable, Sendable, Equatable {
        public let date: Date
        public let rxBytes: Int
        public let txBytes: Int
        public var totalBytes: Int { rxBytes + txBytes }
        public var id: Date { date }

        public init(date: Date, rxBytes: Int, txBytes: Int) {
            self.date = date
            self.rxBytes = rxBytes
            self.txBytes = txBytes
        }

        public func total(for direction: DeviceUsageDirection) -> Int {
            switch direction {
            case .both: return totalBytes
            case .download: return rxBytes
            case .upload: return txBytes
            }
        }
    }

    public struct BarColumn: Identifiable, Sendable, Equatable {
        public let id: String
        public let date: Date
        public let kind: String
        public let isDownload: Bool
        public let bytes: Int
    }

    public static func stableRowID(
        for date: Date,
        suffix: String,
        byMonth: Bool = false,
        calendar: Calendar = .current
    ) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 0
        let m = comps.month ?? 0
        if byMonth {
            return String(format: "%04d%02d-%@", y, m, suffix)
        }
        let d = comps.day ?? 0
        return String(format: "%04d%02d%02d-%@", y, m, d, suffix)
    }

    public static func columns(
        from items: [PeriodItem],
        direction: DeviceUsageDirection,
        byMonth: Bool = false,
        calendar: Calendar = .current
    ) -> [BarColumn] {
        var out: [BarColumn] = []
        out.reserveCapacity(items.count * (direction == .both ? 2 : 1))
        for item in items {
            if direction.showsDownload {
                out.append(BarColumn(
                    id: stableRowID(for: item.date, suffix: "rx", byMonth: byMonth, calendar: calendar),
                    date: item.date,
                    kind: L("Приём"),
                    isDownload: true,
                    bytes: item.rxBytes
                ))
            }
            if direction.showsUpload {
                out.append(BarColumn(
                    id: stableRowID(for: item.date, suffix: "tx", byMonth: byMonth, calendar: calendar),
                    date: item.date,
                    kind: L("Отдача"),
                    isDownload: false,
                    bytes: item.txBytes
                ))
            }
        }
        return out
    }

    /// Parses raw day totals from `usage` without gap filling or truncation.
    private static func rawDailyMap(
        from usage: ClientUsageResponse,
        calendar cal: Calendar
    ) -> (days: [Date: (rx: UInt64, tx: UInt64)], usageDay: Date?) {
        let compactFmt = DateFormatter()
        compactFmt.calendar = cal
        compactFmt.locale = Locale(identifier: "en_US_POSIX")
        compactFmt.timeZone = cal.timeZone
        compactFmt.dateFormat = "yyyyMMdd"

        let dashedFmt = DateFormatter()
        dashedFmt.calendar = cal
        dashedFmt.locale = Locale(identifier: "en_US_POSIX")
        dashedFmt.timeZone = cal.timeZone
        dashedFmt.dateFormat = "yyyy-MM-dd"

        func parseDay(_ raw: String) -> Date? {
            compactFmt.date(from: raw) ?? dashedFmt.date(from: raw)
        }

        var byDay: [Date: (rx: UInt64, tx: UInt64)] = [:]
        for pt in usage.history {
            guard let date = parseDay(pt.day) else { continue }
            let start = cal.startOfDay(for: date)
            byDay[start] = (pt.rx_total, pt.tx_total)
        }
        var parsedUsageDay: Date?
        if !usage.day.isEmpty, let todayDate = parseDay(usage.day) {
            let start = cal.startOfDay(for: todayDate)
            parsedUsageDay = start
            if (usage.rx_total != nil || usage.tx_total != nil), byDay[start] == nil {
                byDay[start] = (usage.rx_total ?? 0, usage.tx_total ?? 0)
            }
        }
        return (byDay, parsedUsageDay)
    }

    /// Contiguous daily series for a device.
    /// - Returns `[]` when `usage` has no day entries at all.
    /// - When `limit` is provided, fills every missing calendar day with zero from `(endDay - limit + 1)`
    ///   through `endDay`, where `endDay` is `today` (if passed) or the latest day in `usage`.
    /// - When `limit` is `nil`, fills every missing calendar day from the earliest day through `endDay`.
    public static func dailyItems(
        from usage: ClientUsageResponse,
        limit: Int? = nil,
        today: Date? = nil,
        calendar cal: Calendar = .current
    ) -> [PeriodItem] {
        let parsed = rawDailyMap(from: usage, calendar: cal)
        guard !parsed.days.isEmpty else { return [] }
        let sortedKeys = parsed.days.keys.sorted()
        guard let earliest = sortedKeys.first, let latest = sortedKeys.last else { return [] }

        let endDay: Date
        if let today {
            endDay = cal.startOfDay(for: today)
        } else if let usageDay = parsed.usageDay {
            endDay = max(usageDay, latest)
        } else {
            endDay = latest
        }

        if let limit, limit > 0 {
            var out: [PeriodItem] = []
            out.reserveCapacity(limit)
            for offset in stride(from: -(limit - 1), through: 0, by: 1) {
                guard let day = cal.date(byAdding: .day, value: offset, to: endDay) else { continue }
                let start = cal.startOfDay(for: day)
                let v = parsed.days[start] ?? (0, 0)
                out.append(PeriodItem(
                    date: start,
                    rxBytes: Int(min(v.rx, UInt64(Int.max))),
                    txBytes: Int(min(v.tx, UInt64(Int.max)))
                ))
            }
            return out
        }

        var out: [PeriodItem] = []
        var cursor = earliest
        var guardSteps = 0
        while cursor <= endDay && guardSteps < 4000 {
            let start = cal.startOfDay(for: cursor)
            let v = parsed.days[start] ?? (0, 0)
            out.append(PeriodItem(
                date: start,
                rxBytes: Int(min(v.rx, UInt64(Int.max))),
                txBytes: Int(min(v.tx, UInt64(Int.max)))
            ))
            guard let next = cal.date(byAdding: .day, value: 1, to: start) else { break }
            cursor = cal.startOfDay(for: next)
            guardSteps += 1
        }
        return out
    }

    /// Contiguous monthly series for a device.
    /// - Prefers persistent `usage.monthly` ledger rows (up to 12 months) when present, falling back to
    ///   aggregating `usage.history` / `usage.day` for any month missing from `usage.monthly`.
    /// - Returns `[]` when neither `usage.monthly` nor daily entries contain any month.
    public static func monthlyItems(
        from usage: ClientUsageResponse,
        limit: Int? = nil,
        today: Date? = nil,
        calendar cal: Calendar = .current
    ) -> [PeriodItem] {
        let parsed = rawDailyMap(from: usage, calendar: cal)

        func monthStart(for date: Date) -> Date? {
            let comps = cal.dateComponents([.year, .month], from: date)
            return cal.date(from: DateComponents(year: comps.year, month: comps.month, day: 1))
        }

        let compactMonthFmt = DateFormatter()
        compactMonthFmt.calendar = cal
        compactMonthFmt.locale = Locale(identifier: "en_US_POSIX")
        compactMonthFmt.timeZone = cal.timeZone
        compactMonthFmt.dateFormat = "yyyyMM"

        let dashedMonthFmt = DateFormatter()
        dashedMonthFmt.calendar = cal
        dashedMonthFmt.locale = Locale(identifier: "en_US_POSIX")
        dashedMonthFmt.timeZone = cal.timeZone
        dashedMonthFmt.dateFormat = "yyyy-MM"

        var byMonth: [Date: (rx: UInt64, tx: UInt64)] = [:]
        for pt in usage.monthly {
            guard let date = compactMonthFmt.date(from: pt.month) ?? dashedMonthFmt.date(from: pt.month),
                  let mStart = monthStart(for: date) else { continue }
            let prev = byMonth[mStart] ?? (0, 0)
            byMonth[mStart] = (prev.rx &+ pt.rx_total, prev.tx &+ pt.tx_total)
        }

        var dailyByMonth: [Date: (rx: UInt64, tx: UInt64)] = [:]
        for (day, totals) in parsed.days {
            guard let mStart = monthStart(for: day) else { continue }
            let prev = dailyByMonth[mStart] ?? (0, 0)
            dailyByMonth[mStart] = (
                prev.rx &+ totals.rx,
                prev.tx &+ totals.tx
            )
        }
        for (mStart, totals) in dailyByMonth where byMonth[mStart] == nil {
            byMonth[mStart] = totals
        }

        let sortedMonths = byMonth.keys.sorted()
        guard let firstMonth = sortedMonths.first, let latestMonth = sortedMonths.last else { return [] }

        let endMonth: Date
        if let today, let m = monthStart(for: today) {
            endMonth = m
        } else if let usageDay = parsed.usageDay, let m = monthStart(for: usageDay) {
            endMonth = max(m, latestMonth)
        } else {
            endMonth = latestMonth
        }

        if let limit, limit > 0 {
            var out: [PeriodItem] = []
            out.reserveCapacity(limit)
            for offset in stride(from: -(limit - 1), through: 0, by: 1) {
                guard let m = cal.date(byAdding: .month, value: offset, to: endMonth),
                      let mStart = monthStart(for: m) else { continue }
                let v = byMonth[mStart] ?? (0, 0)
                out.append(PeriodItem(
                    date: mStart,
                    rxBytes: Int(min(v.rx, UInt64(Int.max))),
                    txBytes: Int(min(v.tx, UInt64(Int.max)))
                ))
            }
            return out
        }

        var out: [PeriodItem] = []
        var cursor = firstMonth
        var guardSteps = 0
        while cursor <= endMonth && guardSteps < 240 {
            let v = byMonth[cursor] ?? (0, 0)
            out.append(PeriodItem(
                date: cursor,
                rxBytes: Int(min(v.rx, UInt64(Int.max))),
                txBytes: Int(min(v.tx, UInt64(Int.max)))
            ))
            guard let next = cal.date(byAdding: .month, value: 1, to: cursor),
                  let nextStart = monthStart(for: next) else { break }
            cursor = nextStart
            guardSteps += 1
        }
        return out
    }
}

/// Shared X-axis domain helper for bar charts so buckets keep a stable width even on short histories.
enum UsageChartDomain {
    static func xDomain(
        first: Date?,
        last: Date?,
        byMonth: Bool,
        calendar: Calendar = .current
    ) -> ClosedRange<Date>? {
        guard let first, let last else { return nil }
        let unit: Calendar.Component = byMonth ? .month : .day
        let end = calendar.date(byAdding: unit, value: 1, to: last) ?? last.addingTimeInterval(byMonth ? 30 * 86_400 : 86_400)
        guard end > first else { return nil }
        return first...end
    }
}

/// Discovered OpenWrt LuCI interface creation options from `iface-create-options` (#55).
public struct InterfaceCreateOptions: Codable, Sendable, Equatable {
    public struct DeviceOption: Codable, Sendable, Equatable, Identifiable {
        public var id: String { name }
        public let name: String
        public let kind: String
        public let usedBy: [String]
        public let label: String?

        public init(name: String, kind: String, usedBy: [String] = [], label: String? = nil) {
            self.name = name
            self.kind = kind
            self.usedBy = usedBy
            self.label = label
        }

        public var kindTitle: String {
            switch kind {
            case "ethernet": return L("Ethernet")
            case "bridge": return L("Мост")
            case "wireless": return L("Wi‑Fi")
            case "vpn": return L("VPN")
            case "vlan": return L("VLAN")
            case "alias": return L("Псевдоним")
            default: return L("Устройство")
            }
        }

        public var isAdvanced: Bool {
            kind == "alias"
                || name.hasPrefix("@")
                || name == "eth0"
                || kind == "vlan"
                || name.contains(".")
                || kind == "other"
        }

        public var displayTitle: String {
            let tail = usedBy.isEmpty ? "" : " (\(usedBy.joined(separator: ", ")))"
            if let label, !label.isEmpty {
                return "\(label) (\(name)) · \(kindTitle)\(tail)"
            }
            return "\(name) · \(kindTitle)\(tail)"
        }
    }

    public let protocols: [String]
    public let devices: [DeviceOption]
    public let zones: [String]

    public init(protocols: [String], devices: [DeviceOption], zones: [String]) {
        self.protocols = protocols
        self.devices = devices
        self.zones = zones
    }

    public static func parse(_ text: String) -> InterfaceCreateOptions? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(InterfaceCreateOptions.self, from: data)
    }

    public static func fallback(interfaces: [NetworkInterfaceInfo], zones: [String] = []) -> InterfaceCreateOptions {
        var usedMap: [String: [String]] = [:]
        var seenDevs: Set<String> = []
        var devOptions: [DeviceOption] = []
        var zoneSet = Set(zones.filter { !$0.isEmpty })

        for iface in interfaces {
            if let z = iface.zone, !z.isEmpty { zoneSet.insert(z) }
            if let d = iface.device, !d.isEmpty, d != "lo" {
                usedMap[d, default: []].append(iface.name)
            }
        }

        for iface in interfaces {
            if let d = iface.device, !d.isEmpty, d != "lo", seenDevs.insert(d).inserted {
                let kind: String
                if d.hasPrefix("br-") { kind = "bridge" }
                else if d.hasPrefix("phy") || d.hasPrefix("wlan") { kind = "wireless" }
                else if d.hasPrefix("awg") || d.hasPrefix("wg") || d.hasPrefix("tun") || d.hasPrefix("tap") || d.hasPrefix("pptp-") || d.hasPrefix("l2tp-") { kind = "vpn" }
                else if d.contains(".") { kind = "vlan" }
                else if d.hasPrefix("eth") || d.hasPrefix("lan") || d.hasPrefix("wan") { kind = "ethernet" }
                else { kind = "other" }
                devOptions.append(DeviceOption(name: d, kind: kind, usedBy: usedMap[d] ?? []))
            }
        }

        for iface in interfaces where iface.name != "loopback" && iface.name != "globals" {
            let alias = "@\(iface.name)"
            if seenDevs.insert(alias).inserted {
                devOptions.append(DeviceOption(name: alias, kind: "alias", usedBy: [iface.name]))
            }
        }

        return InterfaceCreateOptions(
            protocols: InterfaceCreateRule.supportedProtocols,
            devices: devOptions,
            zones: zoneSet.sorted()
        )
    }
}

/// Scenario presets for creating OpenWrt interfaces with beginner-friendly defaults while preserving full OpenWrt control.
public enum InterfaceCreatePreset: String, CaseIterable, Identifiable, Sendable {
    case internet
    case vpn
    case local

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .internet: return L("Интернет")
        case .vpn: return L("VPN")
        case .local: return L("Сеть")
        }
    }

    public var subtitle: String {
        switch self {
        case .internet:
            return L("Основное или резервное подключение к провайдеру (зона wan).")
        case .vpn:
            return L("VPN: AmneziaWG, Xray (подписка), WireGuard, PPTP, L2TP или PPPoE.")
        case .local:
            return L("Дополнительная внутренняя или гостевая сеть (зона lan).")
        }
    }

    public func allowedProtocols(from available: [String]) -> [String] {
        let availSet = Set(available)
        let preferred: [String]
        switch self {
        case .internet:
            preferred = ["dhcp", "dhcpv6", "pppoe", "static"]
        case .vpn:
            preferred = ["amneziawg", "xray", "wireguard", "pptp", "l2tp", "pppoe"]
        case .local:
            preferred = ["static", "none"]
        }
        let filtered = preferred.filter { availSet.contains($0) }
        return filtered.isEmpty ? available : filtered
    }

    public func recommendedDevices(
        from compatible: [InterfaceCreateOptions.DeviceOption],
        proto: String
    ) -> [InterfaceCreateOptions.DeviceOption] {
        guard InterfaceCreateRule.usesDevice(proto: proto) else { return [] }
        let nonAdvanced = compatible.filter { !$0.isAdvanced }
        let pool = nonAdvanced.isEmpty ? compatible : nonAdvanced

        switch self {
        case .internet, .vpn:
            // Show WAN-oriented uplinks for Internet and PPPoE vpn; hide br-lan, LAN switch ports, and Wi-Fi APs.
            let wanMatches = pool.filter { dev in
                let lower = dev.name.lowercased()
                if dev.kind == "wireless" || dev.kind == "bridge" || lower.hasPrefix("lan") {
                    return false
                }
                return lower.hasPrefix("wan")
                    || dev.usedBy.contains { $0.lowercased().hasPrefix("wan") }
                    || dev.usedBy.isEmpty
            }
            if !wanMatches.isEmpty { return wanMatches }
            let ethFallback = pool.filter { dev in
                let lower = dev.name.lowercased()
                return dev.kind != "wireless" && dev.kind != "bridge" && !lower.hasPrefix("lan")
            }
            return ethFallback.isEmpty ? pool : ethFallback
        case .local:
            // Show LAN bridges, switch ports, and Wi-Fi radios; hide WAN uplinks.
            let lanMatches = pool.filter { dev in
                let lower = dev.name.lowercased()
                if lower.hasPrefix("wan") { return false }
                return dev.kind == "bridge"
                    || dev.kind == "wireless"
                    || lower.hasPrefix("lan")
                    || dev.usedBy.contains { $0.lowercased().hasPrefix("lan") }
            }
            if !lanMatches.isEmpty { return lanMatches }
            let nonWanFallback = pool.filter { !$0.name.lowercased().hasPrefix("wan") }
            return nonWanFallback.isEmpty ? pool : nonWanFallback
        }
    }

    public func defaultZone(from zones: [String]) -> String {
        let lower = Set(zones.map { $0.lowercased() })
        switch self {
        case .internet:
            return lower.contains("wan") ? (zones.first { $0.lowercased() == "wan" } ?? "wan") : ""
        case .local:
            return lower.contains("lan") ? (zones.first { $0.lowercased() == "lan" } ?? "lan") : ""
        case .vpn:
            if let vpn = zones.first(where: { $0.lowercased() == "vpn" }) { return vpn }
            if let wan = zones.first(where: { $0.lowercased() == "wan" }) { return wan }
            return ""
        }
    }

    public func suggestedName(existing: Set<String>, proto: String) -> String {
        let used = Set(existing.map { $0.lowercased() })
        switch self {
        case .internet:
            if !used.contains("wan") { return "wan" }
            for idx in 2...99 where !used.contains("wan\(idx)") { return "wan\(idx)" }
            return ""
        case .vpn:
            switch proto {
            case "wireguard":
                for idx in 0...99 where !used.contains("wg\(idx)") { return "wg\(idx)" }
                return ""
            case "xray":
                if !used.contains("xray") { return "xray" }
                for idx in 1...99 where !used.contains("xray\(idx)") { return "xray\(idx)" }
                return ""
            case "pptp":
                if !used.contains("pptp") { return "pptp" }
                for idx in 0...99 where !used.contains("pptp\(idx)") { return "pptp\(idx)" }
                return ""
            case "l2tp":
                if !used.contains("l2tp") { return "l2tp" }
                for idx in 0...99 where !used.contains("l2tp\(idx)") { return "l2tp\(idx)" }
                return ""
            case "pppoe":
                if !used.contains("pppoe") { return "pppoe" }
                for idx in 2...99 where !used.contains("wan\(idx)") { return "wan\(idx)" }
                return ""
            default:
                for idx in 0...99 where !used.contains("awg\(idx)") { return "awg\(idx)" }
                return ""
            }
        case .local:
            for idx in 2...99 where !used.contains("lan\(idx)") { return "lan\(idx)" }
            return ""
        }
    }
}

/// LuCI compatibility rules for interface creation (`iface-set create=1`) (#55).
public enum InterfaceCreateRule {
    public static let supportedProtocols: [String] = [
        "dhcp", "dhcpv6", "static", "pppoe", "none", "amneziawg", "wireguard", "xray", "pptp", "l2tp",
    ]

    /// Fallback protocols before router `iface-create-options` arrive (omits optional
    /// kernel/package vpns so they only appear when reported as installed by the router).
    public static let defaultFallbackProtocols: [String] = [
        "dhcp", "dhcpv6", "static", "pppoe", "none",
    ]

    public static let reservedNames: Set<String> = ["loopback", "globals"]

    public static func availableProtocols(from options: InterfaceCreateOptions?) -> [String] {
        guard let options, !options.protocols.isEmpty else { return defaultFallbackProtocols }
        let installed = Set(options.protocols.map { $0.lowercased() })
        let matched = supportedProtocols.filter { installed.contains($0) }
        return matched.isEmpty ? defaultFallbackProtocols : matched
    }

    public static func isVPNProtocol(_ proto: String) -> Bool {
        proto == "amneziawg" || proto == "wireguard" || proto == "xray" || proto == "pptp" || proto == "l2tp"
    }

    public static func protocolTitle(_ proto: String) -> String {
        switch proto {
        case "dhcp": return L("DHCP-клиент")
        case "dhcpv6": return L("DHCPv6-клиент")
        case "static": return L("Статический адрес")
        case "pppoe": return L("PPPoE")
        case "none": return L("Неуправляемый (Unmanaged)")
        case "amneziawg": return L("AmneziaWG (VPN)")
        case "wireguard": return L("WireGuard (VPN)")
        case "xray": return L("Xray (подписка)")
        case "pptp": return L("PPTP (VPN)")
        case "l2tp": return L("L2TP (VPN)")
        default: return proto.uppercased()
        }
    }

    public static func protocolSubtitle(_ proto: String) -> String {
        switch proto {
        case "dhcp":
            return L("Автоматическое получение IPv4-адреса и DNS от вышестоящей сети или провайдера.")
        case "dhcpv6":
            return L("Получение IPv6-адреса и префикса по протоколу DHCPv6.")
        case "static":
            return L("Ручное указание IPv4-адреса, маски подсети и, при необходимости, шлюза.")
        case "pppoe":
            return L("Подключение по логину и паролю. Можно использовать и для доступа к провайдеру, и как VPN.")
        case "none":
            return L("Интерфейс без назначения IP-адреса на уровне OpenWrt (например, порт моста или мониторинга).")
        case "amneziawg":
            return L("VPN AmneziaWG: выберите файл .conf, сохранённый конфиг или создайте интерфейс для последующей настройки.")
        case "wireguard":
            return L("VPN WireGuard: создаёт собственное виртуальное устройство ядра без привязки к физическому порту.")
        case "xray":
            return L("VPN Xray по подписке: вставьте ссылку, выберите сервер и включите маршрутизацию через xray0.")
        case "pptp":
            return L("VPN PPTP к серверу по адресу, логину и паролю.")
        case "l2tp":
            return L("VPN L2TP к серверу по адресу, логину и паролю.")
        default:
            return ""
        }
    }

    public static func usesDevice(proto: String) -> Bool {
        supportedProtocols.contains(proto) && !isVPNProtocol(proto)
    }

    public static func requiresDevice(proto: String) -> Bool {
        proto == "pppoe"
    }

    public static func isVPNDeviceName(_ name: String) -> Bool {
        name.hasPrefix("awg") || name.hasPrefix("wg") || name.hasPrefix("xray") || name.hasPrefix("tun") || name.hasPrefix("tap") || name.hasPrefix("pptp-") || name.hasPrefix("l2tp-")
    }

    public static func isDeviceCompatible(_ dev: InterfaceCreateOptions.DeviceOption, proto: String) -> Bool {
        guard usesDevice(proto: proto) else { return false }
        if dev.name == "lo" { return false }
        switch proto {
        case "pppoe":
            return !dev.name.hasPrefix("@") && dev.kind != "alias" && dev.kind != "vpn" && !isVPNDeviceName(dev.name)
        case "none":
            return !dev.name.hasPrefix("@") && dev.kind != "alias"
        default:
            return dev.kind != "vpn" && !isVPNDeviceName(dev.name)
        }
    }

    public static func isCustomDeviceCompatible(_ raw: String, proto: String) -> Bool {
        let dev = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dev.isEmpty, usesDevice(proto: proto) else { return !usesDevice(proto: proto) && dev.isEmpty }
        guard !dev.hasPrefix("-"),
              dev.range(of: "^[A-Za-z0-9_.@-]{1,32}$", options: .regularExpression) != nil,
              dev != "lo" else { return false }
        switch proto {
        case "pppoe":
            return !dev.hasPrefix("@") && !isVPNDeviceName(dev)
        case "none":
            return !dev.hasPrefix("@")
        default:
            return !isVPNDeviceName(dev)
        }
    }

    public static func compatibleDevices(
        from devices: [InterfaceCreateOptions.DeviceOption],
        proto: String
    ) -> [InterfaceCreateOptions.DeviceOption] {
        devices.filter { isDeviceCompatible($0, proto: proto) }
    }

    public static func isValidZone(_ zone: String) -> Bool {
        let z = zone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !z.isEmpty else { return true }
        return z.range(of: "^[A-Za-z0-9_]{1,16}$", options: .regularExpression) != nil
    }

    public static func isValidMTU(_ raw: String) -> String? {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        guard clean.utf8.allSatisfy({ (48...57).contains($0) }),
              let val = Int(clean),
              (576...9200).contains(val) else {
            return L("MTU: укажите целое число от 576 до 9200.")
        }
        return nil
    }

    public static func zoneValidationError(
        zone rawZone: String,
        proto: String,
        availableZones: [String],
        optionsLoaded: Bool,
        allowWithoutZone: Bool = false
    ) -> String? {
        let z = rawZone.trimmingCharacters(in: .whitespacesAndNewlines)
        if !z.isEmpty {
            if optionsLoaded && !availableZones.contains(z) {
                return L("Зона firewall «\(z)» не найдена на Wi‑Fi роутере. Выберите существующую зону.")
            }
            return nil
        }
        guard proto != "none", optionsLoaded, !allowWithoutZone else { return nil }
        if availableZones.isEmpty {
            return L("На Wi‑Fi роутере не найдены зоны firewall. Подтвердите создание без зоны или создайте зону в OpenWrt.")
        }
        return L("Выберите зону firewall (без неё трафик и NAT для интерфейса работать не будут) или разрешите создание без зоны.")
    }

    public static func zoneFallbackNotice(
        preset: InterfaceCreatePreset,
        zone rawZone: String,
        availableZones: [String],
        optionsLoaded: Bool
    ) -> String? {
        guard optionsLoaded, preset == .vpn else { return nil }
        let lowerZones = Set(availableZones.map { $0.lowercased() })
        if !lowerZones.contains("vpn"), rawZone.lowercased() == "wan" {
            return L("Отдельной зоны «vpn» на роутере нет — интерфейс будет добавлен в зону «wan».")
        }
        return nil
    }

    public static func validate(
        name rawName: String,
        proto: String,
        device rawDevice: String,
        existingNames: Set<String>,
        zone: String = "",
        ipaddr: String = "",
        netmask: String = "",
        username: String = "",
        server: String = "",
        password: String = ""
    ) -> String? {
        guard supportedProtocols.contains(proto) else {
            return L("Неподдерживаемый протокол интерфейса.")
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.hasPrefix("-"), InterfaceStateRow.isOnePort(name) else {
            return L("Имя: 1–15 символов (латиница, цифры, ., _, -), не начинается с «-».")
        }
        if reservedNames.contains(name.lowercased()) {
            return L("Имя «\(name)» зарезервировано системой OpenWrt.")
        }
        if existingNames.contains(name) {
            return L("Интерфейс с именем «\(name)» уже существует.")
        }
        if !isValidZone(zone) {
            return L("Имя зоны firewall: только латиница, цифры и «_» (до 16 символов).")
        }

        let dev = rawDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        if !usesDevice(proto: proto) {
            if !dev.isEmpty {
                return L("VPN протокол не использует отдельное физическое устройство.")
            }
        } else {
            if requiresDevice(proto: proto) && dev.isEmpty {
                return L("Для PPPoE выберите физическое устройство или VLAN.")
            }
            if !dev.isEmpty && !isCustomDeviceCompatible(dev, proto: proto) {
                return L("Устройство «\(dev)» несовместимо с выбранным протоколом.")
            }
        }

        if proto == "static" {
            let ipTrim = ipaddr.trimmingCharacters(in: .whitespacesAndNewlines)
            let ipOnly = ipTrim.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            if !isValidIPv4(ipOnly) {
                return L("Укажите корректный IPv4-адрес (например, 192.168.2.1).")
            }
            if !ipTrim.contains("/") {
                let maskTrim = netmask.trimmingCharacters(in: .whitespacesAndNewlines)
                if !maskTrim.isEmpty && !isValidIPv4(maskTrim) {
                    return L("Укажите корректную маску подсети (например, 255.255.255.0).")
                }
            }
        }

        if proto == "pppoe" {
            if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return L("Укажите имя пользователя (логин) PPPoE.")
            }
        }

        if proto == "pptp" || proto == "l2tp" {
            if !isValidServerAddress(server) {
                return L("Укажите адрес или домен сервера (например, vpn.example.com).")
            }
            if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return L("Укажите имя пользователя (логин).")
            }
            if password.isEmpty {
                return L("Укажите пароль.")
            }
        }

        return nil
    }

    private static func isValidServerAddress(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.hasPrefix("-"), !s.hasSuffix("."), !s.contains(".."), s.count <= 128 else {
            return false
        }
        if isValidIPv4(s) {
            return true
        }
        // Basic IPv6 literal check (hex digits + colons) or standard hostname
        if s.contains(":"),
           s.range(of: "^[0-9A-Fa-f:]{2,45}$", options: .regularExpression) != nil {
            return true
        }
        return s.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]{0,127}$", options: .regularExpression) != nil
    }

    private static func isValidIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { p in
            !p.isEmpty && p.allSatisfy(\.isNumber) && (0...255).contains(Int(p) ?? -1)
        }
    }
}

/// Metadata + entries for a file, URL, or pasted list imported into Rules (#56, #57).
/// One IP-prefix file on the router, shown as a file rather than one row per subnet.
public struct RoutingZoneFile: Identifiable, Hashable, Sendable {
    public var name: String
    public var target: String
    public var count: Int
    public var active: Bool

    public var id: String { name }

    public init(name: String, target: String, count: Int, active: Bool) {
        self.name = name
        self.target = target
        self.count = count
        self.active = active
    }

    /// `name|target|count|active` from helper `zone_file:` lines.
    public static func parse(_ value: String) -> RoutingZoneFile? {
        let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4,
              parts[0].range(of: "^[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil,
              parts[1] == "direct" || parts[1] == "vpn",
              let count = Int(parts[2]), count >= 0,
              parts[3] == "0" || parts[3] == "1" else {
            return nil
        }
        return RoutingZoneFile(name: parts[0], target: parts[1], count: count, active: parts[3] == "1")
    }

    public var summary: String {
        active
            ? L("\(count) подсетей · работает")
            : L("\(count) подсетей · не применено")
    }
}

/// One domain file written for a chosen catalog list. Lines are not in this record.
public struct RoutingNameFile: Identifiable, Hashable, Sendable {
    public let name: String
    public let target: String
    public let count: Int
    public let active: Bool

    public var id: String { name }

    public init(name: String, target: String, count: Int, active: Bool) {
        self.name = name
        self.target = target
        self.count = count
        self.active = active
    }

    public static func parse(_ value: String) -> RoutingNameFile? {
        let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4,
              parts[0].range(of: "^[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil,
              !parts[0].hasPrefix("-"),
              !parts[0].hasPrefix("."),
              parts[1] == "direct" || parts[1] == "vpn",
              let count = Int(parts[2]), count >= 0,
              parts[3] == "0" || parts[3] == "1" else {
            return nil
        }
        return RoutingNameFile(name: parts[0], target: parts[1], count: count, active: parts[3] == "1")
    }

    public var summary: String {
        active
            ? L("\(count) имён · работает")
            : L("\(count) имён · не применено")
    }
}

/// One row on a route card: the prefix file, the name file, or both under one name.
public struct RouteListFile: Identifiable, Hashable, Sendable {
    public let name: String
    public let target: String
    public let prefixCount: Int
    public let nameCount: Int
    public let prefixActive: Bool
    public let nameActive: Bool

    public var id: String { name }

    public var active: Bool {
        (prefixCount == 0 || prefixActive) && (nameCount == 0 || nameActive)
    }

    public var summary: String {
        if nameCount == 0 {
            return RoutingZoneFile(name: name, target: target, count: prefixCount, active: prefixActive).summary
        }
        if prefixCount == 0 {
            return RoutingNameFile(name: name, target: target, count: nameCount, active: nameActive).summary
        }
        let names = RoutingNameFile(name: name, target: target, count: nameCount, active: nameActive).summary
        let prefixes = RoutingZoneFile(name: name, target: target, count: prefixCount, active: prefixActive).summary
        return names + " · " + prefixes
    }

    public static func merge(zones: [RoutingZoneFile], names: [RoutingNameFile], target: String) -> [RouteListFile] {
        var order: [String] = []
        var prefixes: [String: RoutingZoneFile] = [:]
        var domains: [String: RoutingNameFile] = [:]
        for zone in zones where zone.target == target {
            if prefixes[zone.name] == nil { order.append(zone.name) }
            prefixes[zone.name] = zone
        }
        for file in names where file.target == target {
            if prefixes[file.name] == nil && domains[file.name] == nil { order.append(file.name) }
            domains[file.name] = file
        }
        return order.map { name in
            RouteListFile(
                name: name,
                target: target,
                prefixCount: prefixes[name]?.count ?? 0,
                nameCount: domains[name]?.count ?? 0,
                prefixActive: prefixes[name]?.active ?? false,
                nameActive: domains[name]?.active ?? false
            )
        }
    }
}

public struct ImportedRuleSource: Identifiable, Hashable, Sendable {
    public let id: String
    public var target: String    // "direct" | "vpn"
    public var kind: String      // "file" | "url" | "text"
    public var name: String
    public var importedAt: Date
    public var entries: [String]

    public init(
        id: String,
        target: String,
        kind: String,
        name: String,
        importedAt: Date = Date(),
        entries: [String]
    ) {
        self.id = id
        self.target = target
        self.kind = kind
        self.name = name
        self.importedAt = importedAt
        self.entries = entries
    }

    public static func makeID(name: String, target: String) -> String {
        let short = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        return "\(target)_\(short)"
    }

    public var kindTitle: String {
        switch kind {
        case "file": return L("файл")
        case "url": return L("ссылка")
        default: return L("список")
        }
    }

    public var icon: String {
        switch kind {
        case "file": return "doc.text"
        case "url": return "link"
        default: return "doc.on.clipboard"
        }
    }

    /// Removes one imported source and removes its entries from `list`, keeping entries still present in another source for the same `target`.
    public static func removeSource(
        _ id: String,
        from sources: [ImportedRuleSource],
        list: [String],
        target: String
    ) -> (sources: [ImportedRuleSource], list: [String]) {
        guard let removed = sources.first(where: { $0.id == id && $0.target == target }) else {
            return (sources, list)
        }
        let nextSources = sources.filter { !($0.id == id && $0.target == target) }
        let removedSet = Set(removed.entries)
        let keptByOthers = Set(
            nextSources
                .filter { $0.target == target }
                .flatMap(\.entries)
        )
        let nextList = list.filter { entry in
            !removedSet.contains(entry) || keptByOthers.contains(entry)
        }
        return (nextSources, nextList)
    }

    /// Merges or replaces an imported source record while preserving existing entries on same-name merge.
    public static func applyImport(
        _ source: ImportedRuleSource,
        into sources: [ImportedRuleSource],
        replaceTarget: Bool
    ) -> [ImportedRuleSource] {
        var next = replaceTarget ? sources.filter { $0.target != source.target } : sources
        let otherTarget = source.target == "direct" ? "vpn" : "direct"
        let movedSet = Set(source.entries)
        for i in next.indices where next[i].target == otherTarget {
            next[i].entries.removeAll { movedSet.contains($0) }
        }
        if !replaceTarget,
           let existingIdx = next.firstIndex(where: { $0.target == source.target && $0.name == source.name }) {
            var seen = Set(next[existingIdx].entries)
            for entry in source.entries where seen.insert(entry).inserted {
                next[existingIdx].entries.append(entry)
            }
            next[existingIdx].importedAt = source.importedAt
        } else if !source.entries.isEmpty {
            next.append(source)
        }
        return next.filter { !$0.entries.isEmpty }
    }
}

/// Response payload from helper subcommand `client-rates`.
public struct ClientRatesResponse: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public let mac: String
        public let ip: String
        public let rx_bytes: Int?
        public let tx_bytes: Int?
        public let rx_rate: Double?
        public let tx_rate: Double?
        public let source: String?
        public let scope: String?
        public let partial: Bool?
        public let accuracy_reason: String?
    }
    public let timestamp: TimeInterval
    public let rates: [Entry]

    public static func parse(_ text: String) -> ClientRatesResponse? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ClientRatesResponse.self, from: data)
    }
}

/// One bridge port that is not a Wi‑Fi radio. The speed is the link speed, not throughput.
struct LANPort: Identifiable, Hashable {
    let name: String
    let linkMbps: Int?
    var id: String { name }

    var title: String {
        name.uppercased().replacingOccurrences(of: "LAN", with: "LAN ")
    }

    static func parse(_ text: String) -> [LANPort] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 2, f[0] == "port", !f[1].isEmpty else { return nil }
            let raw = f.count > 2 ? Int(f[2]) : nil
            let speed = (raw ?? 0) > 0 ? raw : nil
            return LANPort(name: f[1], linkMbps: speed)
        }
    }

    var speedLabel: String {
        guard let linkMbps, linkMbps > 0 else { return L("скорость соединения порта неизвестна") }
        if linkMbps >= 1000 {
            let g = Double(linkMbps) / 1000
            let sep = RouterPilotLocalization.isEnglish ? "." : ","
            let text = g.rounded() == g ? String(Int(g)) : String(format: "%.1f", g).replacingOccurrences(of: ".", with: sep)
            return L("скорость соединения порта \(text) Гбит/с")
        }
        return L("скорость соединения порта \(linkMbps) Мбит/с")
    }

    /// One section per bridge port. Cable devices the bridge did not name stay out of these sections.
    static func sections(devices: [LANDevice], ports: [LANPort]) -> [PortSection] {
        let wired = devices.filter { $0.online && $0.isWired }
        var names = ports.map(\.name)
        for device in wired {
            let name = device.link.isEmpty ? device.iface : device.link
            if !name.isEmpty, !name.hasPrefix("wifi"), !names.contains(name) { names.append(name) }
        }
        return names.map { name in
            let port = ports.first { $0.name == name } ?? LANPort(name: name, linkMbps: nil)
            let list = wired
                .filter { $0.link == name || $0.iface == name }
                .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            return PortSection(port: port, devices: list)
        }
    }
}

struct PortSection: Identifiable, Hashable {
    let port: LANPort
    let devices: [LANDevice]
    var id: String { port.id }
}

public enum InterfaceKind: String, Codable, Sendable, CaseIterable {
    case wan, lan, vpn, other
    public var title: String {
        switch self {
        case .wan: return "WAN"
        case .lan: return "LAN"
        case .vpn: return L("VPN")
        case .other: return L("Другой")
        }
    }

    public var sectionTitle: String {
        switch self {
        case .wan: return L("Интернет (WAN)")
        case .lan: return L("Домашняя сеть (LAN)")
        case .vpn: return L("VPN")
        case .other: return L("Прочие интерфейсы")
        }
    }
}

public enum ProtectionReason: String, Codable, Sendable {
    case activeSSHSession = "active_ssh_session"
    case defaultGateway = "default_gateway"
    case systemCore = "system_core"
    case dhcpServer = "dhcp_server"
}

public struct InterfaceProtection: Codable, Sendable, Equatable {
    public let isActiveSession: Bool
    public let isDefaultGateway: Bool
    public let isSystemCore: Bool
    public let canDown: Bool
    public let canDelete: Bool
    public let reasons: [ProtectionReason]

    public init(isActiveSession: Bool = false, isDefaultGateway: Bool = false, isSystemCore: Bool = false, canDown: Bool = true, canDelete: Bool = true, reasons: [ProtectionReason] = []) {
        self.isActiveSession = isActiveSession
        self.isDefaultGateway = isDefaultGateway
        self.isSystemCore = isSystemCore
        self.canDown = canDown
        self.canDelete = canDelete
        self.reasons = reasons
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isActiveSession = (try? container.decode(Bool.self, forKey: .isActiveSession)) ?? false
        self.isDefaultGateway = (try? container.decode(Bool.self, forKey: .isDefaultGateway)) ?? false
        self.isSystemCore = (try? container.decode(Bool.self, forKey: .isSystemCore)) ?? false
        self.canDown = (try? container.decode(Bool.self, forKey: .canDown)) ?? true
        self.canDelete = (try? container.decode(Bool.self, forKey: .canDelete)) ?? true
        self.reasons = (try? container.decode([ProtectionReason].self, forKey: .reasons)) ?? []
    }
}

public struct InternetConnectionSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let protoLabel: String
    public let physicalPort: String?
    public let isPrimary: Bool
    public let isUp: Bool
    public let isUpKnown: Bool
    public let statusText: String
    public let detailAddress: String?

    public var title: String {
        var parts = [name, protoLabel]
        if let physicalPort, !physicalPort.isEmpty {
            parts.append(physicalPort)
        }
        return parts.joined(separator: " · ")
    }

    public static func protoDisplayName(_ proto: String) -> String {
        switch proto.lowercased() {
        case "dhcp": return "DHCP"
        case "dhcpv6": return "DHCPv6"
        case "pppoe": return "PPPoE"
        case "pptp": return "PPTP"
        case "l2tp": return "L2TP"
        case "static": return "Static"
        case "none": return "None"
        default: return proto.isEmpty ? "WAN" : proto.uppercased()
        }
    }

    public static func physicalPortName(from device: String?) -> String? {
        guard let raw = device?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("pppoe-") || lower.hasPrefix("pptp-") || lower.hasPrefix("l2tp-") || lower.hasPrefix("@") {
            return nil
        }
        return raw
    }

    static func build(
        interfaces: [NetworkInterfaceInfo],
        status: RouterStatus
    ) -> [InternetConnectionSummary] {
        let wanIfaces = interfaces.filter { iface in
            guard iface.zone?.lowercased() == "wan", !iface.isVPN else { return false }
            let lowerName = iface.name.lowercased()
            let lowerProto = iface.proto.lowercased()
            if lowerProto == "dhcpv6" || lowerName == "wan6" || (iface.device?.hasPrefix("@") == true) {
                return false
            }
            return true
        }

        if wanIfaces.isEmpty {
            let fallbackPort = physicalPortName(from: status.wanDevice) ?? (status.wanDevice.isEmpty ? "WAN" : status.wanDevice)
            let gw = status.wanGateway.isEmpty ? nil : L("шлюз \(status.wanGateway)")
            return [
                InternetConnectionSummary(
                    id: "wan",
                    name: fallbackPort,
                    protoLabel: "WAN",
                    physicalPort: nil,
                    isPrimary: true,
                    isUp: status.internetState == .ok,
                    isUpKnown: status.internetState != .unknown,
                    statusText: status.internetState.title,
                    detailAddress: gw
                )
            ]
        }

        let primaryIndex = wanIfaces.firstIndex { iface in
            if !status.wanGateway.isEmpty && iface.gateway == status.wanGateway { return true }
            if !status.wanDevice.isEmpty && (iface.device == status.wanDevice || "pppoe-\(iface.name)" == status.wanDevice) {
                return true
            }
            return iface.name.lowercased() == "wan"
        } ?? 0

        var ordered = wanIfaces
        if primaryIndex != 0 {
            let primary = ordered.remove(at: primaryIndex)
            ordered.insert(primary, at: 0)
        }

        return ordered.enumerated().map { idx, iface in
            let isPrimary = (idx == 0)
            let port = physicalPortName(from: iface.device)
                ?? (isPrimary ? physicalPortName(from: status.wanDevice) : nil)
            let statusText: String
            if !iface.isUpKnown {
                statusText = L("неизвестно")
            } else if iface.isUp {
                statusText = L("поднят")
            } else if let errCode = iface.error?.uppercased(), errCode == "AUTH_FAILED" || errCode == "AUTHENTICATION_FAILED" {
                statusText = L("ошибка входа")
            } else if let errCode = iface.error?.uppercased(), errCode == "MPPE_FAILED" {
                statusText = L("ошибка шифрования")
            } else {
                statusText = L("нет связи")
            }
            let gw = (iface.gateway?.isEmpty == false ? iface.gateway : (isPrimary && !status.wanGateway.isEmpty ? status.wanGateway : nil))
            let detail: String?
            if let gw, !gw.isEmpty {
                detail = L("шлюз \(gw)")
            } else if let ip = iface.ipAddress, !ip.isEmpty {
                detail = ip
            } else {
                detail = nil
            }
            return InternetConnectionSummary(
                id: iface.id,
                name: iface.name,
                protoLabel: protoDisplayName(iface.proto),
                physicalPort: port,
                isPrimary: isPrimary,
                isUp: iface.isUp,
                isUpKnown: iface.isUpKnown,
                statusText: statusText,
                detailAddress: detail
            )
        }
    }
}

public enum PPTPEncryptionMode: String, CaseIterable, Identifiable, Sendable {
    case required128 = "require_mppe_128"
    case optional = "mppe_optional"
    case none = "nomppe"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .required128: return L("Обязательно MPPE-128")
        case .optional: return L("Если доступно")
        case .none: return L("Без шифрования")
        }
    }

    public var pppdOptions: String {
        switch self {
        case .required128: return "require-mppe-128"
        case .optional: return ""
        case .none: return "nomppe"
        }
    }

    public static let requiredPackages: [String] = [
        "ppp-mod-pptp",
        "kmod-gre",
        "kmod-nf-nathelper-pptp",
    ]

    public static func from(pppdOptions: String?) -> PPTPEncryptionMode {
        let trimmed = pppdOptions?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if trimmed == "nomppe" { return .none }
        if trimmed.isEmpty { return .optional }
        return .required128
    }
}

public struct VPNUplinkOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let title: String

    public static func available(from interfaces: [NetworkInterfaceInfo], excluding: String? = nil) -> [VPNUplinkOption] {
        interfaces.filter { iface in
            guard !iface.isVPN, iface.isUp else { return false }
            let lower = iface.name.lowercased()
            if lower == "loopback" || lower == "lo" { return false }
            if let excluding, lower == excluding.lowercased() { return false }
            return true
        }
        .map { iface in
            var parts = [iface.name]
            if let dev = InternetConnectionSummary.physicalPortName(from: iface.device) ?? iface.device, !dev.isEmpty {
                parts.append(dev)
            }
            if let ip = iface.ipAddress, !ip.isEmpty {
                parts.append(ip)
            }
            return VPNUplinkOption(id: iface.name, name: iface.name, title: parts.joined(separator: " · "))
        }
    }
}

public struct NetworkInterfaceInfo: Identifiable, Codable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let device: String?
    /// Up/down as read from the router; nil when it was not read (#34).
    public let upState: Bool?
    /// True only when the router said the interface is up. Unknown is not up.
    public var isUp: Bool { upState == true }
    public var isUpKnown: Bool { upState != nil }
    public let proto: String
    public let vpnType: String?
    public let ipAddress: String?
    public let uciIpAddress: String?
    public let netmask: String?
    public let gateway: String?
    public let broadcast: String?
    public let dnsServers: [String]
    public let zone: String?
    public let isVPN: Bool
    public let rxBytes: UInt64?
    public let txBytes: UInt64?
    public let uptime: TimeInterval?
    public let protection: InterfaceProtection
    public let reqprefix: String?
    public let ip6Address: String?
    public let ip6Gateway: String?
    public let ip6Prefix: String?
    public let error: String?
    public let server: String?
    public let username: String?
    public let uplink: String?
    public let pppdOptions: String?
    public let autoGre: Bool
    public var isStale: Bool
    public var lastConfirmedAt: Date?

    enum CodingKeys: String, CodingKey {
        case name, device
        case upState = "isUp"
        case proto, vpnType, ipAddress, uciIpAddress, netmask, gateway, broadcast, dnsServers, zone, isVPN
        case rxBytes, txBytes, uptime, protection, reqprefix, ip6Address, ip6Gateway, ip6Prefix, error
        case server, username, uplink, pppdOptions, autoGre
        case isStale, lastConfirmedAt
    }

    /// Per-interface DNS is plain addresses from `network.<iface>.dns`.
    /// dnsmasq forwards such as `/ru/77.88.8.8` are global, never an interface's (#34).
    public static func interfaceDNS(_ list: [String]) -> [String] {
        list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains("/") }
    }

    public init(name: String, device: String? = nil, isUp: Bool? = true, proto: String = "dhcp", vpnType: String? = nil, ipAddress: String? = nil, uciIpAddress: String? = nil, netmask: String? = nil, gateway: String? = nil, broadcast: String? = nil, dnsServers: [String] = [], zone: String? = nil, isVPN: Bool = false, rxBytes: UInt64? = nil, txBytes: UInt64? = nil, uptime: TimeInterval? = nil, protection: InterfaceProtection = InterfaceProtection(), reqprefix: String? = nil, ip6Address: String? = nil, ip6Gateway: String? = nil, ip6Prefix: String? = nil, error: String? = nil, server: String? = nil, username: String? = nil, uplink: String? = nil, pppdOptions: String? = nil, autoGre: Bool = true, isStale: Bool = false, lastConfirmedAt: Date? = nil) {
        self.name = name
        self.device = device
        self.upState = isUp
        self.proto = proto
        self.vpnType = vpnType
        self.ipAddress = ipAddress
        self.uciIpAddress = uciIpAddress
        self.netmask = netmask
        self.gateway = gateway
        self.broadcast = broadcast
        self.dnsServers = Self.interfaceDNS(dnsServers)
        self.zone = zone
        self.isVPN = isVPN
        self.rxBytes = rxBytes
        self.txBytes = txBytes
        self.uptime = uptime
        self.protection = protection
        self.reqprefix = reqprefix
        self.ip6Address = ip6Address
        self.ip6Gateway = ip6Gateway
        self.ip6Prefix = ip6Prefix
        self.error = error
        self.server = server
        self.username = username
        self.uplink = uplink
        self.pppdOptions = pppdOptions
        self.autoGre = autoGre
        self.isStale = isStale
        self.lastConfirmedAt = lastConfirmedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.device = try? container.decodeIfPresent(String.self, forKey: .device)
        self.upState = try? container.decodeIfPresent(Bool.self, forKey: .upState)
        self.proto = (try? container.decode(String.self, forKey: .proto)) ?? "dhcp"
        self.vpnType = try? container.decodeIfPresent(String.self, forKey: .vpnType)
        self.ipAddress = try? container.decodeIfPresent(String.self, forKey: .ipAddress)
        self.uciIpAddress = try? container.decodeIfPresent(String.self, forKey: .uciIpAddress)
        self.netmask = try? container.decodeIfPresent(String.self, forKey: .netmask)
        self.gateway = try? container.decodeIfPresent(String.self, forKey: .gateway)
        self.broadcast = try? container.decodeIfPresent(String.self, forKey: .broadcast)
        self.dnsServers = Self.interfaceDNS((try? container.decode([String].self, forKey: .dnsServers)) ?? [])
        self.zone = try? container.decodeIfPresent(String.self, forKey: .zone)
        self.isVPN = (try? container.decode(Bool.self, forKey: .isVPN)) ?? false
        self.rxBytes = try? container.decodeIfPresent(UInt64.self, forKey: .rxBytes)
        self.txBytes = try? container.decodeIfPresent(UInt64.self, forKey: .txBytes)
        self.uptime = try? container.decodeIfPresent(TimeInterval.self, forKey: .uptime)
        self.protection = (try? container.decode(InterfaceProtection.self, forKey: .protection)) ?? InterfaceProtection()
        self.reqprefix = try? container.decodeIfPresent(String.self, forKey: .reqprefix)
        self.ip6Address = try? container.decodeIfPresent(String.self, forKey: .ip6Address)
        self.ip6Gateway = try? container.decodeIfPresent(String.self, forKey: .ip6Gateway)
        self.ip6Prefix = try? container.decodeIfPresent(String.self, forKey: .ip6Prefix)
        self.error = try? container.decodeIfPresent(String.self, forKey: .error)
        self.server = try? container.decodeIfPresent(String.self, forKey: .server)
        self.username = try? container.decodeIfPresent(String.self, forKey: .username)
        self.uplink = try? container.decodeIfPresent(String.self, forKey: .uplink)
        self.pppdOptions = try? container.decodeIfPresent(String.self, forKey: .pppdOptions)
        self.autoGre = (try? container.decodeIfPresent(Bool.self, forKey: .autoGre)) ?? true
        self.isStale = (try? container.decodeIfPresent(Bool.self, forKey: .isStale)) ?? false
        self.lastConfirmedAt = try? container.decodeIfPresent(Date.self, forKey: .lastConfirmedAt)
    }

    public var errorDisplayText: String? {
        guard let code = error?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else {
            return nil
        }
        switch code.uppercased() {
        case "AUTH_FAILED", "AUTHENTICATION_FAILED":
            return L("Ошибка входа: неверный логин или пароль (\(code))")
        case "MPPE_FAILED":
            return L("Ошибка шифрования MPPE: сервер не принял выбранный режим (\(code))")
        case "GRE_BLOCKED":
            return L("GRE заблокирован файрволом — включите авто-GRE или разрешите GRE в правилах (\(code))")
        case "CONNECT_REFUSED":
            return L("Сервер не отвечает или отклонил соединение (\(code))")
        case "CONNECT_FAILED":
            return L("Не удалось подключиться к серверу (\(code))")
        case "PEER_DEAD":
            return L("Сервер разорвал соединение (\(code))")
        case "CONNECT_TIMEOUT":
            return L("Сервер не отвечает — проверьте адрес и GRE (\(code))")
        case "NO_DEVICE":
            return L("Устройство не найдено — возможно, пакет протокола ещё не подхвачен netifd (\(code))")
        case "USER_REQUEST":
            return nil
        default:
            return L("Ошибка подключения: \(code)")
        }
    }

    public var resolvedVPNType: VPNType {
        if let vt = vpnType, !vt.isEmpty {
            return VPNType(rawHelper: vt)
        }
        let p = proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch p {
        case "xray": return .xray
        case "amneziawg": return .awg
        case "wireguard", "wg": return .wireguard
        case "pptp": return .pptp
        case "l2tp": return .l2tp
        case "tun", "openvpn": return .tun
        default:
            if let dev = device?.lowercased(), dev.hasPrefix("xray") { return .xray }
            if name.lowercased().hasPrefix("xray"), isVPN { return .xray }
            return .other
        }
    }

    public var displayProtocolTitle: String {
        if resolvedVPNType == .xray { return "XRAY" }
        return proto.uppercased()
    }

    public var kind: InterfaceKind {
        let normalizedProto = proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let vpnProtocols: Set<String> = ["amneziawg", "wireguard", "xray", "openvpn", "pptp", "l2tp"]

        if isVPN || vpnProtocols.contains(normalizedProto) { return .vpn }
        guard let normalizedZone = zone?.lowercased(), !normalizedZone.isEmpty else { return .other }

        switch normalizedZone {
        case "wan", "wan6": return .wan
        case "lan": return .lan
        case "vpn": return .vpn
        default: return .other
        }
    }

    /// True when UCI has an IPv4 address (or the interface uses a dynamic IPv4 proto)
    /// while live runtime (`ubus` / kernel) currently has no IPv4 address assigned.
    public var hasMissingRuntimeAddress: Bool {
        let liveIP = (ipAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard liveIP.isEmpty else { return false }
        let staleUCI = (uciIpAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !staleUCI.isEmpty { return true }
        let p = proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let liveIP6 = (ip6Address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (p == "dhcp" || p == "pppoe") && liveIP6.isEmpty
    }

    /// True when an IPv6-named interface (`wan6`, `lan6`, etc.) is misconfigured with IPv4 `dhcp`.
    public var hasIPv6NameWithIPv4DHCP: Bool {
        Self.isIPv6NamedInterface(name) && proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dhcp"
    }

    public static func isIPv6NamedInterface(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count >= 2, trimmed.hasSuffix("6") else { return false }
        let prefix = trimmed.dropLast()
        return prefix.last?.isLetter == true
    }

    /// Configuration error detected on this interface (e.g. `wan6` configured with IPv4 `dhcp`
    /// or another interface on the same physical device also running IPv4 `dhcp`).
    public func configurationError(among allInterfaces: [NetworkInterfaceInfo]) -> String? {
        if hasIPv6NameWithIPv4DHCP {
            return L("Ошибка конфигурации: используется DHCP (IPv4) вместо DHCPv6")
        }
        let p = proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let dev = (device ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if p == "dhcp", !dev.isEmpty {
            let peers = allInterfaces.filter {
                $0.name != name
                    && $0.proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dhcp"
                    && ($0.device ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == dev
            }
            if let first = peers.first {
                return L("Ошибка конфигурации: второй DHCPv4 на устройстве \(dev) (конфликт с \(first.name))")
            }
        }
        return nil
    }
}

/// Single source of truth for protocol-specific UCI options in `network.<iface>`.
public enum InterfaceProtocolFields: Sendable {
    public static let staticIPv4Keys: [String] = ["ipaddr", "netmask", "gateway", "broadcast"]
    public static let pppKeys: [String] = ["username", "password", "pppd_options", "server", "uplink"]
    public static let dhcpv6Keys: [String] = ["reqprefix"]
    public static let staticIPv6Keys: [String] = ["ip6addr", "ip6gw", "ip6prefix"]
    public static let sharedOptionalKeys: [String] = ["dns"]

    public static let allProtocolSpecificKeys: [String] =
        staticIPv4Keys + pppKeys + dhcpv6Keys + staticIPv6Keys + sharedOptionalKeys

    /// Protocol-specific UCI options valid for `proto`.
    public static func allowedKeys(for proto: String) -> Set<String> {
        switch proto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "static":
            return Set(staticIPv4Keys + staticIPv6Keys + sharedOptionalKeys)
        case "dhcp":
            return Set(staticIPv6Keys + sharedOptionalKeys)
        case "dhcpv6":
            return Set(dhcpv6Keys + sharedOptionalKeys)
        case "pppoe":
            return Set(["username", "password", "pppd_options"] + staticIPv6Keys + sharedOptionalKeys)
        case "pptp", "l2tp":
            return Set(pppKeys + sharedOptionalKeys)
        case "none":
            return []
        default:
            return Set(allProtocolSpecificKeys)
        }
    }

    /// UCI keys that do not belong to `proto` and should always be deleted when saving.
    public static func extraneousKeys(for proto: String) -> [String] {
        let allowed = allowedKeys(for: proto)
        return allProtocolSpecificKeys.filter { !allowed.contains($0) && $0 != "dns" }
    }

    /// UCI keys to clear when switching an interface from `oldProto` to `newProto`.
    /// Includes `dns` so static DNS servers are not silently carried over to DHCP/PPPoE/DHCPv6.
    public static func keysToClearOnSwitch(from oldProto: String, to newProto: String) -> [String] {
        let oldNorm = oldProto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let newNorm = newProto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard oldNorm != newNorm else {
            return extraneousKeys(for: newNorm)
        }
        var keys = extraneousKeys(for: newNorm)
        if !keys.contains("dns") {
            keys.append("dns")
        }
        return keys
    }
}

public enum InterfaceOperationalState: String, Codable, Sendable, Equatable {
    case working
    case stopped
    case notAnswering
    case checking
    case unknown

    public var title: String {
        switch self {
        case .working: return L("Работает")
        case .stopped: return L("Остановлен")
        case .notAnswering: return L("Не отвечает")
        case .checking: return L("Проверяется")
        case .unknown: return L("Состояние неизвестно")
        }
    }

    public var isOk: Bool {
        self == .working
    }

    public var isNeutral: Bool {
        switch self {
        case .stopped, .checking, .unknown: return true
        case .working, .notAnswering: return false
        }
    }
}

public enum InterfaceAction: String, Codable, Sendable, Equatable {
    case start
    case restart
    case stop
    case editInterface
    case editVPN
    case delete
}

extension NetworkInterfaceInfo {
    /// State without a live answer: stale or unknown data is never shown as working (#34).
    public var offlineState: InterfaceOperationalState {
        upState == false ? .stopped : .unknown
    }

    public func availableActions(statusConfirmed: Bool = true) -> [InterfaceAction] {
        var actions: [InterfaceAction] = []
        if isUp {
            actions.append(.restart)
            if protection.canDown && !protection.isActiveSession {
                actions.append(.stop)
            }
        } else {
            actions.append(.start)
        }
        actions.append(.editInterface)
        if kind == .vpn {
            actions.append(.editVPN)
        }
        if protection.canDelete && !protection.isActiveSession && upState == false {
            actions.append(.delete)
        }
        return actions
    }
}

extension RouterStatus {
    public func interfaceState(for iface: NetworkInterfaceInfo) -> InterfaceOperationalState {
        iface.isStale || !iface.isUpKnown ? iface.offlineState : liveState(for: iface)
    }

    private func liveState(for iface: NetworkInterfaceInfo) -> InterfaceOperationalState {
        guard iface.isUp else {
            return .stopped
        }
        guard iface.kind == .vpn else {
            return .working
        }
        guard let t = vpn(named: iface.name) else {
            return .unknown
        }
        if t.type == .xray {
            switch t.serviceState {
            case .stopped, .missing: return .stopped
            case .unknown: return .unknown
            case .running, .none:
                if !t.present { return .stopped }
                if vpnAlive(t.id) && t.answering { return .working }
                if vpnProbePending(t.id) { return .checking }
                if t.probeAnswered && !t.probeOK { return .notAnswering }
                return .unknown
            }
        }
        if vpnAlive(t.id) && t.answering {
            return .working
        }
        if vpnProbePending(t.id) {
            return .checking
        }
        if !t.alive || !t.answering {
            return .notAnswering
        }
        return .unknown
    }
}

/// Routing policy (split / full / pinned path).
/// `auto` means **split vpn**.
struct PathMode: RawRepresentable, Hashable, Identifiable, CaseIterable, Sendable, ExpressibleByStringLiteral {
    let rawValue: String

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        self.rawValue = trimmed
    }

    init(stringLiteral value: String) {
        self.rawValue = value
    }

    private init(valid: String) {
        self.rawValue = valid
    }

    var id: String { rawValue }

    static let auto = PathMode(valid: "auto")
    static let full = PathMode(valid: "full")
    static let direct = PathMode(valid: "direct")
    static let wan = PathMode(valid: "wan")

    /// Pinned primary vpn fallback (used if a router uses awg0).
    static let awg0 = PathMode(valid: "awg0")
    /// Pinned backup vpn (awg1). Kept for backward compatibility.
    static let awg1 = PathMode(valid: "awg1")

    static func vpn(_ id: String) -> PathMode {
        PathMode(rawValue: id) ?? .auto
    }

    static var allCases: [PathMode] { [.auto, .full, .direct, .wan] }

    static func availableModes(
        vpns: [VPNStatus] = [],
        zapretInstalled: Bool? = false,
        current: PathMode? = nil
    ) -> [PathMode] {
        var modes: [PathMode] = [.auto, .full, .direct]
        if zapretInstalled == true || zapretInstalled == nil || current == .wan {
            modes.append(.wan)
        }
        return modes
    }

    /// Path is pinned with a force file; routing will not change vpns
    /// until the pin is cleared (`auto` / `full`).
    var isManual: Bool { self != .auto && self != .full }

    /// Mode pins traffic to a specific vpn interface.
    var isVPN: Bool { isManual && self != .wan && self != .direct }

    var title: String {
        switch self {
        case .auto: return L("Автоматически")
        case .full: return L("Всё через VPN")
        case .awg0: return L("Только основной VPN")
        case .awg1: return L("Только запасной VPN (старый режим)")
        case .direct: return L("Без VPN")
        case .wan: return L("Только zapret")
        default:
            return L("Только VPN \(rawValue)")
        }
    }

    var detail: String {
        switch self {
        case .auto:
            return L("Разделение через VPN: VPN и сохранённый список «Напрямую». Прямой доступ и почта идут напрямую через провайдера.")
        case .full:
            return L("Разделение через VPN выключено: прямой доступ и список «Напрямую» идут через VPN. Список не удаляется и снова действует в «Автоматически». Напрямую остаются почта и устройства с переключателем «Напрямую».")
        case .awg0:
            return L("Закрепить основной VPN. Разделение через VPN остаётся: прямой доступ и список «Напрямую» идут через провайдера.")
        case .awg1:
            return L("Этот ручной режим убран. Выберите другой режим.")
        case .direct:
            return L("Весь трафик напрямую через провайдера, без VPN. Заблокированные сайты не откроются.")
        case .wan:
            return L("Напрямую через провайдера, но заблокированные сайты пробивает zapret. VPN не используются.")
        default:
            return L("Закрепить VPN \(rawValue). Разделение через VPN остаётся: прямой доступ и список «Напрямую» идут через провайдера.")
        }
    }
}

/// A vpn config saved on the router under /etc/vpnsplit/secrets.
struct SavedKey: Identifiable, Hashable {
    let file: String
    let endpoint: String
    let address: String
    let activeOn: [String]
    let modified: Date?
    var peerPublicKey: String = ""

    init(
        file: String,
        endpoint: String,
        address: String,
        activeOn: [String],
        modified: Date?,
        peerPublicKey: String = ""
    ) {
        self.file = file
        self.endpoint = endpoint
        self.address = address
        self.activeOn = activeOn
        self.modified = modified
        self.peerPublicKey = peerPublicKey
    }

    var id: String { file }

    /// Assigned configurations can always be removed after user confirmation:
    /// deleting detaches or replaces the slot first rather than blocking removal (#66).
    var requiresDetachBeforeDelete: Bool { false }
    var isAssigned: Bool { !activeOn.isEmpty }
    var isUnassigned: Bool { activeOn.isEmpty }

    /// Resolves which interfaces a saved key is uniquely active on, ensuring that
    /// at most one saved configuration claims each VPN interface even when multiple
    /// saved `.conf` files share the same private key.
    static func resolvedActiveInterfaces(
        for key: SavedKey,
        in allKeys: [SavedKey],
        status: RouterStatus?
    ) -> [String] {
        var result: [String] = []
        for iface in key.activeOn {
            let candidates = allKeys.filter { $0.activeOn.contains(iface) }
            guard candidates.count > 1 else {
                result.append(iface)
                continue
            }
            let liveVPN = status?.vpns.first { $0.id == iface || $0.uciInterface == iface }
            let winner = candidates.max { lhs, rhs in
                let lhsScore = matchScore(lhs, liveVPN: liveVPN)
                let rhsScore = matchScore(rhs, liveVPN: liveVPN)
                if lhsScore != rhsScore { return lhsScore < rhsScore }
                let lhsDate = lhs.modified ?? .distantPast
                let rhsDate = rhs.modified ?? .distantPast
                if lhsDate != rhsDate { return lhsDate < rhsDate }
                return lhs.file > rhs.file
            }
            if winner?.file == key.file {
                result.append(iface)
            }
        }
        return result
    }

    private static func matchScore(_ key: SavedKey, liveVPN: VPNStatus?) -> Int {
        guard let liveVPN else { return 0 }
        var score = 0
        if !liveVPN.endpoint.isEmpty && key.endpoint == liveVPN.endpoint { score += 4 }
        if !liveVPN.address.isEmpty && key.address == liveVPN.address { score += 2 }
        return score
    }

    struct SlotAssignment: Equatable, Sendable {
        let assignedIfaces: [String]
        let activeSlotIfaces: [String]
        let spareSlotIfaces: [String]

        var isAssigned: Bool { !assignedIfaces.isEmpty }
        var hasActiveSlot: Bool { !activeSlotIfaces.isEmpty }
        var isSpareOnly: Bool { !assignedIfaces.isEmpty && activeSlotIfaces.isEmpty }
    }

    func slotAssignment(in status: RouterStatus?) -> SlotAssignment {
        guard !activeOn.isEmpty else {
            return SlotAssignment(assignedIfaces: [], activeSlotIfaces: [], spareSlotIfaces: [])
        }
        var activeSlots: [String] = []
        var spareSlots: [String] = []
        let primaryLiveID: String? = {
            guard let vpns = status?.vpns else { return nil }
            return vpns.first(where: { $0.present })?.id ?? vpns.first?.id
        }()
        for iface in activeOn {
            let isCurrentPath = status?.activePath == iface || status?.forcedMode == iface
            let isDefaultPrimary = (status?.activePath.isEmpty ?? true) && primaryLiveID == iface
            if isCurrentPath || isDefaultPrimary {
                activeSlots.append(iface)
            } else {
                spareSlots.append(iface)
            }
        }
        return SlotAssignment(
            assignedIfaces: activeOn,
            activeSlotIfaces: activeSlots,
            spareSlotIfaces: spareSlots
        )
    }

    func replacementCandidates(in allKeys: [SavedKey]) -> [SavedKey] {
        allKeys.filter { $0.file != file }
    }

    var title: String {
        let name = file.hasSuffix(".conf") ? String(file.dropLast(5)) : file
        // The unique storage suffix is not part of the user's configuration name.
        if name.count > 37, UUID(uuidString: String(name.suffix(36))) != nil,
           name.dropLast(36).hasSuffix("-") { return String(name.dropLast(37)) }
        return name
    }

    static func parse(_ text: String) -> [SavedKey] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 4, !f[0].isEmpty else { return nil }
            let ts = f.count > 4 ? TimeInterval(f[4]) : nil
            let peerPk = f.count > 5 ? f[5] : ""
            return SavedKey(
                file: f[0], endpoint: f[1], address: f[2],
                activeOn: f[3].split(separator: ",").map(String.init),
                modified: ts.map { Date(timeIntervalSince1970: $0) },
                peerPublicKey: peerPk
            )
        }
        .sorted { ($0.activeOn.isEmpty ? 1 : 0, $0.title) < ($1.activeOn.isEmpty ? 1 : 0, $1.title) }
    }
}

/// One `stats` reading from the router. Rates are derived from two samples.
struct StatsSample {
    let time: Date
    let load1: Double
    let cpuBusy: Int
    let cpuIdle: Int
    let memTotalKB: Int
    let memAvailKB: Int
    let tempC: Int?
    let conns: Int
    let rx: [String: Int]   // interface -> bytes
    let tx: [String: Int]
    let state: String
    /// Provider interface from the default route. Empty when the route did not name one.
    let wanDevice: String
    /// Wi‑Fi station with a strictly larger byte increase than the next one, if any.
    let wifiBusyMAC: String
    let wifiBusyRX: Int
    let wifiBusyTX: Int
    let devCounters: [String: (rx: Int, tx: Int)]
    let devCounterSources: [String: String]
    let devCounterScopes: [String: String]
    let devCounterPartial: [String: Bool]
    let devCounterReasons: [String: String]
    let devCountersCached: Bool
    let devCachedRates: [String: (rxRate: Double, txRate: Double)]
    let devWifiConnectedSeconds: [String: Int]
    /// Monotonic kernel uptime in seconds from `/proc/uptime`, used for clock-jump-free `dt`.
    let uptimeSeconds: Double?

    init(
        time: Date,
        load1: Double,
        cpuBusy: Int,
        cpuIdle: Int,
        memTotalKB: Int,
        memAvailKB: Int,
        tempC: Int?,
        conns: Int,
        rx: [String: Int],
        tx: [String: Int],
        state: String,
        wanDevice: String,
        wifiBusyMAC: String,
        wifiBusyRX: Int,
        wifiBusyTX: Int,
        devCounters: [String: (rx: Int, tx: Int)],
        devCounterSources: [String: String] = [:],
        devCounterScopes: [String: String] = [:],
        devCounterPartial: [String: Bool] = [:],
        devCounterReasons: [String: String] = [:],
        devCountersCached: Bool = false,
        devCachedRates: [String: (rxRate: Double, txRate: Double)] = [:],
        devWifiConnectedSeconds: [String: Int] = [:],
        uptimeSeconds: Double? = nil
    ) {
        self.time = time
        self.load1 = load1
        self.cpuBusy = cpuBusy
        self.cpuIdle = cpuIdle
        self.memTotalKB = memTotalKB
        self.memAvailKB = memAvailKB
        self.tempC = tempC
        self.conns = conns
        self.rx = rx
        self.tx = tx
        self.state = state
        self.wanDevice = wanDevice
        self.wifiBusyMAC = wifiBusyMAC
        self.wifiBusyRX = wifiBusyRX
        self.wifiBusyTX = wifiBusyTX
        self.devCounters = devCounters
        self.devCounterSources = devCounterSources
        self.devCounterScopes = devCounterScopes
        self.devCounterPartial = devCounterPartial
        self.devCounterReasons = devCounterReasons
        self.devCountersCached = devCountersCached
        self.devCachedRates = devCachedRates
        self.devWifiConnectedSeconds = devWifiConnectedSeconds
        self.uptimeSeconds = uptimeSeconds
    }

    static func parse(_ text: String) -> StatsSample? {
        var kv: [String: String] = [:]
        var devCounters: [String: (rx: Int, tx: Int)] = [:]
        var devCounterSources: [String: String] = [:]
        var devCounterScopes: [String: String] = [:]
        var devCounterPartial: [String: Bool] = [:]
        var devCounterReasons: [String: String] = [:]
        var devCachedRates: [String: (rxRate: Double, txRate: Double)] = [:]
        var devWifiConnectedSeconds: [String: Int] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = String(line[..<eq])
            let v = String(line[line.index(after: eq)...])
            if k == "dev_counter" {
                let parts = v.split(separator: "|")
                if parts.count >= 3, let rx = Int(parts[1]), let tx = Int(parts[2]) {
                    let mac = String(parts[0]).lowercased()
                    devCounters[mac] = (rx: rx, tx: tx)
                    if parts.count >= 4 {
                        devCounterSources[mac] = String(parts[3])
                    }
                }
                continue
            }
            if k == "dev_rate" {
                let parts = v.split(separator: "|")
                if parts.count >= 3, let rxRate = Double(parts[1]), let txRate = Double(parts[2]) {
                    let mac = String(parts[0]).lowercased()
                    devCachedRates[mac] = (rxRate: rxRate, txRate: txRate)
                }
                continue
            }
            if k == "dev_wconn" {
                let parts = v.split(separator: "|")
                if parts.count >= 2, let conn = Int(parts[1]), conn > 0 {
                    devWifiConnectedSeconds[String(parts[0]).lowercased()] = conn
                }
                continue
            }
            if k == "dev_meta" {
                let parts = v.split(separator: "|", omittingEmptySubsequences: false)
                if parts.count >= 3 {
                    let mac = String(parts[0]).lowercased()
                    let scp = String(parts[1])
                    if !scp.isEmpty { devCounterScopes[mac] = scp }
                    devCounterPartial[mac] = (parts[2] == "1" || parts[2] == "true")
                    if parts.count >= 4 {
                        let rsn = String(parts[3])
                        if !rsn.isEmpty && rsn != "none" {
                            devCounterReasons[mac] = rsn
                        }
                    }
                    if parts.count >= 5, let conn = Int(parts[4]), conn > 0 {
                        devWifiConnectedSeconds[mac] = conn
                    }
                }
                continue
            }
            kv[k] = v
        }
        guard let ts = TimeInterval(kv["ts"] ?? "") else { return nil }
        var rx: [String: Int] = [:], tx: [String: Int] = [:]
        for (k, v) in kv where k.hasPrefix("if_") {
            let name = String(k.dropFirst(3).dropLast(3))
            if k.hasSuffix("_rx") { rx[name] = Int(v) ?? 0 } else if k.hasSuffix("_tx") { tx[name] = Int(v) ?? 0 }
        }
        let load = (kv["load"] ?? "").split(separator: " ").first.flatMap { Double($0) } ?? 0
        return StatsSample(
            time: Date(timeIntervalSince1970: ts),
            load1: load,
            cpuBusy: Int(kv["cpu_busy"] ?? "") ?? 0,
            cpuIdle: Int(kv["cpu_idle"] ?? "") ?? 0,
            memTotalKB: Int(kv["mem_total_kb"] ?? "") ?? 0,
            memAvailKB: Int(kv["mem_avail_kb"] ?? "") ?? 0,
            tempC: Int(kv["temp_mc"] ?? "").map { $0 / 1000 },
            conns: Int(kv["conns"] ?? "") ?? 0,
            rx: rx, tx: tx,
            state: kv["state"] ?? "",
            wanDevice: kv["wan_dev"] ?? "",
            wifiBusyMAC: (kv["wifi_busy_mac"] ?? "").lowercased(),
            wifiBusyRX: Int(kv["wifi_busy_rx"] ?? "") ?? 0,
            wifiBusyTX: Int(kv["wifi_busy_tx"] ?? "") ?? 0,
            devCounters: devCounters,
            devCounterSources: devCounterSources,
            devCounterScopes: devCounterScopes,
            devCounterPartial: devCounterPartial,
            devCounterReasons: devCounterReasons,
            devCountersCached: kv["dev_cached"] == "1",
            devCachedRates: devCachedRates,
            devWifiConnectedSeconds: devWifiConnectedSeconds,
            uptimeSeconds: Double(kv["uptime_s"] ?? "")
        )
    }
}

/// A point on the live charts, computed from two consecutive samples.
struct RatePoint: Identifiable, Equatable {
    let id = UUID()
    let time: Date
    /// Changes when a sample was skipped, so the line does not invent a curve across the gap.
    let segment: Int
    /// False when the provider interface had no byte counters. Those points are not a speed.
    let speedKnown: Bool
    let vpnDown: Double      // Mbit/s through vpns
    let vpnUp: Double
    let directDown: Double   // Mbit/s on the provider interface that was not vpn traffic
    let directUp: Double
    /// Measured provider WAN throughput before encapsulation filtering, when available.
    let measuredWanDown: Double?
    let measuredWanUp: Double?
    let cpuPercent: Double
    let memUsedPercent: Double
    let load1: Double
    let tempC: Int?
    let conns: Int

    init(
        time: Date,
        segment: Int,
        speedKnown: Bool,
        vpnDown: Double,
        vpnUp: Double,
        directDown: Double,
        directUp: Double,
        cpuPercent: Double,
        memUsedPercent: Double,
        load1: Double,
        tempC: Int?,
        conns: Int,
        measuredWanDown: Double? = nil,
        measuredWanUp: Double? = nil
    ) {
        self.time = time
        self.segment = segment
        self.speedKnown = speedKnown
        self.vpnDown = vpnDown
        self.vpnUp = vpnUp
        self.directDown = directDown
        self.directUp = directUp
        self.measuredWanDown = measuredWanDown
        self.measuredWanUp = measuredWanUp
        self.cpuPercent = cpuPercent
        self.memUsedPercent = memUsedPercent
        self.load1 = load1
        self.tempC = tempC
        self.conns = conns
    }

    var wanUp: Double { measuredWanUp ?? (vpnUp + directUp) }
    var wanDown: Double { measuredWanDown ?? (vpnDown + directDown) }

    /// Direct download drawn on the speed chart. Only «Без VPN» adds the
    /// vpn rate here. The stored point is left unchanged.
    func displayedDirectDown(for mode: ChartSeriesMode) -> Double {
        mode.foldsVPNIntoDirect ? directDown + vpnDown : directDown
    }

    /// Upload drawn and spoken on the chart. «Только VPN» is the vpn's
    /// own upload. Direct upload is not added to it.
    func displayedUpload(for mode: ChartSeriesMode) -> Double {
        mode == .vpnOnly ? vpnUp : wanUp
    }
}

/// Per-interface traffic for a calendar period, from vnstat on the router.
struct UsagePeriod: Identifiable, Equatable {
    let date: Date
    let rx: Int
    let tx: Int
    var id: Date { date }
    var total: Int { rx + tx }
}

struct UsageReport: Equatable {
    var daily: [String: [UsagePeriod]] = [:]    // interface -> last days
    var monthly: [String: [UsagePeriod]] = [:]
    var totals: [String: (rx: Int, tx: Int)] = [:]

    static func == (lhs: UsageReport, rhs: UsageReport) -> Bool {
        guard lhs.daily == rhs.daily, lhs.monthly == rhs.monthly,
              lhs.totals.count == rhs.totals.count else { return false }
        for (key, value) in lhs.totals {
            guard let other = rhs.totals[key], other.rx == value.rx, other.tx == value.tx else { return false }
        }
        return true
    }

    /// Parses `vnstat --json d N` / `--json m N` output.
    static func parse(daily dailyJSON: Data, monthly monthlyJSON: Data) -> UsageReport {
        var r = UsageReport()
        r.daily = parseInterfaces(dailyJSON, key: "day", totals: &r.totals)
        var ignored: [String: (rx: Int, tx: Int)] = [:]
        r.monthly = parseInterfaces(monthlyJSON, key: "month", totals: &ignored)
        return r
    }

    private static func parseInterfaces(_ data: Data, key: String, totals: inout [String: (rx: Int, tx: Int)]) -> [String: [UsagePeriod]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ifaces = root["interfaces"] as? [[String: Any]] else { return [:] }
        var out: [String: [UsagePeriod]] = [:]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        for i in ifaces {
            guard let name = i["name"] as? String, let traffic = i["traffic"] as? [String: Any] else { continue }
            if let t = traffic["total"] as? [String: Any] {
                totals[name] = (t["rx"] as? Int ?? 0, t["tx"] as? Int ?? 0)
            }
            let rows = traffic[key] as? [[String: Any]] ?? []
            out[name] = rows.compactMap { row in
                guard let d = row["date"] as? [String: Any], let y = d["year"] as? Int, let m = d["month"] as? Int else { return nil }
                let day = d["day"] as? Int ?? 1
                guard let date = cal.date(from: DateComponents(year: y, month: m, day: day)) else { return nil }
                return UsagePeriod(date: date, rx: row["rx"] as? Int ?? 0, tx: row["tx"] as? Int ?? 0)
            }
            .sorted { $0.date < $1.date }
        }
        return out
    }

    /// VPN interfaces present in vnstat.
    func vpnSeries(provider: String, byMonth: Bool, knownVPNs: Set<String> = []) -> [[UsagePeriod]] {
        let dict = byMonth ? monthly : daily
        return dict.compactMap { key, periods in
            guard key != provider, (isVPNInterface(key) || knownVPNs.contains(key)) else { return nil }
            return periods
        }
    }

    func isVPNInterface(_ name: String) -> Bool {
        name.hasPrefix("awg") || name.hasPrefix("wg") || name.hasPrefix("tun") || name.hasPrefix("tap") || name.hasPrefix("pptp-") || name.hasPrefix("l2tp-")
    }

    struct SeriesItem: Identifiable, Equatable {
        let date: Date
        let vpnBytes: Int
        let directBytes: Int
        let totalBytes: Int
        var id: Date { date }

        /// Draw-time split. Only «Без VPN» moves vpn bytes into direct.
        /// «Только VPN» hides the direct column without adding it to the vpn.
        /// `totalBytes` stays the provider total, except «Только VPN»,
        /// where the drawn «Всего» is the vpn alone. Direct is not added.
        func displayed(for mode: ChartSeriesMode) -> SeriesItem {
            switch mode {
            case .noVPN:
                return SeriesItem(
                    date: date,
                    vpnBytes: 0,
                    directBytes: directBytes + vpnBytes,
                    totalBytes: totalBytes
                )
            case .vpnOnly:
                return SeriesItem(
                    date: date,
                    vpnBytes: vpnBytes,
                    directBytes: directBytes,
                    totalBytes: vpnBytes
                )
            case .split:
                return self
            }
        }

        /// Bar columns for one period. Bytes are not deleted from the report.
        func barColumns(for mode: ChartSeriesMode) -> [UsageReport.UsageBarColumn] {
            switch mode {
            case .noVPN:
                return [UsageReport.UsageBarColumn(kind: .direct, bytes: directBytes + vpnBytes)]
            case .vpnOnly:
                return [UsageReport.UsageBarColumn(kind: .vpn, bytes: vpnBytes)]
            case .split:
                return [
                    UsageReport.UsageBarColumn(kind: .vpn, bytes: vpnBytes),
                    UsageReport.UsageBarColumn(kind: .direct, bytes: directBytes),
                ]
            }
        }
    }

    /// One stacked usage bar. The raw values are the existing chart labels.
    struct UsageBarColumn: Equatable, Sendable {
        enum Kind: String, Equatable, Sendable {
            case vpn = "VPN"
            case direct = "Напрямую"

            /// Drawn and spoken name. Bytes stay on the same kind either way.
            func label(for mode: ChartSeriesMode) -> String {
                switch self {
                case .vpn: return L("VPN")
                case .direct: return mode == .noVPN ? L("Трафик") : L("Напрямую")
                }
            }
        }
        var kind: Kind
        var bytes: Int
    }

    /// First row per vpn per day, summed across vpns. Later duplicate rows
    /// on the same vpn are ignored, matching a first-match scan.
    private func vpnDays(provider: String, byMonth: Bool, knownVPNs: Set<String>) -> [Date: (rx: Int, tx: Int)] {
        var days: [Date: (rx: Int, tx: Int)] = [:]
        for periods in vpnSeries(provider: provider, byMonth: byMonth, knownVPNs: knownVPNs) {
            var seen = Set<Date>()
            for period in periods where seen.insert(period.date).inserted {
                let current = days[period.date] ?? (rx: 0, tx: 0)
                days[period.date] = (rx: current.rx + period.rx, tx: current.tx + period.tx)
            }
        }
        return days
    }

    /// VPN and direct traffic series for the chart.
    func series(provider: String, byMonth: Bool, limit: Int? = nil, knownVPNs: Set<String> = []) -> [SeriesItem] {
        let wan = (byMonth ? monthly[provider] : daily[provider]) ?? []
        let days = vpnDays(provider: provider, byMonth: byMonth, knownVPNs: knownVPNs)
        let keep = limit ?? (byMonth ? 12 : 30)
        return wan.suffix(keep).map { period in
            guard let day = days[period.date] else {
                return SeriesItem(date: period.date, vpnBytes: 0, directBytes: 0, totalBytes: period.total)
            }
            let vpn = day.rx + day.tx
            return SeriesItem(date: period.date, vpnBytes: vpn, directBytes: max(0, period.total - vpn), totalBytes: period.total)
        }
    }

    /// VPN, direct, and provider sums for the periods drawn on the usage chart.
    /// Direct is the per-period remainder. A lifetime subtraction hides upload
    /// when the vpn's all-time total exceeds the provider on that direction.
    func window(provider: String, byMonth: Bool, limit: Int? = nil, knownVPNs: Set<String> = []) -> UsageWindow {
        let wan = (byMonth ? monthly[provider] : daily[provider]) ?? []
        let days = vpnDays(provider: provider, byMonth: byMonth, knownVPNs: knownVPNs)
        let keep = limit ?? (byMonth ? 12 : 30)
        var window = UsageWindow()
        for period in wan.suffix(keep) {
            window.wanRx += period.rx
            window.wanTx += period.tx
            guard let day = days[period.date] else { continue }
            window.vpnRx += day.rx
            window.vpnTx += day.tx
            window.directRx += max(0, period.rx - day.rx)
            window.directTx += max(0, period.tx - day.tx)
        }
        return window
    }
}

struct UsageWindow {
    var vpnRx = 0
    var vpnTx = 0
    var directRx = 0
    var directTx = 0
    var wanRx = 0
    var wanTx = 0

    /// Draw-time totals. Only «Без VPN» adds vpn bytes to direct.
    /// «Только VPN» shows the vpn as «Всего» and does not add direct.
    func displayed(for mode: ChartSeriesMode) -> UsageWindow {
        switch mode {
        case .noVPN:
            var copy = self
            copy.directRx += copy.vpnRx
            copy.directTx += copy.vpnTx
            copy.vpnRx = 0
            copy.vpnTx = 0
            return copy
        case .vpnOnly:
            var copy = self
            copy.wanRx = copy.vpnRx
            copy.wanTx = copy.vpnTx
            return copy
        case .split:
            return self
        }
    }
}

/// The period the usage filter is showing. Totals and the chart window both
/// read this, so the selected button and the figures stay the same period.
struct UsageRangeSelection: Equatable {
    /// 0 = 7 days, 1 = 30 days, 2 = months.
    var range: Int

    var byMonth: Bool { range == 2 }

    /// Periods included in the large totals.
    var totalLimit: Int {
        switch range {
        case 0: return 7
        case 1: return 30
        default: return 12
        }
    }

    /// Bars loaded for the chart. Daily ranges scroll inside this series.
    var seriesLimit: Int { byMonth ? 12 : 30 }

    /// Day columns on screen at once. The month chart shows the whole series.
    var visibleDays: Int? {
        switch range {
        case 0: return 3
        case 1: return 7
        default: return nil
        }
    }

    func periodFigures(in report: UsageReport, provider: String, knownVPNs: Set<String> = []) -> UsageSummaryFigures {
        UsageSummaryFigures.period(
            report.window(provider: provider, byMonth: byMonth, limit: totalLimit, knownVPNs: knownVPNs)
        )
    }
}

/// Large figures on the usage card. With no bar held, each column is the
/// period's receive and transmit split. A held bar replaces that split with
/// the bar's vpn and direct sums; those series have no direction split.
struct UsageSummaryFigures: Equatable {
    struct Column: Equatable {
        var sum: Int? = nil
        var rx: Int? = nil
        var tx: Int? = nil

        /// Period columns show ↓ and ↑. A selected bar does not.
        var showsDirection: Bool { rx != nil && tx != nil }
    }

    var vpn: Column
    var direct: Column
    var total: Column

    static func period(_ window: UsageWindow) -> UsageSummaryFigures {
        UsageSummaryFigures(
            vpn: Column(rx: window.vpnRx, tx: window.vpnTx),
            direct: Column(rx: window.directRx, tx: window.directTx),
            total: Column(rx: window.wanRx, tx: window.wanTx)
        )
    }

    /// One chart bar. When the vpn was not counted for that period, only
    /// the provider total is a real reading — vpn and direct stay empty
    /// instead of a fabricated zero.
    static func selection(vpnBytes: Int, directBytes: Int, totalBytes: Int) -> UsageSummaryFigures {
        let vpnCounted = vpnBytes > 0 || directBytes > 0 || totalBytes == 0
        if vpnCounted {
            return UsageSummaryFigures(
                vpn: Column(sum: vpnBytes),
                direct: Column(sum: directBytes),
                total: Column(sum: totalBytes)
            )
        }
        return UsageSummaryFigures(
            vpn: Column(),
            direct: Column(),
            total: Column(sum: totalBytes)
        )
    }

    static func selection(_ item: UsageReport.SeriesItem) -> UsageSummaryFigures {
        selection(vpnBytes: item.vpnBytes, directBytes: item.directBytes, totalBytes: item.totalBytes)
    }
}

struct WiFiRadio: Identifiable, Equatable {
    let id: Int
    var on: Bool
    var band: String
    var channel: String
    var ssid: String
    var key: String
    var encryption: String
    var clients: Int
    var htmode = ""
    var hidden = false
    /// dBm as a string; empty means the driver maximum.
    var txpower = ""
    var htmodes: [String] = []
    var channels: [String] = []

    var bandTitle: String {
        switch band {
        case "2g": return L("2,4 ГГц")
        case "5g": return L("5 ГГц")
        case "6g": return L("6 ГГц")
        default: return band
        }
    }

    /// Channels the radio offers without radar detection. When the band is
    /// switched off the driver lists nothing, so fall back to the usual set.
    var channelChoices: [String] {
        var list = channels
        if list.isEmpty {
            list = band == "2g" ? (1...11).map(String.init) : ["36", "40", "44", "48", "149", "153", "157", "161", "165"]
        }
        if channel != "auto", !channel.isEmpty, !list.contains(channel) { list.insert(channel, at: 0) }
        return list
    }

    /// Widths in MHz the radio supports, in the newest standard it offers.
    var widthChoices: [String] {
        let modes = htmodes.isEmpty ? (band == "2g" ? ["HE20", "HE40"] : ["HE20", "HE40", "HE80", "HE160"]) : htmodes
        let prefix = modes.contains { $0.hasPrefix("HE") } ? "HE" : (modes.contains { $0.hasPrefix("VHT") } ? "VHT" : "HT")
        var list = modes.filter { $0.range(of: "^\(prefix)[0-9]+$", options: .regularExpression) != nil }
        if !htmode.isEmpty, !list.contains(htmode) { list.insert(htmode, at: 0) }
        return list
    }

    static func widthTitle(_ mode: String) -> String {
        let mhz = mode.drop { !$0.isNumber }
        let std = mode.hasPrefix("HE") ? "Wi‑Fi 6" : (mode.hasPrefix("VHT") ? "Wi‑Fi 5" : "Wi‑Fi 4")
        return L("\(String(mhz)) МГц · \(std)")
    }

    static var encryptions: [(id: String, title: String)] {
        [
            ("psk-mixed", L("WPA/WPA2 (старые устройства)")),
            ("psk2", "WPA2"),
            ("sae-mixed", L("WPA2/WPA3 (рекомендуется)")),
            ("sae", L("WPA3 (только новые)")),
        ]
    }

    static var powers: [(id: String, title: String)] {
        [
            ("", L("Максимальная")),
            ("23", L("Высокая (200 мВт)")),
            ("20", L("Средняя (100 мВт)")),
            ("17", L("Пониженная (50 мВт)")),
            ("14", L("Низкая (25 мВт)")),
        ]
    }
}

/// A DHCP reservation: the device always gets the same address.
struct StaticLease: Identifiable, Hashable {
    let name: String
    let mac: String
    let ip: String
    var id: String { mac.lowercased() }

    static func parse(_ text: String) -> [StaticLease] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, !f[1].isEmpty else { return nil }
            return StaticLease(name: f[0], mac: f[1], ip: f[2])
        }
        .sorted { (Int($0.ip.split(separator: ".").last ?? "") ?? 0) < (Int($1.ip.split(separator: ".").last ?? "") ?? 0) }
    }
}

/// adblock-fast on the router: DNS-level ad blocking for the whole network.
struct AdblockStatus: Equatable {
    struct List: Identifiable, Hashable {
        let index: Int
        var enabled: Bool
        let name: String
        var id: Int { index }
    }

    var installed = false
    var enabled = false
    var entries: Int?
    var lists: [List] = []

    static func parse(_ text: String) -> AdblockStatus {
        var s = AdblockStatus()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq], v = String(line[line.index(after: eq)...])
            switch k {
            case "installed": s.installed = v == "1"
            case "enabled": s.enabled = v == "1"
            case "entries": s.entries = Int(v)
            case "list":
                let f = v.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                if f.count == 3, let i = Int(f[0]) { s.lists.append(List(index: i, enabled: f[1] == "1", name: f[2])) }
            default: break
            }
        }
        return s
    }
}

/// Where traffic to one site goes, as the router's marking rules see it.
struct PathCheck {
    struct Hit: Identifiable {
        let ip: String
        let verdict: String
        /// Mode «Всё через VPN» was on: local addresses take the vpn.
        var fullVPN = false
        var id: String { ip }

        var title: String {
            reason(listName: nil)
        }

        func reason(listName: String?) -> String {
            switch verdict {
            case "vpn-list":
                let name = listName ?? L("Через VPN")
                return L("через VPN — сайт в списке «\(name)»")
            case "direct-list" where fullVPN:
                let name = listName ?? L("Напрямую")
                return L("в списке «\(name)», но в режиме «Всё через VPN» идёт через VPN")
            case "direct-list":
                let name = listName ?? L("Напрямую")
                return L("напрямую — сайт в списке «\(name)»")
            case "ru" where fullVPN, "prefix" where fullVPN:
                return L("через VPN — прямой адрес, но включён режим «Всё через VPN»")
            case "ru", "prefix":
                return L("напрямую — по списку подсетей")
            default:
                return L("через VPN")
            }
        }

        var direct: Bool { !fullVPN && (verdict == "direct-list" || verdict == "ru" || verdict == "prefix") }
    }

    func matchedListName(
        for verdict: String,
        builtinDomains: [String]
    ) -> String? {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func matches(_ entries: [String]) -> Bool {
            entries.contains { entry in
                let e = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !e.isEmpty && (normalizedHost == e || normalizedHost.hasSuffix("." + e))
            }
        }
        switch verdict {
        case "direct-list":
            return matches(builtinDomains) ? L("Исключения на роутере") : L("Напрямую")
        case "vpn-list":
            return L("Через VPN")
        default:
            return nil
        }
    }

    enum ResolveFailure: Equatable {
        case nxdomain
        case ipv6Only
        case dnsError
        case unknown
    }

    var host = ""
    var active = ""
    var fullVPN = false
    var resolved = true
    var resolveFailure: ResolveFailure? = nil
    var hits: [Hit] = []

    struct Presentation: Equatable {
        let title: String
        let subtitle: String?
        let iconName: String
        let isDirect: Bool
    }

    func presentation(vpns: [VPNStatus]) -> Presentation {
        let hasAnyVPN = !vpns.isEmpty
        let activeIsVPN = hasAnyVPN && !active.isEmpty && active != "direct" && active != "wan"
        let rulesAllDirect = hits.allSatisfy(\.direct)
        let rulesMixed = !rulesAllDirect && hits.contains(where: \.direct)
        let actuallyDirect = !activeIsVPN || rulesAllDirect

        let title: String
        let iconName: String
        let isDirect: Bool
        if actuallyDirect {
            title = L("\(host) идёт напрямую")
            iconName = "arrow.up.right"
            isDirect = true
        } else if rulesMixed {
            title = L("\(host): часть адресов напрямую, часть через VPN")
            iconName = "lock.shield"
            isDirect = false
        } else {
            title = L("\(host) идёт через VPN")
            iconName = "lock.shield"
            isDirect = false
        }

        let subtitle: String?
        if !hasAnyVPN {
            subtitle = nil
        } else if activeIsVPN {
            if rulesAllDirect {
                subtitle = nil
            } else if let vpn = vpns.first(where: { $0.id == active }) {
                subtitle = L("Сейчас работает \(vpn.role.lowercased()) VPN (\(vpn.id)).")
            } else {
                subtitle = L("Сейчас работает VPN \(active).")
            }
        } else if !rulesAllDirect {
            switch active {
            case "wan":
                subtitle = L("По правилам пошёл бы через VPN, но сейчас VPN не отвечает — трафик идёт напрямую.")
            case "direct":
                subtitle = L("По правилам пошёл бы через VPN, но сейчас включён режим «Без VPN» — трафик идёт напрямую.")
            default:
                subtitle = L("По правилам пошёл бы через VPN, но сейчас путь VPN не активен.")
            }
        } else {
            subtitle = nil
        }

        return Presentation(title: title, subtitle: subtitle, iconName: iconName, isDirect: isDirect)
    }

    func noResolveMessage(hasVPN: Bool) -> String {
        switch resolveFailure {
        case .nxdomain:
            return L("Имя «\(host)» не нашлось в DNS. Проверьте написание.")
        case .ipv6Only:
            return L("У «\(host)» есть только IPv6-запись (AAAA), без IPv4-адреса.")
        case .dnsError, .unknown, nil:
            return hasVPN
                ? L("DNS не ответил при проверке «\(host)». Проверьте работу DNS или VPN.")
                : L("DNS не ответил при проверке «\(host)». Проверьте работу DNS.")
        }
    }

    var noResolveMessage: String {
        noResolveMessage(hasVPN: true)
    }

    static func parse(_ text: String, host: String) -> PathCheck {
        var c = PathCheck(host: host)
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq], v = String(line[line.index(after: eq)...])
            switch k {
            case "active": c.active = v
            case "full": c.fullVPN = v == "1"
            case "noresolve": c.resolved = false
            case "noresolve_reason":
                switch v.lowercased() {
                case "nxdomain": c.resolveFailure = .nxdomain
                case "ipv6_only": c.resolveFailure = .ipv6Only
                case "dns_error", "timeout", "refused", "servfail": c.resolveFailure = .dnsError
                default: c.resolveFailure = .unknown
                }
            case "ip":
                let f = v.split(separator: "|").map(String.init)
                if f.count == 2 { c.hits.append(Hit(ip: f[0], verdict: f[1])) }
            default: break
            }
        }
        if !c.resolved && c.resolveFailure == nil {
            c.resolveFailure = .unknown
        }
        for i in c.hits.indices { c.hits[i].fullVPN = c.fullVPN }
        return c
    }
}

/// Planned reboot from cron. `weekday` nil = every day; 0 = Sunday.
struct RebootSchedule: Equatable {
    var enabled = false
    var hour = 5
    var minute = 0
    var weekday: Int?

    static func parse(_ s: String) -> RebootSchedule {
        let f = s.split(separator: " ").map(String.init)
        guard f.count == 3, let m = Int(f[0]), let h = Int(f[1]) else { return RebootSchedule() }
        return RebootSchedule(enabled: true, hour: h, minute: m, weekday: Int(f[2]))
    }

    static var weekdays: [String] {
        [
            L("воскресенье"), L("понедельник"), L("вторник"), L("среда"),
            L("четверг"), L("пятница"), L("суббота"),
        ]
    }
}

public enum VPNCardMode: Equatable, Sendable {
    case hidden
    case unknown
    case visible

    /// Charts keep the vpn split until every vpn is confirmed down.
    var hidesVPNSeries: Bool { self == .hidden }
}

/// How the load and usage charts draw vpn and direct traffic.
/// Unknown vpn state or an unknown policy stays `.split` and hides nothing.
enum ChartSeriesMode: Equatable, Sendable {
    /// VPN interface is confirmed down, or the policy is «Без VPN».
    case noVPN
    /// Policy is «Всё через VPN» and the vpn interface is up.
    case vpnOnly
    /// Both series, including when the vpn or the policy is not known yet.
    case split

    var foldsVPNIntoDirect: Bool { self == .noVPN }
    var showsVPNSeries: Bool { self != .noVPN }
    var showsDirectSeries: Bool { self != .vpnOnly }
    var showsDirectEstimateNote: Bool { self == .split }

    /// `vpn` nil or `.unknown`, or `policy` nil, is `.split`.
    /// A confirmed-down vpn is `.noVPN` for every known policy.
    static func resolve(vpn: VPNCardMode?, policy: PathMode?) -> ChartSeriesMode {
        guard let vpn, vpn != .unknown, let policy else { return .split }
        if vpn == .hidden { return .noVPN }
        if policy == .direct { return .noVPN }
        if policy == .full { return .vpnOnly }
        return .split
    }

    /// Charts use only the policy this status confirms. `settings.mode` is
    /// written before `set-mode` answers, so it is not a policy. An empty or
    /// missing force is unknown and stays `.split`.
    static func current(status: RouterStatus?) -> ChartSeriesMode {
        resolve(vpn: status?.vpnCardMode, policy: status?.routingPolicy)
    }
}

public enum CommandExecutionStage: Equatable, Sendable {
    case idle
    case executing(description: String)
    case verifying(description: String)
    case success(description: String)
    case error(description: String)
}

/// Changes the router will undo by itself at `deadline` unless the user keeps them.
public struct PendingChange: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var titles: [String]
    public var deadline: Date

    public init(id: UUID = UUID(), titles: [String], deadline: Date) {
        self.id = id
        self.titles = titles
        self.deadline = deadline
    }

    public enum SafeApplyStatus: Equatable, Sendable {
        case notArmed
        case armed(PendingChange)
        case rollingBack(PendingChange)
    }

    /// Parses `safe-status`, distinguishing between `armed=0`, active countdown (`remaining > 0`),
    /// and in-progress rollback (`armed=1`, `remaining <= 0`).
    public static func parseStatus(_ s: String, now: Date = Date(), existing: PendingChange? = nil) -> SafeApplyStatus {
        var armed = false
        var remaining = 0
        var titles: [String] = []
        for line in s.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "armed": armed = parts[1] == "1"
            case "remaining": remaining = Int(parts[1]) ?? 0
            case "title": titles.append(parts[1])
            default: break
            }
        }
        guard armed else { return .notArmed }
        let id: UUID
        if let existing, existing.titles == titles || titles.isEmpty {
            id = existing.id
        } else {
            id = UUID()
        }
        let effectiveTitles = titles.isEmpty ? (existing?.titles ?? []) : titles
        if remaining > 0 {
            return .armed(PendingChange(id: id, titles: effectiveTitles, deadline: now.addingTimeInterval(TimeInterval(remaining))))
        }
        return .rollingBack(PendingChange(id: id, titles: effectiveTitles, deadline: now))
    }

    /// Parses `safe-status`; nil when nothing is waiting for confirmation.
    public static func parse(_ s: String, now: Date = Date(), existing: PendingChange? = nil) -> PendingChange? {
        guard case .armed(let change) = parseStatus(s, now: now, existing: existing) else {
            return nil
        }
        return change
    }
}

struct TimeZoneChoice: Identifiable, Hashable {
    let zonename: String
    let tz: String
    let title: String
    var id: String { zonename }

    static var common: [TimeZoneChoice] {
        [
            .init(zonename: "Europe/Kaliningrad", tz: "EET-2", title: L("Калининград (UTC+2)")),
            .init(zonename: "Europe/Moscow", tz: "MSK-3", title: L("Москва (UTC+3)")),
            .init(zonename: "Europe/Samara", tz: "<+04>-4", title: L("Самара (UTC+4)")),
            .init(zonename: "Asia/Yekaterinburg", tz: "<+05>-5", title: L("Екатеринбург (UTC+5)")),
            .init(zonename: "Asia/Omsk", tz: "<+06>-6", title: L("Омск (UTC+6)")),
            .init(zonename: "Asia/Krasnoyarsk", tz: "<+07>-7", title: L("Красноярск (UTC+7)")),
            .init(zonename: "Asia/Irkutsk", tz: "<+08>-8", title: L("Иркутск (UTC+8)")),
            .init(zonename: "Asia/Yakutsk", tz: "<+09>-9", title: L("Якутск (UTC+9)")),
            .init(zonename: "Asia/Vladivostok", tz: "<+10>-10", title: L("Владивосток (UTC+10)")),
            .init(zonename: "Asia/Magadan", tz: "<+11>-11", title: L("Магадан (UTC+11)")),
            .init(zonename: "Asia/Kamchatka", tz: "<+12>-12", title: L("Камчатка (UTC+12)")),
            .init(zonename: "Europe/Minsk", tz: "<+03>-3", title: L("Минск (UTC+3)")),
            .init(zonename: "Asia/Almaty", tz: "<+05>-5", title: L("Алматы (UTC+5)")),
            .init(zonename: "Europe/Berlin", tz: "CET-1CEST,M3.5.0,M10.5.0/3", title: L("Берлин (UTC+1/+2)")),
            .init(zonename: "America/New_York", tz: "EST5EDT,M3.2.0,M11.1.0", title: L("Нью‑Йорк (UTC−5/−4)")),
            .init(zonename: "UTC", tz: "UTC0", title: "UTC"),
        ]
    }
}

struct DNSSettings: Equatable {
    var ru: [String] = []
    var global: [String] = []
    var mode = ""        // tunnel | vpn | direct | full | "" (unknown yet)
    var active: [String] = []
    var redirect53 = false

    /// Plain badge for the DNS screen. `vpnUp` is nil when the router has not confirmed it.
    /// Split is claimed only while both lists are in use, the mode is the split mode, and a vpn is up.
    func currentPathBadge(vpnUp: Bool?, routingPolicy: PathMode? = nil) -> String {
        if mode == "direct" || global.isEmpty {
            return L("сейчас: всё через провайдера")
        }
        if vpnUp == false {
            return L("сейчас: всё через провайдера")
        }
        guard vpnUp == true else {
            return L("сейчас: неизвестно")
        }
        if mode == "full" {
            return L("сейчас: всё через VPN")
        }
        if mode == "tunnel" || mode == "vpn" {
            return L("сейчас: раздельно")
        }
        if let routingPolicy {
            switch routingPolicy {
            case .full: return L("сейчас: всё через VPN")
            case .auto: return L("сейчас: раздельно")
            case .direct, .wan: return L("сейчас: всё через провайдера")
            default: return L("сейчас: раздельно")
            }
        }
        return L("сейчас: неизвестно")
    }

    /// True when the editor still shows the last lists taken from the router, so a newer reading may replace it.
    /// A stale cache must not count as an unsaved edit.
    static func shouldReplaceEditor(
        localProvider: [String],
        localVPN: [String],
        localRedirect: Bool,
        adoptedProvider: [String],
        adoptedVPN: [String],
        adoptedRedirect: Bool,
        hasAdopted: Bool
    ) -> Bool {
        guard hasAdopted else { return true }
        return localProvider == adoptedProvider && localVPN == adoptedVPN && localRedirect == adoptedRedirect
    }

    /// Why Apply cannot run, in plain language. Nil when both lists have an address.
    static func applyUnavailableReason(provider: [String], vpn: [String]) -> String? {
        if provider.isEmpty && vpn.isEmpty {
            return L("Оба списка пустые. Добавьте хотя бы один адрес в каждый — без этого Применить недоступно.")
        }
        if provider.isEmpty {
            return L("Список «Провайдерские / Локальные DNS» пуст. Добавьте адрес, который Wi‑Fi роутер спросит через провайдера. Пока список пуст, Применить недоступно.")
        }
        if vpn.isEmpty {
            return L("Список «Резолверы через VPN» пуст. Добавьте адрес, который Wi‑Fi роутер спросит через VPN. Пока список пуст, Применить недоступно.")
        }
        return nil
    }

    static func parse(_ text: String) -> DNSSettings {
        var s = DNSSettings()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq], v = String(line[line.index(after: eq)...])
            switch k {
            case "ru": s.ru = v.split(separator: " ").map(String.init)
            case "global": s.global = v.split(separator: " ").map(String.init)
            case "mode": s.mode = v
            case "active": s.active = v.split(separator: " ").map(String.init)
            case "redirect53", "redirect", "port53_redirect":
                s.redirect53 = (v == "1" || v.lowercased() == "true" || v.lowercased() == "on")
            default: break
            }
        }
        return s
    }

    struct Preset: Identifiable {
        let name: String
        let servers: [String]
        var id: String { name }
    }

    static var ruPresets: [Preset] {
        [
            .init(name: L("Яндекс"), servers: ["77.88.8.8", "77.88.8.1"]),
            .init(name: L("Яндекс Безопасный"), servers: ["77.88.8.88", "77.88.8.2"]),
            .init(name: L("Яндекс Семейный"), servers: ["77.88.8.7", "77.88.8.3"]),
            .init(name: "SkyDNS", servers: ["193.58.251.251"]),
        ]
    }

    static var globalPresets: [Preset] {
        [
            .init(name: "Cloudflare", servers: ["1.1.1.1", "1.0.0.1"]),
            .init(name: "Google", servers: ["8.8.8.8", "8.8.4.4"]),
            .init(name: "Quad9", servers: ["9.9.9.9", "149.112.112.112"]),
            .init(name: L("AdGuard (режет рекламу)"), servers: ["94.140.14.14", "94.140.15.15"]),
            .init(name: L("AdGuard без фильтров"), servers: ["94.140.14.140", "94.140.14.141"]),
            .init(name: "OpenDNS", servers: ["208.67.222.222", "208.67.220.220"]),
        ]
    }
}

struct RouterSettings: Equatable {
    var mode: PathMode = .auto
    var migratedFrom: String?
    var passwordSet = false
    var sshPort = "22"
    var hostname = ""
    var zonename = ""
    var timezone = ""
    var routerTime = ""
    var lanIP = ""
    var dhcpStart = ""
    var dhcpLimit = ""
    var dhcpLease = ""
    var watchdogEnabled = true
    var watchdogRunning = false
    var zapretInstalled: Bool? = nil
    var zapretCapability: CapabilityState {
        switch zapretInstalled {
        case .some(true): return .installed
        case .some(false): return .notInstalled
        case .none: return .unknown
        }
    }
    var radios: [WiFiRadio] = []
    var upnpInstalled = false
    var upnpEnabled = false
    var ledsOn = true
    var watchdogInterval = 20
    var watchdogFails = 3
    var watchdogOKs = 3
    var reboot = RebootSchedule()
    var model = ""
    var firmware = ""
    var kernel = ""
    var overlayTotalKB = 0
    var overlayUsedKB = 0
    var memTotalKB = 0
    var ruleSourcesSupported: Bool? = nil

    static func parse(_ text: String) -> RouterSettings {
        var kv: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        var s = RouterSettings()
        s.mode = PathMode(rawValue: kv["mode"] ?? "") ?? .auto
        if let mf = kv["migrated_from"], !mf.isEmpty {
            s.migratedFrom = mf
        }
        s.hostname = kv["hostname"] ?? ""
        s.zonename = kv["zonename"] ?? ""
        s.timezone = kv["timezone"] ?? ""
        s.routerTime = kv["router_time"] ?? ""
        s.lanIP = kv["lan_ip"] ?? ""
        s.dhcpStart = kv["dhcp_start"] ?? ""
        s.dhcpLimit = kv["dhcp_limit"] ?? ""
        s.dhcpLease = kv["dhcp_lease"] ?? ""
        s.watchdogEnabled = kv["watchdog_enabled"] != "0"
        s.passwordSet = kv["password"] == "1"
        s.sshPort = kv["ssh_port"] ?? "22"
        s.watchdogRunning = (Int(kv["watchdog_running"] ?? "") ?? 0) > 0
        if let inst = kv["zapret_installed"], !inst.isEmpty {
            s.zapretInstalled = inst == "1"
        }
        for r in 0...3 where kv["wifi\(r)_ssid"] != nil || kv["wifi\(r)_on"] != nil {
            s.radios.append(WiFiRadio(
                id: r,
                on: kv["wifi\(r)_on"] != "0",
                band: kv["wifi\(r)_band"] ?? "",
                channel: kv["wifi\(r)_channel"] ?? "",
                ssid: kv["wifi\(r)_ssid"] ?? "",
                key: kv["wifi\(r)_key"] ?? "",
                encryption: kv["wifi\(r)_enc"] ?? "",
                clients: Int(kv["wifi\(r)_clients"] ?? "") ?? 0,
                htmode: kv["wifi\(r)_htmode"] ?? "",
                hidden: kv["wifi\(r)_hidden"] == "1",
                txpower: kv["wifi\(r)_txpower"] ?? "",
                htmodes: (kv["wifi\(r)_htmodes"] ?? "").split(separator: " ").map(String.init),
                channels: (kv["wifi\(r)_channels"] ?? "").split(separator: " ").map(String.init)
            ))
        }
        s.upnpInstalled = kv["upnp_installed"] == "1"
        s.upnpEnabled = kv["upnp"] == "1"
        s.ledsOn = kv["leds"] != "0"
        s.watchdogInterval = Int(kv["wd_INTERVAL"] ?? "") ?? 20
        s.watchdogFails = Int(kv["wd_FAILS_NEEDED"] ?? "") ?? 3
        s.watchdogOKs = Int(kv["wd_OK_NEEDED"] ?? "") ?? 3
        s.reboot = RebootSchedule.parse(kv["reboot_cron"] ?? "")
        s.model = kv["model"] ?? ""
        s.firmware = kv["firmware"] ?? ""
        s.kernel = kv["kernel"] ?? ""
        let ov = (kv["overlay_kb"] ?? "").split(separator: " ").compactMap { Int($0) }
        if ov.count == 2 { s.overlayTotalKB = ov[0]; s.overlayUsedKB = ov[1] }
        s.memTotalKB = Int(kv["mem_total_kb"] ?? "") ?? 0
        if let rs = kv["rule_sources_supported"], !rs.isEmpty {
            s.ruleSourcesSupported = rs == "1"
        } else if kv["caps_key"] != nil || !s.firmware.isEmpty {
            // `caps` ran cleanly without advertising `rule_sources_supported=1`.
            s.ruleSourcesSupported = false
        }
        return s
    }
}

/// One line in the app's own activity log: what was sent to the router and
/// how it ended. Lets the user see that a click actually reached the router.
struct ActivityEntry: Identifiable {
    enum Kind { case ok, fail, info }
    let id = UUID()
    let time: Date
    let kind: Kind
    let title: String
    let detail: String
}

/// Preferred display unit for live network speeds across Overview, Status, and Device cards.
public enum SpeedDisplayUnit: String, CaseIterable, Identifiable, Sendable {
    case mbps
    case mbytes
    case gbytes

    public static let storageKey = "speedDisplayUnit"

    public static var current: SpeedDisplayUnit {
        resolve(rawValue: UserDefaults.standard.string(forKey: storageKey))
    }

    public static func resolve(rawValue: String?) -> SpeedDisplayUnit {
        guard let rawValue, let parsed = SpeedDisplayUnit(rawValue: rawValue) else { return .mbps }
        return parsed
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mbps: return L("Мбит/с")
        case .mbytes: return L("МБ/с")
        case .gbytes: return L("ГБ/с")
        }
    }
}

public enum Format {
    public static func age(_ seconds: Int) -> String {
        if seconds < 60 { return L("\(seconds) с") }
        if seconds < 3600 { return L("\(seconds / 60) мин") }
        if seconds < 86400 { return L("\(seconds / 3600) ч \((seconds % 3600) / 60) мин") }
        return L("\(seconds / 86400) д \((seconds % 86400) / 3600) ч")
    }

    public static func megabytes(_ kb: Int) -> String {
        L("\(kb / 1024) МБ")
    }

    public static func bytes(_ b: Int) -> String {
        let d = Double(b)
        if d >= 1_099_511_627_776 { return String(format: L("%.2f ТБ"), d / 1_099_511_627_776) }
        if d >= 1_073_741_824 { return String(format: L("%.2f ГБ"), d / 1_073_741_824) }
        if d >= 1_048_576 { return String(format: L("%.1f МБ"), d / 1_048_576) }
        if d >= 1024 { return String(format: L("%.0f КБ"), d / 1024) }
        return L("\(Int(b)) Б")
    }

    public static func bytes(_ b: UInt64) -> String {
        let d = Double(b)
        if d >= 1_099_511_627_776 { return String(format: L("%.2f ТБ"), d / 1_099_511_627_776) }
        if d >= 1_073_741_824 { return String(format: L("%.2f ГБ"), d / 1_073_741_824) }
        if d >= 1_048_576 { return String(format: L("%.1f МБ"), d / 1_048_576) }
        if d >= 1024 { return String(format: L("%.0f КБ"), d / 1024) }
        return L("\(Int(b)) Б")
    }

    public static func rate(_ bytesPerSecond: Double) -> String {
        let b = max(0, bytesPerSecond)
        if b >= 1_073_741_824 {
            return String(format: L("%.2f ГБ/с"), b / 1_073_741_824)
        } else if b >= 1_048_576 {
            return String(format: L("%.1f МБ/с"), b / 1_048_576)
        } else if b >= 1024 {
            return String(format: L("%.0f КБ/с"), b / 1024)
        } else if b > 0 {
            return L("\(Int(b)) Б/с")
        } else {
            return L("0 Б/с")
        }
    }

    public static func speed(bytesPerSecond: Double, unit: SpeedDisplayUnit = SpeedDisplayUnit.current) -> String {
        let b = max(0, bytesPerSecond)
        switch unit {
        case .mbps:
            return mbit(b * 8 / 1_000_000)
        case .mbytes:
            return rate(b)
        case .gbytes:
            if b <= 0 { return L("0 ГБ/с") }
            let gb = b / 1_073_741_824
            if gb >= 1 {
                return String(format: L("%.2f ГБ/с"), gb)
            }
            return String(format: L("%.3f ГБ/с"), gb)
        }
    }

    public static func speedFromMbit(_ value: Double, unit: SpeedDisplayUnit = SpeedDisplayUnit.current) -> String {
        let v = max(0, value)
        switch unit {
        case .mbps:
            return mbit(v)
        case .mbytes, .gbytes:
            return speed(bytesPerSecond: v * 125_000, unit: unit)
        }
    }

    public static func mbit(_ value: Double) -> String {
        let v = max(0, value)
        if v >= 100 { return String(format: L("%.0f Мбит/с"), v) }
        if v >= 10 { return String(format: L("%.1f Мбит/с"), v) }
        if v >= 0.9995 { return String(format: L("%.2f Мбит/с"), v) }
        return String(format: L("%.0f кбит/с"), v * 1000)
    }
}
