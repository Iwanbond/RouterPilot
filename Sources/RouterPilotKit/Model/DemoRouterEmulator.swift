import Foundation
import CryptoKit

/// In-memory OpenWrt 25.12 router emulator for Demo Mode (GL.iNet Flint 2 / GL-MT6000).
/// Implements the exact `/etc/vpnsplit/pilot.sh` command protocol at the `SSHClient` boundary
/// so every screen, chart, and mutation works identically to a live router with zero network I/O.
actor DemoRouterEmulator {
    // MARK: - Internal State

    struct VPNConfigRecord: Equatable {
        var file: String
        var endpoint: String
        var address: String
        var peerPublicKey: String
        var rawConfig: String
        var modified: Date
    }

    struct VPNRuntime: Equatable {
        var name: String
        var type: VPNType
        var present: Bool
        var endpoint: String
        var address: String
        var peerPublicKey: String
        var pingMs: Int
        var probeOK: Bool
        var rxBytes: UInt64
        var txBytes: UInt64
        var handshakeOffsetSeconds: Int
    }

    struct InterfaceRecord: Equatable {
        var name: String
        var device: String
        var proto: String
        var enabled: Bool
        var ipAddress: String
        var netmask: String
        var gateway: String
        var broadcast: String
        var dnsServers: [String]
        var zone: String
        var isVPN: Bool
        var vpnType: String?
        var mtu: String
        var metric: String
        var macaddr: String
        var mssfix: Bool
        var reqprefix: String
        var ip6Address: String
        var ip6Gateway: String
        var ip6Prefix: String
        var username: String
        var server: String
        var uplink: String
        var pppdOptions: String
        var autoGre: Bool
        var protection: InterfaceProtection
        var rxBytes: UInt64
        var txBytes: UInt64
        var uptimeSeconds: TimeInterval
    }

    struct WiFiRadioState: Equatable {
        var id: Int
        var on: Bool
        var band: String
        var channel: String
        var ssid: String
        var key: String
        var encryption: String
        var htmode: String
        var hidden: Bool
        var txpower: String
        var country: String
        var wmm: Bool
        var isolate: Bool
        var macfilter: String
        var maclist: [String]
        var ieee80211r: Bool
        var ieee80211k: Bool
        var bssTransition: Bool
        var mobilityDomain: String
        var ftOverDS: Bool
        var ftPSKGenerateLocal: Bool
        var ieee80211w: String
        var disassocLowAck: Bool
        var multicastToUnicast: Bool
        var noscan: Bool
        var htmodes: [String]
        var channels: [String]
        var dfsChannels: [String]
        var liveMode: String
        var liveNoise: String
        var scanned: Bool
    }

    struct DeviceRecord: Equatable {
        var ip: String
        var mac: String
        var hostname: String
        var alias: String
        var staticName: String
        var mdnsName: String
        var bypass: Bool
        var blocked: Bool
        var online: Bool
        var link: String
        var iface: String
        var connectedSeconds: Int
        var signal: Int?
        var rateMbps: Int?
        var mdnsModel: String
        var services: [String]
        var homekit: Int?
        var upnpVendor: String
        var upnpModel: String
        var upnpType: String
        var dhcpVendor: String
        /// Relative share of home traffic (weights sum to ~1.0).
        var trafficWeight: Double
        /// Share of bytes that are download (rx) vs upload (tx).
        var rxShare: Double
        /// Cumulative live byte counters since boot (for `stats` / `client-rates`).
        var liveRxBytes: Int
        var liveTxBytes: Int
        /// Most recent live speed in bytes/sec (for `client-rates`).
        var lastRxRateBps: Double
        var lastTxRateBps: Double
    }

    struct DayTraffic: Equatable {
        var year: Int
        var month: Int
        var day: Int
        var wanRx: Int
        var wanTx: Int
        var primaryVpnRx: Int
        var primaryVpnTx: Int
        var backupVpnRx: Int
        var backupVpnTx: Int
    }

    struct DeviceDayTraffic: Equatable {
        var year: Int
        var month: Int
        var day: Int
        var rx: UInt64
        var tx: UInt64
    }

    struct StateSnapshot {
        var hostname: String
        var zonename: String
        var timezone: String
        var lanIP: String
        var dhcpStart: String
        var dhcpLimit: String
        var dhcpLease: String
        var upnpEnabled: Bool
        var ledsOn: Bool
        var rebootSchedule: RebootSchedule
        var routingMode: PathMode
        var activePath: String
        var forcedMode: String
        var fullVPN: Bool
        var interfaces: [InterfaceRecord]
        var vpns: [VPNRuntime]
        var savedKeys: [VPNConfigRecord]
        var radios: [WiFiRadioState]
        var devices: [DeviceRecord]
        var staticLeases: [StaticLease]
        var directDomains: [String]
        var vpnDomains: [String]
        var builtinDomains: [String]
        var zoneFiles: [String: (target: String, lines: [String])]
        var nameFiles: [String: (target: String, lines: [String])]
        var ruleSources: [ImportedRuleSource]
        var dnsRU: [String]
        var dnsGlobal: [String]
        var dnsRedirect53: Bool
        var adblockEnabled: Bool
        var adblockLists: [(index: Int, enabled: Bool, name: String)]
        var installedPackages: [String: String]
        var deviceLimits: [String: DeviceLimits]
        var vendorHook: Bool
        var ifaceStateFile: [String: InterfaceStateRow]
    }

    // MARK: - Mutable Router State

    private var createdAt: Date
    private var bootOffsetSeconds: TimeInterval
    private var hostname: String
    private var zonename: String
    private var timezone: String
    private var lanIP: String
    private var dhcpStart: String
    private var dhcpLimit: String
    private var dhcpLease: String
    private var upnpEnabled: Bool
    private var ledsOn: Bool
    private var rebootSchedule: RebootSchedule
    private var routingMode: PathMode
    private var activePath: String
    private var forcedMode: String
    private var fullVPN: Bool

    private var interfaces: [InterfaceRecord]
    private var vpns: [VPNRuntime]
    private var savedKeys: [VPNConfigRecord]
    private var radios: [WiFiRadioState]
    private var devices: [DeviceRecord]
    private var staticLeases: [StaticLease]
    private var directDomains: [String]
    private var vpnDomains: [String]
    private var builtinDomains: [String]
    private var zoneFiles: [String: (target: String, lines: [String])]
    private var nameFiles: [String: (target: String, lines: [String])]
    private var ruleSources: [ImportedRuleSource]
    private var dnsRU: [String]
    private var dnsGlobal: [String]
    private var dnsRedirect53: Bool
    private var adblockEnabled: Bool
    private var adblockLists: [(index: Int, enabled: Bool, name: String)]
    private var installedPackages: [String: String]
    private var deviceLimits: [String: DeviceLimits]
    private var vendorHook: Bool
    private var ifaceStateFile: [String: InterfaceStateRow]
    private var xrayHWID: String
    private var xrayUserAgent: String

    // Safe Apply state
    private var safeArmed: Bool = false
    private var safeDeadline: Date = .distantPast
    private var safeTitles: [String] = []
    private var safeSnapshot: StateSnapshot?

    // Traffic & telemetry counters
    private var dailyHistory: [DayTraffic] = []
    private var deviceDailyHistory: [String: [DeviceDayTraffic]] = [:]
    private var liveStatsUptime: Double = 0
    private var lastStatsTickAt: Date
    private var statsTickCount: Int = 0
    private var cpuBusyTicks: Int = 1_420_000
    private var cpuIdleTicks: Int = 8_580_000
    private var wanCounterRx: Int = 84_520_110_400
    private var wanCounterTx: Int = 14_218_640_900
    private var vpnCountersRx: [String: Int] = [:]
    private var vpnCountersTx: [String: Int] = [:]
    private var cmdLogLines: [String] = []

    /// Exposed for tests to verify every executed command went through the emulator.
    private(set) var executedCommandsCount: Int = 0

    // MARK: - Init

    init(now: Date = Date()) {
        self.createdAt = now
        self.bootOffsetSeconds = 14 * 86_400 + 6 * 3_600 + 23 * 60 + 18
        self.lastStatsTickAt = now
        self.hostname = DemoMode.defaultHostname
        self.zonename = "Europe/Moscow"
        self.timezone = "MSK-3"
        self.lanIP = "192.168.8.1"
        self.dhcpStart = "100"
        self.dhcpLimit = "150"
        self.dhcpLease = "12h"
        self.upnpEnabled = true
        self.ledsOn = true
        self.rebootSchedule = RebootSchedule(enabled: true, hour: 4, minute: 30, weekday: 0)
        self.routingMode = .auto
        self.activePath = "awg_eu"
        self.forcedMode = ""
        self.fullVPN = false
        self.xrayHWID = "RP-DEMO-MT6000-01"
        self.xrayUserAgent = XraySubscriptionFetch.defaultUserAgent
        self.vendorHook = true

        let primaryPeerPK = "3f8aKpL9vQ2mN7xR4tY6wZ1cB5dE8hJ0kM2pS4uV9wA="
        let backupPeerPK = "7mN2pR5tV8xZ1bD4fH6jK9lM0nQ3rS5uW7yA9cE2gI0="
        let sparePeerPK = "9qW3eR5tY7uI1oP4aS6dF8gH0jK2lZ4xC6vB8nM1kL0="

        self.vpns = [
            VPNRuntime(
                name: "awg_eu",
                type: .awg,
                present: true,
                endpoint: "198.51.100.42:51820",
                address: "10.66.10.2/32",
                peerPublicKey: primaryPeerPK,
                pingMs: 34,
                probeOK: true,
                rxBytes: 148_250_000_000,
                txBytes: 21_480_000_000,
                handshakeOffsetSeconds: 24
            ),
            VPNRuntime(
                name: "wg_backup",
                type: .wireguard,
                present: true,
                endpoint: "203.0.113.84:51820",
                address: "10.66.20.2/32",
                peerPublicKey: backupPeerPK,
                pingMs: 41,
                probeOK: true,
                rxBytes: 12_940_000_000,
                txBytes: 1_890_000_000,
                handshakeOffsetSeconds: 47
            ),
        ]

        let samplePriv1 = "cA9vR2mK8xL4pN6qT1wY3zB5dF7hJ9kM0nP2rS4uV6w="
        let samplePriv2 = "eB1wS3nL9yM5qP7rU2xZ4aC6eG8iK0lN1oQ3sT5vW7x="
        let samplePriv3 = "gD3yU5pN1aO7sR9tW4zB6cE8gI0kM2nP3qS5uV7xY9z="

        self.savedKeys = [
            VPNConfigRecord(
                file: "eu-amsterdam.conf",
                endpoint: "198.51.100.42:51820",
                address: "10.66.10.2/32",
                peerPublicKey: primaryPeerPK,
                rawConfig: """
                [Interface]
                PrivateKey = \(samplePriv1)
                Address = 10.66.10.2/32
                DNS = 1.1.1.1
                MTU = 1280
                Jc = 4
                Jmin = 40
                Jmax = 70
                S1 = 28
                S2 = 44
                H1 = 101245112
                H2 = 204819223
                H3 = 309182334
                H4 = 412983445

                [Peer]
                PublicKey = \(primaryPeerPK)
                AllowedIPs = 0.0.0.0/0
                Endpoint = 198.51.100.42:51820
                PersistentKeepalive = 25
                """,
                modified: now.addingTimeInterval(-86_400 * 18)
            ),
            VPNConfigRecord(
                file: "de-frankfurt.conf",
                endpoint: "203.0.113.84:51820",
                address: "10.66.20.2/32",
                peerPublicKey: backupPeerPK,
                rawConfig: """
                [Interface]
                PrivateKey = \(samplePriv2)
                Address = 10.66.20.2/32
                DNS = 9.9.9.9
                MTU = 1280

                [Peer]
                PublicKey = \(backupPeerPK)
                AllowedIPs = 0.0.0.0/0
                Endpoint = 203.0.113.84:51820
                PersistentKeepalive = 25
                """,
                modified: now.addingTimeInterval(-86_400 * 9)
            ),
            VPNConfigRecord(
                file: "fi-helsinki.conf",
                endpoint: "198.51.100.77:51820",
                address: "10.66.30.2/32",
                peerPublicKey: sparePeerPK,
                rawConfig: """
                [Interface]
                PrivateKey = \(samplePriv3)
                Address = 10.66.30.2/32
                DNS = 1.1.1.1
                MTU = 1280
                Jc = 5
                Jmin = 35
                Jmax = 80
                S1 = 22
                S2 = 38
                H1 = 152341111
                H2 = 263452222
                H3 = 374563333
                H4 = 485674444

                [Peer]
                PublicKey = \(sparePeerPK)
                AllowedIPs = 0.0.0.0/0
                Endpoint = 198.51.100.77:51820
                PersistentKeepalive = 25
                """,
                modified: now.addingTimeInterval(-86_400 * 3)
            ),
        ]

        self.interfaces = [
            InterfaceRecord(
                name: "wan",
                device: "wan",
                proto: "dhcp",
                enabled: true,
                ipAddress: "203.0.113.10",
                netmask: "255.255.255.0",
                gateway: "203.0.113.1",
                broadcast: "203.0.113.255",
                dnsServers: ["203.0.113.53", "203.0.113.54"],
                zone: "wan",
                isVPN: false,
                vpnType: nil,
                mtu: "1500",
                metric: "10",
                macaddr: "",
                mssfix: true,
                reqprefix: "",
                ip6Address: "",
                ip6Gateway: "",
                ip6Prefix: "",
                username: "",
                server: "",
                uplink: "",
                pppdOptions: "",
                autoGre: true,
                protection: InterfaceProtection(),
                rxBytes: 242_810_000_000,
                txBytes: 38_420_000_000,
                uptimeSeconds: 14 * 86_400 + 6 * 3_600
            ),
            InterfaceRecord(
                name: "wan6",
                device: "wan",
                proto: "dhcpv6",
                enabled: true,
                ipAddress: "",
                netmask: "",
                gateway: "",
                broadcast: "",
                dnsServers: [],
                zone: "wan",
                isVPN: false,
                vpnType: nil,
                mtu: "",
                metric: "",
                macaddr: "",
                mssfix: false,
                reqprefix: "auto",
                ip6Address: "2001:db8:1::10/128",
                ip6Gateway: "fe80::1",
                ip6Prefix: "2001:db8:1:100::/56",
                username: "",
                server: "",
                uplink: "",
                pppdOptions: "",
                autoGre: true,
                protection: InterfaceProtection(),
                rxBytes: 1_240_000_000,
                txBytes: 310_000_000,
                uptimeSeconds: 14 * 86_400 + 6 * 3_600
            ),
            InterfaceRecord(
                name: "lan",
                device: "br-lan",
                proto: "static",
                enabled: true,
                ipAddress: "192.168.8.1",
                netmask: "255.255.255.0",
                gateway: "",
                broadcast: "192.168.8.255",
                dnsServers: [],
                zone: "lan",
                isVPN: false,
                vpnType: nil,
                mtu: "1500",
                metric: "",
                macaddr: "",
                mssfix: false,
                reqprefix: "",
                ip6Address: "",
                ip6Gateway: "",
                ip6Prefix: "",
                username: "",
                server: "",
                uplink: "",
                pppdOptions: "",
                autoGre: true,
                protection: InterfaceProtection(isActiveSession: true, isSystemCore: true, canDown: false, canDelete: false, reasons: [.activeSSHSession, .dhcpServer]),
                rxBytes: 41_900_000_000,
                txBytes: 239_400_000_000,
                uptimeSeconds: 14 * 86_400 + 6 * 3_600 + 18
            ),
            InterfaceRecord(
                name: "awg_eu",
                device: "awg_eu",
                proto: "amneziawg",
                enabled: true,
                ipAddress: "10.66.10.2/32",
                netmask: "",
                gateway: "",
                broadcast: "",
                dnsServers: ["1.1.1.1"],
                zone: "vpn",
                isVPN: true,
                vpnType: "amneziawg",
                mtu: "1280",
                metric: "",
                macaddr: "",
                mssfix: true,
                reqprefix: "",
                ip6Address: "",
                ip6Gateway: "",
                ip6Prefix: "",
                username: "",
                server: "198.51.100.42:51820",
                uplink: "",
                pppdOptions: "",
                autoGre: true,
                protection: InterfaceProtection(),
                rxBytes: 148_250_000_000,
                txBytes: 21_480_000_000,
                uptimeSeconds: 14 * 86_400 + 5 * 3_600
            ),
            InterfaceRecord(
                name: "wg_backup",
                device: "wg_backup",
                proto: "wireguard",
                enabled: true,
                ipAddress: "10.66.20.2/32",
                netmask: "",
                gateway: "",
                broadcast: "",
                dnsServers: ["9.9.9.9"],
                zone: "vpn",
                isVPN: true,
                vpnType: "wireguard",
                mtu: "1280",
                metric: "",
                macaddr: "",
                mssfix: true,
                reqprefix: "",
                ip6Address: "",
                ip6Gateway: "",
                ip6Prefix: "",
                username: "",
                server: "203.0.113.84:51820",
                uplink: "",
                pppdOptions: "",
                autoGre: true,
                protection: InterfaceProtection(),
                rxBytes: 12_940_000_000,
                txBytes: 1_890_000_000,
                uptimeSeconds: 9 * 86_400 + 2 * 3_600
            ),
        ]

        self.radios = [
            WiFiRadioState(
                id: 0,
                on: true,
                band: "2g",
                channel: "6",
                ssid: "HomeNet",
                key: "HomeNet2026",
                encryption: "psk2+ccmp",
                htmode: "HE20",
                hidden: false,
                txpower: "18",
                country: "DE",
                wmm: true,
                isolate: false,
                macfilter: "disable",
                maclist: [],
                ieee80211r: true,
                ieee80211k: true,
                bssTransition: true,
                mobilityDomain: "a1b2",
                ftOverDS: false,
                ftPSKGenerateLocal: true,
                ieee80211w: "1",
                disassocLowAck: true,
                multicastToUnicast: true,
                noscan: false,
                htmodes: ["HT20", "HT40", "HE20", "HE40"],
                channels: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13"],
                dfsChannels: [],
                liveMode: "AX",
                liveNoise: "-93",
                scanned: false
            ),
            WiFiRadioState(
                id: 1,
                on: true,
                band: "5g",
                channel: "36",
                ssid: "HomeNet_5G",
                key: "HomeNet2026",
                encryption: "sae-mixed",
                htmode: "HE80",
                hidden: false,
                txpower: "20",
                country: "DE",
                wmm: true,
                isolate: false,
                macfilter: "disable",
                maclist: [],
                ieee80211r: true,
                ieee80211k: true,
                bssTransition: true,
                mobilityDomain: "a1b2",
                ftOverDS: false,
                ftPSKGenerateLocal: true,
                ieee80211w: "1",
                disassocLowAck: true,
                multicastToUnicast: true,
                noscan: false,
                htmodes: ["VHT20", "VHT40", "VHT80", "HE20", "HE40", "HE80", "HE160"],
                channels: ["36", "40", "44", "48", "149", "153", "157", "161"],
                dfsChannels: ["52", "56", "60", "64", "100", "104", "108", "112", "116", "120", "124", "128", "132", "136", "140"],
                liveMode: "AX",
                liveNoise: "-95",
                scanned: false
            ),
        ]

        self.devices = [
            // Wired LAN
            DeviceRecord(
                ip: "192.168.8.101", mac: "02:1a:2b:01:00:01", hostname: "Apple-TV",
                alias: "", staticName: "Apple TV", mdnsName: "Apple TV",
                bypass: false, blocked: false, online: true,
                link: "lan1", iface: "lan1", connectedSeconds: 482_100, signal: nil, rateMbps: 1000,
                mdnsModel: "AppleTV14,1", services: ["airplay", "companion-link", "mediaremotetv"], homekit: nil,
                upnpVendor: "Apple", upnpModel: "Apple TV 4K", upnpType: "MediaRenderer", dhcpVendor: "",
                trafficWeight: 0.240, rxShare: 0.96,
                liveRxBytes: 18_420_000_000, liveTxBytes: 760_000_000,
                lastRxRateBps: 2_850_000, lastTxRateBps: 110_000
            ),
            DeviceRecord(
                ip: "192.168.8.102", mac: "02:1a:2b:01:00:02", hostname: "PlayStation-5",
                alias: "", staticName: "PlayStation 5", mdnsName: "PlayStation 5",
                bypass: true, blocked: false, online: true,
                link: "lan2", iface: "lan2", connectedSeconds: 92_400, signal: nil, rateMbps: 1000,
                mdnsModel: "", services: [], homekit: nil,
                upnpVendor: "Sony Interactive Entertainment", upnpModel: "PlayStation 5", upnpType: "MediaPlayer", dhcpVendor: "",
                trafficWeight: 0.220, rxShare: 0.94,
                liveRxBytes: 15_910_000_000, liveTxBytes: 980_000_000,
                lastRxRateBps: 1_920_000, lastTxRateBps: 145_000
            ),
            DeviceRecord(
                ip: "192.168.8.103", mac: "02:1a:2b:01:00:03", hostname: "home-nas",
                alias: "", staticName: "Home NAS", mdnsName: "Home NAS",
                bypass: false, blocked: false, online: true,
                link: "lan3", iface: "lan3", connectedSeconds: 1_210_000, signal: nil, rateMbps: 2500,
                mdnsModel: "", services: ["smb", "afpovertcp"], homekit: nil,
                upnpVendor: "Synology", upnpModel: "DS923+", upnpType: "MediaServer", dhcpVendor: "dhcpcd-9.4",
                trafficWeight: 0.210, rxShare: 0.62,
                liveRxBytes: 11_450_000_000, liveTxBytes: 7_020_000_000,
                lastRxRateBps: 1_180_000, lastTxRateBps: 740_000
            ),
            DeviceRecord(
                ip: "192.168.8.104", mac: "02:1a:2b:01:00:04", hostname: "desktop-pc",
                alias: "", staticName: "Desktop PC", mdnsName: "Desktop PC",
                bypass: false, blocked: false, online: true,
                link: "lan4", iface: "lan4", connectedSeconds: 34_800, signal: nil, rateMbps: 2500,
                mdnsModel: "", services: [], homekit: nil,
                upnpVendor: "", upnpModel: "", upnpType: "", dhcpVendor: "MSFT 5.0",
                trafficWeight: 0.170, rxShare: 0.84,
                liveRxBytes: 12_180_000_000, liveTxBytes: 2_310_000_000,
                lastRxRateBps: 1_420_000, lastTxRateBps: 290_000
            ),
            // Wi-Fi 5 GHz (wifi1)
            DeviceRecord(
                ip: "192.168.8.111", mac: "02:1a:2b:02:00:01", hostname: "MacBook-Air",
                alias: "MacBook Air", staticName: "", mdnsName: "MacBook Air",
                bypass: false, blocked: false, online: true,
                link: "wifi1", iface: "phy1-ap0", connectedSeconds: 18_600, signal: -51, rateMbps: 1201,
                mdnsModel: "Mac15,12", services: ["companion-link", "airplay"], homekit: nil,
                upnpVendor: "Apple", upnpModel: "", upnpType: "", dhcpVendor: "",
                trafficWeight: 0.075, rxShare: 0.80,
                liveRxBytes: 4_850_000_000, liveTxBytes: 1_210_000_000,
                lastRxRateBps: 680_000, lastTxRateBps: 175_000
            ),
            DeviceRecord(
                ip: "192.168.8.112", mac: "02:1a:2b:02:00:02", hostname: "iPhone",
                alias: "", staticName: "", mdnsName: "iPhone",
                bypass: false, blocked: false, online: true,
                link: "wifi1", iface: "phy1-ap0", connectedSeconds: 11_400, signal: -56, rateMbps: 866,
                mdnsModel: "iPhone17,1", services: ["companion-link", "apple-mobdev2"], homekit: nil,
                upnpVendor: "Apple", upnpModel: "", upnpType: "", dhcpVendor: "",
                trafficWeight: 0.045, rxShare: 0.85,
                liveRxBytes: 3_120_000_000, liveTxBytes: 540_000_000,
                lastRxRateBps: 420_000, lastTxRateBps: 78_000
            ),
            DeviceRecord(
                ip: "192.168.8.113", mac: "02:1a:2b:02:00:03", hostname: "iPad-Air",
                alias: "iPad Air", staticName: "", mdnsName: "iPad Air",
                bypass: false, blocked: false, online: true,
                link: "wifi1", iface: "phy1-ap0", connectedSeconds: 6_200, signal: -61, rateMbps: 720,
                mdnsModel: "iPad14,8", services: ["companion-link"], homekit: nil,
                upnpVendor: "Apple", upnpModel: "", upnpType: "", dhcpVendor: "",
                trafficWeight: 0.032, rxShare: 0.90,
                liveRxBytes: 2_380_000_000, liveTxBytes: 260_000_000,
                lastRxRateBps: 310_000, lastTxRateBps: 35_000
            ),
            // Wi-Fi 2.4 GHz (wifi0)
            DeviceRecord(
                ip: "192.168.8.121", mac: "02:1a:2b:03:00:01", hostname: "smart-lamp",
                alias: "Smart Lamp", staticName: "", mdnsName: "Smart Lamp",
                bypass: false, blocked: false, online: true,
                link: "wifi0", iface: "phy0-ap0", connectedSeconds: 950_400, signal: -64, rateMbps: 72,
                mdnsModel: "", services: ["hap"], homekit: 5,
                upnpVendor: "", upnpModel: "Yeelight Desk Lamp", upnpType: "", dhcpVendor: "",
                trafficWeight: 0.0025, rxShare: 0.65,
                liveRxBytes: 42_000_000, liveTxBytes: 22_000_000,
                lastRxRateBps: 1_800, lastTxRateBps: 950
            ),
            DeviceRecord(
                ip: "192.168.8.122", mac: "02:1a:2b:03:00:02", hostname: "robot-vacuum",
                alias: "Robot Vacuum", staticName: "", mdnsName: "Robot Vacuum",
                bypass: false, blocked: false, online: true,
                link: "wifi0", iface: "phy0-ap0", connectedSeconds: 734_200, signal: -68, rateMbps: 65,
                mdnsModel: "", services: ["miio"], homekit: nil,
                upnpVendor: "Roborock", upnpModel: "Roborock S8", upnpType: "", dhcpVendor: "",
                trafficWeight: 0.0030, rxShare: 0.60,
                liveRxBytes: 58_000_000, liveTxBytes: 38_000_000,
                lastRxRateBps: 2_400, lastTxRateBps: 1_600
            ),
            DeviceRecord(
                ip: "192.168.8.123", mac: "02:1a:2b:03:00:03", hostname: "brother-printer",
                alias: "Printer", staticName: "Printer", mdnsName: "Brother HL-L2350DW",
                bypass: false, blocked: false, online: true,
                link: "wifi0", iface: "phy0-ap0", connectedSeconds: 1_054_000, signal: -62, rateMbps: 144,
                mdnsModel: "HL-L2350DW", services: ["ipp", "printer"], homekit: nil,
                upnpVendor: "Brother", upnpModel: "HL-L2350DW", upnpType: "Printer", dhcpVendor: "",
                trafficWeight: 0.0025, rxShare: 0.72,
                liveRxBytes: 36_000_000, liveTxBytes: 14_000_000,
                lastRxRateBps: 1_100, lastTxRateBps: 450
            ),
            // Offline device
            DeviceRecord(
                ip: "192.168.8.115", mac: "02:1a:2b:02:00:05", hostname: "Nintendo-Switch",
                alias: "Nintendo Switch", staticName: "", mdnsName: "Nintendo Switch",
                bypass: false, blocked: false, online: false,
                link: "", iface: "", connectedSeconds: 0, signal: nil, rateMbps: nil,
                mdnsModel: "", services: [], homekit: nil,
                upnpVendor: "Nintendo", upnpModel: "Switch", upnpType: "", dhcpVendor: "",
                trafficWeight: 0.005, rxShare: 0.92,
                liveRxBytes: 0, liveTxBytes: 0,
                lastRxRateBps: 0, lastTxRateBps: 0
            ),
        ]

        self.staticLeases = [
            StaticLease(name: "Apple TV", mac: "02:1a:2b:01:00:01", ip: "192.168.8.101"),
            StaticLease(name: "PlayStation 5", mac: "02:1a:2b:01:00:02", ip: "192.168.8.102"),
            StaticLease(name: "Home NAS", mac: "02:1a:2b:01:00:03", ip: "192.168.8.103"),
            StaticLease(name: "Printer", mac: "02:1a:2b:03:00:03", ip: "192.168.8.123"),
        ]

        self.directDomains = ["bank.example", "local-tv.example", "gov-portal.example"]
        self.vpnDomains = ["streaming.example", "cloud-dev.example", "ai-tools.example"]
        self.builtinDomains = ["playstation.net", "sonyentertainmentnetwork.com"]
        self.zoneFiles = [
            "streaming": (target: "vpn", lines: ["198.51.100.0/26", "198.51.100.64/26"]),
        ]
        self.nameFiles = [
            "streaming": (target: "vpn", lines: ["stream.example", "cdn-video.example", "movies.example"]),
            "gaming-direct": (target: "direct", lines: ["psn-store.example", "game-updates.example"]),
        ]
        self.ruleSources = []

        self.dnsRU = ["77.88.8.8", "77.88.8.1"]
        self.dnsGlobal = ["1.1.1.1", "9.9.9.9"]
        self.dnsRedirect53 = true

        self.adblockEnabled = true
        self.adblockLists = [
            (index: 0, enabled: true, name: "oisd_small"),
            (index: 1, enabled: true, name: "hagezi_light"),
            (index: 2, enabled: false, name: "stevenblack"),
        ]

        self.installedPackages = [
            "kmod-amneziawg": "6.6.86+1.0.20250901-r1",
            "amneziawg-tools": "1.0.20250901-r1",
            "luci-proto-amneziawg": "25.12.0-r1",
            "adblock-fast": "1.2.4-r1",
            "dnsmasq-full": "2.91-r1",
        ]
        self.deviceLimits = [:]
        self.ifaceStateFile = [:]

        self.vpnCountersRx = [
            "awg_eu": 49_820_500_000,
            "wg_backup": 3_410_200_000,
        ]
        self.vpnCountersTx = [
            "awg_eu": 8_140_300_000,
            "wg_backup": 520_100_000,
        ]

        let initialUptime = self.bootOffsetSeconds
        self.liveStatsUptime = initialUptime

        // Seed initial interface state file rows matching live interfaces.
        for iface in self.interfaces {
            self.ifaceStateFile[iface.name] = Self.makeInterfaceStateRow(from: iface, now: now)
        }

        // Seed realistic command log history.
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        self.cmdLogLines = [
            "\(fmt.string(from: now.addingTimeInterval(-3600 * 14))) [boot] pilot.sh probe ok=1 active=awg_eu",
            "\(fmt.string(from: now.addingTimeInterval(-3600 * 6))) [ios] set-mode auto -> ok (active=awg_eu)",
            "\(fmt.string(from: now.addingTimeInterval(-3600 * 2))) [ios] set-bypass 192.168.8.102 on -> ok",
            "\(fmt.string(from: now.addingTimeInterval(-900))) [cron] probe ok=1 wan=ok awg_eu=34ms wg_backup=41ms",
        ]

        // Pre-populate 6 months (full 6 past months + current month) of realistic home traffic (~750–950 GB/mo).
        let (days, devDays) = Self.generateSixMonthHistory(now: now, devices: self.devices)
        self.dailyHistory = days
        self.deviceDailyHistory = devDays
    }

    // MARK: - 6-Month Synthetic Traffic Generator

    private static func generateSixMonthHistory(
        now: Date,
        devices: [DeviceRecord]
    ) -> ([DayTraffic], [String: [DeviceDayTraffic]]) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let todayStart = cal.startOfDay(for: now)
        let todayComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let currentHourFraction = Double(todayComps.hour ?? 12) + Double(todayComps.minute ?? 0) / 60.0

        // Start on the 1st day of the month 6 months ago so we have 6 full completed past months + current month.
        let currentMonthStart = cal.date(from: DateComponents(year: todayComps.year, month: todayComps.month, day: 1)) ?? todayStart
        let startDay = cal.date(byAdding: .month, value: -6, to: currentMonthStart) ?? cal.date(byAdding: .day, value: -185, to: todayStart)!

        // Deterministic PRNG (SplitMix64) so every day looks natural and stable across reads.
        var rngState: UInt64 = 0x52_50_44_45_4D_4F_37_38 // "RPDEMO78"
        func nextUnit() -> Double {
            rngState &+= 0x9E37_79B9_7F4A_7C15
            var z = rngState
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z >> 31)
            return Double(z >> 11) / Double(1 << 53)
        }

        // Cumulative diurnal share up to hour h in [0, 24]: quiet night (0..7), morning (7..12),
        // afternoon (12..18), evening streaming/gaming peak (18..24).
        func diurnalProgress(at hour: Double) -> Double {
            let h = min(max(hour, 0), 24)
            if h < 7 {
                return 0.04 + (h / 7.0) * 0.06
            } else if h < 12 {
                return 0.10 + ((h - 7.0) / 5.0) * 0.15
            } else if h < 18 {
                return 0.25 + ((h - 12.0) / 6.0) * 0.25
            } else {
                return 0.50 + ((h - 18.0) / 6.0) * 0.50
            }
        }

        var days: [DayTraffic] = []
        var byMAC: [String: [DeviceDayTraffic]] = [:]
        for d in devices { byMAC[d.mac.lowercased()] = [] }

        let gib = 1_073_741_824.0
        var cursor = startDay
        var dayIndex = 0
        while cursor <= todayStart && dayIndex < 260 {
            let c = cal.dateComponents([.year, .month, .day, .weekday], from: cursor)
            let year = c.year ?? 2026
            let month = c.month ?? 1
            let day = c.day ?? 1
            let weekday = c.weekday ?? 2 // 1=Sun, 7=Sat
            let isWeekend = (weekday == 1 || weekday == 7)
            let isToday = cal.isDate(cursor, inSameDayAs: todayStart)

            // Subtle monthly seasonality targeting ~760–940 GB/month (~25–30 GB/day average).
            let monthPhase = sin(Double(month) * 0.85 + 0.4) * 0.06
            let baseGB: Double = isWeekend
                ? (28.5 + nextUnit() * 8.5)    // 28.5..37 GB on weekends
                : (20.5 + nextUnit() * 7.5)    // 20.5..28 GB on weekdays
            // Occasional game download / NAS cloud sync spike (~7% of days).
            let spikeRoll = nextUnit()
            let spikeGB: Double = spikeRoll > 0.93 ? (8.0 + nextUnit() * 10.0) : 0.0

            var totalGB = (baseGB + spikeGB) * (1.0 + monthPhase)
            if isToday {
                totalGB *= diurnalProgress(at: currentHourFraction)
                totalGB = max(totalGB, 2.4)
            }

            let totalBytes = Int(totalGB * gib)
            let rxFraction = 0.84 + nextUnit() * 0.05 // ~84-89% download
            let wanRx = Int(Double(totalBytes) * rxFraction)
            let wanTx = max(1, totalBytes - wanRx)

            // VPN split: ~57-66% primary AWG, ~2-5% backup WG on occasional failover days.
            let primaryShare = 0.56 + nextUnit() * 0.10
            let backupShare = (nextUnit() > 0.78) ? (0.04 + nextUnit() * 0.05) : (0.008 + nextUnit() * 0.012)
            let pRx = Int(Double(wanRx) * primaryShare)
            let pTx = Int(Double(wanTx) * (primaryShare * 0.92))
            let bRx = Int(Double(wanRx) * backupShare)
            let bTx = Int(Double(wanTx) * (backupShare * 0.90))

            days.append(DayTraffic(
                year: year, month: month, day: day,
                wanRx: wanRx, wanTx: wanTx,
                primaryVpnRx: pRx, primaryVpnTx: pTx,
                backupVpnRx: bRx, backupVpnTx: bTx
            ))

            // Distribute across devices coherently with realistic per-device variance.
            var rawWeights: [Double] = []
            rawWeights.reserveCapacity(devices.count)
            for dev in devices {
                if isToday && !dev.online {
                    rawWeights.append(0)
                    continue
                }
                var w = dev.trafficWeight * (0.72 + nextUnit() * 0.56)
                if !dev.online && !isWeekend {
                    w *= 0.25
                }
                if isWeekend && (dev.hostname == "PlayStation-5" || dev.hostname == "Apple-TV") {
                    w *= 1.28
                }
                rawWeights.append(w)
            }
            let sumW = max(rawWeights.reduce(0, +), 0.0001)
            for (idx, dev) in devices.enumerated() {
                let share = rawWeights[idx] / sumW
                let devTotal = Double(totalBytes) * share
                let devRx = UInt64(max(0, devTotal * dev.rxShare))
                let devTx = UInt64(max(0, devTotal * (1.0 - dev.rxShare)))
                byMAC[dev.mac.lowercased(), default: []].append(DeviceDayTraffic(
                    year: year, month: month, day: day, rx: devRx, tx: devTx
                ))
            }

            guard let next = cal.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = cal.startOfDay(for: next)
            dayIndex += 1
        }

        return (days, byMAC)
    }

    // MARK: - Initial Live Chart Warmup

    /// Generates a 60-second history of realistic live `RatePoint` and per-device `DeviceRatePoint`
    /// samples so live speed/load charts are populated immediately on entering Demo Mode.
    func initialLiveChartSeed(now: Date = Date()) -> (
        rates: [RatePoint],
        deviceRates: [String: DeviceRate],
        deviceHistory: [String: [DeviceRatePoint]]
    ) {
        let count = 20
        let step: TimeInterval = 3
        var rates: [RatePoint] = []
        var devHist: [String: [DeviceRatePoint]] = [:]
        var latestDevRates: [String: DeviceRate] = [:]

        for i in 0..<count {
            let t = now.addingTimeInterval(-TimeInterval(count - 1 - i) * step)
            let phase = Double(i) * 0.42
            let wanDown = max(4.2, 34.0 + 18.0 * sin(phase) + 9.5 * cos(phase * 1.7 + 0.6))
            let wanUp = max(1.1, 7.2 + 3.4 * sin(phase * 0.8 + 0.4) + 1.8 * cos(phase * 1.9))

            let vpnFactor: Double
            if fullVPN {
                vpnFactor = 0.96
            } else if routingMode == .direct || activePath == "direct" || activePath == "wan" || !hasAliveVPN {
                vpnFactor = 0.0
            } else {
                vpnFactor = 0.62 + 0.06 * sin(phase * 0.6)
            }
            let vpnDown = wanDown * vpnFactor
            let vpnUp = wanUp * vpnFactor
            let directDown = TelemetryCoordinator.visibleDirectMbps(residual: max(0, wanDown - vpnDown), vpn: vpnDown)
            let directUp = TelemetryCoordinator.visibleDirectMbps(residual: max(0, wanUp - vpnUp), vpn: vpnUp)

            let cpu = min(92, max(6, 11.5 + wanDown * 0.18 + 3.0 * sin(phase * 0.9)))
            let mem = min(85, max(32, 39.2 + 1.6 * sin(phase * 0.35)))
            let load1 = max(0.12, 0.28 + wanDown * 0.006 + 0.06 * cos(phase))
            let tempC = 48 + Int((2.0 * sin(phase * 0.25) + (wanDown > 45 ? 2.0 : 0.0)).rounded())
            let conns = 218 + Int(34.0 * sin(phase * 0.5) + wanDown * 0.9)

            rates.append(RatePoint(
                time: t,
                segment: 0,
                speedKnown: true,
                vpnDown: vpnDown,
                vpnUp: vpnUp,
                directDown: directDown,
                directUp: directUp,
                cpuPercent: cpu,
                memUsedPercent: mem,
                load1: load1,
                tempC: tempC,
                conns: conns,
                measuredWanDown: wanDown,
                measuredWanUp: wanUp
            ))

            let totalDownBps = wanDown * 125_000.0
            let totalUpBps = wanUp * 125_000.0
            let activeWeight = max(devices.filter(\.online).reduce(0.0) { $0 + $1.trafficWeight }, 0.001)
            for dev in devices where dev.online {
                let share = dev.trafficWeight / activeWeight
                let jitter = 0.8 + 0.4 * sin(phase + Double(dev.ip.hashValue & 0xFF) * 0.13)
                let rxBps = max(120, totalDownBps * share * jitter)
                let txBps = max(60, totalUpBps * share * (1.2 - 0.2 * jitter))
                let key = dev.ip.isEmpty ? "mac:\(dev.mac.lowercased())" : dev.ip
                devHist[key, default: []].append(DeviceRatePoint(
                    timestamp: t, rxRate: rxBps, txRate: txBps, segment: 0
                ))
                if i == count - 1 {
                    let source = dev.link.hasPrefix("wifi") ? "wifi" : "port"
                    latestDevRates[key] = DeviceRate(
                        mac: dev.mac,
                        ip: dev.ip,
                        rxRate: rxBps,
                        txRate: txBps,
                        timestamp: t,
                        isStale: false,
                        source: source,
                        scope: "all",
                        isPartial: false,
                        accuracyReason: nil
                    )
                }
            }
        }

        return (rates, latestDevRates, devHist)
    }

    // MARK: - Command Dispatch (SSHClient Boundary)

    func execute(command: String, stdin: Data?) -> SSHResult {
        executedCommandsCount += 1
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Raw probe / connectivity check commands
        if trimmed == "exit 0" {
            return SSHResult(code: 0, out: "", err: "")
        }
        if trimmed == "echo up" {
            return SSHResult(code: 0, out: "up\n", err: "")
        }

        // 2. Helper deployment check & install
        if trimmed.contains("echo helper-current") {
            return SSHResult(code: 0, out: "helper-current\n", err: "")
        }
        if trimmed.contains("echo installed") {
            return SSHResult(code: 0, out: "installed\n", err: "")
        }

        // 3. Interface apply script (`PILOT_SKIP_RELOAD=1 ... iface-set <port> ...`)
        if trimmed.contains("PILOT_SKIP_RELOAD=1") && trimmed.contains("iface-set") {
            if let port = extractArg(after: "iface-set", in: trimmed) {
                return handleIfaceSet(port: port, stdin: stdin)
            }
            return SSHResult(code: 1, out: "", err: "missing interface name")
        }

        // 4. Raw key upload (`umask 077; mkdir -p /etc/vpnsplit/secrets && set -C && cat > <path> && echo ok`)
        if trimmed.contains("/etc/vpnsplit/secrets/") && trimmed.contains("cat >") {
            return handleKeyUpload(command: trimmed, stdin: stdin)
        }

        // 5. Helper subcommand invocation (`PILOT_CLIENT=... sh /etc/vpnsplit/pilot.sh <args...>`)
        let args = parseHelperArgs(from: trimmed)
        guard let sub = args.first else {
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let rest = Array(args.dropFirst())
        return dispatchHelper(subcommand: sub, args: rest, stdin: stdin)
    }

    private func dispatchHelper(subcommand: String, args: [String], stdin: Data?) -> SSHResult {
        switch subcommand {
        case "status":
            return SSHResult(code: 0, out: renderStatus(), err: "")
        case "health":
            return SSHResult(code: 0, out: renderHealth(), err: "")
        case "probe":
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "stats":
            return SSHResult(code: 0, out: renderStats(), err: "")
        case "client-rates":
            return SSHResult(code: 0, out: renderClientRates(), err: "")
        case "usage":
            return SSHResult(code: 0, out: renderUsage(), err: "")
        case "client-usage":
            let mac = (args.first ?? "").lowercased()
            return SSHResult(code: 0, out: renderClientUsage(mac: mac), err: "")
        case "settings":
            return SSHResult(code: 0, out: renderSettings(), err: "")
        case "caps":
            return SSHResult(code: 0, out: renderCaps(), err: "")
        case "devices":
            return SSHResult(code: 0, out: renderDevices(), err: "")
        case "device-info":
            return SSHResult(code: 0, out: renderDeviceInfo(), err: "")
        case "clients-json":
            return SSHResult(code: 0, out: renderClientsJSON(), err: "")
        case "domains":
            return SSHResult(code: 0, out: renderDomains(), err: "")
        case "dns":
            return SSHResult(code: 0, out: renderDNS(), err: "")
        case "leases":
            return SSHResult(code: 0, out: renderLeases(), err: "")
        case "adblock":
            return SSHResult(code: 0, out: renderAdblock(), err: "")
        case "wifi-air":
            return SSHResult(code: 0, out: renderWiFiAir(), err: "")
        case "wifi-scan":
            return handleWiFiScan(args: args)
        case "keys":
            return SSHResult(code: 0, out: renderKeys(), err: "")
        case "cmdlog":
            return SSHResult(code: 0, out: cmdLogLines.joined(separator: "\n") + (cmdLogLines.isEmpty ? "" : "\n"), err: "")
        case "cmdlog-clear":
            cmdLogLines.removeAll()
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "ctl-list":
            return SSHResult(code: 0, out: renderLimits(), err: "")
        case "ctl-set":
            return handleCtlSet(args: args, stdin: stdin)
        case "ctl-tick", "ctl-clear":
            if subcommand == "ctl-clear" { deviceLimits.removeAll() }
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "pkg-status":
            return SSHResult(code: 0, out: renderPackages(), err: "")
        case "pkg-add":
            return handlePkgAdd(packages: args)
        case "dnsmasq-install":
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "iface-list":
            return SSHResult(code: 0, out: renderIfaceList(), err: "")
        case "iface-create-options":
            return SSHResult(code: 0, out: renderIfaceCreateOptions(), err: "")
        case "iface-up":
            return handleIfaceToggle(name: args.first ?? "", up: true)
        case "iface-down":
            return handleIfaceToggle(name: args.first ?? "", up: false)
        case "iface-delete":
            return handleIfaceDelete(name: args.first ?? "")
        case "iface-set":
            return handleIfaceSet(port: args.first ?? "", stdin: stdin)
        case "iface-live":
            return handleIfaceLive(port: args.first ?? "")
        case "iface-state":
            return handleIfaceState(args: args, stdin: stdin)
        case "network-restart":
            appendLog("network-restart -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "set-mode":
            return handleSetMode(arg: args.first ?? "auto")
        case "apply-key":
            return handleApplyKey(args: args)
        case "export-key":
            return handleExportKey(args: args)
        case "delete-key":
            return handleDeleteKey(file: args.first ?? "")
        case "detach-key":
            return handleDetachKey(iface: args.first ?? "")
        case "restart-vpn":
            return handleRestartVPN(iface: args.first ?? "")
        case "set-wifi":
            return handleSetWiFi(radioArg: args.first ?? "0", stdin: stdin)
        case "restart-wifi":
            appendLog("restart-wifi -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "set-domains":
            return handleSetDomains(stdin: stdin)
        case "zone-put":
            return handleZonePut(args: args, stdin: stdin)
        case "zone-del":
            return handleZoneDel(name: args.first ?? "")
        case "zone-lines":
            return handleZoneLines(name: args.first ?? "")
        case "name-put":
            return handleNamePut(args: args, stdin: stdin)
        case "name-del":
            return handleNameDel(name: args.first ?? "")
        case "name-lines":
            return handleNameLines(name: args.first ?? "")
        case "set-dns":
            return handleSetDNS(stdin: stdin)
        case "set-adblock":
            return handleSetAdblock(args: args, stdin: stdin)
        case "set-bypass":
            return handleSetBypass(args: args)
        case "set-block":
            return handleSetBlock(args: args)
        case "migrate-block":
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "set-alias":
            return handleSetAlias(args: args)
        case "set-name":
            return handleSetName(args: args)
        case "delete-lease":
            return handleDeleteLease(mac: args.first ?? "")
        case "forget-device":
            return handleForgetDevice(args: args)
        case "set-dhcp":
            return handleSetDHCP(args: args)
        case "set-upnp":
            upnpEnabled = (args.first == "on")
            appendLog("set-upnp \(upnpEnabled ? "on" : "off") -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "set-hostname":
            let next = (args.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !next.isEmpty { hostname = next }
            appendLog("set-hostname \(hostname) -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "set-timezone":
            if args.count >= 2 {
                zonename = args[0]
                timezone = args[1]
            }
            appendLog("set-timezone \(zonename) -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "set-leds":
            ledsOn = (args.first == "on")
            appendLog("set-leds \(ledsOn ? "on" : "off") -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "set-reboot-schedule":
            return handleSetRebootSchedule(args: args)
        case "set-password":
            appendLog("set-password args=(hidden) -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "set-self-model":
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "set-vendor-hook":
            vendorHook = (args.first == "on")
            appendLog("set-vendor-hook \(vendorHook ? "on" : "off") -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "backup":
            return handleBackup()
        case "reboot":
            return handleReboot()
        case "diag":
            return handleDiag(args: args)
        case "safe-arm":
            return handleSafeArm(args: args, stdin: stdin)
        case "safe-status":
            return SSHResult(code: 0, out: renderSafeStatus(), err: "")
        case "safe-confirm":
            return handleSafeConfirm()
        case "safe-rollback":
            return handleSafeRollback()
        case "upgrade-scripts":
            appendLog("upgrade-scripts -> ok")
            return SSHResult(code: 0, out: "upgraded=0\ncustom_scripts=\ncustom_scripts_sig=\n", err: "")
        case "xray-hwid":
            return SSHResult(code: 0, out: "hwid=RP-****-MT6000\n", err: "")
        case "xray-ua-get":
            return SSHResult(code: 0, out: "ua=\(xrayUserAgent)\n", err: "")
        case "xray-ua-set":
            let nextUA = String(decoding: stdin ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            xrayUserAgent = nextUA.isEmpty ? XraySubscriptionFetch.defaultUserAgent : nextUA
            appendLog("xray-ua-set args=(hidden) -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "xray-check":
            return SSHResult(code: 0, out: "ok=1\nissues=\n", err: "")
        case "xray-setup", "xray-apply", "xray-stop":
            appendLog("\(subcommand) args=(hidden) -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        case "xray-fetch":
            return SSHResult(code: 1, out: "", err: "В демо-режиме загрузка внешней подписки отключена.")
        default:
            appendLog("\(subcommand) -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
    }

    // MARK: - Helpers & Derived Runtime Values

    private var currentUptimeSeconds: Int {
        max(1, Int(bootOffsetSeconds + Date().timeIntervalSince(createdAt)))
    }

    private var hasAliveVPN: Bool {
        vpns.contains { $0.present && $0.probeOK }
    }

    private var currentActivePath: String {
        if routingMode == .direct || forcedMode == "direct" || forcedMode == "wan" {
            return "direct"
        }
        if !forcedMode.isEmpty, let forced = vpns.first(where: { $0.name == forcedMode && $0.present }) {
            return forced.name
        }
        if let current = vpns.first(where: { $0.name == activePath && $0.present && $0.probeOK }) {
            return current.name
        }
        if let firstUp = vpns.first(where: { $0.present && $0.probeOK }) {
            return firstUp.name
        }
        return "direct"
    }

    private var currentExitIP: String {
        let path = currentActivePath
        if path == "direct" || path == "wan" {
            return "203.0.113.10"
        }
        if let vpn = vpns.first(where: { $0.name == path }) {
            let hostPart = vpn.endpoint.split(separator: ":").first.map(String.init) ?? ""
            if !hostPart.isEmpty { return hostPart }
        }
        return "198.51.100.42"
    }

    private var currentDNSMode: String {
        let path = currentActivePath
        if path == "direct" || path == "wan" { return "direct" }
        if fullVPN { return "full" }
        return "tunnel"
    }

    private func appendLog(_ text: String) {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        cmdLogLines.append("\(fmt.string(from: Date())) [demo] \(text)")
        if cmdLogLines.count > 400 {
            cmdLogLines.removeFirst(cmdLogLines.count - 400)
        }
    }

    private func makeSnapshot() -> StateSnapshot {
        StateSnapshot(
            hostname: hostname,
            zonename: zonename,
            timezone: timezone,
            lanIP: lanIP,
            dhcpStart: dhcpStart,
            dhcpLimit: dhcpLimit,
            dhcpLease: dhcpLease,
            upnpEnabled: upnpEnabled,
            ledsOn: ledsOn,
            rebootSchedule: rebootSchedule,
            routingMode: routingMode,
            activePath: activePath,
            forcedMode: forcedMode,
            fullVPN: fullVPN,
            interfaces: interfaces,
            vpns: vpns,
            savedKeys: savedKeys,
            radios: radios,
            devices: devices,
            staticLeases: staticLeases,
            directDomains: directDomains,
            vpnDomains: vpnDomains,
            builtinDomains: builtinDomains,
            zoneFiles: zoneFiles,
            nameFiles: nameFiles,
            ruleSources: ruleSources,
            dnsRU: dnsRU,
            dnsGlobal: dnsGlobal,
            dnsRedirect53: dnsRedirect53,
            adblockEnabled: adblockEnabled,
            adblockLists: adblockLists,
            installedPackages: installedPackages,
            deviceLimits: deviceLimits,
            vendorHook: vendorHook,
            ifaceStateFile: ifaceStateFile
        )
    }

    private func restoreSnapshot(_ s: StateSnapshot) {
        hostname = s.hostname
        zonename = s.zonename
        timezone = s.timezone
        lanIP = s.lanIP
        dhcpStart = s.dhcpStart
        dhcpLimit = s.dhcpLimit
        dhcpLease = s.dhcpLease
        upnpEnabled = s.upnpEnabled
        ledsOn = s.ledsOn
        rebootSchedule = s.rebootSchedule
        routingMode = s.routingMode
        activePath = s.activePath
        forcedMode = s.forcedMode
        fullVPN = s.fullVPN
        interfaces = s.interfaces
        vpns = s.vpns
        savedKeys = s.savedKeys
        radios = s.radios
        devices = s.devices
        staticLeases = s.staticLeases
        directDomains = s.directDomains
        vpnDomains = s.vpnDomains
        builtinDomains = s.builtinDomains
        zoneFiles = s.zoneFiles
        nameFiles = s.nameFiles
        ruleSources = s.ruleSources
        dnsRU = s.dnsRU
        dnsGlobal = s.dnsGlobal
        dnsRedirect53 = s.dnsRedirect53
        adblockEnabled = s.adblockEnabled
        adblockLists = s.adblockLists
        installedPackages = s.installedPackages
        deviceLimits = s.deviceLimits
        vendorHook = s.vendorHook
        ifaceStateFile = s.ifaceStateFile
    }

    // MARK: - Core Renderers (`status`, `health`, `stats`, `usage`, `client-usage`, `settings`, `caps`)

    private func renderHealth() -> String {
        let now = Int(Date().timeIntervalSince1970)
        let path = currentActivePath
        let tempMC = 48_500 + Int(sin(Double(now) / 17.0) * 1_800)
        let memAvail = 632_000 + Int(cos(Double(now) / 23.0) * 14_000)
        let vpnNames = vpns.map(\.name).joined(separator: " ")

        var lines: [String] = [
            "hostname=\(hostname)",
            "uptime_s=\(currentUptimeSeconds)",
            "mem_avail_kb=\(memAvail)",
            "temp_mc=\(tempMC)",
            "state=\(path)",
            "force=\(forcedMode)",
            "full=\(fullVPN ? 1 : 0)",
            "default_dev=\(path == "direct" ? "wan" : path)",
            "watchdog=1",
            "zapret=0",
            "zapret_installed=0",
            "cron=1",
            "wan_dev=wan",
            "wan_gw=203.0.113.1",
            "probe_age=4",
            "probe_mtime=\(now - 4)",
            "probe_gw=1",
            "probe_ru=1",
            "ru_probe=1",
            "probe_ru_addr=203.0.113.1",
            "wan_state=ok",
            "vpns=\(vpnNames)",
            "probe_vpn=\(path == "direct" ? (vpns.first?.name ?? "") : path)",
            "probe_vpn_ok=\(hasAliveVPN ? 1 : 0)",
            "exit_ip=\(currentExitIP)",
            "custom_scripts=",
            "custom_scripts_sig=",
            "domain_rules_disabled=0",
        ]

        var dnsTokens: [String] = []
        if currentDNSMode == "tunnel" {
            for r in dnsRU { dnsTokens.append("/direct/\(r)") }
            dnsTokens.append(contentsOf: dnsGlobal)
        } else if currentDNSMode == "full" {
            dnsTokens.append(contentsOf: dnsGlobal)
        } else {
            dnsTokens.append(contentsOf: dnsRU)
        }
        lines.append("dns=\(dnsTokens.joined(separator: " "))")

        for v in vpns {
            let hsAge = v.present ? ((now + v.handshakeOffsetSeconds) % 115 + 4) : -1
            lines.append("\(v.name)_type=\(v.type.rawValue)")
            lines.append("\(v.name)_dev=\(v.name)")
            lines.append("\(v.name)_present=\(v.present ? 1 : 0)")
            lines.append("\(v.name)_endpoint=\(v.endpoint)")
            lines.append("\(v.name)_addr=\(v.address)")
            lines.append("\(v.name)_peer_pk=\(v.peerPublicKey)")
            lines.append("\(v.name)_hs_age=\(hsAge)")
            lines.append("\(v.name)_ping_ms=\(v.present ? v.pingMs + (now % 5) - 2 : -1)")
            lines.append("\(v.name)_probe=\(v.present && v.probeOK ? 1 : 0)")
            lines.append("probe_\(v.name)_ok=\(v.present && v.probeOK ? 1 : 0)")
            lines.append("\(v.name)_rx=\(Format.bytes(v.rxBytes))")
            lines.append("\(v.name)_tx=\(Format.bytes(v.txBytes))")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func renderStatus() -> String {
        renderHealth()
    }

    private func renderStats() -> String {
        let now = Date()
        let elapsedWall = now.timeIntervalSince(lastStatsTickAt)
        // Always step by at least 1.0 s on explicit rapid calls (e.g. unit tests) so deltas are non-zero.
        let dt = statsTickCount == 0 ? 3.0 : max(1.0, min(elapsedWall, 15.0))
        lastStatsTickAt = now
        statsTickCount += 1
        liveStatsUptime += dt

        let phase = Double(statsTickCount) * 0.45 + now.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600) * 0.02
        let wanDownMbps = max(6.0, 36.0 + 19.0 * sin(phase) + 11.0 * cos(phase * 1.6 + 0.5))
        let wanUpMbps = max(1.5, 7.8 + 3.6 * sin(phase * 0.85 + 0.3) + 2.0 * cos(phase * 1.8))

        let wanRxDelta = Int(wanDownMbps * 125_000.0 * dt)
        let wanTxDelta = Int(wanUpMbps * 125_000.0 * dt)
        wanCounterRx += wanRxDelta
        wanCounterTx += wanTxDelta

        let path = currentActivePath
        let vpnFactor: Double
        if fullVPN && path != "direct" {
            vpnFactor = 0.96
        } else if path == "direct" || path == "wan" || !hasAliveVPN {
            vpnFactor = 0.0
        } else {
            vpnFactor = 0.63 + 0.05 * sin(phase * 0.7)
        }

        let vpnRxDelta = Int(Double(wanRxDelta) * vpnFactor)
        let vpnTxDelta = Int(Double(wanTxDelta) * vpnFactor)
        if path != "direct" && path != "wan" {
            vpnCountersRx[path, default: 10_000_000] += vpnRxDelta
            vpnCountersTx[path, default: 2_000_000] += vpnTxDelta
            if let idx = vpns.firstIndex(where: { $0.name == path }) {
                vpns[idx].rxBytes += UInt64(max(0, vpnRxDelta))
                vpns[idx].txBytes += UInt64(max(0, vpnTxDelta))
            }
            if let idx = interfaces.firstIndex(where: { $0.name == path }) {
                interfaces[idx].rxBytes += UInt64(max(0, vpnRxDelta))
                interfaces[idx].txBytes += UInt64(max(0, vpnTxDelta))
            }
        }
        if let wanIdx = interfaces.firstIndex(where: { $0.name == "wan" }) {
            interfaces[wanIdx].rxBytes += UInt64(max(0, wanRxDelta))
            interfaces[wanIdx].txBytes += UInt64(max(0, wanTxDelta))
        }

        // Advance today's daily usage bar so total consumption visibly grows in real time.
        if !dailyHistory.isEmpty {
            let lastIdx = dailyHistory.count - 1
            dailyHistory[lastIdx].wanRx += wanRxDelta
            dailyHistory[lastIdx].wanTx += wanTxDelta
            if path == vpns.first?.name {
                dailyHistory[lastIdx].primaryVpnRx += vpnRxDelta
                dailyHistory[lastIdx].primaryVpnTx += vpnTxDelta
            } else if path != "direct" && path != "wan" {
                dailyHistory[lastIdx].backupVpnRx += vpnRxDelta
                dailyHistory[lastIdx].backupVpnTx += vpnTxDelta
            }
        }

        // Distribute live deltas across online devices and grow each device's daily ledger.
        let activeWeight = max(devices.filter(\.online).reduce(0.0) { $0 + $1.trafficWeight }, 0.001)
        var busiestWiFiMAC = ""
        var busiestWiFiDelta = 0
        var busiestWiFiRx = 0
        var busiestWiFiTx = 0

        for idx in devices.indices where devices[idx].online && !devices[idx].blocked {
            let share = devices[idx].trafficWeight / activeWeight
            let jitter = 0.82 + 0.36 * sin(phase + Double(idx) * 1.1)
            let devRxDelta = max(180, Int(Double(wanRxDelta) * share * jitter))
            let devTxDelta = max(90, Int(Double(wanTxDelta) * share * (1.15 - 0.15 * jitter)))
            devices[idx].liveRxBytes += devRxDelta
            devices[idx].liveTxBytes += devTxDelta
            devices[idx].lastRxRateBps = Double(devRxDelta) / dt
            devices[idx].lastTxRateBps = Double(devTxDelta) / dt
            devices[idx].connectedSeconds += Int(dt.rounded())

            let mac = devices[idx].mac.lowercased()
            if var hist = deviceDailyHistory[mac], !hist.isEmpty {
                hist[hist.count - 1].rx += UInt64(devRxDelta)
                hist[hist.count - 1].tx += UInt64(devTxDelta)
                deviceDailyHistory[mac] = hist
            }

            if devices[idx].link.hasPrefix("wifi") {
                let dTotal = devRxDelta + devTxDelta
                if dTotal > busiestWiFiDelta {
                    busiestWiFiDelta = dTotal
                    busiestWiFiMAC = mac
                    busiestWiFiRx = devRxDelta
                    busiestWiFiTx = devTxDelta
                }
            }
        }

        // Advance CPU jiffies to reflect ~10-25% realistic Flint 2 load.
        let targetCPU = min(0.65, max(0.07, 0.11 + wanDownMbps * 0.002 + 0.03 * sin(phase * 0.9)))
        let totalTickStep = Int(400.0 * dt)
        let busyStep = max(1, Int(Double(totalTickStep) * targetCPU))
        let idleStep = max(1, totalTickStep - busyStep)
        cpuBusyTicks += busyStep
        cpuIdleTicks += idleStep

        let load1 = String(format: "%.2f %.2f %.2f", max(0.14, 0.26 + wanDownMbps * 0.0055), 0.34, 0.31)
        let memAvailKB = 630_000 + Int(cos(phase * 0.4) * 14_000)
        let tempMC = 48_500 + Int(sin(phase * 0.3) * 2_000) + (wanDownMbps > 45 ? 1_200 : 0)
        let conns = 224 + Int(32.0 * sin(phase * 0.5) + wanDownMbps * 0.85)

        var lines: [String] = [
            "ts=\(Int(now.timeIntervalSince1970))",
            String(format: "uptime_s=%.2f", liveStatsUptime),
            "load=\(load1)",
            "cpu_busy=\(cpuBusyTicks)",
            "cpu_idle=\(cpuIdleTicks)",
            "mem_total_kb=1048576",
            "mem_avail_kb=\(memAvailKB)",
            "temp_mc=\(tempMC)",
            "conns=\(conns)",
            "state=\(path)",
            "wan_dev=wan",
            "if_wan_rx=\(wanCounterRx)",
            "if_wan_tx=\(wanCounterTx)",
        ]

        for v in vpns {
            let rx = vpnCountersRx[v.name] ?? Int(min(v.rxBytes, UInt64(Int.max / 2)))
            let tx = vpnCountersTx[v.name] ?? Int(min(v.txBytes, UInt64(Int.max / 2)))
            lines.append("if_\(v.name)_rx=\(rx)")
            lines.append("if_\(v.name)_tx=\(tx)")
        }

        if !busiestWiFiMAC.isEmpty {
            lines.append("wifi_busy_mac=\(busiestWiFiMAC)")
            lines.append("wifi_busy_rx=\(busiestWiFiRx)")
            lines.append("wifi_busy_tx=\(busiestWiFiTx)")
        }

        for dev in devices where dev.online {
            let mac = dev.mac.lowercased()
            let src = dev.link.hasPrefix("wifi") ? "W" : "E:\(dev.link.isEmpty ? "lan1" : dev.link)"
            lines.append("dev_counter=\(mac)|\(dev.liveRxBytes)|\(dev.liveTxBytes)|\(src)")
            lines.append("dev_meta=\(mac)|all|0|none|\(dev.connectedSeconds)")
            if dev.link.hasPrefix("wifi") {
                lines.append("dev_wconn=\(mac)|\(dev.connectedSeconds)")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func renderClientRates() -> String {
        let now = Date().timeIntervalSince1970
        let entries: [ClientRatesResponse.Entry] = devices.filter(\.online).map { dev in
            ClientRatesResponse.Entry(
                mac: dev.mac.lowercased(),
                ip: dev.ip,
                rx_bytes: dev.liveRxBytes,
                tx_bytes: dev.liveTxBytes,
                rx_rate: dev.blocked ? 0 : dev.lastRxRateBps,
                tx_rate: dev.blocked ? 0 : dev.lastTxRateBps,
                source: dev.link.hasPrefix("wifi") ? "wifi" : "port",
                scope: "all",
                partial: false,
                accuracy_reason: nil
            )
        }
        let resp = ClientRatesResponse(timestamp: now, rates: entries)
        guard let data = try? JSONEncoder().encode(resp) else { return "{\"timestamp\":0,\"rates\":[]}\n" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private func renderUsage() -> String {
        let primaryName = vpns.first?.name ?? "awg_eu"
        let backupName = vpns.count > 1 ? vpns[1].name : "wg_backup"

        // Aggregate monthly buckets from full 6-month daily history.
        struct MonthKey: Hashable, Comparable {
            let year: Int
            let month: Int
            static func < (lhs: Self, rhs: Self) -> Bool {
                lhs.year != rhs.year ? lhs.year < rhs.year : lhs.month < rhs.month
            }
        }
        struct MonthAgg {
            var wanRx = 0, wanTx = 0
            var pRx = 0, pTx = 0
            var bRx = 0, bTx = 0
        }

        var monthlyMap: [MonthKey: MonthAgg] = [:]
        var totalWanRx = 0, totalWanTx = 0
        var totalPRx = 0, totalPTx = 0
        var totalBRx = 0, totalBTx = 0

        for d in dailyHistory {
            let mk = MonthKey(year: d.year, month: d.month)
            var agg = monthlyMap[mk] ?? MonthAgg()
            agg.wanRx += d.wanRx; agg.wanTx += d.wanTx
            agg.pRx += d.primaryVpnRx; agg.pTx += d.primaryVpnTx
            agg.bRx += d.backupVpnRx; agg.bTx += d.backupVpnTx
            monthlyMap[mk] = agg

            totalWanRx += d.wanRx; totalWanTx += d.wanTx
            totalPRx += d.primaryVpnRx; totalPTx += d.primaryVpnTx
            totalBRx += d.backupVpnRx; totalBTx += d.backupVpnTx
        }

        let sortedMonths = monthlyMap.keys.sorted()

        func encodeVNStat(daily: Bool) -> String {
            func ifaceObj(
                name: String,
                totalRx: Int,
                totalTx: Int,
                dayRows: [[String: Any]]? = nil,
                monthRows: [[String: Any]]? = nil
            ) -> [String: Any] {
                var traffic: [String: Any] = [
                    "total": ["rx": totalRx, "tx": totalTx],
                ]
                if let dayRows { traffic["day"] = dayRows }
                if let monthRows { traffic["month"] = monthRows }
                return ["name": name, "traffic": traffic]
            }

            let ifaces: [[String: Any]]
            if daily {
                let wanDays = dailyHistory.map { d -> [String: Any] in
                    ["date": ["year": d.year, "month": d.month, "day": d.day], "rx": d.wanRx, "tx": d.wanTx]
                }
                let pDays = dailyHistory.map { d -> [String: Any] in
                    ["date": ["year": d.year, "month": d.month, "day": d.day], "rx": d.primaryVpnRx, "tx": d.primaryVpnTx]
                }
                let bDays = dailyHistory.map { d -> [String: Any] in
                    ["date": ["year": d.year, "month": d.month, "day": d.day], "rx": d.backupVpnRx, "tx": d.backupVpnTx]
                }
                ifaces = [
                    ifaceObj(name: "wan", totalRx: totalWanRx, totalTx: totalWanTx, dayRows: wanDays),
                    ifaceObj(name: primaryName, totalRx: totalPRx, totalTx: totalPTx, dayRows: pDays),
                    ifaceObj(name: backupName, totalRx: totalBRx, totalTx: totalBTx, dayRows: bDays),
                ]
            } else {
                let wanMonths = sortedMonths.map { mk -> [String: Any] in
                    let a = monthlyMap[mk]!
                    return ["date": ["year": mk.year, "month": mk.month], "rx": a.wanRx, "tx": a.wanTx]
                }
                let pMonths = sortedMonths.map { mk -> [String: Any] in
                    let a = monthlyMap[mk]!
                    return ["date": ["year": mk.year, "month": mk.month], "rx": a.pRx, "tx": a.pTx]
                }
                let bMonths = sortedMonths.map { mk -> [String: Any] in
                    let a = monthlyMap[mk]!
                    return ["date": ["year": mk.year, "month": mk.month], "rx": a.bRx, "tx": a.bTx]
                }
                ifaces = [
                    ifaceObj(name: "wan", totalRx: totalWanRx, totalTx: totalWanTx, monthRows: wanMonths),
                    ifaceObj(name: primaryName, totalRx: totalPRx, totalTx: totalPTx, monthRows: pMonths),
                    ifaceObj(name: backupName, totalRx: totalBRx, totalTx: totalBTx, monthRows: bMonths),
                ]
            }

            let root: [String: Any] = ["interfaces": ifaces]
            guard let data = try? JSONSerialization.data(withJSONObject: root) else { return "{}" }
            return String(decoding: data, as: UTF8.self)
        }

        return encodeVNStat(daily: true) + "\n---\n" + encodeVNStat(daily: false) + "\n"
    }

    private func renderClientUsage(mac rawMAC: String) -> String {
        let mac = rawMAC.lowercased()
        let device = devices.first { $0.mac.lowercased() == mac }
        let hist = deviceDailyHistory[mac] ?? []

        let todayDay = hist.last
        let dayString = todayDay.map { String(format: "%04d%02d%02d", $0.year, $0.month, $0.day) } ?? {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd"
            return f.string(from: Date())
        }()

        let dayPoints: [[String: Any]] = hist.map { pt in
            [
                "day": String(format: "%04d%02d%02d", pt.year, pt.month, pt.day),
                "rx_total": pt.rx,
                "tx_total": pt.tx,
            ]
        }

        // Aggregate 6+ months per device.
        var byMonth: [String: (rx: UInt64, tx: UInt64)] = [:]
        var monthOrder: [String] = []
        for pt in hist {
            let key = String(format: "%04d%02d", pt.year, pt.month)
            if byMonth[key] == nil { monthOrder.append(key) }
            let cur = byMonth[key] ?? (0, 0)
            byMonth[key] = (cur.rx + pt.rx, cur.tx + pt.tx)
        }
        let monthPoints: [[String: Any]] = monthOrder.map { key in
            let v = byMonth[key] ?? (0, 0)
            return [
                "month": key,
                "ip": device?.ip ?? "",
                "rx_total": v.rx,
                "tx_total": v.tx,
            ]
        }

        let isWired = device.map { !$0.link.isEmpty && !$0.link.hasPrefix("wifi") } ?? false
        let payload: [String: Any] = [
            "day": dayString,
            "mac": mac,
            "updated_at": Int(Date().timeIntervalSince1970),
            "rx_total": todayDay?.rx ?? 0,
            "tx_total": todayDay?.tx ?? 0,
            "wired": isWired,
            "partial": false,
            "source": isWired ? "port" : "wifi",
            "scope": "all",
            "history": dayPoints,
            "monthly": monthPoints,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return "{}\n" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private func renderSettings() -> String {
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.dateFormat = "HH:mm"
        let routerTime = timeFmt.string(from: Date())
        let rebootStr: String
        if rebootSchedule.enabled {
            let dow = rebootSchedule.weekday.map(String.init) ?? "*"
            rebootStr = "\(rebootSchedule.minute) \(rebootSchedule.hour) \(dow)"
        } else {
            rebootStr = ""
        }

        var lines: [String] = [
            "mode=\(routingMode.rawValue)",
            "password=1",
            "ssh_port=22",
            "hostname=\(hostname)",
            "zonename=\(zonename)",
            "timezone=\(timezone)",
            "router_time=\(routerTime)",
            "lan_ip=\(lanIP)",
            "dhcp_start=\(dhcpStart)",
            "dhcp_limit=\(dhcpLimit)",
            "dhcp_lease=\(dhcpLease)",
            "watchdog_enabled=1",
            "watchdog_running=1",
            "upnp_installed=1",
            "upnp=\(upnpEnabled ? 1 : 0)",
            "leds=\(ledsOn ? 1 : 0)",
            "wd_INTERVAL=20",
            "wd_FAILS_NEEDED=3",
            "wd_OK_NEEDED=3",
            "reboot_cron=\(rebootStr)",
            "zapret_installed=0",
            "rule_sources_supported=1",
        ]

        for r in radios {
            let clientCount = r.on ? devices.filter { $0.online && $0.link == "wifi\(r.id)" }.count : 0
            let chNum = Int(r.channel) ?? (r.band == "2g" ? 6 : 36)
            let freq = WiFiAir.frequency(chNum, band: r.band)
            lines.append("wifi\(r.id)_on=\(r.on ? 1 : 0)")
            lines.append("wifi\(r.id)_band=\(r.band)")
            lines.append("wifi\(r.id)_channel=\(r.channel)")
            lines.append("wifi\(r.id)_ssid=\(r.ssid)")
            lines.append("wifi\(r.id)_key=\(r.key)")
            lines.append("wifi\(r.id)_enc=\(r.encryption)")
            lines.append("wifi\(r.id)_clients=\(clientCount)")
            lines.append("wifi\(r.id)_htmode=\(r.htmode)")
            lines.append("wifi\(r.id)_hidden=\(r.hidden ? 1 : 0)")
            lines.append("wifi\(r.id)_txpower=\(r.txpower)")
            lines.append("wifi\(r.id)_country=\(r.country)")
            lines.append("wifi\(r.id)_wmm=\(r.wmm ? 1 : 0)")
            lines.append("wifi\(r.id)_isolate=\(r.isolate ? 1 : 0)")
            lines.append("wifi\(r.id)_macfilter=\(r.macfilter)")
            lines.append("wifi\(r.id)_maclist=\(r.maclist.joined(separator: " "))")
            lines.append("wifi\(r.id)_ieee80211r=\(r.ieee80211r ? 1 : 0)")
            lines.append("wifi\(r.id)_ieee80211k=\(r.ieee80211k ? 1 : 0)")
            lines.append("wifi\(r.id)_bss_transition=\(r.bssTransition ? 1 : 0)")
            lines.append("wifi\(r.id)_mobility_domain=\(r.mobilityDomain)")
            lines.append("wifi\(r.id)_ft_over_ds=\(r.ftOverDS ? 1 : 0)")
            lines.append("wifi\(r.id)_ft_psk_generate_local=\(r.ftPSKGenerateLocal ? 1 : 0)")
            lines.append("wifi\(r.id)_ieee80211w=\(r.ieee80211w)")
            lines.append("wifi\(r.id)_disassoc_low_ack=\(r.disassocLowAck ? 1 : 0)")
            lines.append("wifi\(r.id)_mcast_to_ucast=\(r.multicastToUnicast ? 1 : 0)")
            lines.append("wifi\(r.id)_noscan=\(r.noscan ? 1 : 0)")
            lines.append("wifi\(r.id)_live_txpower=\(r.txpower)")
            lines.append("wifi\(r.id)_live_mode=\(r.liveMode)")
            lines.append("wifi\(r.id)_live_freq=\(freq)")
            lines.append("wifi\(r.id)_live_noise=\(r.liveNoise)")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func renderCaps() -> String {
        var lines: [String] = [
            "caps_key=demo-gl-mt6000-2512",
            "model=\(DemoMode.routerModel)",
            "firmware=\(DemoMode.defaultFirmware)",
            "kernel=6.6.86",
            "overlay_kb=7340032 268435",
            "mem_total_kb=1048576",
            "zapret_installed=0",
            "rule_sources_supported=1",
        ]
        for r in radios {
            lines.append("wifi\(r.id)_htmodes=\(r.htmodes.joined(separator: " "))")
            lines.append("wifi\(r.id)_channels=\(r.channels.joined(separator: " "))")
            lines.append("wifi\(r.id)_dfs_channels=\(r.dfsChannels.joined(separator: " "))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Devices, Leases, Limits

    private func renderDevices() -> String {
        var lines: [String] = [
            "port|lan1|1000",
            "port|lan2|1000",
            "port|lan3|2500",
            "port|lan4|2500",
        ]
        for d in devices {
            let radioOff: Bool = {
                if d.link == "wifi0" { return !(radios.first(where: { $0.id == 0 })?.on ?? true) }
                if d.link == "wifi1" { return !(radios.first(where: { $0.id == 1 })?.on ?? true) }
                return false
            }()
            let effectiveOnline = d.online && !radioOff
            let fields: [String] = [
                d.ip,
                d.mac,
                d.hostname,
                d.bypass ? "1" : "0",
                d.blocked ? "1" : "0",
                effectiveOnline ? "1" : "0",
                d.alias,
                d.staticName,
                d.mdnsName,
                effectiveOnline ? d.link : "",
                effectiveOnline ? String(d.connectedSeconds) : "",
                effectiveOnline ? (d.signal.map(String.init) ?? "") : "",
                d.blocked ? "mac" : "",
                effectiveOnline ? d.iface : "",
                effectiveOnline ? (d.rateMbps.map(String.init) ?? "") : "",
            ]
            lines.append(fields.joined(separator: "|"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func renderDeviceInfo() -> String {
        var lines: [String] = ["vendor_hook=\(vendorHook ? 1 : 0)"]
        for d in devices {
            let fields: [String] = [
                d.mac.lowercased(),
                d.mdnsModel,
                d.mdnsName,
                d.services.joined(separator: ","),
                d.homekit.map(String.init) ?? "",
                d.upnpVendor,
                d.upnpModel,
                d.upnpType,
                d.dhcpVendor,
            ]
            lines.append(fields.joined(separator: "|"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func renderClientsJSON() -> String {
        let clients = devices.map { d in
            ClientFingerprint(
                mac: d.mac.lowercased(),
                ip: d.ip,
                isRandomMac: false,
                hostname: d.hostname,
                mdnsModel: d.mdnsModel,
                dhcpVendorClass: d.dhcpVendor,
                dhcpOptionsFingerprint: "",
                upnpModel: d.upnpModel,
                upnpIconURL: "",
                ouiVendor: d.upnpVendor,
                rssi: d.signal
            )
        }
        let payload = ClientsJSON(clients: clients)
        guard let data = try? JSONEncoder().encode(payload) else { return "{\"clients\":[]}\n" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private func renderLeases() -> String {
        staticLeases.map { "\($0.name)|\($0.mac)|\($0.ip)" }.joined(separator: "\n") + (staticLeases.isEmpty ? "" : "\n")
    }

    private func renderLimits() -> String {
        let cal = Calendar(identifier: .iso8601)
        let comps = cal.dateComponents([.weekday, .hour, .minute], from: Date())
        let isoDay = ((comps.weekday ?? 2) + 5) % 7 + 1
        let nowStr = String(format: "%d %02d:%02d", isoDay, comps.hour ?? 12, comps.minute ?? 0)
        var lines: [String] = [
            "tz=\(timezone)",
            "now=\(nowStr)",
            "active=\(deviceLimits.isEmpty ? 0 : 1)",
            "cron=1",
        ]
        for (_, l) in deviceLimits.sorted(by: { $0.key < $1.key }) where !l.isEmpty {
            let sched = l.schedule.isEmpty ? "-" : l.schedule.map(\.spec).joined(separator: ";")
            let tz = l.timeZoneID ?? "-"
            lines.append("rule=\(l.mac)|\(l.downKbit)|\(l.upKbit)|\(l.dailyMinutes)|\(l.cutoff ?? "-")|\(sched)|\(l.usedMinutes)|\(l.offReason?.rawValue ?? "")|\(tz)|-")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Domains, DNS, Adblock, Packages

    private func renderDomains() -> String {
        var lines: [String] = [
            "dnsmasq_nftset=1",
            "domain_rules_disabled=0",
        ]
        for d in directDomains { lines.append("direct:\(d)") }
        for v in vpnDomains { lines.append("vpn:\(v)") }
        for b in builtinDomains { lines.append("builtin:\(b)") }
        for (name, entry) in zoneFiles.sorted(by: { $0.key < $1.key }) {
            lines.append("zone_file:\(name)|\(entry.target)|\(entry.lines.count)|1")
        }
        for (name, entry) in nameFiles.sorted(by: { $0.key < $1.key }) {
            lines.append("name_file:\(name)|\(entry.target)|\(entry.lines.count)|1")
        }
        for src in ruleSources {
            let ts = Int(src.importedAt.timeIntervalSince1970)
            lines.append("source_meta:\(src.id)|\(src.target)|\(src.kind)|\(src.name)|\(ts)")
            for e in src.entries {
                lines.append("source_entry:\(src.id)|\(e)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func renderDNS() -> String {
        let mode = currentDNSMode
        let activeList: [String] = mode == "direct" ? dnsRU : dnsGlobal
        let lines = [
            "ru=\(dnsRU.joined(separator: " "))",
            "global=\(dnsGlobal.joined(separator: " "))",
            "mode=\(mode)",
            "active=\(activeList.joined(separator: " "))",
            "redirect53=\(dnsRedirect53 ? 1 : 0)",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    private func renderAdblock() -> String {
        let activeCount = adblockLists.filter(\.enabled).count
        let entries = adblockEnabled ? activeCount * 62_425 : 0
        var lines = [
            "installed=1",
            "enabled=\(adblockEnabled ? 1 : 0)",
            "entries=\(entries)",
        ]
        for l in adblockLists {
            lines.append("list=\(l.index)|\(l.enabled ? 1 : 0)|\(l.name)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func renderPackages() -> String {
        let allKnown = [
            "kmod-amneziawg", "amneziawg-tools", "luci-proto-amneziawg",
            "xray-core", "kmod-tun",
            "adblock-fast", "banip", "https-dns-proxy",
            "ppp-mod-pptp", "kmod-gre", "kmod-nf-nathelper-pptp", "xl2tpd",
            "dnsmasq-full",
        ]
        var lines = ["manager=apk"]
        for pkg in allKnown {
            if let ver = installedPackages[pkg] {
                lines.append("pkg:\(pkg)|1|\(ver)")
            } else {
                lines.append("pkg:\(pkg)|0|")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Wi-Fi Air & Scan

    private func renderWiFiAir() -> String {
        var lines: [String] = []
        for r in radios {
            let ch = Int(r.channel) ?? (r.band == "2g" ? 6 : 36)
            let freq = WiFiAir.frequency(ch, band: r.band)
            let width: Int = {
                if r.htmode.contains("160") { return 160 }
                if r.htmode.contains("80") { return 80 }
                if r.htmode.contains("40") { return 40 }
                return 20
            }()
            let iface = r.id == 0 ? "phy0-ap0" : "phy1-ap0"
            lines.append("radio=\(r.id)|\(iface)|\(r.band)|\(freq)|\(ch)|\(width)|\(freq)|\(r.country)|\(r.liveNoise)")

            // Channels
            if r.band == "2g" {
                for n in 1...13 {
                    let cf = WiFiAir.frequency(n, band: "2g")
                    lines.append("chan=\(r.id)|\(n)|\(cf)|20.0||20MHz,HT40")
                }
            } else {
                let nonDFS = [36, 40, 44, 48, 149, 153, 157, 161]
                let dfs = [52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140]
                for n in nonDFS {
                    let cf = WiFiAir.frequency(n, band: "5g")
                    lines.append("chan=\(r.id)|\(n)|\(cf)|23.0||20MHz,HT40,HE80,HE160")
                }
                for n in dfs {
                    let cf = WiFiAir.frequency(n, band: "5g")
                    lines.append("chan=\(r.id)|\(n)|\(cf)|23.0|dfs,usable|20MHz,HT40,HE80,HE160")
                }
            }

            // Working channel load
            let busy = r.band == "2g" ? 31 : 14
            let rx = r.band == "2g" ? 21 : 8
            let tx = r.band == "2g" ? 7 : 5
            lines.append("load=\(r.id)|\(freq)|\(busy)|\(rx)|\(tx)|2000")

            // Survey & synthetic neighbors
            if r.band == "2g" {
                let neighbours: [(String, String, Int, Int, Int, Int)] = [
                    ("02:aa:11:00:00:01", "Apartment_42", 2437, -64, 6, 20),
                    ("02:aa:11:00:00:02", "TP-Link_8F12", 2412, -59, 1, 40),
                    ("02:aa:11:00:00:03", "Keenetic-4910", 2412, -71, 1, 20),
                    ("02:aa:11:00:00:04", "NeighborWiFi", 2437, -74, 6, 20),
                    ("02:aa:11:00:00:05", "Studio_2G", 2462, -79, 11, 20),
                    ("02:aa:11:00:00:06", "HomeFiber_24", 2422, -68, 3, 20),
                ]
                for nb in neighbours where r.scanned || nb.4 == ch {
                    let center = nb.5 == 40 ? nb.4 + 2 : nb.4
                    lines.append("bss=\(r.id)|\(nb.0)|\(nb.2)|\(nb.3)|\(nb.4)|\(nb.5)|\(center)|1200|\(nb.1)")
                }
                if r.scanned {
                    for (c, busyMs) in [(1, 780), (6, 560), (11, 190)] {
                        let f = WiFiAir.frequency(c, band: "2g")
                        lines.append("survey=\(r.id)|\(f)|\(c == ch ? 1 : 0)|-93|2000|\(busyMs)|\(busyMs - 80)|60")
                    }
                }
            } else {
                let neighbours: [(String, String, Int, Int, Int, Int, Int)] = [
                    ("02:aa:22:00:00:01", "Apartment_42_5G", 5180, -67, 36, 80, 42),
                    ("02:aa:22:00:00:02", "Keenetic-4910_5G", 5220, -73, 44, 80, 42),
                    ("02:aa:22:00:00:03", "Office5G", 5745, -81, 149, 80, 155),
                    ("02:aa:22:00:00:04", "Loft_5G", 5260, -78, 52, 80, 58),
                ]
                for nb in neighbours where r.scanned || nb.4 == ch {
                    lines.append("bss=\(r.id)|\(nb.0)|\(nb.2)|\(nb.3)|\(nb.4)|\(nb.5)|\(nb.6)|950|\(nb.1)")
                }
                if r.scanned {
                    for (c, busyMs) in [(36, 360), (44, 310), (149, 110), (157, 90)] {
                        let f = WiFiAir.frequency(c, band: "5g")
                        lines.append("survey=\(r.id)|\(f)|\(c == ch ? 1 : 0)|-95|2000|\(busyMs)|\(busyMs - 40)|40")
                    }
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Interfaces & Keys Renderers

    private func renderKeys() -> String {
        savedKeys.map { k in
            let active = vpns.filter { v in
                (!k.peerPublicKey.isEmpty && v.peerPublicKey == k.peerPublicKey)
                    || (!k.endpoint.isEmpty && v.endpoint == k.endpoint && v.address == k.address)
            }.map(\.name).joined(separator: ",")
            let ts = Int(k.modified.timeIntervalSince1970)
            return "\(k.file)|\(k.endpoint)|\(k.address)|\(active)|\(ts)|\(k.peerPublicKey)"
        }.joined(separator: "\n") + (savedKeys.isEmpty ? "" : "\n")
    }

    private func renderIfaceList() -> String {
        let now = Date()
        let items: [NetworkInterfaceInfo] = interfaces.map { rec in
            NetworkInterfaceInfo(
                name: rec.name,
                device: rec.device.isEmpty ? nil : rec.device,
                isUp: rec.enabled,
                proto: rec.proto,
                vpnType: rec.vpnType,
                ipAddress: rec.enabled ? (rec.ipAddress.isEmpty ? nil : rec.ipAddress) : nil,
                uciIpAddress: rec.ipAddress.isEmpty ? nil : rec.ipAddress,
                netmask: rec.netmask.isEmpty ? nil : rec.netmask,
                gateway: rec.gateway.isEmpty ? nil : rec.gateway,
                broadcast: rec.broadcast.isEmpty ? nil : rec.broadcast,
                dnsServers: rec.dnsServers,
                zone: rec.zone.isEmpty ? nil : rec.zone,
                isVPN: rec.isVPN,
                rxBytes: rec.rxBytes,
                txBytes: rec.txBytes,
                uptime: rec.enabled ? rec.uptimeSeconds + now.timeIntervalSince(createdAt) : 0,
                protection: rec.protection,
                reqprefix: rec.reqprefix.isEmpty ? nil : rec.reqprefix,
                ip6Address: rec.ip6Address.isEmpty ? nil : rec.ip6Address,
                ip6Gateway: rec.ip6Gateway.isEmpty ? nil : rec.ip6Gateway,
                ip6Prefix: rec.ip6Prefix.isEmpty ? nil : rec.ip6Prefix,
                error: nil,
                server: rec.server.isEmpty ? nil : rec.server,
                username: rec.username.isEmpty ? nil : rec.username,
                uplink: rec.uplink.isEmpty ? nil : rec.uplink,
                pppdOptions: rec.pppdOptions.isEmpty ? nil : rec.pppdOptions,
                autoGre: rec.autoGre,
                isStale: false,
                lastConfirmedAt: now
            )
        }
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(items) else { return "[]\n" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private func renderIfaceCreateOptions() -> String {
        var usedBy: [String: [String]] = [:]
        for iface in interfaces where !iface.device.isEmpty {
            usedBy[iface.device, default: []].append(iface.name)
        }
        let r0SSID = radios.first(where: { $0.id == 0 })?.ssid ?? "HomeNet"
        let r1SSID = radios.first(where: { $0.id == 1 })?.ssid ?? "HomeNet_5G"
        let devs: [InterfaceCreateOptions.DeviceOption] = [
            .init(name: "wan", kind: "ethernet", usedBy: usedBy["wan"] ?? []),
            .init(name: "br-lan", kind: "bridge", usedBy: usedBy["br-lan"] ?? []),
            .init(name: "lan1", kind: "ethernet", usedBy: usedBy["lan1"] ?? []),
            .init(name: "lan2", kind: "ethernet", usedBy: usedBy["lan2"] ?? []),
            .init(name: "lan3", kind: "ethernet", usedBy: usedBy["lan3"] ?? []),
            .init(name: "lan4", kind: "ethernet", usedBy: usedBy["lan4"] ?? []),
            .init(name: "phy0-ap0", kind: "wireless", usedBy: usedBy["phy0-ap0"] ?? ["lan"], label: r0SSID),
            .init(name: "phy1-ap0", kind: "wireless", usedBy: usedBy["phy1-ap0"] ?? ["lan"], label: r1SSID),
            .init(name: "wan.100", kind: "vlan", usedBy: usedBy["wan.100"] ?? []),
            .init(name: "@wan", kind: "alias", usedBy: ["wan"]),
            .init(name: "@lan", kind: "alias", usedBy: ["lan"]),
        ]
        var zones = ["lan", "wan", "vpn", "guest"]
        for iface in interfaces where !iface.zone.isEmpty && !zones.contains(iface.zone) {
            zones.append(iface.zone)
        }
        let opts = InterfaceCreateOptions(
            protocols: ["dhcp", "static", "pppoe", "dhcpv6", "amneziawg", "wireguard", "pptp", "l2tp", "none"],
            devices: devs,
            zones: zones
        )
        guard let data = try? JSONEncoder().encode(opts) else { return "{}\n" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private static func makeInterfaceStateRow(from rec: InterfaceRecord, now: Date) -> InterfaceStateRow {
        let fields: [String: String] = [
            "proto": rec.proto,
            "enabled": rec.enabled ? "1" : "0",
            "ipaddr": rec.ipAddress,
            "netmask": rec.netmask,
            "gateway": rec.gateway,
            "broadcast": rec.broadcast,
            "dns": rec.dnsServers.joined(separator: ","),
            "zone": rec.zone,
            "mtu": rec.mtu,
            "metric": rec.metric,
            "macaddr": rec.macaddr,
            "mssfix": rec.mssfix ? "1" : "0",
            "reqprefix": rec.reqprefix,
            "ip6addr": rec.ip6Address,
            "ip6gw": rec.ip6Gateway,
            "ip6prefix": rec.ip6Prefix,
            "username": rec.username,
            "netifd_present": "1",
            "netifd_up": rec.enabled ? "1" : "0",
            "netifd_device": rec.device.isEmpty ? rec.name : rec.device,
        ]
        return InterfaceStateRow(name: rec.name, timestamp: Int(now.timeIntervalSince1970), fields: fields)
    }

    private func formatStateRow(_ row: InterfaceStateRow, includeNetifd: Bool) -> String {
        var parts = ["name=\(row.name)", "ts=\(row.timestamp)"]
        for key in InterfaceStateRow.comparedKeys {
            parts.append("\(key)=\(row.fields[key] ?? "")")
        }
        if includeNetifd {
            for key in ["netifd_present", "netifd_up", "netifd_device"] {
                if let val = row.fields[key] {
                    parts.append("\(key)=\(val)")
                }
            }
        }
        return parts.joined(separator: "\t")
    }

    // MARK: - Mutation Handlers

    private func handleSetMode(arg: String) -> SSHResult {
        let trimmed = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case "full":
            guard !vpns.isEmpty else {
                return SSHResult(code: 1, out: "", err: "Нет настроенных VPN-интерфейсов.")
            }
            routingMode = .full
            fullVPN = true
            forcedMode = ""
            activePath = vpns.first(where: { $0.present && $0.probeOK })?.name ?? vpns.first!.name
        case "direct", "wan":
            routingMode = .direct
            fullVPN = false
            forcedMode = "direct"
            activePath = "direct"
        case "auto":
            routingMode = .auto
            fullVPN = false
            forcedMode = ""
            activePath = vpns.first(where: { $0.present && $0.probeOK })?.name ?? "direct"
        default:
            guard let chosen = vpns.first(where: { $0.name == trimmed }) else {
                return SSHResult(code: 1, out: "", err: "VPN \(trimmed) не найден.")
            }
            routingMode = PathMode(rawValue: chosen.name) ?? .auto
            fullVPN = false
            forcedMode = chosen.name
            activePath = chosen.present ? chosen.name : "direct"
        }
        appendLog("set-mode \(trimmed) -> ok (active=\(currentActivePath))")
        let out = """
        mode=\(trimmed)
        state=\(currentActivePath)
        full=\(fullVPN ? 1 : 0)
        zapret=0
        zapret_installed=0
        """
        return SSHResult(code: 0, out: out + "\n", err: "")
    }

    private func handleIfaceToggle(name: String, up: Bool) -> SSHResult {
        guard let idx = interfaces.firstIndex(where: { $0.name == name }) else {
            return SSHResult(code: 1, out: "", err: "Интерфейс \(name) не найден.")
        }
        interfaces[idx].enabled = up
        if up { interfaces[idx].uptimeSeconds = 1 }
        if let vIdx = vpns.firstIndex(where: { $0.name == name }) {
            vpns[vIdx].present = up
            vpns[vIdx].probeOK = up
        }
        ifaceStateFile[name] = Self.makeInterfaceStateRow(from: interfaces[idx], now: Date())
        activePath = currentActivePath
        appendLog("\(up ? "iface-up" : "iface-down") \(name) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleIfaceDelete(name: String) -> SSHResult {
        guard let idx = interfaces.firstIndex(where: { $0.name == name }) else {
            return SSHResult(code: 1, out: "", err: "Интерфейс \(name) не найден.")
        }
        if interfaces[idx].protection.isActiveSession {
            return SSHResult(code: 1, out: "", err: "Нельзя удалить интерфейс текущей SSH-сессии.")
        }
        interfaces.remove(at: idx)
        vpns.removeAll { $0.name == name }
        ifaceStateFile.removeValue(forKey: name)
        if forcedMode == name { forcedMode = "" }
        if activePath == name { activePath = currentActivePath }
        appendLog("iface-delete \(name) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleIfaceSet(port: String, stdin: Data?) -> SSHResult {
        guard InterfaceStateRow.isOnePort(port) else {
            return SSHResult(code: 1, out: "", err: "Некорректное имя интерфейса.")
        }
        let kv = parseKV(stdin)
        let isCreate = kv["create"] == "1"
        if let existingIdx = interfaces.firstIndex(where: { $0.name == port }) {
            if interfaces[existingIdx].protection.isActiveSession && !isCreate {
                return SSHResult(code: 1, out: "", err: "Интерфейс текущей сессии нельзя изменить.")
            }
            var rec = interfaces[existingIdx]
            applyIfaceParams(kv, to: &rec)
            interfaces[existingIdx] = rec
            syncVPNRecord(for: rec)
            ifaceStateFile[port] = Self.makeInterfaceStateRow(from: rec, now: Date())
        } else {
            let proto = (kv["proto"] ?? "dhcp").lowercased()
            let vpnProtos: Set<String> = ["amneziawg", "wireguard", "wg", "pptp", "l2tp", "openvpn", "tun", "xray"]
            let isVPN = vpnProtos.contains(proto)
            var rec = InterfaceRecord(
                name: port,
                device: kv["device"] ?? (isVPN ? port : "lan4"),
                proto: proto,
                enabled: (kv["enabled"] ?? "1") != "0",
                ipAddress: kv["ipaddr"] ?? "",
                netmask: kv["netmask"] ?? (proto == "static" ? "255.255.255.0" : ""),
                gateway: kv["gateway"] ?? "",
                broadcast: kv["broadcast"] ?? "",
                dnsServers: parseDNSList(kv["dns"] ?? ""),
                zone: kv["zone"] ?? (isVPN ? "vpn" : "lan"),
                isVPN: isVPN,
                vpnType: isVPN ? proto : nil,
                mtu: kv["mtu"] ?? (isVPN ? "1280" : ""),
                metric: kv["metric"] ?? "",
                macaddr: kv["macaddr"] ?? "",
                mssfix: kv["mssfix"] == "1",
                reqprefix: kv["reqprefix"] ?? "",
                ip6Address: kv["ip6addr"] ?? "",
                ip6Gateway: kv["ip6gw"] ?? "",
                ip6Prefix: kv["ip6prefix"] ?? "",
                username: kv["username"] ?? "",
                server: kv["server"] ?? "",
                uplink: kv["uplink"] ?? "",
                pppdOptions: kv["pppd_options"] ?? "",
                autoGre: (kv["auto_gre"] ?? "1") != "0",
                protection: InterfaceProtection(),
                rxBytes: 0,
                txBytes: 0,
                uptimeSeconds: 1
            )
            applyIfaceParams(kv, to: &rec)
            interfaces.append(rec)
            syncVPNRecord(for: rec)
            ifaceStateFile[port] = Self.makeInterfaceStateRow(from: rec, now: Date())
        }
        appendLog("iface-set \(port) args=(hidden) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func applyIfaceParams(_ kv: [String: String], to rec: inout InterfaceRecord) {
        if let v = kv["proto"], !v.isEmpty {
            let nextProto = v.lowercased()
            if nextProto != rec.proto {
                rec.proto = nextProto
                let vpnProtos: Set<String> = ["amneziawg", "wireguard", "wg", "pptp", "l2tp", "openvpn", "tun", "xray"]
                rec.isVPN = vpnProtos.contains(nextProto)
                rec.vpnType = rec.isVPN ? nextProto : nil
            }
        }
        if let v = kv["device"], !v.isEmpty { rec.device = v }
        if let v = kv["enabled"] { rec.enabled = (v != "0") }
        if let v = kv["ipaddr"] { rec.ipAddress = v }
        if let v = kv["netmask"] { rec.netmask = v }
        if let v = kv["gateway"] { rec.gateway = v }
        if let v = kv["broadcast"] { rec.broadcast = v }
        if let v = kv["dns"] { rec.dnsServers = parseDNSList(v) }
        if let v = kv["zone"] { rec.zone = v }
        if let v = kv["mtu"] { rec.mtu = v }
        if let v = kv["metric"] { rec.metric = v }
        if let v = kv["macaddr"] { rec.macaddr = v }
        if let v = kv["mssfix"] { rec.mssfix = (v == "1") }
        if let v = kv["reqprefix"] { rec.reqprefix = v }
        if let v = kv["ip6addr"] { rec.ip6Address = v }
        if let v = kv["ip6gw"] { rec.ip6Gateway = v }
        if let v = kv["ip6prefix"] { rec.ip6Prefix = v }
        if let v = kv["username"] { rec.username = v }
        if let v = kv["server"] { rec.server = v }
        if let v = kv["uplink"] { rec.uplink = v }
        if let v = kv["pppd_options"] { rec.pppdOptions = v }
        if let v = kv["auto_gre"] { rec.autoGre = (v != "0") }
    }

    private func syncVPNRecord(for rec: InterfaceRecord) {
        if rec.isVPN {
            let vType = VPNType(rawHelper: rec.vpnType ?? rec.proto)
            if let idx = vpns.firstIndex(where: { $0.name == rec.name }) {
                vpns[idx].present = rec.enabled
                vpns[idx].probeOK = rec.enabled
                vpns[idx].type = vType
                if !rec.ipAddress.isEmpty { vpns[idx].address = rec.ipAddress }
                if !rec.server.isEmpty { vpns[idx].endpoint = rec.server }
            } else {
                vpns.append(VPNRuntime(
                    name: rec.name,
                    type: vType,
                    present: rec.enabled,
                    endpoint: rec.server.isEmpty ? "198.51.100.90:51820" : rec.server,
                    address: rec.ipAddress.isEmpty ? "10.66.40.2/32" : rec.ipAddress,
                    peerPublicKey: "",
                    pingMs: 36,
                    probeOK: rec.enabled,
                    rxBytes: 0,
                    txBytes: 0,
                    handshakeOffsetSeconds: 12
                ))
            }
        } else {
            vpns.removeAll { $0.name == rec.name }
        }
    }

    private func handleIfaceLive(port: String) -> SSHResult {
        guard let rec = interfaces.first(where: { $0.name == port }) else {
            return SSHResult(code: 1, out: "", err: "not found")
        }
        let row = Self.makeInterfaceStateRow(from: rec, now: Date())
        return SSHResult(code: 0, out: formatStateRow(row, includeNetifd: true) + "\n", err: "")
    }

    private func handleIfaceState(args: [String], stdin: Data?) -> SSHResult {
        if args.isEmpty {
            let lines = ifaceStateFile.values
                .sorted { $0.name < $1.name }
                .map { formatStateRow($0, includeNetifd: false) }
            return SSHResult(code: 0, out: lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n"), err: "")
        }
        guard args.count >= 2 else { return SSHResult(code: 1, out: "", err: "missing port") }
        let port = args[1]
        let kv = parseKV(stdin)
        let row = InterfaceStateRow(name: port, timestamp: Int(Date().timeIntervalSince1970), fields: kv)
        ifaceStateFile[port] = row
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleKeyUpload(command: String, stdin: Data?) -> SSHResult {
        let raw = String(decoding: stdin ?? Data(), as: UTF8.self)
        let parsed = AWGConfig.parse(raw)
        let fileName: String = {
            if let range = command.range(of: "/etc/vpnsplit/secrets/") {
                let tail = command[range.upperBound...]
                let token = tail.split(whereSeparator: { $0.isWhitespace || $0 == "'" || $0 == "\"" || $0 == "&" }).first
                if let token, !token.isEmpty { return String(token) }
            }
            return "demo-\(Int(Date().timeIntervalSince1970)).conf"
        }()

        let rec = VPNConfigRecord(
            file: fileName,
            endpoint: parsed.endpoint.isEmpty ? "198.51.100.99:51820" : parsed.endpoint,
            address: parsed.address.isEmpty ? "10.66.50.2/32" : parsed.address,
            peerPublicKey: parsed.publicKey,
            rawConfig: raw,
            modified: Date()
        )
        savedKeys.removeAll { $0.file == fileName }
        savedKeys.append(rec)

        // Check if this combined upload also runs `apply-key` in the same command.
        if command.contains("apply-key"), let targetIface = extractArg(after: "apply-key", in: command) {
            return applyConfig(rec, to: targetIface)
        }
        appendLog("save-key \(fileName) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleApplyKey(args: [String]) -> SSHResult {
        guard args.count >= 2 else {
            return SSHResult(code: 1, out: "", err: "missing apply-key arguments")
        }
        let iface = args[0]
        let path = args[1]
        let fileName = (path as NSString).lastPathComponent
        guard let key = savedKeys.first(where: { $0.file == fileName }) else {
            return SSHResult(code: 1, out: "", err: "Конфигурация \(fileName) не найдена.")
        }
        return applyConfig(key, to: iface)
    }

    private func applyConfig(_ key: VPNConfigRecord, to iface: String) -> SSHResult {
        let parsed = AWGConfig.parse(key.rawConfig)
        let isAWG = !parsed.jc.isEmpty || !parsed.paramsSummary.isEmpty
        let proto = isAWG ? "amneziawg" : "wireguard"
        let vType: VPNType = isAWG ? .awg : .wireguard

        if let idx = vpns.firstIndex(where: { $0.name == iface }) {
            vpns[idx].type = vType
            vpns[idx].present = true
            vpns[idx].probeOK = true
            vpns[idx].endpoint = key.endpoint
            vpns[idx].address = key.address
            vpns[idx].peerPublicKey = key.peerPublicKey
            vpns[idx].pingMs = 31
        } else {
            vpns.append(VPNRuntime(
                name: iface,
                type: vType,
                present: true,
                endpoint: key.endpoint,
                address: key.address,
                peerPublicKey: key.peerPublicKey,
                pingMs: 31,
                probeOK: true,
                rxBytes: 0,
                txBytes: 0,
                handshakeOffsetSeconds: 8
            ))
        }

        if let idx = interfaces.firstIndex(where: { $0.name == iface }) {
            interfaces[idx].proto = proto
            interfaces[idx].vpnType = proto
            interfaces[idx].isVPN = true
            interfaces[idx].enabled = true
            interfaces[idx].ipAddress = key.address
            interfaces[idx].server = key.endpoint
            ifaceStateFile[iface] = Self.makeInterfaceStateRow(from: interfaces[idx], now: Date())
        } else {
            let rec = InterfaceRecord(
                name: iface,
                device: iface,
                proto: proto,
                enabled: true,
                ipAddress: key.address,
                netmask: "",
                gateway: "",
                broadcast: "",
                dnsServers: ["1.1.1.1"],
                zone: "vpn",
                isVPN: true,
                vpnType: proto,
                mtu: parsed.mtu.isEmpty ? "1280" : parsed.mtu,
                metric: "",
                macaddr: "",
                mssfix: true,
                reqprefix: "",
                ip6Address: "",
                ip6Gateway: "",
                ip6Prefix: "",
                username: "",
                server: key.endpoint,
                uplink: "",
                pppdOptions: "",
                autoGre: true,
                protection: InterfaceProtection(),
                rxBytes: 0,
                txBytes: 0,
                uptimeSeconds: 1
            )
            interfaces.append(rec)
            ifaceStateFile[iface] = Self.makeInterfaceStateRow(from: rec, now: Date())
        }

        appendLog("apply-key \(iface) args=(hidden) -> ok")
        let out = """
        ok
        iface=\(iface)
        endpoint=\(key.endpoint)
        address=\(key.address)
        handshake=1
        hs_age=3
        """
        return SSHResult(code: 0, out: out + "\n", err: "")
    }

    private func handleExportKey(args: [String]) -> SSHResult {
        guard args.count >= 2 else { return SSHResult(code: 0, out: "ok\n", err: "") }
        let iface = args[0]
        let backupName = args[1].hasSuffix(".conf") ? args[1] : "\(args[1]).conf"
        if let v = vpns.first(where: { $0.name == iface }) {
            if !savedKeys.contains(where: { $0.file == backupName }) {
                savedKeys.append(VPNConfigRecord(
                    file: backupName,
                    endpoint: v.endpoint,
                    address: v.address,
                    peerPublicKey: v.peerPublicKey,
                    rawConfig: "[Interface]\nAddress = \(v.address)\n[Peer]\nPublicKey = \(v.peerPublicKey)\nEndpoint = \(v.endpoint)\n",
                    modified: Date()
                ))
            }
        }
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleDeleteKey(file: String) -> SSHResult {
        if let removed = savedKeys.first(where: { $0.file == file }) {
            savedKeys.removeAll { $0.file == file }
            // Detach any VPN still pointing exclusively to this deleted key.
            let affectedNames = vpns.filter {
                (!removed.peerPublicKey.isEmpty && $0.peerPublicKey == removed.peerPublicKey)
                    || ($0.endpoint == removed.endpoint && $0.address == removed.address)
            }.map(\.name)
            for name in affectedNames {
                _ = handleDetachKey(iface: name)
            }
        }
        appendLog("delete-key args=(hidden) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleDetachKey(iface: String) -> SSHResult {
        if let idx = vpns.firstIndex(where: { $0.name == iface }) {
            vpns[idx].present = false
            vpns[idx].probeOK = false
            vpns[idx].endpoint = ""
            vpns[idx].peerPublicKey = ""
        }
        if let idx = interfaces.firstIndex(where: { $0.name == iface }) {
            interfaces[idx].enabled = false
            ifaceStateFile[iface] = Self.makeInterfaceStateRow(from: interfaces[idx], now: Date())
        }
        if forcedMode == iface { forcedMode = "" }
        activePath = currentActivePath
        appendLog("detach-key \(iface) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleRestartVPN(iface: String) -> SSHResult {
        guard let idx = vpns.firstIndex(where: { $0.name == iface }) else {
            return SSHResult(code: 1, out: "", err: "VPN \(iface) не найден.")
        }
        vpns[idx].present = true
        vpns[idx].probeOK = true
        vpns[idx].handshakeOffsetSeconds = 2
        if let iIdx = interfaces.firstIndex(where: { $0.name == iface }) {
            interfaces[iIdx].enabled = true
            interfaces[iIdx].uptimeSeconds = 1
        }
        appendLog("restart-vpn \(iface) -> ok")
        let out = """
        ok
        iface=\(iface)
        endpoint=\(vpns[idx].endpoint)
        address=\(vpns[idx].address)
        handshake=1
        hs_age=2
        """
        return SSHResult(code: 0, out: out + "\n", err: "")
    }

    private func handleSetWiFi(radioArg: String, stdin: Data?) -> SSHResult {
        guard let id = Int(radioArg), let idx = radios.firstIndex(where: { $0.id == id }) else {
            return SSHResult(code: 1, out: "", err: "Радиомодуль Wi‑Fi не найден.")
        }
        let kv = parseKV(stdin)
        if let v = kv["on"] { radios[idx].on = (v != "0") }
        if let v = kv["ssid"], !v.isEmpty { radios[idx].ssid = v }
        if let v = kv["key"], !v.isEmpty { radios[idx].key = v }
        if let v = kv["channel"], !v.isEmpty { radios[idx].channel = v }
        if let v = kv["htmode"], !v.isEmpty { radios[idx].htmode = v }
        if let v = kv["encryption"], !v.isEmpty { radios[idx].encryption = v }
        if let v = kv["hidden"] { radios[idx].hidden = (v == "1") }
        if let v = kv["txpower"] { radios[idx].txpower = v }
        if let v = kv["country"], !v.isEmpty { radios[idx].country = v.uppercased() }
        if let v = kv["wmm"] { radios[idx].wmm = (v != "0") }
        if let v = kv["isolate"] { radios[idx].isolate = (v == "1") }
        if let v = kv["macfilter"] { radios[idx].macfilter = v }
        if let v = kv["maclist"] { radios[idx].maclist = WiFiMAC.parseList(v) }
        if let v = kv["ieee80211r"] { radios[idx].ieee80211r = (v == "1") }
        if let v = kv["ieee80211k"] { radios[idx].ieee80211k = (v == "1") }
        if let v = kv["bss_transition"] { radios[idx].bssTransition = (v == "1") }
        if let v = kv["mobility_domain"] { radios[idx].mobilityDomain = v.lowercased() }
        if let v = kv["ft_over_ds"] { radios[idx].ftOverDS = (v == "1") }
        if let v = kv["ft_psk_generate_local"] { radios[idx].ftPSKGenerateLocal = (v != "0") }
        if let v = kv["ieee80211w"] { radios[idx].ieee80211w = v }
        if let v = kv["disassoc_low_ack"] { radios[idx].disassocLowAck = (v != "0") }
        if let v = kv["multicast_to_unicast"] { radios[idx].multicastToUnicast = (v == "1") }
        if let v = kv["noscan"] { radios[idx].noscan = (v == "1") }
        appendLog("set-wifi \(id) args=(hidden) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleWiFiScan(args: [String]) -> SSHResult {
        if let id = args.first.flatMap(Int.init), let idx = radios.firstIndex(where: { $0.id == id }) {
            radios[idx].scanned = true
        } else {
            for idx in radios.indices { radios[idx].scanned = true }
        }
        appendLog("wifi-scan \(args.first ?? "all") -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleSetDomains(stdin: Data?) -> SSHResult {
        let text = String(decoding: stdin ?? Data(), as: UTF8.self)
        var nextDirect: [String] = []
        var nextVPN: [String] = []
        var nextBuiltin: [String] = []
        var builtinManaged = false
        var sourcesManaged = false
        var sourceOrder: [String] = []
        var sourceMap: [String: ImportedRuleSource] = [:]

        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq]
            let v = String(line[line.index(after: eq)...])
            switch k {
            case "direct": nextDirect.append(v)
            case "vpn": nextVPN.append(v)
            case "builtin_managed": builtinManaged = (v == "1")
            case "builtin": nextBuiltin.append(v)
            case "sources_managed": sourcesManaged = (v == "1")
            case "source_meta":
                let p = v.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                if p.count >= 5 {
                    let id = p[0]
                    if sourceMap[id] == nil { sourceOrder.append(id) }
                    sourceMap[id] = ImportedRuleSource(
                        id: id,
                        target: p[1],
                        kind: p[2],
                        name: p[3..<(p.count - 1)].joined(separator: " "),
                        importedAt: Date(timeIntervalSince1970: TimeInterval(p.last ?? "0") ?? Date().timeIntervalSince1970),
                        entries: []
                    )
                }
            case "source_entry":
                if let bar = v.firstIndex(of: "|") {
                    let id = String(v[..<bar])
                    let entry = String(v[v.index(after: bar)...])
                    sourceMap[id]?.entries.append(entry)
                }
            default: break
            }
        }
        directDomains = nextDirect
        vpnDomains = nextVPN
        if builtinManaged { builtinDomains = nextBuiltin }
        if sourcesManaged { ruleSources = sourceOrder.compactMap { sourceMap[$0] } }
        appendLog("set-domains direct=\(directDomains.count) vpn=\(vpnDomains.count) -> ok")
        return SSHResult(code: 0, out: "ok\nsources_saved=1\n", err: "")
    }

    private func parseFramedLines(_ stdin: Data?) -> [String] {
        let raw = String(decoding: stdin ?? Data(), as: UTF8.self)
        return raw.split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.hasPrefix("#pilot-end") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private func handleZonePut(args: [String], stdin: Data?) -> SSHResult {
        guard args.count >= 2 else { return SSHResult(code: 1, out: "", err: "missing args") }
        let name = args[0], target = args[1]
        let lines = parseFramedLines(stdin)
        zoneFiles[name] = (target: target, lines: lines)
        appendLog("zone-put \(name) \(target) (\(lines.count)) -> ok")
        return SSHResult(code: 0, out: "zone_file:\(name)|\(target)|\(lines.count)|1\n", err: "")
    }

    private func handleZoneDel(name: String) -> SSHResult {
        zoneFiles.removeValue(forKey: name)
        appendLog("zone-del \(name) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleZoneLines(name: String) -> SSHResult {
        let lines = zoneFiles[name]?.lines ?? []
        return SSHResult(code: 0, out: lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n"), err: "")
    }

    private func handleNamePut(args: [String], stdin: Data?) -> SSHResult {
        guard args.count >= 2 else { return SSHResult(code: 1, out: "", err: "missing args") }
        let name = args[0], target = args[1]
        let lines = parseFramedLines(stdin)
        nameFiles[name] = (target: target, lines: lines)
        appendLog("name-put \(name) \(target) (\(lines.count)) -> ok")
        return SSHResult(code: 0, out: "name_file:\(name)|\(target)|\(lines.count)|1\n", err: "")
    }

    private func handleNameDel(name: String) -> SSHResult {
        nameFiles.removeValue(forKey: name)
        appendLog("name-del \(name) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleNameLines(name: String) -> SSHResult {
        let lines = nameFiles[name]?.lines ?? []
        return SSHResult(code: 0, out: lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n"), err: "")
    }

    private func handleSetDNS(stdin: Data?) -> SSHResult {
        let kv = parseKV(stdin)
        if let ru = kv["ru"] {
            dnsRU = ru.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        if let global = kv["global"] {
            dnsGlobal = global.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        if let r53 = kv["redirect53"] ?? kv["redirect"] {
            dnsRedirect53 = (r53 == "1" || r53.lowercased() == "on" || r53.lowercased() == "true")
        }
        appendLog("set-dns ru=\(dnsRU.count) global=\(dnsGlobal.count) redirect53=\(dnsRedirect53 ? 1 : 0) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleSetAdblock(args: [String], stdin: Data?) -> SSHResult {
        adblockEnabled = (args.first == "on")
        let body = String(decoding: stdin ?? Data(), as: UTF8.self)
        for line in body.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "|").map(String.init)
            if parts.count >= 2, let idx = Int(parts[0]), let pos = adblockLists.firstIndex(where: { $0.index == idx }) {
                adblockLists[pos].enabled = (parts[1] == "1")
            }
        }
        appendLog("set-adblock \(adblockEnabled ? "on" : "off") -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleSetBypass(args: [String]) -> SSHResult {
        guard args.count >= 2 else { return SSHResult(code: 1, out: "", err: "missing args") }
        let ip = args[0], on = (args[1] == "on")
        if let idx = devices.firstIndex(where: { $0.ip == ip }) {
            devices[idx].bypass = on
        }
        appendLog("set-bypass \(ip) \(on ? "on" : "off") -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleSetBlock(args: [String]) -> SSHResult {
        guard args.count >= 3 else { return SSHResult(code: 1, out: "", err: "missing args") }
        let ip = args[0], mac = args[1].lowercased(), on = (args[2] == "on")
        if let idx = devices.firstIndex(where: { $0.ip == ip || (!mac.isEmpty && mac != "-" && $0.mac.lowercased() == mac) }) {
            devices[idx].blocked = on
        }
        appendLog("set-block \(ip) \(on ? "on" : "off") -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleSetAlias(args: [String]) -> SSHResult {
        guard args.count >= 2 else { return SSHResult(code: 1, out: "", err: "missing args") }
        let mac = args[0].lowercased(), alias = args[1]
        if let idx = devices.firstIndex(where: { $0.mac.lowercased() == mac }) {
            devices[idx].alias = alias
        }
        appendLog("set-alias \(mac) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleSetName(args: [String]) -> SSHResult {
        guard args.count >= 3 else { return SSHResult(code: 1, out: "", err: "missing args") }
        let ip = args[0], mac = args[1].lowercased(), name = args[2]
        staticLeases.removeAll { $0.mac.lowercased() == mac }
        staticLeases.append(StaticLease(name: name, mac: mac, ip: ip))
        if let idx = devices.firstIndex(where: { $0.mac.lowercased() == mac }) {
            devices[idx].staticName = name
            devices[idx].ip = ip
        }
        appendLog("set-name \(ip) \(name) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleDeleteLease(mac rawMAC: String) -> SSHResult {
        let mac = rawMAC.lowercased()
        staticLeases.removeAll { $0.mac.lowercased() == mac }
        if let idx = devices.firstIndex(where: { $0.mac.lowercased() == mac }) {
            devices[idx].staticName = ""
        }
        appendLog("delete-lease \(mac) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleForgetDevice(args: [String]) -> SSHResult {
        let mac = (args.first ?? "").lowercased()
        let ip = args.count > 1 ? args[1] : ""
        devices.removeAll { $0.mac.lowercased() == mac || (!ip.isEmpty && $0.ip == ip) }
        staticLeases.removeAll { $0.mac.lowercased() == mac }
        deviceLimits.removeValue(forKey: mac)
        appendLog("forget-device \(mac) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleSetDHCP(args: [String]) -> SSHResult {
        guard args.count >= 3 else { return SSHResult(code: 1, out: "", err: "missing args") }
        dhcpStart = args[0]
        dhcpLimit = args[1]
        dhcpLease = args[2]
        appendLog("set-dhcp \(dhcpStart) \(dhcpLimit) \(dhcpLease) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleCtlSet(args: [String], stdin: Data?) -> SSHResult {
        guard let rawMAC = args.first, !rawMAC.isEmpty else {
            return SSHResult(code: 1, out: "", err: "missing mac")
        }
        let mac = rawMAC.lowercased()
        let kv = parseKV(stdin)
        let down = Int(kv["down"] ?? "") ?? 0
        let up = Int(kv["up"] ?? "") ?? 0
        let daily = Int(kv["daily"] ?? "") ?? 0
        let cutoffRaw = kv["cutoff"] ?? "-"
        let cutoff = (cutoffRaw == "-" || cutoffRaw.isEmpty) ? nil : cutoffRaw
        let schedRaw = kv["schedule"] ?? "-"
        let sched: [DeviceLimits.Window] = (schedRaw == "-" || schedRaw.isEmpty)
            ? []
            : schedRaw.split(separator: ";").compactMap(DeviceLimits.Window.parse)
        let tzID = kv["timezone"].flatMap { $0.isEmpty ? nil : $0 }

        let rule = DeviceLimits(
            mac: mac, downKbit: down, upKbit: up, dailyMinutes: daily,
            cutoff: cutoff, schedule: sched, usedMinutes: 0, offReason: nil,
            timeZoneID: tzID
        )
        if rule.isEmpty {
            deviceLimits.removeValue(forKey: mac)
        } else {
            deviceLimits[mac] = rule
        }
        appendLog("ctl-set \(mac) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleSetRebootSchedule(args: [String]) -> SSHResult {
        if args.first == "off" {
            rebootSchedule = RebootSchedule(enabled: false)
            appendLog("set-reboot-schedule off -> ok")
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        guard args.count >= 3, let m = Int(args[0]), let h = Int(args[1]) else {
            return SSHResult(code: 1, out: "", err: "invalid schedule")
        }
        let wd = args[2] == "*" ? nil : Int(args[2])
        rebootSchedule = RebootSchedule(enabled: true, hour: h, minute: m, weekday: wd)
        appendLog("set-reboot-schedule \(m) \(h) \(args[2]) -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handlePkgAdd(packages: [String]) -> SSHResult {
        for pkg in packages where !pkg.isEmpty {
            installedPackages[pkg] = "25.12.0-demo1"
        }
        appendLog("pkg-add \(packages.joined(separator: " ")) -> ok")
        return SSHResult(code: 0, out: "ok \(packages.joined(separator: " "))\n", err: "")
    }

    private func handleBackup() -> SSHResult {
        // Synthetic minimal tar-like payload (no real router credentials or data).
        let manifest = """
        RouterPilot Demo Configuration Snapshot
        Model: \(DemoMode.routerModel)
        Firmware: \(DemoMode.defaultFirmware)
        Hostname: \(hostname)
        Mode: \(routingMode.rawValue)
        WiFi 2.4G: \(radios.first?.ssid ?? "HomeNet")
        WiFi 5G: \(radios.dropFirst().first?.ssid ?? "HomeNet_5G")
        """
        let data = Data(manifest.utf8)
        appendLog("backup -> ok (\(data.count) B)")
        return SSHResult(code: 0, out: data.base64EncodedString() + "\n", err: "")
    }

    private func handleReboot() -> SSHResult {
        bootOffsetSeconds = 12
        createdAt = Date()
        liveStatsUptime = 12
        appendLog("reboot -> simulated ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    // MARK: - Diagnostics (`path`, `ping`, `trace`, `lookup`)

    private func handleDiag(args: [String]) -> SSHResult {
        guard args.count >= 2 else { return SSHResult(code: 1, out: "", err: "missing diag args") }
        let kind = args[0]
        let target = args[1].lowercased()
        let via = args.count > 2 ? args[2] : ""

        // Deterministic synthetic RFC 5737 IPv4 from target host.
        let digest = SHA256.hash(data: Data(target.utf8))
        let bytes = Array(digest)
        let octet1 = Int(bytes[0] % 200) + 10
        let octet2 = Int(bytes[1] % 200) + 10
        let syntheticIP1 = "198.51.100.\(octet1)"
        let syntheticIP2 = "203.0.113.\(octet2)"

        func domainMatches(_ host: String, list: [String]) -> Bool {
            list.contains { entry in
                let e = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !e.isEmpty && (host == e || host.hasSuffix("." + e))
            }
        }

        switch kind {
        case "path":
            let path = currentActivePath
            var verdict = "vpn"
            if domainMatches(target, list: vpnDomains)
                || nameFiles.values.contains(where: { $0.target == "vpn" && domainMatches(target, list: $0.lines) }) {
                verdict = "vpn-list"
            } else if domainMatches(target, list: directDomains)
                || domainMatches(target, list: builtinDomains)
                || nameFiles.values.contains(where: { $0.target == "direct" && domainMatches(target, list: $0.lines) }) {
                verdict = "direct-list"
            } else if target.hasSuffix(".local") || target.hasSuffix(".lan") {
                verdict = "direct-list"
            }
            let out = """
            active=\(path)
            full=\(fullVPN ? 1 : 0)
            ip=\(syntheticIP1)|\(verdict)
            ip=\(syntheticIP2)|\(verdict)
            """
            appendLog("diag path \(target) -> \(verdict)")
            return SSHResult(code: 0, out: out + "\n", err: "")

        case "ping":
            let viaLabel = via.isEmpty ? currentActivePath : via
            let baseMs = (viaLabel == "direct" || viaLabel == "wan") ? 14.8 : 34.2
            let out = """
            PING \(target) (\(syntheticIP1)): 56 data bytes
            64 bytes from \(syntheticIP1): seq=0 ttl=57 time=\(String(format: "%.1f", baseMs)) ms
            64 bytes from \(syntheticIP1): seq=1 ttl=57 time=\(String(format: "%.1f", baseMs + 1.3)) ms
            64 bytes from \(syntheticIP1): seq=2 ttl=57 time=\(String(format: "%.1f", baseMs - 0.6)) ms
            64 bytes from \(syntheticIP1): seq=3 ttl=57 time=\(String(format: "%.1f", baseMs + 0.4)) ms

            --- \(target) ping statistics ---
            4 packets transmitted, 4 packets received, 0% packet loss
            round-trip min/avg/max = \(String(format: "%.1f/%.1f/%.1f", baseMs - 0.6, baseMs + 0.3, baseMs + 1.3)) ms
            """
            appendLog("diag ping \(target) -> ok")
            return SSHResult(code: 0, out: out + "\n", err: "")

        case "trace":
            let viaLabel = via.isEmpty ? currentActivePath : via
            let hop1 = (viaLabel == "direct" || viaLabel == "wan") ? "203.0.113.1" : "10.66.10.1"
            let hop2 = (viaLabel == "direct" || viaLabel == "wan") ? "203.0.113.254" : "198.51.100.1"
            let out = """
            traceroute to \(target) (\(syntheticIP1)), 30 hops max, 46 byte packets
             1  \(lanIP)  0.412 ms  0.388 ms  0.371 ms
             2  \(hop1)  4.210 ms  4.105 ms  4.088 ms
             3  \(hop2)  16.842 ms  16.510 ms  16.612 ms
             4  \(syntheticIP1)  33.914 ms  34.120 ms  33.805 ms
            """
            appendLog("diag trace \(target) -> ok")
            return SSHResult(code: 0, out: out + "\n", err: "")

        case "lookup":
            let resolver = (currentDNSMode == "direct" ? dnsRU.first : dnsGlobal.first) ?? "1.1.1.1"
            let out = """
            Server:    \(resolver)
            Address 1: \(resolver)

            Name:      \(target)
            Address 1: \(syntheticIP1)
            Address 2: \(syntheticIP2)
            """
            appendLog("diag lookup \(target) -> ok")
            return SSHResult(code: 0, out: out + "\n", err: "")

        default:
            return SSHResult(code: 1, out: "", err: "Неизвестный тип диагностики.")
        }
    }

    // MARK: - Safe Apply

    private func handleSafeArm(args: [String], stdin: Data?) -> SSHResult {
        let secs = Int(args.first ?? "") ?? RouterService.confirmSeconds
        if !safeArmed {
            safeSnapshot = makeSnapshot()
        }
        safeArmed = true
        safeDeadline = Date().addingTimeInterval(TimeInterval(max(10, secs)))
        let title = String(decoding: stdin ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty && !safeTitles.contains(title) {
            safeTitles.append(title)
        }
        appendLog("safe-arm \(secs)s -> armed")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func renderSafeStatus() -> String {
        guard safeArmed else { return "armed=0\n" }
        let remaining = Int(ceil(safeDeadline.timeIntervalSinceNow))
        if remaining <= 0 {
            _ = handleSafeRollback()
            return "armed=0\n"
        }
        var lines = ["armed=1", "remaining=\(remaining)"]
        for t in safeTitles { lines.append("title=\(t)") }
        return lines.joined(separator: "\n") + "\n"
    }

    private func handleSafeConfirm() -> SSHResult {
        safeArmed = false
        safeDeadline = .distantPast
        safeTitles.removeAll()
        safeSnapshot = nil
        appendLog("safe-confirm -> ok")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    private func handleSafeRollback() -> SSHResult {
        if let snap = safeSnapshot {
            restoreSnapshot(snap)
        }
        safeArmed = false
        safeDeadline = .distantPast
        safeTitles.removeAll()
        safeSnapshot = nil
        appendLog("safe-rollback -> restored")
        return SSHResult(code: 0, out: "ok\n", err: "")
    }

    // MARK: - Shell Parsing Utilities

    private func parseHelperArgs(from command: String) -> [String] {
        let afterHelper: Substring
        if let range = command.range(of: RouterHelperScript.path) {
            afterHelper = command[range.upperBound...]
        } else if let range = command.range(of: "pilot.sh") {
            afterHelper = command[range.upperBound...]
        } else {
            return []
        }
        return tokenizeShellWords(String(afterHelper))
    }

    private func tokenizeShellWords(_ input: String) -> [String] {
        var words: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var hasToken = false
        var iterator = input.makeIterator()

        while let ch = iterator.next() {
            if inSingle {
                if ch == "'" {
                    inSingle = false
                } else {
                    current.append(ch)
                }
            } else if inDouble {
                if ch == "\"" {
                    inDouble = false
                } else if ch == "\\", let next = iterator.next() {
                    current.append(next)
                } else {
                    current.append(ch)
                }
            } else {
                if ch == "'" {
                    inSingle = true
                    hasToken = true
                } else if ch == "\"" {
                    inDouble = true
                    hasToken = true
                } else if ch.isWhitespace {
                    if hasToken {
                        words.append(current)
                        current = ""
                        hasToken = false
                    }
                } else if ch == "\\" {
                    if let next = iterator.next() {
                        current.append(next)
                        hasToken = true
                    }
                } else {
                    current.append(ch)
                    hasToken = true
                }
            }
        }
        if hasToken {
            words.append(current)
        }
        return words
    }

    private func extractArg(after token: String, in command: String) -> String? {
        guard let range = command.range(of: token) else { return nil }
        let rest = String(command[range.upperBound...])
        return tokenizeShellWords(rest).first
    }

    private func parseKV(_ data: Data?) -> [String: String] {
        guard let data else { return [:] }
        let text = String(decoding: data, as: UTF8.self)
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let v = String(line[line.index(after: eq)...])
            out[k] = v
        }
        return out
    }

    private func parseDNSList(_ raw: String) -> [String] {
        raw.replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}
