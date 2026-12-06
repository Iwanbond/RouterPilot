import Foundation
import CryptoKit

/// The same LF/CRLF, ASCII-key grammar is enforced by parse_awg on the router.
/// Preserve the original portable file (sections, comments and other options);
/// the helper snapshots and validates consumed fields before applying them.
public struct AWGConfig {
    static let fields = "PrivateKey Address Endpoint PublicKey PresharedKey MTU ListenPort DNS Jc Jmin Jmax S1 S2 S3 S4 H1 H2 H3 H4 I1 I2 I3 I4 I5 HeaderProtectionKey ContentPaddingAddition RekeyAfterTime RekeyTimeout RejectAfterTime KeepaliveTimeout MaxHandshakeAttempts PersistentKeepalive".split(separator: " ").map(String.init)
    private static let keyFields: Set<String> = ["PrivateKey", "PublicKey", "PresharedKey", "HeaderProtectionKey"]
    private static let initPacketFields: Set<String> = ["I1", "I2", "I3", "I4", "I5"]
    private static let forbiddenCommandDirectives: Set<String> = [
        "postup", "preup", "postdown", "predown",
        "exec", "execute", "command", "script", "hook"
    ]
    private static let numberFields: Set<String> = [
        "Jc", "Jmin", "Jmax", "S1", "S2", "S3", "S4",
        "H1", "H2", "H3", "H4", "RekeyAfterTime", "RekeyTimeout",
        "RejectAfterTime", "KeepaliveTimeout", "MaxHandshakeAttempts", "PersistentKeepalive",
        "ContentPaddingAddition"
    ]
    static let awgParamKeys = ["Jc", "Jmin", "Jmax", "S1", "S2", "S3", "S4", "H1", "H2", "H3", "H4"]
    let address: String
    let endpoint: String
    let jc: String
    public let mtu: String
    public let listenPort: String
    public let dns: String
    let paramsSummary: String
    public let publicKey: String
    let hasPrivateKey: Bool
    let hasPublicKey: Bool
    let hasPresharedKey: Bool
    let hasHeaderKey: Bool
    let raw: String
    let parseProblems: [String]

    init(
        address: String,
        endpoint: String,
        jc: String,
        mtu: String = "",
        listenPort: String = "",
        dns: String = "",
        paramsSummary: String = "",
        publicKey: String = "",
        hasPrivateKey: Bool,
        hasPublicKey: Bool,
        hasPresharedKey: Bool,
        hasHeaderKey: Bool,
        raw: String,
        parseProblems: [String]
    ) {
        self.address = address
        self.endpoint = endpoint
        self.jc = jc
        self.mtu = mtu
        self.listenPort = listenPort
        self.dns = dns
        self.paramsSummary = paramsSummary
        self.publicKey = publicKey
        self.hasPrivateKey = hasPrivateKey
        self.hasPublicKey = hasPublicKey
        self.hasPresharedKey = hasPresharedKey
        self.hasHeaderKey = hasHeaderKey
        self.raw = raw
        self.parseProblems = parseProblems
    }

    var keysSummary: String {
        if hasPrivateKey && hasPublicKey {
            if hasPresharedKey {
                return L("приватный, публичный и preshared есть")
            }
            return L("приватный и публичный есть")
        } else if hasPrivateKey {
            return L("только приватный")
        } else if hasPublicKey {
            return L("только публичный")
        } else {
            return L("нет ключей")
        }
    }

    var isComplete: Bool { problems.isEmpty }

    var problems: [String] {
        var p = parseProblems
        if !hasPrivateKey { p.append(L("нет PrivateKey")) }
        if !hasPublicKey { p.append(L("нет PublicKey пира")) }
        if address.isEmpty { p.append(L("нет Address")) }
        if endpoint.isEmpty { p.append(L("нет Endpoint")) }
        if jc.isEmpty { p.append(L("нет параметров AmneziaWG (Jc)")) }
        if !endpoint.isEmpty, !Self.validEndpoint(endpoint) { p.append(L("Endpoint: нужен IPv4, [IPv6] или DNS-сервер и порт 1–65535")) }
        return p
    }

    /// Decodes UTF-8 (with or without BOM) and UTF-16 (LE/BE with BOM, or BOM-less with NUL pattern).
    public static func decodeText(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let bytes = [UInt8](data)
        let text: String?
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            text = String(data: data.dropFirst(3), encoding: .utf8)
        } else if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
        } else if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            text = String(data: data.dropFirst(2), encoding: .utf16BigEndian)
        } else if bytes.contains(0), bytes.count >= 2, bytes.count % 2 == 0 {
            let evenZero = stride(from: 0, to: bytes.count, by: 2).filter { bytes[$0] == 0 }.count
            let oddZero = stride(from: 1, to: bytes.count, by: 2).filter { bytes[$0] == 0 }.count
            if oddZero >= evenZero {
                text = String(data: data, encoding: .utf16LittleEndian)
            } else {
                text = String(data: data, encoding: .utf16BigEndian)
            }
        } else {
            text = String(data: data, encoding: .utf8)
        }
        guard let decoded = text else { return nil }
        return decoded.hasPrefix("\u{feff}") ? String(decoded.dropFirst()) : decoded
    }

    static func parse(data: Data) -> AWGConfig {
        guard let text = decodeText(from: data) else {
            return AWGConfig(
                address: "",
                endpoint: "",
                jc: "",
                hasPrivateKey: false,
                hasPublicKey: false,
                hasPresharedKey: false,
                hasHeaderKey: false,
                raw: "",
                parseProblems: [L("не удалось прочитать файл")]
            )
        }
        return parse(text)
    }

    static func parse(_ text: String) -> AWGConfig {
        let normalizedText = text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
        var kv: [String: String] = [:]
        var errors: [String] = []
        let whitespace = CharacterSet(charactersIn: " \t")
        for bytes in normalizedText.utf8.split(separator: 10, omittingEmptySubsequences: false) {
            let line = String(decoding: bytes, as: UTF8.self)
            let unixLine = line.hasSuffix("\r") ? line.dropLast() : line[...]
            let t = unixLine.trimmingCharacters(in: whitespace)
            if t.hasPrefix("#") || t.hasPrefix(";") {
                if t.contains("$(") || t.contains("`") {
                    errors.append(L("обнаружена попытка внедрения команд оболочки в комментарии"))
                }
                continue
            }
            if t.contains("$(") || t.contains("`") {
                errors.append(L("обнаружена попытка внедрения команд оболочки"))
                continue
            }
            guard let eq = t.firstIndex(of: "=") else { continue }
            let key = String(t[..<eq].trimmingCharacters(in: whitespace))
            let normalizedKey = key.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
            if forbiddenCommandDirectives.contains(normalizedKey) {
                errors.append(L("запрещённая директива выполнения команд: \(key)"))
                continue
            }
            guard fields.contains(key) else { continue }
            let val = String(t[t.index(after: eq)...].trimmingCharacters(in: whitespace))
            if initPacketFields.contains(key) && val.isEmpty {
                continue
            }
            guard val.utf8.allSatisfy({ (32...126).contains($0) }) else {
                errors.append(L("недопустимые символы в \(key)")); continue
            }
            let valid: Bool
            if keyFields.contains(key) {
                valid = !val.isEmpty && val.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 43 || $0 == 47 || $0 == 61 }
            } else if numberFields.contains(key) {
                valid = val.range(of: #"^[0-9]+(-[0-9]+)?$"#, options: .regularExpression) != nil
            } else if initPacketFields.contains(key) {
                valid = val.range(of: #"^([ ]*(<b 0x[0-9a-fA-F]+>|<r[dc]? [0-9]+>|<t>|<c>)[ ]*)+$"#, options: .regularExpression) != nil
            } else if key == "MTU" {
                valid = val.utf8.allSatisfy({ (48...57).contains($0) }) && (Int(val).map { (576...9200).contains($0) } == true)
            } else if key == "ListenPort" {
                valid = val.utf8.allSatisfy({ (48...57).contains($0) }) && (Int(val).map { (1...65535).contains($0) } == true)
            } else if key == "DNS" {
                valid = !val.isEmpty && val.range(of: #"^[0-9a-fA-F.: ,]+$"#, options: .regularExpression) != nil
            } else if key == "Address" {
                valid = !val.isEmpty && val.range(of: #"^[0-9a-fA-F.:/ ,]+$"#, options: .regularExpression) != nil
            } else if key == "Endpoint" {
                valid = !val.isEmpty && val.range(of: #"^[A-Za-z0-9.:\[\]-]+$"#, options: .regularExpression) != nil
            } else {
                valid = true
            }
            guard valid else {
                errors.append(L("недопустимый формат \(key)")); continue
            }
            if key == "Address", let existing = kv[key], !existing.isEmpty {
                kv[key] = "\(existing), \(val)"
            } else {
                if kv[key] != nil { errors.append(L("повторное поле \(key)")) }
                kv[key] = val
            }
        }
        let summary = awgParamKeys.compactMap { key -> String? in
            guard let val = kv[key], !val.isEmpty else { return nil }
            return "\(key) \(val)"
        }.joined(separator: " · ")
        return AWGConfig(
            address: kv["Address"] ?? "",
            endpoint: kv["Endpoint"] ?? "",
            jc: kv["Jc"] ?? "",
            mtu: kv["MTU"] ?? "",
            listenPort: kv["ListenPort"] ?? "",
            dns: kv["DNS"] ?? "",
            paramsSummary: summary,
            publicKey: kv["PublicKey"] ?? "",
            hasPrivateKey: !(kv["PrivateKey"] ?? "").isEmpty,
            hasPublicKey: !(kv["PublicKey"] ?? "").isEmpty,
            hasPresharedKey: !(kv["PresharedKey"] ?? "").isEmpty,
            hasHeaderKey: !(kv["HeaderProtectionKey"] ?? "").isEmpty,
            raw: normalizedText,
            parseProblems: errors
        )
    }

    public static func isValidBase64Key32(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: trimmed), data.count == 32 else {
            return false
        }
        return true
    }

    static func validEndpoint(_ value: String) -> Bool {
        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]"),
                  close > value.index(after: value.startIndex) else { return false }
            let afterBracket = value.index(after: close)
            guard afterBracket < value.endIndex, value[afterBracket] == ":" else { return false }
            let portStr = value[value.index(after: afterBracket)...]
            guard !portStr.isEmpty, portStr.count <= 5,
                  portStr.utf8.allSatisfy({ (48...57).contains($0) }),
                  let port = Int(portStr), (1...65535).contains(port) else { return false }
            let host = String(value[value.index(after: value.startIndex)..<close])
            var sin6 = in6_addr()
            guard host.withCString({ inet_pton(AF_INET6, $0, &sin6) }) == 1 else { return false }
            let bytes = withUnsafeBytes(of: sin6) { Array($0) }
            let isUnspecified = bytes.allSatisfy { $0 == 0 }
            let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
            return !isUnspecified && !isLoopback
        }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty, parts[1].count <= 5,
              parts[1].utf8.allSatisfy({ (48...57).contains($0) }),
              let port = Int(parts[1]), (1...65535).contains(port) else { return false }
        let host = String(parts[0])
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        if host.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) {
            let octets = host.split(separator: ".", omittingEmptySubsequences: false)
            return octets.count == 4 && octets.allSatisfy { !$0.isEmpty && $0.count <= 3 && Int($0).map { (0...255).contains($0) } == true }
        }
        let dns = host.hasSuffix(".") ? String(host.dropLast()) : host
        let labels = dns.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            let b = Array(label.utf8)
            func alnum(_ c: UInt8) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
            return !b.isEmpty && b.count <= 63 && alnum(b[0]) && alnum(b[b.count - 1]) && b.allSatisfy { alnum($0) || $0 == 45 }
        }
    }

    public static func derivePublicKey(fromPrivateKeyBase64 privateKey: String) -> String? {
        let trimmed = privateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var data = Data(base64Encoded: trimmed), data.count == 32 else {
            return nil
        }
        defer {
            data.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
        }
        guard let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) else {
            return nil
        }
        return key.publicKey.rawRepresentation.base64EncodedString()
    }
}
