import Foundation

/// Functional categories for router and application errors.
public enum ErrorCategory: String, Codable, Sendable, CaseIterable {
    case wifi = "Wi-Fi"
    case interfaces = "Интерфейсы"
    case mode = "Режим маршрутизации"
    case system = "Система"
    case ssh = "SSH / Подключение"
    case dns = "DNS / AdBlock"
    case general = "Общие"

    public var localizedTitle: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .interfaces: return L("Интерфейсы")
        case .mode: return L("Режим маршрутизации")
        case .system: return L("Система")
        case .ssh: return L("SSH / Подключение")
        case .dns: return L("DNS / AdBlock")
        case .general: return L("Общие")
        }
    }
}

/// Outcome of a user action or router operation.
public enum ErrorOutcome: String, Codable, Sendable, CaseIterable {
    case confirmedFailure = "confirmedFailure"
    case timeout = "timeout"
    case partial = "partial"
    case unknownOutcome = "unknownOutcome"
    case userCancelled = "userCancelled"

    public var localizedDescription: String {
        switch self {
        case .confirmedFailure: return L("Подтверждённый сбой")
        case .timeout: return L("Таймаут")
        case .partial: return L("Частичный результат")
        case .unknownOutcome: return L("Неизвестный результат")
        case .userCancelled: return L("Отменено пользователем")
        }
    }
}

/// Sanitizer ensuring all sensitive data (passwords, tokens, private keys) are stripped before storage or export.
public enum ErrorSanitizer {
    private static let keyPatterns: [NSRegularExpression] = [
        // Quoted values (allowing spaces/commas/semicolons/escaped quotes) or unquoted tokens,
        // including JSON keys: "password":"secret", 'token': 'abc', password='my secret pass', passphrase=..., pwd=...
        try! NSRegularExpression(pattern: #"(?i)(password|passwd|passphrase|pass|pwd|psk|secret|token|key|private_key|preshared_key|privatekey|presharedkey|auth_token)(["']?)\s*[:=]\s*(?:'((?:[^'\\]|\\.)+)'|"((?:[^"\\]|\\.)+)"|([^'"\s,;}\]]+))"#, options: []),
        // option password '...' or option password secret in OpenWrt uci
        try! NSRegularExpression(pattern: #"(?i)(?:option|list)\s+(password|key|private_key|preshared_key|secret|passphrase|awg_header_protection_key)\s+(?:'([^']+)'|"([^"]+)"|(\S+))"#, options: []),
        // WireGuard PrivateKey = ... or PresharedKey = ...
        try! NSRegularExpression(pattern: #"(?i)(PrivateKey|PresharedKey)\s*=\s*([A-Za-z0-9+/=]{40,45})"#, options: []),
        // Base64 32-byte keys (Curve25519 keys: 42-43 chars + '=')
        try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{42,43}=(?![A-Za-z0-9+/])"#, options: []),
        // 64-hexadecimal pre-shared keys or secrets
        try! NSRegularExpression(pattern: #"(?<![0-9a-fA-F])[0-9a-fA-F]{64}(?![0-9a-fA-F])"#, options: []),
        // Bearer tokens (including trailing base64 padding '=')
        try! NSRegularExpression(pattern: #"(?i)Bearer\s+([A-Za-z0-9._~+/=-]+)"#, options: []),
        // URLs with embedded userinfo (e.g. https://user:password@host)
        try! NSRegularExpression(pattern: #"(?i)(https?|ssh|ftp)://([^/\s:@]+):([^/\s@]+)@"#, options: []),
        // Proxy / VPN URIs (vless://, vmess://, trojan://, ss://, hysteria2://, hy2://)
        try! NSRegularExpression(pattern: #"(?i)(vless|vmess|trojan|ss|hysteria2|hy2)://[^\s"'<>]+"#, options: []),
        // UUIDs (e.g. VLESS user ids)
        try! NSRegularExpression(pattern: #"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#, options: []),
        // Reality / HWID / Xray key-value fields in JSON, headers, or logs
        try! NSRegularExpression(pattern: #"(?i)(publicKey|shortId|privateKey|x-hwid|hwid|subscriptionUrl|subUrl)(["']?)\s*[:=]\s*(?:'((?:[^'\\]|\\.)+)'|"((?:[^"\\]|\\.)+)"|([^'"\s,;}\]]+))"#, options: []),
    ]

    public static func sanitize(_ text: String, knownSecrets: [String] = []) -> String {
        var result = text

        // 1. Structured key-value, UCI, WireGuard, Bearer, and URL userinfo patterns first
        // so a short knownSecret (e.g. "pass") cannot mangle keywords like "password" or "passphrase"
        // before their full values are redacted.
        let kvRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[0].stringByReplacingMatches(in: result, options: [], range: kvRange, withTemplate: "$1$2=(hidden)")

        let uciRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[1].stringByReplacingMatches(in: result, options: [], range: uciRange, withTemplate: "option $1 '(hidden)'")

        let wgRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[2].stringByReplacingMatches(in: result, options: [], range: wgRange, withTemplate: "$1 = (hidden)")

        let b64Range = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[3].stringByReplacingMatches(in: result, options: [], range: b64Range, withTemplate: "(hidden-key)")

        let hexRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[4].stringByReplacingMatches(in: result, options: [], range: hexRange, withTemplate: "(hidden-hex)")

        let bearerRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[5].stringByReplacingMatches(in: result, options: [], range: bearerRange, withTemplate: "Bearer (hidden)")

        let urlRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[6].stringByReplacingMatches(in: result, options: [], range: urlRange, withTemplate: "$1://$2:(hidden)@")

        let vpnURIRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[7].stringByReplacingMatches(in: result, options: [], range: vpnURIRange, withTemplate: "$1://(hidden)")

        let uuidRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[8].stringByReplacingMatches(in: result, options: [], range: uuidRange, withTemplate: "(hidden-uuid)")

        let xrayFieldRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[9].stringByReplacingMatches(in: result, options: [], range: xrayFieldRange, withTemplate: "$1$2=(hidden)")

        // 2. Replace any remaining occurrences of known explicit secrets longest-first
        // so a short secret never partially masks a longer one.
        let orderedSecrets = knownSecrets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        for trimmed in orderedSecrets {
            if trimmed.count >= 4 {
                result = result.replacingOccurrences(of: trimmed, with: "(hidden)")
            } else {
                result = replaceToken(trimmed, in: result, with: "(hidden)")
            }
        }

        return result
    }

    /// Replaces `secret` only when it is not part of a longer ASCII token.
    private static func replaceToken(_ secret: String, in text: String, with replacement: String) -> String {
        let pattern = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: secret) + "(?![A-Za-z0-9])"
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}

/// Structured record of an operational error or failure.
public struct ErrorJournalEvent: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let category: ErrorCategory
    public let functionName: String
    public let operationStage: String
    public let outcome: ErrorOutcome
    public let errorMessage: String
    public let diagnosticContext: [String: String]

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: ErrorCategory,
        functionName: String,
        operationStage: String,
        outcome: ErrorOutcome,
        errorMessage: String,
        diagnosticContext: [String: String] = [:],
        knownSecrets: [String] = []
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.functionName = ErrorSanitizer.sanitize(functionName, knownSecrets: knownSecrets)
        self.operationStage = operationStage
        self.outcome = outcome
        self.errorMessage = ErrorSanitizer.sanitize(errorMessage, knownSecrets: knownSecrets)

        var sanitizedContext: [String: String] = [:]
        for (k, v) in diagnosticContext {
            sanitizedContext[k] = ErrorSanitizer.sanitize(v, knownSecrets: knownSecrets)
        }
        self.diagnosticContext = sanitizedContext
    }

    public var iso8601Timestamp: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withTimeZone]
        return formatter.string(from: timestamp)
    }
}

/// Model representing a user action failure requiring user intervention (alert or diagnostic report).
public struct ActionFailure: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let message: String
    public let event: ErrorJournalEvent

    public init(id: UUID = UUID(), title: String, message: String, event: ErrorJournalEvent) {
        self.id = id
        self.title = title
        self.message = message
        self.event = event
    }
}
