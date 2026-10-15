import Foundation

/// SSH transport: Citadel (iOS) / OpenSSH (macOS) via `SSHClient`.
/// Username and port come from the selected `RouterProfile` endpoint.
struct SSHTransport: RouterTransport {
    let host: String
    var port: Int = 22
    var username: String = "root"
    var password: String? = nil

    init(host: String, port: Int = 22, username: String = "root", password: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }

    init(endpoint: RouterEndpoint, password: String?) {
        self.host = endpoint.host
        self.port = endpoint.port
        self.username = endpoint.username.isEmpty ? "root" : endpoint.username
        self.password = password
    }

    private var client: SSHClient {
        SSHClient(host: host, port: port, username: username, password: password)
    }

    func run(
        _ command: String,
        stdin: Data? = nil,
        connectTimeout: Int = 6,
        retry: Bool = true
    ) async throws -> SSHResult {
        try await client.run(command, stdin: stdin, connectTimeout: connectTimeout, retry: retry)
    }

    func dropMaster() {
        client.dropMaster()
    }
}
