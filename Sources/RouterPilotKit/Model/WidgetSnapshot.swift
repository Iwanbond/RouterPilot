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
    /// Short VPN line, the same phrase as the router card.
    public var vpnHeadline: String
    public var model: String
    /// First two words of the firmware, as on the router card.
    public var firmware: String
    /// Exit country already resolved by the app. Never a country from another address.
    public var country: String
    /// Confirmed online devices, or "—" until this session has read the list.
    public var onlineText: String
    /// Busiest Wi‑Fi station, only when a real leader was measured.
    public var busyWiFi: String?
    /// True while the numbers were restored from disk and the router has not confirmed them.
    public var fromCache: Bool

    public static let kind = "RouterPilotStatus"
    public static let appGroupID = "group.local.vanya.routerpilot"
    private static let fileName = "widget-snapshot.json"

    public init(
        updatedAt: Date,
        hostname: String,
        vpnHeadline: String,
        model: String,
        firmware: String,
        country: String,
        onlineText: String,
        busyWiFi: String?,
        fromCache: Bool
    ) {
        self.updatedAt = updatedAt
        self.hostname = hostname
        self.vpnHeadline = vpnHeadline
        self.model = model
        self.firmware = firmware
        self.country = country
        self.onlineText = onlineText
        self.busyWiFi = busyWiFi
        self.fromCache = fromCache
    }

    public static var empty: WidgetSnapshot {
        WidgetSnapshot(
            updatedAt: .distantPast,
            hostname: "",
            vpnHeadline: "Нет данных",
            model: "",
            firmware: "",
            country: "страна неизвестна",
            onlineText: "—",
            busyWiFi: nil,
            fromCache: false
        )
    }

    public static var placeholder: WidgetSnapshot {
        WidgetSnapshot(
            updatedAt: Date(),
            hostname: "home-router",
            vpnHeadline: "VPN включён",
            model: "Router AX6000",
            firmware: "OpenWrt 24.10",
            country: "Нидерланды",
            onlineText: "12",
            busyWiFi: "Телевизор · приём 40 Мбит/с / отдача 2 Мбит/с",
            fromCache: false
        )
    }

    /// `updatedAt` is the time of the last live status or health reading.
    /// Writing the file must not pretend the router answered just now.
    static func make(
        status: RouterStatus?,
        updatedAt: Date,
        model: String,
        firmware: String,
        country: String,
        onlineText: String,
        busyWiFi: String?,
        fromCache: Bool
    ) -> WidgetSnapshot {
        guard let status else { return .empty }
        return WidgetSnapshot(
            updatedAt: updatedAt,
            hostname: status.hostname,
            vpnHeadline: status.glanceHeadline,
            model: model,
            firmware: firmware,
            country: country,
            onlineText: onlineText,
            busyWiFi: busyWiFi,
            fromCache: fromCache
        )
    }
}

public enum WidgetSnapshotStore {
    private static let defaultsKey = "widgetSnapshot.v1"

    private static var fileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID)?
            .appendingPathComponent("widget-snapshot.json")
    }

    public static func load() -> WidgetSnapshot {
        if let url = fileURL,
           let data = try? Data(contentsOf: url),
           let snap = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) {
            return snap
        }
        if let data = UserDefaults(suiteName: WidgetSnapshot.appGroupID)?.data(forKey: defaultsKey),
           let snap = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) {
            return snap
        }
        return .empty
    }

    static func save(_ snapshot: WidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        if let url = fileURL {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic])
        }
        UserDefaults(suiteName: WidgetSnapshot.appGroupID)?.set(data, forKey: defaultsKey)
        reloadTimelines()
    }

    static func publish(
        status: RouterStatus?,
        updatedAt: Date,
        model: String,
        firmware: String,
        country: String,
        onlineText: String,
        busyWiFi: String?,
        fromCache: Bool
    ) {
        save(.make(
            status: status,
            updatedAt: updatedAt,
            model: model,
            firmware: firmware,
            country: country,
            onlineText: onlineText,
            busyWiFi: busyWiFi,
            fromCache: fromCache
        ))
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
