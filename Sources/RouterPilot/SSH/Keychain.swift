import Foundation

/// Stores the router password in Application Support (mode 600).
/// The login keychain was tied to the ad-hoc code signature and popped a
/// system dialog on every launch — and often rejected the password the user
/// typed, because that dialog wants the *keychain* password, not the router’s.
enum Keychain {
    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RouterPilot", isDirectory: true)
            .appendingPathComponent("passwords", isDirectory: true)
    }

    static func password(for host: String) -> String? {
        let u = url(for: host)
        guard let data = try? Data(contentsOf: u), !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for host: String) {
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let u = url(for: host)
        try? Data(password.utf8).write(to: u, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }

    static func delete(for host: String) {
        try? FileManager.default.removeItem(at: url(for: host))
    }

    private static func url(for host: String) -> URL {
        let safe = host.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(safe)
    }
}
