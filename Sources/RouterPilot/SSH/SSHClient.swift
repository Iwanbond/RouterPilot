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
/// root in without a password, so BatchMode is enough. Every call is a fresh
/// connection; the helper script on the router does the real work.
struct SSHClient {
    let host: String

    func run(_ command: String, stdin: Data? = nil, connectTimeout: Int = 6) async throws -> SSHResult {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                p.arguments = [
                    "-o", "BatchMode=yes",
                    "-o", "ConnectTimeout=\(connectTimeout)",
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "LogLevel=ERROR",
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
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: SSHResult(
                    code: p.terminationStatus,
                    out: String(decoding: outData, as: UTF8.self),
                    err: String(decoding: errData, as: UTF8.self)
                ))
            }
        }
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
}
