import Foundation

// MARK: - Routing policy vs Сторож
//
// «Автоматически» = split-tunnel *routing policy* (what goes via VPN vs direct).
// «Сторож» = separate proprietary *capability* (failover.sh / vpnfailover).
// Auto must not require Сторож; Сторож must not redefine PathMode.

/// Semantic routing policy. Wire values stay on `PathMode` (`auto`/`full`/…).
enum RoutingPolicy: String, CaseIterable, Identifiable, Equatable {
    /// Split tunnel: RU (and allow-lists) direct, rest via VPN. Wire: `auto`.
    case split
    /// Full tunnel: RU sites take the VPN too. Wire: `full`.
    case fullTunnel
    /// Pin primary tunnel. Wire: `awg0`.
    case pinPrimary
    /// Direct + zapret only. Wire: `wan`.
    case wanZapret
    /// No VPN, no zapret. Wire: `direct`.
    case direct
    /// Legacy pin of backup tunnel. Wire: `awg1`.
    case pinBackup

    var id: String { rawValue }

    /// Maps the helper's `set-mode` / settings `mode=` token.
    init(pathMode: PathMode) {
        switch pathMode {
        case .auto: self = .split
        case .full: self = .fullTunnel
        case .awg0: self = .pinPrimary
        case .wan: self = .wanZapret
        case .direct: self = .direct
        case .awg1: self = .pinBackup
        }
    }

    var pathMode: PathMode {
        switch self {
        case .split: return .auto
        case .fullTunnel: return .full
        case .pinPrimary: return .awg0
        case .wanZapret: return .wan
        case .direct: return .direct
        case .pinBackup: return .awg1
        }
    }

    /// Policy modes are not “watchdog modes”; failover is orthogonal.
    var isSplitOrFull: Bool { self == .split || self == .fullTunnel }
}

/// Proprietary tunnel failover («Сторож»). Absent on stock OpenWrt.
struct WatchdogCapability: Equatable, Sendable {
    /// `failover.sh` or `/etc/init.d/vpnfailover` is present.
    var present: Bool
    var enabled: Bool
    var running: Bool
    var interval: Int
    var failsNeeded: Int
    var oksNeeded: Int

    static let absent = WatchdogCapability(
        present: false, enabled: false, running: false,
        interval: 20, failsNeeded: 3, oksNeeded: 3
    )

    /// Builds from caps (+ optional settings/status overlays).
    static func parse(
        caps: [String: String],
        settings: [String: String] = [:],
        statusRunning: Bool? = nil
    ) -> WatchdogCapability {
        let present: Bool = {
            if let v = caps["watchdog_present"] { return v == "1" }
            // Older caps without the key: infer from settings wd_* or enabled bit.
            if settings["wd_INTERVAL"] != nil || settings["watchdog_enabled"] != nil { return true }
            return false
        }()
        guard present else { return .absent }
        var w = WatchdogCapability.absent
        w.present = true
        w.enabled = (settings["watchdog_enabled"] ?? caps["watchdog_enabled"]) != "0"
        if let statusRunning {
            w.running = statusRunning
        } else {
            w.running = (Int(settings["watchdog_running"] ?? caps["watchdog_running"] ?? "") ?? 0) > 0
        }
        w.interval = Int(settings["wd_INTERVAL"] ?? "") ?? 20
        w.failsNeeded = Int(settings["wd_FAILS_NEEDED"] ?? "") ?? 3
        w.oksNeeded = Int(settings["wd_OK_NEEDED"] ?? "") ?? 3
        return w
    }
}

/// Whether the VPN tab can drive tunnels, needs a package, or cannot run VPN.
enum VPNSupportStatus: Equatable, Sendable {
    /// Kernel + layout enough to manage tunnels.
    case ready
    /// Hardware/OS OK but a required package/module is missing (Z4 installs it).
    case needsPackage(missing: [String])
    /// Board/firmware cannot host the VPN stack we manage.
    case unsupported(reason: String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// Snapshot of what the router is and can do (`pilot.sh caps`).
struct RouterCapabilities: Equatable, Sendable {
    var capsKey = ""
    var model = ""
    var board = ""
    var firmware = ""
    var kernel = ""
    var memTotalKB = 0
    var overlayTotalKB = 0
    var overlayUsedKB = 0
    var overlayFreeKB = 0
    var kmodWireGuard = false
    var kmodAmneziaWG = false
    var wifiRadioCount = 0
    var zapretInstalled = false
    var adblockInstalled = false
    var upnpInstalled = false
    var vnstatInstalled = false
    /// Proprietary `/etc/vpnsplit` tree present.
    var vpnsplitPresent = false
    var watchdog = WatchdogCapability.absent

    var overlayUsedFraction: Double {
        guard overlayTotalKB > 0 else { return 0 }
        return Double(overlayUsedKB) / Double(overlayTotalKB)
    }

    /// Derived VPN readiness. AmneziaWG preferred; plain WireGuard still counts as installable path.
    var vpnSupport: VPNSupportStatus {
        if kmodAmneziaWG || kmodWireGuard {
            return .ready
        }
        // OpenWrt-ish board with flash: packages can be installed (Z4).
        if !firmware.isEmpty || !kernel.isEmpty {
            var missing: [String] = []
            if !kmodAmneziaWG { missing.append("kmod-amneziawg") }
            if !kmodWireGuard { missing.append("kmod-wireguard") }
            return .needsPackage(missing: missing)
        }
        return .unsupported(reason: "Не удалось определить прошивку OpenWrt на устройстве")
    }

    static func parse(_ text: String) -> RouterCapabilities {
        var kv: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        var c = RouterCapabilities()
        c.capsKey = kv["caps_key"] ?? ""
        c.model = kv["model"] ?? ""
        c.board = kv["board"] ?? ""
        c.firmware = kv["firmware"] ?? ""
        c.kernel = kv["kernel"] ?? ""
        c.memTotalKB = Int(kv["mem_total_kb"] ?? "") ?? 0
        let ov = (kv["overlay_kb"] ?? "").split(separator: " ").compactMap { Int($0) }
        if ov.count >= 2 {
            c.overlayTotalKB = ov[0]
            c.overlayUsedKB = ov[1]
        }
        if let free = Int(kv["overlay_free_kb"] ?? "") {
            c.overlayFreeKB = free
        } else if c.overlayTotalKB > 0 {
            c.overlayFreeKB = max(0, c.overlayTotalKB - c.overlayUsedKB)
        }
        c.kmodWireGuard = kv["kmod_wireguard"] == "1"
        c.kmodAmneziaWG = kv["kmod_amneziawg"] == "1"
        c.wifiRadioCount = Int(kv["wifi_radios"] ?? "") ?? {
            // Older caps: count wifiN_htmodes / wifiN_channels keys.
            Set(kv.keys.compactMap { k -> Int? in
                guard k.hasPrefix("wifi"), let us = k.firstIndex(of: "_") else { return nil }
                return Int(k[k.index(k.startIndex, offsetBy: 4)..<us])
            }).count
        }()
        c.zapretInstalled = kv["zapret_installed"] == "1"
        c.adblockInstalled = kv["adblock_installed"] == "1"
        c.upnpInstalled = kv["upnp_installed"] == "1"
        c.vnstatInstalled = kv["vnstat_installed"] == "1"
        c.vpnsplitPresent = kv["vpnsplit"] == "1"
        c.watchdog = WatchdogCapability.parse(caps: kv)
        return c
    }

    /// Merges live settings/status into the watchdog slice without losing caps facts.
    mutating func apply(settings text: String, statusRunning: Bool? = nil) {
        var kv: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        watchdog = WatchdogCapability.parse(caps: [
            "watchdog_present": watchdog.present || kv["watchdog_enabled"] != nil || kv["wd_INTERVAL"] != nil ? "1" : "0"
        ], settings: kv, statusRunning: statusRunning)
        if overlayTotalKB == 0 {
            let ov = (kv["overlay_kb"] ?? "").split(separator: " ").compactMap { Int($0) }
            if ov.count >= 2 {
                overlayTotalKB = ov[0]
                overlayUsedKB = ov[1]
                overlayFreeKB = max(0, overlayTotalKB - overlayUsedKB)
            }
        }
        if model.isEmpty { model = kv["model"] ?? model }
        if firmware.isEmpty { firmware = kv["firmware"] ?? firmware }
        if kernel.isEmpty { kernel = kv["kernel"] ?? kernel }
        if memTotalKB == 0 { memTotalKB = Int(kv["mem_total_kb"] ?? "") ?? 0 }
        if kv["zapret_installed"] == "1" { zapretInstalled = true }
    }
}
