import Foundation

/// Whether a device-supplied icon URL may be fetched.
/// The host must be the device's own literal address. Redirects are refused
/// by the fetch itself (`followsRedirects` is false).
enum IconURLPolicy {
    static let followsRedirects = false

    static func canonical(_ raw: String, deviceIP: String) -> String? {
        guard raw.hasPrefix("http://") else { return nil }
        if raw.contains(where: { $0 == "@" || $0 == "#" || $0 == "\\" || $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" }) {
            return nil
        }
        let rest = raw.dropFirst("http://".count)
        if rest.hasPrefix("[") {
            guard let end = rest.firstIndex(of: "]") else { return nil }
            let inner = String(rest[rest.index(after: rest.startIndex)..<end])
            guard inner.lowercased() == deviceIP.lowercased(), isV6(inner) else { return nil }
            guard pathOK(String(rest[rest.index(after: end)...])) else { return nil }
            return raw
        }
        guard !deviceIP.contains(":") else { return nil }
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let hostport = String(rest[..<slash])
        let path = String(rest[slash...])
        let host: String
        if let colon = hostport.firstIndex(of: ":") {
            host = String(hostport[..<colon])
            let tail = String(hostport[colon...]) + path
            guard pathOK(tail) else { return nil }
        } else {
            host = hostport
            guard pathOK(path) else { return nil }
        }
        guard host == deviceIP, isV4(host) else { return nil }
        return raw
    }

    private static func isV4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard part.allSatisfy(\.isNumber), part.count <= 3 else { return false }
            if part.count > 1 && part.first == "0" { return false }
            guard let n = Int(part) else { return false }
            return n <= 255
        }
    }

    private static func isV6(_ s: String) -> Bool {
        if s.contains("%") || s.contains(".") || !s.contains(":") { return false }
        let hex = "0123456789abcdefABCDEF"
        guard s.allSatisfy({ hex.contains($0) || $0 == ":" }) else { return false }
        return s.split(separator: ":", omittingEmptySubsequences: false).count <= 8
    }

    private static func pathOK(_ tail: String) -> Bool {
        var path = tail
        if path.hasPrefix(":") {
            guard let slash = path.firstIndex(of: "/") else { return false }
            let port = path[path.index(after: path.startIndex)..<slash]
            guard !port.isEmpty, port.allSatisfy(\.isNumber), port.count <= 5, port.first != "0",
                  let n = Int(port), (1...65535).contains(n) else { return false }
            path = String(path[slash...])
        }
        guard path.hasPrefix("/") else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~!$&()*+,;=%/?-")
        return path.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

enum IconImageBytes {
    static let maxCount = 262_144

    static func isPNGOrJPEG(_ data: Data) -> Bool {
        guard data.count > 32, data.count <= maxCount else { return false }
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        if data.starts(with: png) { return true }
        if data.count >= 3, data[0] == 0xFF, data[1] == 0xD8, data[2] == 0xFF { return true }
        return false
    }
}
