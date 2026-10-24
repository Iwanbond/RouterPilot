import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Compact router glance for Home Screen widgets. Written by the app into the
/// App Group; the WidgetKit extension only reads it and never talks to the
/// router (no SSH credentials or network in the extension).
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public var updatedAt: Date
    public var hostname: String
    public var routerModel: String?
    public var firmware: String?
    public var exitCountry: String?
    public var connectedDevices: Int?
    public var watchdogInstalled: Bool?
    /// Name and traffic of the device that moved the most data this accounting period.
    public var busiestDevice: String?
    /// Short VPN line, e.g. "VPN включён" / "VPN выключен" / "VPN не отвечает".
    public var vpnHeadline: String
    /// Path detail from `RouterStatus.pathTitle`.
    public var vpnPath: String
    public var downMbit: Double?
    public var upMbit: Double?
    public var watchdogRunning: Bool
    public var zapretRunning: Bool
    public var ruReachable: Bool
    /// True when the app currently holds an SSH session.
    public var connected: Bool

    public static let kind = "RouterPilotStatus"
    public static let appGroupID = "group.local.vanya.routerpilot"
    private static let fileName = "widget-snapshot.json"

    public init(
        updatedAt: Date,
        hostname: String,
        vpnHeadline: String,
        vpnPath: String,
        downMbit: Double?,
        upMbit: Double?,
        watchdogRunning: Bool,
        zapretRunning: Bool,
        ruReachable: Bool,
        connected: Bool,
        routerModel: String? = nil,
        firmware: String? = nil,
        exitCountry: String? = nil,
        connectedDevices: Int? = nil,
        watchdogInstalled: Bool? = nil,
        busiestDevice: String? = nil
    ) {
        self.updatedAt = updatedAt
        self.hostname = hostname
        self.routerModel = routerModel
        self.firmware = firmware
        self.exitCountry = exitCountry
        self.connectedDevices = connectedDevices
        self.watchdogInstalled = watchdogInstalled
        self.busiestDevice = busiestDevice
        self.vpnHeadline = vpnHeadline
        self.vpnPath = vpnPath
        self.downMbit = downMbit
        self.upMbit = upMbit
        self.watchdogRunning = watchdogRunning
        self.zapretRunning = zapretRunning
        self.ruReachable = ruReachable
        self.connected = connected
    }

    public static var empty: WidgetSnapshot {
        WidgetSnapshot(
            updatedAt: .distantPast,
            hostname: "",
            vpnHeadline: "Нет данных",
            vpnPath: "Откройте RouterPilot",
            downMbit: nil,
            upMbit: nil,
            watchdogRunning: false,
            zapretRunning: false,
            ruReachable: false,
            connected: false
        )
    }

    public static var placeholder: WidgetSnapshot {
        WidgetSnapshot(
            updatedAt: Date(),
            hostname: "home-router",
            vpnHeadline: "VPN включён",
            vpnPath: "Основной туннель",
            downMbit: 42.5,
            upMbit: 8.1,
            watchdogRunning: true,
            zapretRunning: true,
            ruReachable: true,
            connected: true
        )
    }

    static func make(
        status: RouterStatus?,
        rate: RatePoint?,
        connected: Bool,
        routerModel: String? = nil,
        firmware: String? = nil,
        exitCountry: String? = nil,
        connectedDevices: Int? = nil,
        watchdogInstalled: Bool? = nil,
        busiestDevice: String? = nil,
        at time: Date = Date()
    ) -> WidgetSnapshot {
        guard let status else {
            var empty = Self.empty
            empty.updatedAt = time
            return empty
        }
        let active = status.tunnels.first { $0.id == status.activePath }
        let tunnelDown = !status.isDirect && active?.alive == false
        let headline: String
        if status.isDirect {
            headline = "VPN выключен"
        } else if tunnelDown {
            headline = "VPN не отвечает"
        } else {
            headline = "VPN включён"
        }
        return WidgetSnapshot(
            updatedAt: time,
            hostname: status.hostname,
            vpnHeadline: headline,
            vpnPath: status.pathTitle,
            downMbit: rate.map { $0.vpnDown + $0.directDown },
            upMbit: rate.map { $0.vpnUp + $0.directUp },
            watchdogRunning: status.watchdogRunning,
            zapretRunning: status.zapretRunning,
            ruReachable: status.ruReachable,
            connected: connected,
            routerModel: routerModel,
            firmware: firmware,
            exitCountry: exitCountry,
            connectedDevices: connectedDevices,
            watchdogInstalled: watchdogInstalled,
            busiestDevice: busiestDevice
        )
    }

    func differsMeaningfully(from previous: WidgetSnapshot) -> Bool {
        hostname != previous.hostname || vpnHeadline != previous.vpnHeadline ||
            vpnPath != previous.vpnPath || connected != previous.connected ||
            connectedDevices != previous.connectedDevices || exitCountry != previous.exitCountry ||
            routerModel != previous.routerModel || firmware != previous.firmware ||
            watchdogInstalled != previous.watchdogInstalled || busiestDevice != previous.busiestDevice ||
            downText != previous.downText || upText != previous.upText
    }

    public var downText: String {
        downMbit.map { Format.mbit($0) } ?? "—"
    }

    public var upText: String {
        upMbit.map { Format.mbit($0) } ?? "—"
    }

    public var protectionLine: String {
        var parts: [String] = []
        if watchdogInstalled == true { parts.append(watchdogRunning ? "Сторож ✓" : "Сторож ✗") }
        parts.append(zapretRunning ? "zapret ✓" : "zapret ✗")
        parts.append(ruReachable ? "RU ✓" : "RU ✗")
        return parts.joined(separator: " · ")
    }
}

public enum WidgetSnapshotStore {
    private static var fileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID)?
            .appendingPathComponent("widget-snapshot.json")
    }

    public static func load() -> WidgetSnapshot {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else {
            return .empty
        }
        return snap
    }

    static func save(_ snapshot: WidgetSnapshot) {
        guard let url = fileURL,
              let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
        reloadTimelines()
    }

    static func publish(status: RouterStatus?, rate: RatePoint?, connected: Bool,
                        routerModel: String?, firmware: String?, exitCountry: String?, connectedDevices: Int?,
                        watchdogInstalled: Bool?, busiestDevice: String? = nil) {
        let next = WidgetSnapshot.make(status: status, rate: rate, connected: connected,
                                       routerModel: routerModel, firmware: firmware,
                                       exitCountry: exitCountry, connectedDevices: connectedDevices,
                                       watchdogInstalled: watchdogInstalled, busiestDevice: busiestDevice)
        let previous = load()
        if !next.differsMeaningfully(from: previous), next.updatedAt.timeIntervalSince(previous.updatedAt) < 60 { return }
        save(next)
    }

    static func clear() {
        save(.empty)
    }

    private static func reloadTimelines() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
        #endif
    }
}
