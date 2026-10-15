import Foundation
#if os(iOS)
import RouterPilotSSH
#endif

struct SSHResult {
    let code: Int32
    let out: String
    let err: String

    var ok: Bool { code == 0 }
    var authFailed: Bool { code == 255 && err.contains("Permission denied") }
    var hostKeyChanged: Bool { code == 255 && err.contains("Host key verification failed") }
}

enum SSHError: LocalizedError {
    case launch(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .launch(let m): return "Не удалось запустить ssh: \(m)"
        case .failed(let m): return m
        }
    }
}

/// Runs commands on the router over SSH. The router usually runs Dropbear.
///
/// Authentication: with no password the account must allow a blank login;
/// with one, password authentication is used. Username and port come from the
/// selected profile (defaults: `root`, 22).
///
/// The connection is kept open and reused: the first call opens the TCP/SSH
/// session, every following call rides on it and completes in tens of
/// milliseconds instead of a full handshake. Transient failures are retried
/// once.
///
/// macOS drives the system `ssh` through a control socket; iOS has no
/// processes and uses the in-process client from RouterPilotSSH (Citadel).
struct SSHClient {
    let host: String
    var port: Int = 22
    var username: String = "root"
    var password: String? = nil

    func run(_ command: String, stdin: Data? = nil, connectTimeout: Int = 6, retry: Bool = true) async throws -> SSHResult {
        let r = try await runOnce(command, stdin: stdin, connectTimeout: connectTimeout)
        if r.code == 255, retry, Self.isTransient(r.err) {
            dropMaster()
            try? await Task.sleep(for: .milliseconds(400))
            return try await runOnce(command, stdin: stdin, connectTimeout: connectTimeout)
        }
        return r
    }

    /// Runs a helper subcommand and returns stdout, or throws with stderr.
    /// Each argument reaches the helper as one word, whatever it contains.
    func helper(_ args: String..., stdin: Data? = nil) async throws -> String {
        try await helper(args, stdin: stdin)
    }

    func helper(_ args: [String], stdin: Data? = nil) async throws -> String {
        let r = try await run(Self.helperCommand + " " + args.map(Self.quote).joined(separator: " "), stdin: stdin)
        guard r.ok else {
            let msg = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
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
            || err.contains("Connection reset")
            || err.contains("Connection closed")
            || err.contains("Broken pipe")
            || err.contains("mux_client")
            || err.contains("control socket")
    }
}

#if os(macOS)
extension SSHClient {
    private var controlPath: String {
        let safeUser = username.replacingOccurrences(of: "/", with: "_")
        return NSTemporaryDirectory() + "routerpilot-\(safeUser)@\(host)-\(port).sock"
    }

    private var sshTarget: String { "\(username)@\(host)" }

    func dropMaster() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-o", "ControlPath=\(controlPath)", "-O", "exit", sshTarget]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    static func forgetHostKey(_ host: String, port: Int = 22) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        // OpenSSH known_hosts uses [host]:port when port ≠ 22.
        p.arguments = ["-R", port == 22 ? host : "[\(host)]:\(port)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    // MARK: askpass

    /// A tiny script that prints the password from an environment variable.
    /// Written once into Application Support with 0700 permissions.
    private static let askpassPath: String = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RouterPilot", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = dir.appendingPathComponent("askpass.sh")
        let body = "#!/bin/sh\nprintf '%s\\n' \"$ROUTERPILOT_PW\"\n"
        if (try? String(contentsOf: url, encoding: .utf8)) != body {
            try? body.write(to: url, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url.path
    }()

    private func runOnce(_ command: String, stdin: Data?, connectTimeout: Int) async throws -> SSHResult {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                var args: [String] = [
                    "-p", "\(port)",
                    "-o", "ConnectTimeout=\(connectTimeout)",
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "LogLevel=ERROR",
                    "-o", "ControlMaster=auto",
                    "-o", "ControlPath=\(controlPath)",
                    "-o", "ControlPersist=60",
                    "-o", "ServerAliveInterval=10",
                    "-o", "NumberOfPasswordPrompts=1",
                ]
                var env = ProcessInfo.processInfo.environment
                if let pw = password, !pw.isEmpty {
                    args += ["-o", "PreferredAuthentications=publickey,password"]
                    env["SSH_ASKPASS"] = Self.askpassPath
                    env["SSH_ASKPASS_REQUIRE"] = "force"
                    env["DISPLAY"] = env["DISPLAY"] ?? ":0"
                    env["ROUTERPILOT_PW"] = pw
                } else {
                    args += ["-o", "BatchMode=yes"]
                }
                args += [sshTarget, command]
                p.arguments = args
                p.environment = env
                let outPipe = Pipe()
                let errPipe = Pipe()
                let inPipe = Pipe()
                p.standardOutput = outPipe
                p.standardError = errPipe
                p.standardInput = inPipe
                do {
                    try p.run()
                } catch {
                    cont.resume(throwing: SSHError.launch(error.localizedDescription))
                    return
                }
                if let stdin {
                    inPipe.fileHandleForWriting.write(stdin)
                }
                try? inPipe.fileHandleForWriting.close()

                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                cont.resume(returning: SSHResult(
                    code: p.terminationStatus,
                    out: String(decoding: outData, as: UTF8.self),
                    err: String(decoding: errData, as: UTF8.self)
                ))
            }
        }
    }
}
#else
extension SSHClient {
    func dropMaster() {
        SSHSessionPool.shared.drop(host: host, port: port, username: username)
    }

    static func dropAllConnections() {
        SSHSessionPool.shared.dropAll()
    }

    static func forgetHostKey(_ host: String, port: Int = 22) {
        SSHSessionPool.forgetHostKey(host: host, port: port)
    }

    /// Transport failures come back as exit code 255 with an OpenSSH-style
    /// message, exactly like the system ssh reports them on macOS.
    private func runOnce(_ command: String, stdin: Data?, connectTimeout: Int) async throws -> SSHResult {
        do {
            let r = try await SSHSessionPool.shared.run(
                host: host,
                port: port,
                username: username,
                password: password,
                command: command,
                stdin: stdin,
                connectTimeout: connectTimeout
            )
            return SSHResult(
                code: r.exitCode,
                out: String(decoding: r.stdout, as: UTF8.self),
                err: String(decoding: r.stderr, as: UTF8.self)
            )
        } catch {
            return SSHResult(code: 255, out: "", err: error.localizedDescription)
        }
    }
}
#endif
