import Foundation

/// Where VPN state lives on the router. Today the only concrete layout is the
/// proprietary vpnsplit tree; later backends (plain UCI WireGuard / nft) can
/// conform without rewriting call sites that currently hardcode `/etc/vpnsplit`.
protocol VPNLayout: Sendable {
    var root: String { get }
    var helperPath: String { get }
    var secretsDir: String { get }
    var forcePath: String { get }
    var failoverScript: String { get }
    var primaryIface: String { get }
    var backupIface: String { get }
}

/// Proprietary split-tunnel layout used by the current helper (`pilot.sh`).
struct VPNSplitLayout: VPNLayout {
    static let shared = VPNSplitLayout()

    let root = "/etc/vpnsplit"
    var helperPath: String { root + "/pilot.sh" }
    var secretsDir: String { root + "/secrets" }
    var forcePath: String { root + "/force" }
    var failoverScript: String { root + "/failover.sh" }
    let primaryIface = "awg0"
    let backupIface = "awg1"
}

/// Active layout for this build. Swap when a non-vpnsplit backend ships.
enum VPNBackends {
    static var current: any VPNLayout { VPNSplitLayout.shared }
}
