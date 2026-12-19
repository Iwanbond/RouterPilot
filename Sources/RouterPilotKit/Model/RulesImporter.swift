import Foundation

public enum TargetList: String, CaseIterable, Identifiable {
    case direct
    case vpn

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .direct: return L("Список: Через провайдера")
        case .vpn: return L("Список: Через VPN")
        }
    }
}

public enum ImportMode: String, CaseIterable, Identifiable {
    case merge
    case replace

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .merge: return L("Дополнить список (Merge)")
        case .replace: return L("Заменить целиком (Replace)")
        }
    }
}

public struct RulesDiff: Equatable {
    public var added: [String] = []
    public var removed: [String] = []
    public var unchanged: [String] = []
    public var rejected: [String] = []

    public init(
        added: [String] = [],
        removed: [String] = [],
        unchanged: [String] = [],
        rejected: [String] = []
    ) {
        self.added = added
        self.removed = removed
        self.unchanged = unchanged
        self.rejected = rejected
    }

    public var addedCount: Int { added.count }
    public var removedCount: Int { removed.count }
    public var unchangedCount: Int { unchanged.count }
    public var rejectedCount: Int { rejected.count }
}

public enum RulesImportError: LocalizedError, Equatable {
    case invalidProtocol
    case fileTooLarge
    case tooManyLines
    case unrecognizedFormat
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidProtocol:
            return L("Разрешён только протокол HTTPS")
        case .fileTooLarge:
            return L("Файл превышает лимит 1 МБ")
        case .tooManyLines:
            return L("Превышен лимит 50 000 строк")
        case .unrecognizedFormat:
            return L("Формат не распознан. Нужен текстовый список или JSON-массив строк и объектов с полями hostname, domain или ip.")
        case .downloadFailed(let reason):
            return L("Ошибка загрузки: \(reason)")
        }
    }
}

final class HTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, RulesImporter.isAllowedRemoteURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

public struct RulesImporter {
    public static let maxByteSize = 1_048_576
    public static let maxLines = 50_000
    public static let maxLineLength = 253
    public static let largeListWarningThreshold = 500

    public struct ParseResult: Equatable {
        public var valid: [String]
        public var rejected: [String]

        public init(valid: [String] = [], rejected: [String] = []) {
            self.valid = valid
            self.rejected = rejected
        }
    }

    public static func isValidIPv4(_ str: String) -> Bool {
        let parts = str.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isNumber }),
                  let num = Int(part), (0...255).contains(num) else { return false }
            if part.count > 1 && part.hasPrefix("0") { return false }
        }
        return true
    }

    public static func isValidIPv6(_ str: String) -> Bool {
        guard str.contains(":") else { return false }
        var sin6 = in6_addr()
        return str.withCString { inet_pton(AF_INET6, $0, &sin6) } == 1
    }

    public static func isValidDomainOrIP(_ str: String) -> Bool {
        guard !str.isEmpty, str.count <= maxLineLength else { return false }
        if isReverseDNSZone(str) { return false }

        // Metacharacters check: reject shell characters, spaces, quotes, etc.
        let forbidden = CharacterSet(charactersIn: ";|&$`'\" \t\r\n*?!(){}[]<>~%^\\+=")
        if str.rangeOfCharacter(from: forbidden) != nil { return false }

        // CIDR notation check: allows / prefix for IPv4 and IPv6
        if str.contains("/") {
            let slashParts = str.split(separator: "/", omittingEmptySubsequences: false)
            guard slashParts.count == 2 else { return false }
            let ipPart = String(slashParts[0])
            let prefixPart = String(slashParts[1])
            guard !prefixPart.isEmpty, prefixPart.allSatisfy({ $0.isNumber }),
                  let prefix = Int(prefixPart) else { return false }

            if isValidIPv4(ipPart) {
                return (0...32).contains(prefix)
            } else if isValidIPv6(ipPart) {
                return (0...128).contains(prefix)
            }
            return false
        }

        // Plain IPv4 check
        if isValidIPv4(str) {
            return true
        }

        // Plain IPv6 check
        if isValidIPv6(str) {
            return true
        }

        // Domain name check (must not contain colons or slashes)
        if str.contains(":") || str.contains("/") { return false }

        for scalar in str.unicodeScalars {
            let isLetter = (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z")
            let isDigit = (scalar >= "0" && scalar <= "9")
            let isDotOrHyphen = (scalar == "." || scalar == "-")
            if !isLetter && !isDigit && !isDotOrHyphen { return false }
        }

        if str.hasPrefix(".") || str.hasSuffix(".") || str.hasPrefix("-") || str.hasSuffix("-") {
            return false
        }
        if str.contains("..") { return false }

        let parts = str.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }

        for part in parts {
            if part.isEmpty || part.count > 63 { return false }
            if part.hasPrefix("-") || part.hasSuffix("-") { return false }
        }

        guard let last = parts.last, last.count >= 2 else { return false }
        if last.allSatisfy({ $0.isNumber }) { return false }

        return true
    }

    public static func parse(text: String, includeObjectIPs: Bool = false) throws -> ParseResult {
        guard text.utf8.count <= maxByteSize else {
            throw RulesImportError.fileTooLarge
        }
        let withoutBOM = strippingBOM(text)
        let document = withoutBOM.trimmingCharacters(in: .whitespacesAndNewlines)
        if looksLikeJSON(document) {
            return try parseJSON(document, includeObjectIPs: includeObjectIPs)
        }
        return try parseLines(withoutBOM)
    }

    /// Reverse-DNS zone names are not destinations. A label such as
    /// `107.100.in-addr.arpa` is neither a host the user opens nor a complete
    /// address, so it is rejected instead of imported or rewritten.
    private static func isReverseDNSZone(_ str: String) -> Bool {
        let lower = str.lowercased()
        return lower == "in-addr.arpa" || lower.hasSuffix(".in-addr.arpa")
            || lower == "ip6.arpa" || lower.hasSuffix(".ip6.arpa")
    }

    private static func strippingBOM(_ text: String) -> String {
        text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
    }

    private static func looksLikeJSON(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return first == "[" || first == "{"
    }

    private static func parseLines(_ text: String) throws -> ParseResult {
        let rawLines = text.components(separatedBy: .newlines)
        guard rawLines.count <= maxLines else {
            throw RulesImportError.tooManyLines
        }

        var valid: [String] = []
        var validSet = Set<String>()
        var rejected: [String] = []

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            // Filter out comments starting with #, ;, //
            if trimmed.hasPrefix("#") || trimmed.hasPrefix(";") || trimmed.hasPrefix("//") {
                continue
            }
            accept(trimmed, valid: &valid, validSet: &validSet, rejected: &rejected)
        }

        return ParseResult(valid: valid, rejected: rejected)
    }

    private static func parseJSON(_ text: String, includeObjectIPs: Bool) throws -> ParseResult {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            throw RulesImportError.unrecognizedFormat
        }
        guard let array = json as? [Any] else {
            throw RulesImportError.unrecognizedFormat
        }
        guard array.count <= maxLines else {
            throw RulesImportError.tooManyLines
        }

        var valid: [String] = []
        var validSet = Set<String>()
        var rejected: [String] = []
        var recognizedShape = array.isEmpty

        for element in array {
            guard let values = jsonRuleValues(element, includeObjectIPs: includeObjectIPs) else {
                rejected.append(L("неподдерживаемый элемент JSON"))
                continue
            }
            recognizedShape = true
            for value in values {
                accept(value, valid: &valid, validSet: &validSet, rejected: &rejected)
            }
        }

        guard recognizedShape else {
            throw RulesImportError.unrecognizedFormat
        }
        return ParseResult(valid: valid, rejected: rejected)
    }

    /// String entries, or objects that carry `hostname` / `domain` / `ip` / `ips`.
    /// By default only `hostname` and `domain` are imported; `ip` and `ips` are ignored
    /// unless `includeObjectIPs` is explicitly enabled so shared CDN IPs do not pollute rules.
    /// Returns nil when the element is not one of those shapes.
    private static func jsonRuleValues(_ element: Any, includeObjectIPs: Bool) -> [String]? {
        if let string = element as? String {
            return [string]
        }
        guard let object = element as? [String: Any] else { return nil }
        var hasKnownField = false
        var values: [String] = []

        for key in ["hostname", "domain"] {
            guard let raw = object.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value,
                  let string = raw as? String else {
                continue
            }
            hasKnownField = true
            values.append(string)
        }

        if let rawIP = object.first(where: { $0.key.caseInsensitiveCompare("ip") == .orderedSame })?.value,
           let ipStr = rawIP as? String {
            hasKnownField = true
            if includeObjectIPs {
                values.append(ipStr)
            }
        }
        if let rawIPs = object.first(where: { $0.key.caseInsensitiveCompare("ips") == .orderedSame })?.value,
           let ipsArray = rawIPs as? [String] {
            hasKnownField = true
            if includeObjectIPs {
                values.append(contentsOf: ipsArray)
            }
        }

        return hasKnownField ? values : nil
    }

    private static func accept(
        _ raw: String,
        valid: inout [String],
        validSet: inout Set<String>,
        rejected: inout [String]
    ) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        if isReverseDNSZone(trimmed) {
            rejected.append("\(trimmed.lowercased()) — \(L("обратная зона DNS"))")
            return
        }
        if isValidDomainOrIP(trimmed) {
            let normalized = trimmed.lowercased()
            if validSet.insert(normalized).inserted {
                valid.append(normalized)
            }
        } else {
            rejected.append(trimmed)
        }
    }

    public static func calculateDiff(
        current: [String],
        imported: [String],
        rejected: [String] = [],
        mode: ImportMode
    ) -> RulesDiff {
        let currentSet = Set(current)
        let importedSet = Set(imported)

        let added = imported.filter { !currentSet.contains($0) }
        let unchanged = current.filter { importedSet.contains($0) }
        let removed: [String]
        switch mode {
        case .merge:
            removed = []
        case .replace:
            removed = current.filter { !importedSet.contains($0) }
        }

        return RulesDiff(
            added: added,
            removed: removed,
            unchanged: unchanged,
            rejected: rejected
        )
    }

    public static func resolveRules(
        current: [String],
        imported: [String],
        mode: ImportMode
    ) -> [String] {
        switch mode {
        case .merge:
            let currentSet = Set(current)
            let newItems = imported.filter { !currentSet.contains($0) }
            return current + newItems
        case .replace:
            return imported
        }
    }

    public static func isAllowedRemoteURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" else { return false }
        guard url.user == nil, url.password == nil else { return false }
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else { return false }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") {
            return false
        }
        var addr4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            let ip = UInt32(bigEndian: addr4.s_addr)
            let a = (ip >> 24) & 0xFF
            let b = (ip >> 16) & 0xFF
            if a == 0 || a == 10 || a == 127 { return false }
            if a == 169 && b == 254 { return false }
            if a == 172 && (16...31).contains(b) { return false }
            if a == 192 && b == 168 { return false }
            if a == 100 && (64...127).contains(b) { return false }
            if a >= 224 { return false }
        }
        var addr6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            let isAllZero = bytes.allSatisfy { $0 == 0 }
            let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
            let isULA = (bytes[0] & 0xFE) == 0xFC
            let isLinkLocal = bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80
            let isMulticast = bytes[0] == 0xFF
            if isAllZero || isLoopback || isULA || isLinkLocal || isMulticast { return false }
        }
        return true
    }

    public static func download(from urlString: String, session: URLSession? = nil) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), isAllowedRemoteURL(url) else {
            throw RulesImportError.invalidProtocol
        }
        if DemoMode.isOfflineActive && session == nil {
            throw RulesImportError.downloadFailed(L("В демо-режиме загрузка по сети отключена"))
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false

        let isCustomSession = (session != nil)
        let activeSession: URLSession
        if let session {
            activeSession = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            activeSession = URLSession(configuration: config, delegate: HTTPSRedirectDelegate(), delegateQueue: nil)
        }
        defer {
            if !isCustomSession {
                activeSession.finishTasksAndInvalidate()
            }
        }

        let (bytes, response) = try await activeSession.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RulesImportError.downloadFailed(L("Некорректный ответ сервера"))
        }
        guard (200...299).contains(http.statusCode) else {
            throw RulesImportError.downloadFailed(L("Код ответа HTTP \(http.statusCode)"))
        }

        if http.expectedContentLength > Int64(maxByteSize) {
            throw RulesImportError.fileTooLarge
        }

        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxByteSize {
                throw RulesImportError.fileTooLarge
            }
        }

        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw RulesImportError.downloadFailed(L("Не удалось декодировать текстовый файл"))
        }
        return text
    }
}
