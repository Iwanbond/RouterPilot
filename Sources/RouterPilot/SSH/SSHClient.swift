import Foundation

struct SSHResult {
    let code: Int32
    let out: String
    let err: String

    var ok: Bool { code == 0 }
    var authFailed: Bool { code == 255 && err.contains("Permission denied") }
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

/// Thin wrapper around the system `ssh`. The router runs Dropbear.
///
/// Authentication: with no password the client runs in BatchMode and relies
/// on the router letting root in with a blank password. With a password it
/// hands it to ssh through SSH_ASKPASS (ssh never reads a tty here), so the
/// same code path works whether or not the router has a password set.
///
/// Connections are multiplexed through a control socket: the first call opens
/// the TCP/SSH session and keeps it, every following call rides on it and
/// completes in tens of milliseconds instead of a full handshake. Transient
/// failures are retried once.
struct SSHClient {
    let host: String
    var password: String? = nil

    private var controlPath: String {
        NSTemporaryDirectory() + "routerpilot-\(host).sock"
    }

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
    func helper(_ args: String, stdin: Data? = nil) async throws -> String {
        let r = try await run("sh /etc/vpnsplit/pilot.sh \(args)", stdin: stdin)
        guard r.ok else {
            let msg = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SSHError.failed(msg.isEmpty ? "Команда завершилась с кодом \(r.code)" : msg)
        }
        return r.out
    }

    func dropMaster() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-o", "ControlPath=\(controlPath)", "-O", "exit", "root@\(host)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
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
                args += ["root@\(host)", command]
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
