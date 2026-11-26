import Foundation
import CryptoKit

/// The same LF/CRLF, ASCII-key grammar is enforced by parse_awg on the router.
/// Preserve the original portable file (sections, comments and other options);
/// the helper snapshots and validates consumed fields before applying them.
public struct AWGConfig {
    static let fields = "PrivateKey Address Endpoint PublicKey PresharedKey Jc Jmin Jmax S1 S2 S3 S4 H1 H2 H3 H4 I1 I2 I3 I4 I5 HeaderProtectionKey ContentPaddingAddition RekeyAfterTime RekeyTimeout RejectAfterTime KeepaliveTimeout MaxHandshakeAttempts PersistentKeepalive".split(separator: " ").map(String.init)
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
        if !endpoint.isEmpty, !Self.validEndpoint(endpoint) { p.append(L("Endpoint: нужен IPv4 или DNS-сервер и порт 1–65535")) }
        return p
    }

    static func parse(_ text: String) -> AWGConfig {
        var kv: [String: String] = [:]
        var errors: [String] = []
        let whitespace = CharacterSet(charactersIn: " \t")
        for bytes in text.utf8.split(separator: 10, omittingEmptySubsequences: false) {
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
            let key = t[..<eq].trimmingCharacters(in: whitespace)
            let normalizedKey = key.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
            if forbiddenCommandDirectives.contains(normalizedKey) {
                errors.append(L("запрещённая директива выполнения команд: \(String(key))"))
                continue
            }
            guard fields.contains(key) else { continue }
            let val = t[t.index(after: eq)...].trimmingCharacters(in: whitespace)
            guard val.utf8.allSatisfy({ (32...126).contains($0) }) else {
                errors.append(L("недопустимые символы в \(String(key))")); continue
            }
            let valid: Bool
            if keyFields.contains(key) {
                valid = !val.isEmpty && val.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 43 || $0 == 47 || $0 == 61 }
            } else if numberFields.contains(key) {
                valid = val.range(of: #"^[0-9]+(-[0-9]+)?$"#, options: .regularExpression) != nil
            } else if initPacketFields.contains(key) {
                valid = val.range(of: #"^([ ]*(<b 0x[0-9a-fA-F]+>|<r[dc]? [0-9]+>|<t>)[ ]*)+$"#, options: .regularExpression) != nil
            } else if key == "Address" {
                valid = !val.isEmpty && val.range(of: #"^[0-9a-fA-F.:/ ,]+$"#, options: .regularExpression) != nil
            } else if key == "Endpoint" {
                valid = !val.isEmpty && val.range(of: #"^[A-Za-z0-9.:-]+$"#, options: .regularExpression) != nil
            } else {
                valid = true
            }
            guard valid else {
                errors.append(L("недопустимый формат \(String(key))")); continue
            }
            if kv[key] != nil { errors.append(L("повторное поле \(String(key))")) }
            kv[key] = val
        }
        let summary = awgParamKeys.compactMap { key -> String? in
            guard let val = kv[key], !val.isEmpty else { return nil }
            return "\(key) \(val)"
        }.joined(separator: " · ")
        return AWGConfig(
            address: kv["Address"] ?? "",
            endpoint: kv["Endpoint"] ?? "",
            jc: kv["Jc"] ?? "",
            paramsSummary: summary,
            publicKey: kv["PublicKey"] ?? "",
            hasPrivateKey: !(kv["PrivateKey"] ?? "").isEmpty,
            hasPublicKey: !(kv["PublicKey"] ?? "").isEmpty,
            hasPresharedKey: !(kv["PresharedKey"] ?? "").isEmpty,
            hasHeaderKey: !(kv["HeaderProtectionKey"] ?? "").isEmpty,
            raw: text,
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
