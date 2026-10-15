import Foundation

/// How the app reaches the router. SSH is the live path; HTTPS (LuCI ubus)
/// is a seam for later zones — profiles may already store it.
enum RouterTransportKind: String, Codable, Sendable, Hashable {
    case ssh
    case https
}

/// Network identity of a router: host, port, and (for SSH) login name.
struct RouterEndpoint: Codable, Equatable, Hashable, Sendable {
    var kind: RouterTransportKind
    var host: String
    /// SSH default 22; HTTPS/LuCI default 443.
    var port: Int
    /// SSH user. Ignored for HTTPS until ubus session login is wired.
    var username: String

    static func ssh(host: String, port: Int = 22, username: String = "root") -> RouterEndpoint {
        RouterEndpoint(kind: .ssh, host: host, port: port, username: username)
    }

    static func https(host: String, port: Int = 443) -> RouterEndpoint {
        RouterEndpoint(kind: .https, host: host, port: port, username: "")
    }

    var displayAddress: String {
        switch kind {
        case .ssh:
            let user = username == "root" ? "" : "\(username)@"
            return port == 22 ? "\(user)\(host)" : "\(user)\(host):\(port)"
        case .https:
            return port == 443 ? "https://\(host)" : "https://\(host):\(port)"
        }
    }
}

/// One saved router. Password lives in Keychain under `credentialsRef` (the
/// profile UUID), not in this struct.
struct RouterProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var name: String
    var endpoint: RouterEndpoint
    /// Last successful `caps` helper output (or empty). Z3 may replace with a
    /// structured snapshot; Z6 can show a short label from this text.
    var lastCaps: String

    /// Keychain account for this profile's password.
    var credentialsRef: String { id.uuidString }

    init(
        id: UUID = UUID(),
        name: String,
        endpoint: RouterEndpoint,
        lastCaps: String = ""
    ) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
        self.lastCaps = lastCaps
    }

    /// Default display name from the host address.
    static func defaultName(forHost host: String) -> String {
        host
    }
}
