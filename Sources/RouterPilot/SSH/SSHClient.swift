import Foundation

struct SSHResult {
    let code: Int32
    let out: String
    let err: String

    var ok: Bool { code == 0 }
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

/// Thin wrapper around the system `ssh`. The router runs Dropbear and lets
/// root in without a password, so BatchMode is enough.
///
/// Connections are multiplexed through a control socket: the first call opens
/// the TCP/SSH session and keeps it for a minute, every following call rides
/// on it and completes in tens of milliseconds instead of a full handshake.
/// Transient failures (the Mac has two interfaces in the router's subnet and
/// occasionally picks the wrong one) are retried once.
struct SSHClient {
    let host: String

    private var controlPath: String {
        NSTemporaryDirectory() + "routerpilot-\(host).sock"
    }

    func run(_ command: String, stdin: Data? = nil, connectTimeout: Int = 6, retry: Bool = true) async throws -> SSHResult {
        let r = try await runOnce(command, stdin: stdin, connectTimeout: connectTimeout)
        if r.code == 255, retry, Self.isTransient(r.err) {
            // A dead control socket or a routing hiccup. Drop the master and go again.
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

    private func runOnce(_ command: String, stdin: Data?, connectTimeout: Int) async throws -> SSHResult {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                p.arguments = [
                    "-o", "BatchMode=yes",
                    "-o", "ConnectTimeout=\(connectTimeout)",
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "LogLevel=ERROR",
                    "-o", "ControlMaster=auto",
                    "-o", "ControlPath=\(controlPath)",
                    "-o", "ControlPersist=60",
                    "-o", "ServerAliveInterval=10",
                    "root@\(host)",
                    command,
                ]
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

                // Read both pipes concurrently so a chatty stderr cannot stall stdout.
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
