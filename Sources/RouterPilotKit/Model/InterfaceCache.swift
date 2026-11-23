import Foundation

/// Caches router network interfaces per router identity (SHA256 SSH host key fingerprint).
/// This prevents interface data from disappearing during transient disconnections or partial status polls,
/// and prevents interface collisions between different routers sharing the same LAN IP address.
public enum InterfaceCache {
    public static func url(fingerprint: String) -> URL? {
        let trimmed = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let safe = trimmed.replacingOccurrences(of: "[^A-Za-z0-9_.-]", with: "_", options: .regularExpression)
        guard !safe.isEmpty, let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("RouterPilot", isDirectory: true).appendingPathComponent("interfaces-\(safe).json")
    }

    public static func load(fingerprint: String) -> [NetworkInterfaceInfo]? {
        guard let url = url(fingerprint: fingerprint),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([NetworkInterfaceInfo].self, from: data) else {
            return nil
        }
        return list
    }

    public static func save(_ interfaces: [NetworkInterfaceInfo], forFingerprint fingerprint: String) {
        guard let url = url(fingerprint: fingerprint) else { return }
        // Ensure no passwords or secrets: NetworkInterfaceInfo contains no credentials.
        guard let data = try? JSONEncoder().encode(interfaces) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public static func saveAsync(_ interfaces: [NetworkInterfaceInfo], forFingerprint fingerprint: String) {
        Task.detached(priority: .utility) {
            await CachePersistence.shared.writeInterfaces(interfaces, fingerprint: fingerprint)
        }
    }

    public static func remove(fingerprint: String) {
        guard let url = url(fingerprint: fingerprint) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
