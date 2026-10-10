import Foundation
import Network

struct DiscoveredRouter: Identifiable, Hashable {
    var id: String { host }
    let host: String
    let label: String
    let isOpenWrt: Bool
    let sshOpen: Bool
}

/// Finds OpenWrt boxes on the LAN. Candidates are the Mac's default gateways
/// plus a few addresses routers usually take. Port 22 is probed first, then
/// the box is asked who it is over ssh.
enum RouterDiscovery {
    static func gateways() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
        p.arguments = ["-rn", "-f", "inet"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var found: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let cols = line.split(separator: " ", omittingEmptySubsequences: true)
            guard cols.count >= 2, cols[0] == "default" else { continue }
            let gw = String(cols[1])
            if isIPv4(gw), !found.contains(gw) { found.append(gw) }
        }
        return found
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { UInt8($0) != nil }
    }

    static func portOpen(_ host: String, port: UInt16 = 22, timeout: TimeInterval = 1.5) async -> Bool {
        await withCheckedContinuation { cont in
            let box = ResumeOnce(cont)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resume(true); conn.cancel()
                case .failed, .cancelled:
                    box.resume(false)
                default:
                    break
                }
            }
            conn.start(queue: DispatchQueue.global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                box.resume(false)
                conn.cancel()
            }
        }
    }

    static func scan(extra: [String]) async -> [DiscoveredRouter] {
        var candidates = gateways()
        for h in extra + ["192.168.1.1", "192.168.0.1", "192.168.31.1", "10.0.0.1"] {
            if isIPv4(h), !candidates.contains(h) { candidates.append(h) }
        }

        return await withTaskGroup(of: DiscoveredRouter?.self) { group in
            for host in candidates {
                group.addTask {
                    guard await portOpen(host) else { return nil }
                    let ssh = SSHClient(host: host)
                    let r = try? await ssh.run(
                        "uci -q get system.@system[0].hostname; . /etc/openwrt_release 2>/dev/null && echo \"$DISTRIB_DESCRIPTION\"",
                        connectTimeout: 4
                    )
                    let lines = (r?.out ?? "").split(separator: "\n").map(String.init)
                    let isOW = (r?.ok ?? false) && lines.count >= 2
                    let label = isOW ? "\(lines[0]) · \(lines[1])" : "SSH открыт, вход без пароля не удался"
                    return DiscoveredRouter(host: host, label: label, isOpenWrt: isOW, sshOpen: true)
                }
            }
            var out: [DiscoveredRouter] = []
            for await r in group { if let r { out.append(r) } }
            return out.sorted { ($0.isOpenWrt ? 0 : 1, $0.host) < ($1.isOpenWrt ? 0 : 1, $1.host) }
        }
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private var cont: CheckedContinuation<Bool, Never>?
    private let lock = NSLock()
    init(_ c: CheckedContinuation<Bool, Never>) { cont = c }
    func resume(_ v: Bool) {
        lock.lock(); defer { lock.unlock() }
        cont?.resume(returning: v)
        cont = nil
    }
}
