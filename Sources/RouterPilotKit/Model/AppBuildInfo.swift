import Foundation

enum AppBuildInfo {
    /// Marketing version from the app bundle. The only copy of the version string.
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    /// `RouterPilot/<version>`. The token is `version` with characters outside
    /// the User-Agent token alphabet turned into `-`. An empty result is `unknown`.
    static var userAgent: String {
        "RouterPilot/\(userAgentVersionToken)"
    }

    static var userAgentVersionToken: String {
        userAgentVersionToken(from: version)
    }

    static func userAgentVersionToken(from version: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._+-")
        let mapped = String(version.map { allowed.contains($0) ? $0 : "-" })
        let token = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return token.isEmpty ? "unknown" : token
    }

    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }

    static var label: String { "\(version) (\(build))" }
}
