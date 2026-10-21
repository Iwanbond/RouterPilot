import Foundation

/// The router's last answers, kept between launches so pages open with data
/// right away while fresh answers load in the background. Stored per router
/// address as the helper's raw text, and dropped whole when the helper
/// changes, because its output format may have changed with it.
struct RouterCache: Codable {
    var helper = ""
    var texts: [String: String] = [:]
    var times: [String: Date] = [:]

    /// Helper commands worth keeping. `keys` and the journal are not: they
    /// are only shown on demand.
    static let commands: Set<String> = ["caps", "settings", "status", "devices", "domains", "leases", "dns", "adblock", "wifi-air", "device-info", "clients-json"]

    subscript(_ command: String) -> String? { texts[command] }

    mutating func store(_ command: String, _ text: String, at time: Date = Date()) {
        guard Self.commands.contains(command) else { return }
        texts[command] = command == "settings" ? Self.withoutSecrets(text) : text
        times[command] = time
    }

    mutating func drop(_ command: String) {
        texts[command] = nil
        times[command] = nil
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

    private static func url(host: String) -> URL? {
        let safe = host.replacingOccurrences(of: "[^A-Za-z0-9.-]", with: "_", options: .regularExpression)
        guard !safe.isEmpty, let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("RouterPilot", isDirectory: true).appendingPathComponent("router-\(safe).json")
    }
}
