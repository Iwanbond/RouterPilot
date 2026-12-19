import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Constants, address validation, offline lookups, and network-isolation guards for Demo Mode (#78).
public enum DemoMode {
    public static let host = "10.1.1.300"
    public static let password = "Trevor"
    public static let routerModel = "GL.iNet GL-MT6000"
    public static let defaultHostname = "Flint2"
    public static let defaultFirmware = "OpenWrt 25.12.0 r28741-4c9a12b8"

    private static let guardLock = NSLock()
    private static var _isOfflineActive = false

    /// Thread-safe flag indicating that Demo Mode is active and outbound network I/O must not run.
    public static var isOfflineActive: Bool {
        get {
            guardLock.lock()
            defer { guardLock.unlock() }
            return _isOfflineActive
        }
        set {
            guardLock.lock()
            _isOfflineActive = newValue
            guardLock.unlock()
        }
    }

    public static func isDemoHost(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines) == host
    }

    public static func matchesCredentials(host rawHost: String, password rawPassword: String) -> Bool {
        isDemoHost(rawHost) && rawPassword == password
    }

    /// Validates a router address typed by the user.
    /// Explicitly accepts `10.1.1.300` as the Demo Mode trigger while rejecting other invalid IPv4 strings.
    public static func isValidRouterAddress(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 253 else { return false }
        if isDemoHost(trimmed) { return true }
        guard !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else { return false }
        if trimmed.contains("://") || trimmed.contains("/") || trimmed.contains("@") { return false }

        // Check IPv6 literal (with optional [brackets] and %zone).
        if trimmed.contains(":") {
            var candidate = trimmed
            if candidate.hasPrefix("[") && candidate.hasSuffix("]") {
                candidate = String(candidate.dropFirst().dropLast())
            }
            if let zone = candidate.firstIndex(of: "%") {
                candidate = String(candidate[..<zone])
            }
            return isValidIPv6(candidate)
        }

        // Pure numeric / dotted-decimal input must be a valid IPv4 (except the explicit demo trigger above).
        if trimmed.unicodeScalars.allSatisfy({ ($0.value >= 48 && $0.value <= 57) || $0.value == 46 }) {
            return isValidIPv4(trimmed)
        }

        // Otherwise allow a valid RFC 1123 hostname containing at least one ASCII letter.
        return isValidHostname(trimmed)
    }

    private static func isValidIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.count <= 3,
                  part.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let value = Int(part), (0...255).contains(value) else {
                return false
            }
        }
        return true
    }

    private static func isValidIPv6(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        var addr = in6_addr()
        return s.withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }

    private static func isValidHostname(_ s: String) -> Bool {
        guard !s.hasPrefix("."), !s.hasSuffix(".") else { return false }
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        var hasLetter = false
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return false }
            guard !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
            for scalar in label.unicodeScalars {
                let v = scalar.value
                let isDigit = v >= 48 && v <= 57
                let isUpper = v >= 65 && v <= 90
                let isLower = v >= 97 && v <= 122
                let isHyphen = v == 45
                guard isDigit || isUpper || isLower || isHyphen else { return false }
                if isUpper || isLower { hasLetter = true }
            }
        }
        return hasLetter
    }

    /// Offline country codes for synthetic RFC 5737 documentation IPs used in Demo Mode.
    static func offlineCountryCode(for ip: String) -> String? {
        let trimmed = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case "198.51.100.42": return "NL"
        case "203.0.113.84": return "DE"
        case "198.51.100.77": return "FI"
        case "203.0.113.10": return "SE"
        default:
            if trimmed.hasPrefix("198.51.100.") { return "NL" }
            if trimmed.hasPrefix("203.0.113.") { return "DE" }
            if trimmed.hasPrefix("192.0.2.") { return "FI" }
            return nil
        }
    }

    @MainActor
    static func offlineCountryInfo(for ip: String) -> ExitCountry.Info? {
        offlineCountryCode(for: ip).map(ExitCountry.Info.init(code:))
    }

    /// Offline synthetic route catalog lists so browsing and installing catalog lists works without HTTP.
    static let routeCatalogItems: [RouteCatalog.Item] = [
        RouteCatalog.Item(
            id: "demo-services-streaming",
            title: "streaming",
            fileName: "streaming",
            group: .services,
            resources: [URL(string: "https://demo.invalid/services/streaming")!]
        ),
        RouteCatalog.Item(
            id: "demo-services-ai",
            title: "openai",
            fileName: "openai",
            group: .services,
            resources: [URL(string: "https://demo.invalid/services/openai")!]
        ),
        RouteCatalog.Item(
            id: "demo-services-devtools",
            title: "github",
            fileName: "github",
            group: .services,
            resources: [URL(string: "https://demo.invalid/services/github")!]
        ),
        RouteCatalog.Item(
            id: "demo-names-gaming",
            title: "playstation",
            fileName: "playstation",
            group: .names,
            resources: [URL(string: "https://demo.invalid/names/playstation")!]
        ),
        RouteCatalog.Item(
            id: "demo-names-media",
            title: "youtube",
            fileName: "youtube",
            group: .names,
            resources: [URL(string: "https://demo.invalid/names/youtube")!]
        ),
        RouteCatalog.Item(
            id: "demo-prefixes-regional",
            title: "demo-regional",
            fileName: "demo-regional",
            group: .prefixes,
            resources: [URL(string: "https://demo.invalid/prefixes/demo-regional")!]
        ),
    ]

    static func routeCatalogSplit(for item: RouteCatalog.Item) -> RouteCatalog.Split {
        switch item.fileName {
        case "streaming":
            return RouteCatalog.Split(
                names: ["stream.example", "cdn-video.example", "movies.example"],
                prefixes: ["198.51.100.0/26"],
                skipped: 0
            )
        case "openai":
            return RouteCatalog.Split(
                names: ["ai-chat.example", "api-ai.example", "models.example"],
                prefixes: ["198.51.100.64/26"],
                skipped: 0
            )
        case "github":
            return RouteCatalog.Split(
                names: ["git-host.example", "packages.example", "docs-dev.example"],
                prefixes: ["203.0.113.0/26"],
                skipped: 0
            )
        case "playstation":
            return RouteCatalog.Split(
                names: ["playstation.net", "sonyentertainmentnetwork.com", "psn-store.example"],
                prefixes: [],
                skipped: 0
            )
        case "youtube":
            return RouteCatalog.Split(
                names: ["video-hub.example", "yt-media.example", "live-stream.example"],
                prefixes: [],
                skipped: 0
            )
        default:
            return RouteCatalog.Split(
                names: [],
                prefixes: ["203.0.113.64/26", "192.0.2.0/25"],
                skipped: 0
            )
        }
    }
}
