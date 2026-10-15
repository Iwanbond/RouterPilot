import Foundation

/// Byte-pipe to a router: run a shell command, optionally with stdin.
/// SSH is implemented; HTTPS/ubus is a typed seam for later zones.
protocol RouterTransport: Sendable {
    func run(
        _ command: String,
        stdin: Data?,
        connectTimeout: Int,
        retry: Bool
    ) async throws -> SSHResult

    /// Tears down a reused session (OpenSSH control master / Citadel pool entry).
    func dropMaster()
}

extension RouterTransport {
    /// Defaulted entry point for `any RouterTransport` (protocol requirements
    /// cannot carry default arguments when used as an existential).
    func exec(
        _ command: String,
        stdin: Data? = nil,
        connectTimeout: Int = 6,
        retry: Bool = true
    ) async throws -> SSHResult {
        try await run(command, stdin: stdin, connectTimeout: connectTimeout, retry: retry)
    }

    /// Runs a helper subcommand and returns stdout, or throws with stderr.
    func helper(_ args: String..., stdin: Data? = nil) async throws -> String {
        try await helper(Array(args), stdin: stdin)
    }

    func helper(_ args: [String], stdin: Data? = nil) async throws -> String {
        let r = try await exec(
            SSHClient.helperCommand + " " + args.map(SSHClient.quote).joined(separator: " "),
            stdin: stdin
        )
        guard r.ok else {
            let msg = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SSHError.failed(msg.isEmpty ? "Команда завершилась с кодом \(r.code)" : msg)
        }
        return r.out
    }
}
