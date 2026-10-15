import Foundation

/// Thin seam for LuCI ubus JSON-RPC over HTTPS (`POST /ubus` → `session.login`).
/// Not wired for live commands yet — Z3+ will fill session + call dispatch.
/// Profiles may already store `kind: .https` so Z6 can offer the choice.
struct UbusHTTPSTransport: RouterTransport {
    let host: String
    var port: Int = 443
    var password: String? = nil

    init(host: String, port: Int = 443, password: String? = nil) {
        self.host = host
        self.port = port
        self.password = password
    }

    init(endpoint: RouterEndpoint, password: String?) {
        self.host = endpoint.host
        self.port = endpoint.port
        self.password = password
    }

    func run(
        _ command: String,
        stdin: Data? = nil,
        connectTimeout: Int = 6,
        retry: Bool = true
    ) async throws -> SSHResult {
        throw SSHError.failed(
            "HTTPS/ubus транспорт ещё не подключён (\(host):\(port)). Выберите профиль с SSH."
        )
    }

    func dropMaster() {}
}
