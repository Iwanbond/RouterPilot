import Foundation

/// The router's last answers, kept between launches so pages open with data
/// right away while fresh answers load in the background. Stored per router
/// address as the helper's raw text, and dropped whole when the helper
/// changes, because its output format may have changed with it.
/// Serializes background disk writes off `@MainActor` so polling never blocks UI frames.
actor CachePersistence {
    static let shared = CachePersistence()

    func write(_ snapshot: RouterCache, host: String) {
        snapshot.save(host: host)
    }

    func writeInterfaces(_ interfaces: [NetworkInterfaceInfo], fingerprint: String) {
        InterfaceCache.save(interfaces, forFingerprint: fingerprint)
    }

    func writeWidgetSnapshot(_ snapshot: WidgetSnapshot) {
        WidgetSnapshotStore.save(snapshot)
    }
}

struct RouterCache: Codable, Sendable {
    var helper = ""
    var texts: [String: String] = [:]
    var times: [String: Date] = [:]

    /// Helper commands worth keeping. `keys` and the journal are not: they
    /// are only shown on demand.
    static let commands: Set<String> = ["caps", "settings", "status", "devices", "domains", "leases", "dns", "adblock", "wifi-air", "device-info", "clients-json", "iface-list"]

    subscript(_ command: String) -> String? { texts[command] }

    mutating func store(_ command: String, _ text: String, at time: Date = Date()) {
        guard Self.commands.contains(command) else { return }
        texts[command] = command == "settings" ? Self.withoutSecrets(text) : text
        times[command] = time
    }

    /// Wi‑Fi passwords stay on the router. A missing key means "keep the
    /// current one" to set-wifi, so a page seeded from the cache cannot wipe it.
    static func withoutSecrets(_ settings: String) -> String {
        settings.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in !(line.hasPrefix("wifi") && line.contains("_key=")) }
            .joined(separator: "\n")
    }

    static func load(host: String) -> RouterCache {
        guard let url = url(host: host),
              let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(RouterCache.self, from: data),
              c.helper == RouterHelperScript.version else {
            return RouterCache(helper: RouterHelperScript.version)
        }
        return c
    }

    func save(host: String) {
        guard let url = Self.url(host: host), let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func saveAsync(host: String) {
        let snapshot = self
        Task.detached(priority: .utility) {
            await CachePersistence.shared.write(snapshot, host: host)
        }
    }

    static func remove(host: String) {
        guard let url = url(host: host) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func url(host: String) -> URL? {
        let safe = host.replacingOccurrences(of: "[^A-Za-z0-9.-]", with: "_", options: .regularExpression)
        guard !safe.isEmpty, let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("RouterPilot", isDirectory: true).appendingPathComponent("router-\(safe).json")
    }
}
