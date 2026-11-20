import Foundation
import RouterPilotSSH

struct SSHResult {
    let code: Int32
    let out: String
    let err: String
    var transportKind: SSHTransportError.Kind? = nil
    /// Set when the transport failed after the exec request was submitted.
    var commandMayHaveStarted: Bool = false

    var ok: Bool { code == 0 }
    var authFailed: Bool { code == 255 && err.contains("Permission denied") }
    var hostKeyChanged: Bool { code == 255 && err.contains("Host key verification failed") }
    var isTransientTransport: Bool {
        guard let transportKind else { return false }
        return transportKind == .timeout || transportKind == .network || transportKind == .closed
    }
}

enum SSHError: LocalizedError {
    case failed(String)
    case transport(SSHTransportError.Kind, String)

    var errorDescription: String? {
        switch self {
        case .failed(let m), .transport(_, let m): return m
        }
    }

    var isTransientTransport: Bool {
        if case .transport(let kind, _) = self {
            return kind == .timeout || kind == .network || kind == .closed
        }
        return false
    }
}

/// Runs commands on the router as root. The router runs Dropbear.
///
/// Authentication requires a non-empty administrator password.
///
/// The connection is kept open and reused: the first call opens the TCP/SSH
/// session, every following call rides on it and completes in tens of
/// milliseconds instead of a full handshake. Transient failures are retried
/// once.
///
/// Both platforms keep the SSH connection inside this process. There is no
/// control socket for another local process to join.
struct SSHClient {
    let host: String
    var password: String? = nil
    var validateSession: (@MainActor @Sendable () throws -> Void)? = nil
    var commandRunner: (@MainActor (String, Data?, Int, Bool) async throws -> SSHResult)? = nil

    private static let statsLaneSubcommands: Set<String> = ["stats", "client-rates"]
    /// iface-live is intentionally absent: a full iface-list on this lane can take 20 s
    /// and would starve the short live-port read used after Apply.
    private static let pollLaneSubcommands: Set<String> = [
        "health", "status", "safe-status", "probe", "stats", "client-rates", "iface-list",
    ]
    /// Running these twice after a channel-open timeout or exit 255 is not safe.
    /// `iface-up` / `iface-down` / `iface-delete` are included: exit 255 can mean
    /// the router already ran `ifup`, `ifdown`, or `uci delete`.
    static let mutatingHelperSubcommands: Set<String> = [
        "set-password", "set-mode", "set-wifi", "apply-key", "safe-arm",
        "iface-up", "iface-down", "iface-delete",
    ]

    static func isHelperSubcommandAllowed(_ subcommand: String, lane: String) -> Bool {
        switch SSHSessionPool.normalizedLane(lane) {
        case "stats":
            return statsLaneSubcommands.contains(subcommand)
        case "poll":
            return pollLaneSubcommands.contains(subcommand)
        default:
            return true
        }
    }

    static func isCommandAllowed(_ command: String, lane: String) -> Bool {
        let normalized = SSHSessionPool.normalizedLane(lane)
        if normalized == "main" { return true }
        let prefix = Self.helperCommand + " "
        guard command.hasPrefix(prefix) else { return false }
        let rest = command.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty,
              !rest.contains(";"), !rest.contains("|"), !rest.contains("&"),
              !rest.contains("`"), !rest.contains("$("), !rest.contains("\n") else { return false }
        let subcommand = String(rest.split(whereSeparator: \.isWhitespace).first ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        return isHelperSubcommandAllowed(subcommand, lane: lane)
    }

    func run(_ command: String, stdin: Data? = nil, connectTimeout: Int = 6, retry: Bool = true, timeout: Int = 90, lane: String = "main") async throws -> SSHResult {
        guard Self.isCommandAllowed(command, lane: lane) else {
            throw SSHError.failed("Команда недоступна на канале \(lane)")
        }
        try Task.checkCancellation()
        try await validateSession?()
        var r: SSHResult
        if let commandRunner { r = try await commandRunner(command, stdin, connectTimeout, retry) }
        else { r = try await runOnce(command, stdin: stdin, connectTimeout: connectTimeout, timeout: timeout, lane: lane) }
        try Task.checkCancellation()
        try await validateSession?()
        if Self.shouldRetry(command: command, result: r, retry: retry), commandRunner == nil {
            // Exit 255 with an active channel is not evicted by the pool. Drop this
            // lane so the retry cannot reuse the same dead socket.
            await SSHSessionPool.shared.dropAndWait(host: host, lane: lane)
            try await Task.sleep(for: .milliseconds(150))
            try await validateSession?()
            r = try await runOnce(command, stdin: stdin, connectTimeout: connectTimeout, timeout: timeout, lane: lane)
            try Task.checkCancellation()
            try await validateSession?()
        }
        return r
    }

    /// A second attempt is safe only when the first one did not already run on the router.
    /// Mutating helpers are not repeated after a submitted exec or a remote exit 255.
    static func shouldRetry(command: String, result: SSHResult, retry: Bool) -> Bool {
        guard retry, result.code == 255 else { return false }
        guard result.isTransientTransport || isTransient(result.err) else { return false }
        if let sub = helperSubcommand(in: command), mutatingHelperSubcommands.contains(sub) {
            if result.commandMayHaveStarted || !result.isTransientTransport {
                return false
            }
        }
        return true
    }

    /// The helper verb after `pilot.sh`, if this command invokes the helper.
    static func helperSubcommand(in command: String) -> String? {
        guard let range = command.range(of: "pilot.sh") else { return nil }
        let rest = command[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = rest.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        guard let word = trimmed.split(whereSeparator: \.isWhitespace).first else { return nil }
        let name = String(word).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        return name.isEmpty ? nil : name
    }

    /// Runs a helper subcommand and returns stdout, or throws with stderr.
    /// Each argument reaches the helper as one word, whatever it contains.
    func helper(_ args: String..., stdin: Data? = nil, timeout: Int = 90, lane: String = "main") async throws -> String {
        try await helper(args, stdin: stdin, timeout: timeout, lane: lane)
    }

    func helper(_ args: [String], stdin: Data? = nil, timeout: Int = 90, lane: String = "main", retry: Bool = true) async throws -> String {
        guard let subcommand = args.first, Self.isHelperSubcommandAllowed(subcommand, lane: lane) else {
            throw SSHError.failed("Команда \(args.first ?? "") недоступна на канале \(lane)")
        }
        // Mutating helpers, including iface-up/down/delete, must not run twice.
        let allowRetry = retry && !Self.mutatingHelperSubcommands.contains(subcommand)
        let r = try await run(Self.helperCommand + " " + args.map(Self.quote).joined(separator: " "), stdin: stdin, retry: allowRetry, timeout: timeout, lane: lane)
        guard r.ok else {
            let msg = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            if let kind = r.transportKind, !r.authFailed, !r.hostKeyChanged {
                throw SSHError.transport(kind, msg.isEmpty ? "Команда завершилась с кодом \(r.code)" : msg)
            }
            throw SSHError.failed(msg.isEmpty ? "Команда завершилась с кодом \(r.code)" : msg)
        }
        return r.out
    }

    /// How the helper is started; PILOT_CLIENT names the platform in the
    /// router's command journal (/tmp/pilot-cmdlog).
    static var helperCommand: String {
        #if os(iOS)
        "PILOT_CLIENT=ios sh \(quote(RouterHelperScript.path))"
        #else
        "PILOT_CLIENT=mac sh \(quote(RouterHelperScript.path))"
        #endif
    }

    /// Quotes a word for the router's shell. Plain words stay as they are so
    /// commands read the same in logs; anything else goes in single quotes.
    static func quote(_ s: String) -> String {
        if s.range(of: "^[A-Za-z0-9@%+=:,./_-]+$", options: .regularExpression) != nil { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func isTransient(_ err: String) -> Bool {
        err.contains("No route to host")
            || err.contains("Connection timed out")
            || err.contains("Operation timed out")
            || err.localizedCaseInsensitiveContains("timed out")
            || err.contains("Connection refused")
            || err.contains("Connection reset")
            || err.contains("Connection closed")
            || err.contains("Broken pipe")
    }

    static func isTransient(_ error: Error) -> Bool {
        // Cancellation is the caller stopping, not a dead link. Treating it as
        // transient made Safe Apply look successful and skip rollback.
        if error is CancellationError { return false }
        if let ssh = error as? SSHError, ssh.isTransientTransport { return true }
        if let transport = error as? SSHTransportError {
            return transport.kind == .timeout || transport.kind == .network || transport.kind == .closed
        }
        return isTransient(error.localizedDescription)
    }
}

extension SSHClient {
    func dropMaster() {
        SSHSessionPool.shared.drop(host: host)
    }

    static func dropAllConnections() {
        SSHSessionPool.shared.dropAll()
    }

    static func forgetHostKey(_ host: String) {
        SSHSessionPool.forgetHostKey(host: host)
    }

    static func hasKnownHostKey(_ host: String) -> Bool {
        SSHSessionPool.hasKnownHostKey(host: host)
    }

    /// Transport failures come back as exit code 255 with an OpenSSH-style
    /// message so RouterService can handle them consistently.
    private func runOnce(_ command: String, stdin: Data?, connectTimeout: Int, timeout: Int, lane: String) async throws -> SSHResult {
        do {
            let r = try await SSHSessionPool.shared.run(
                host: host,
                password: password,
                command: command,
                stdin: stdin,
                connectTimeout: connectTimeout,
                timeout: timeout,
                lane: lane
            )
            return SSHResult(
                code: r.exitCode,
                out: String(decoding: r.stdout, as: UTF8.self),
                err: String(decoding: r.stderr, as: UTF8.self)
            )
        } catch {
            if error is CancellationError {
                throw CancellationError()
            }
            let transport = error as? SSHTransportError
            return SSHResult(
                code: 255,
                out: "",
                err: Self.transportMessage(error),
                transportKind: transport?.kind,
                commandMayHaveStarted: transport?.commandMayHaveStarted ?? false
            )
        }
    }

    /// Keeps "Host key verification failed" visible when NIO wraps the transport error.
    private static func transportMessage(_ error: Error) -> String {
        if let transport = error as? SSHTransportError { return transport.message }
        let ns = error as NSError
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            let inner = transportMessage(underlying)
            if inner.contains("Host key verification failed") { return inner }
        }
        return error.localizedDescription
    }
}
