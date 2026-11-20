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
        case .confirmedFailure: return "Подтверждённый сбой"
        case .timeout: return "Таймаут"
        case .partial: return "Частичный результат"
        case .unknownOutcome: return "Неизвестный результат"
        case .userCancelled: return "Отменено пользователем"
        }
    }
}

/// Sanitizer ensuring all sensitive data (passwords, tokens, private keys) are stripped before storage or export.
public enum ErrorSanitizer {
    private static let keyPatterns: [NSRegularExpression] = [
        // password=... or password: ... or password = ... or key=...
        try! NSRegularExpression(pattern: #"(?i)(password|passwd|pass|psk|secret|token|key|private_key|preshared_key|privatekey|presharedkey|auth_token)\s*[:=]\s*(['"]?)([^'"\s,;]+)\2"#, options: []),
        // option password '...' or option key '...' in OpenWrt uci
        try! NSRegularExpression(pattern: #"(?i)option\s+(password|key|private_key|preshared_key)\s+['"]([^'"]+)['"]"#, options: []),
        // WireGuard PrivateKey = ... or PresharedKey = ...
        try! NSRegularExpression(pattern: #"(?i)(PrivateKey|PresharedKey)\s*=\s*([A-Za-z0-9+/=]{40,45})"#, options: []),
        // Base64 32-byte keys (Curve25519 keys: 42-43 chars + '=')
        try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{42,43}=(?![A-Za-z0-9+/])"#, options: []),
        // 64-hexadecimal pre-shared keys or secrets
        try! NSRegularExpression(pattern: #"(?<![0-9a-fA-F])[0-9a-fA-F]{64}(?![0-9a-fA-F])"#, options: []),
        // Bearer tokens
        try! NSRegularExpression(pattern: #"(?i)Bearer\s+([A-Za-z0-9._~+/-]+)"#, options: []),
    ]

    public static func sanitize(_ text: String, knownSecrets: [String] = []) -> String {
        var result = text

        // 1. Replace known explicit secrets if provided.
        // Four or more characters are replaced wherever they occur. Shorter
        // ones are replaced only as a whole token, so a two-letter password
        // does not eat the same letters inside another word.
        for secret in knownSecrets {
            let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.count >= 4 {
                result = result.replacingOccurrences(of: trimmed, with: "(hidden)")
            } else {
                result = replaceToken(trimmed, in: result, with: "(hidden)")
            }
        }

        // 2. password / secret key-value pairs
        let kvRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[0].stringByReplacingMatches(in: result, options: [], range: kvRange, withTemplate: "$1=(hidden)")

        // 3. UCI options
        let uciRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[1].stringByReplacingMatches(in: result, options: [], range: uciRange, withTemplate: "option $1 '(hidden)'")

        // 4. WG PrivateKey / PresharedKey
        let wgRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[2].stringByReplacingMatches(in: result, options: [], range: wgRange, withTemplate: "$1 = (hidden)")

        // 5. Standalone base64 Curve25519 keys
        let b64Range = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[3].stringByReplacingMatches(in: result, options: [], range: b64Range, withTemplate: "(hidden-key)")

        // 6. Standalone 64-hex keys
        let hexRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[4].stringByReplacingMatches(in: result, options: [], range: hexRange, withTemplate: "(hidden-hex)")

        // 7. Bearer tokens
        let bearerRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = keyPatterns[5].stringByReplacingMatches(in: result, options: [], range: bearerRange, withTemplate: "Bearer (hidden)")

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
