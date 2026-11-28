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
    /// Today's total accounted traffic (e.g. "3.4 ГБ"), if available from vnstat.
    public var todayTraffic: String?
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
        fromCache: Bool,
        todayTraffic: String? = nil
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
        self.todayTraffic = todayTraffic
    }

    private enum CodingKeys: String, CodingKey {
        case updatedAt
        case hostname
        case vpnHeadline
        case model
        case firmware
        case country
        case onlineText
        case busyWiFi
        case fromCache
        case todayTraffic
        // Legacy key from v1 / v2 schemas:
        case vpnPath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        self.hostname = try c.decodeIfPresent(String.self, forKey: .hostname) ?? ""
        if let headline = try c.decodeIfPresent(String.self, forKey: .vpnHeadline), !headline.isEmpty {
            self.vpnHeadline = headline
        } else if let legacyPath = try c.decodeIfPresent(String.self, forKey: .vpnPath), !legacyPath.isEmpty {
            self.vpnHeadline = legacyPath
        } else {
            self.vpnHeadline = L("Нет данных")
        }
        self.model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        self.firmware = try c.decodeIfPresent(String.self, forKey: .firmware) ?? ""
        self.country = try c.decodeIfPresent(String.self, forKey: .country) ?? L("страна неизвестна")
        self.onlineText = try c.decodeIfPresent(String.self, forKey: .onlineText) ?? "—"
        self.busyWiFi = try c.decodeIfPresent(String.self, forKey: .busyWiFi)
        self.fromCache = try c.decodeIfPresent(Bool.self, forKey: .fromCache) ?? false
        self.todayTraffic = try c.decodeIfPresent(String.self, forKey: .todayTraffic)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(hostname, forKey: .hostname)
        try c.encode(vpnHeadline, forKey: .vpnHeadline)
        try c.encode(model, forKey: .model)
        try c.encode(firmware, forKey: .firmware)
        try c.encode(country, forKey: .country)
        try c.encode(onlineText, forKey: .onlineText)
        try c.encodeIfPresent(busyWiFi, forKey: .busyWiFi)
        try c.encode(fromCache, forKey: .fromCache)
        try c.encodeIfPresent(todayTraffic, forKey: .todayTraffic)
    }

    public static var empty: WidgetSnapshot {
        WidgetSnapshot(
            updatedAt: .distantPast,
            hostname: "",
            vpnHeadline: L("Нет данных"),
            model: "",
            firmware: "",
            country: L("страна неизвестна"),
            onlineText: "—",
            busyWiFi: nil,
            fromCache: false,
            todayTraffic: nil
        )
    }

    public static var placeholder: WidgetSnapshot {
        WidgetSnapshot(
            updatedAt: Date(),
            hostname: "home-router",
            vpnHeadline: L("туннель работает"),
            model: "Router AX6000",
            firmware: "OpenWrt 24.10",
            country: L("Нидерланды"),
            onlineText: "12",
            busyWiFi: L("Телевизор · приём 40 Мбит/с / отдача 2 Мбит/с"),
            fromCache: false,
            todayTraffic: L("3.4 ГБ")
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
        fromCache: Bool,
        todayTraffic: String? = nil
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
            fromCache: fromCache,
            todayTraffic: todayTraffic
        )
    }
}

public enum WidgetSnapshotStore {
    private static let defaultsKey = "widgetSnapshot.v1"
    private static let lock = NSLock()
    private static var inMemoryFallback: WidgetSnapshot?
    nonisolated(unsafe) static var fileURLOverride: URL?
    nonisolated(unsafe) static var defaultsOverride: UserDefaults?

    private static var activeDefaults: UserDefaults? {
        defaultsOverride ?? UserDefaults(suiteName: WidgetSnapshot.appGroupID)
    }

    private static var fileURL: URL? {
        if let fileURLOverride { return fileURLOverride }
        return FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID)?
            .appendingPathComponent("widget-snapshot.json")
    }

    public static func load() -> WidgetSnapshot {
        if let memory = lock.withLock({ inMemoryFallback }) {
            return memory
        }
        if let url = fileURL,
           let data = try? Data(contentsOf: url),
           let snap = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) {
            return snap
        }
        // Fall back to UserDefaults only when containerURL is completely unavailable
        // to avoid spurious cfprefsd detachment warnings on iOS.
        if fileURL == nil,
           let data = activeDefaults?.data(forKey: defaultsKey),
           let snap = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) {
            return snap
        }
        return .empty
    }

    public static func save(_ snapshot: WidgetSnapshot) {
        lock.withLock { inMemoryFallback = snapshot }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        if let url = fileURL {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            activeDefaults?.removeObject(forKey: defaultsKey)
        } else {
            activeDefaults?.set(data, forKey: defaultsKey)
        }
        reloadTimelines()
    }

    static func resetTestingState() {
        lock.withLock { inMemoryFallback = nil }
        fileURLOverride = nil
        defaultsOverride = nil
    }

    static func resetInMemoryCacheForTesting() {
        lock.withLock { inMemoryFallback = nil }
    }

    static func publish(
        status: RouterStatus?,
        updatedAt: Date,
        model: String,
        firmware: String,
        country: String,
        onlineText: String,
        busyWiFi: String?,
        fromCache: Bool,
        todayTraffic: String? = nil
    ) {
        let snapshot = WidgetSnapshot.make(
            status: status,
            updatedAt: updatedAt,
            model: model,
            firmware: firmware,
            country: country,
            onlineText: onlineText,
            busyWiFi: busyWiFi,
            fromCache: fromCache,
            todayTraffic: todayTraffic
        )
        let token = bumpWriteToken()
        Task.detached(priority: .utility) {
            await CachePersistence.shared.writeWidgetSnapshot(snapshot, token: token)
        }
    }

    static func clear() {
        _ = bumpWriteToken()
        lock.withLock { inMemoryFallback = nil }
        save(.empty)
    }

    static func writeToken() -> Int {
        WriteGuard.token(for: "widget:snapshot")
    }

    static func bumpWriteToken() -> Int {
        WriteGuard.bump("widget:snapshot")
    }

    private static func reloadTimelines() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
        #endif
    }
}
