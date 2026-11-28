import Foundation
import Network

struct DiscoveredRouter: Identifiable, Hashable {
    var id: String { host }
    let host: String
    let label: String
    let isOpenWrt: Bool
    let sshOpen: Bool
}

/// Finds SSH-reachable routers on the LAN. Candidates are the default gateways
/// plus a few addresses routers usually take. Only TCP port 22 is probed;
/// no unauthenticated SSH login is attempted.
enum RouterDiscovery {
    /// `route -n get default` line `gateway: 192.168.1.1`.
    static func parseDefaultGateway(fromRouteOutput text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { continue }
            let label = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            if label == "gateway", isIPv4(parts[1]) { return parts[1] }
        }
        return nil
    }

    #if os(macOS)
    /// The routing table's default gateway. The first address of the subnet is not that.
    static func macDefaultGateway() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/route")
        process.arguments = ["-n", "get", "default"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return parseDefaultGateway(fromRouteOutput: text)
    }
    #endif

    /// On macOS, the default gateway from the routing table. Otherwise the
    /// first address of each Wi-Fi subnet, which is only a guess.
    static func gateways() -> [String] {
        #if os(macOS)
        if let gateway = macDefaultGateway() { return [gateway] }
        #endif
        var found: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var cur = head
        while let p = cur {
            defer { cur = p.pointee.ifa_next }
            let ifa = p.pointee
            guard let addr = ifa.ifa_addr, let mask = ifa.ifa_netmask,
                  addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: ifa.ifa_name).hasPrefix("en") else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let nm = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            guard nm != 0, nm != .max else { continue }
            let first = (ip & nm) + 1
            let s = "\(first >> 24).\((first >> 16) & 0xff).\((first >> 8) & 0xff).\(first & 0xff)"
            if !found.contains(s) { found.append(s) }
        }
        return found
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { UInt8($0) != nil }
    }

    static func portOpen(_ host: String, port: UInt16 = 22, timeout: TimeInterval = 1.5) async -> Bool {
        if Task.isCancelled { return false }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                let box = ResumeOnce(cont)
                if Task.isCancelled {
                    box.resume(false)
                    conn.cancel()
                    return
                }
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
        } onCancel: {
            conn.cancel()
        }
    }

    static func scanCandidates(extra: [String]) -> [String] {
        let cleanedExtra = extra.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let fallbacks = ["192.168.1.1", "192.168.0.1", "192.168.31.1", "10.0.0.1"]
        var candidates: [String] = []
        for raw in gateways() + cleanedExtra + fallbacks {
            let h = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !h.isEmpty, isIPv4(h) else { continue }
            if !candidates.contains(h) {
                candidates.append(h)
            }
        }
        return candidates
    }

    static func scan(extra: [String]) async -> [DiscoveredRouter] {
        let candidates = scanCandidates(extra: extra)
        return await withTaskGroup(of: DiscoveredRouter?.self) { group in
            for host in candidates {
                group.addTask {
                    guard await portOpen(host) else { return nil }
                    return DiscoveredRouter(host: host, label: L("SSH открыт (порт 22)"), isOpenWrt: false, sshOpen: true)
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
