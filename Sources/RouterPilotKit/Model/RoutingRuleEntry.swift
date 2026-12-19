import Foundation

/// User routing-policy tokens stored in `user-direct.conf` / `user-vpn.conf` and `user-*-ips` on the router.
enum RoutingRuleEntry {
    /// Normalizes a domain, IPv4 literal, or IPv4/CIDR subnet for lists sent via `set-domains`.
    /// Strips a trailing `#` comment, `@…` attributes, and a `domain:` / `full:` prefix.
    static func normalize(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = trimmed.firstIndex(of: "#") {
            trimmed = String(trimmed[..<hash])
        }
        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fields = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard var token = fields.first else { return nil }
        guard fields.dropFirst().allSatisfy({ $0.hasPrefix("@") && $0.count > 1 }) else {
            return nil
        }
        let head = token.lowercased()
        if head.hasPrefix("domain:") {
            token = String(token.dropFirst("domain:".count))
        } else if head.hasPrefix("full:") {
            token = String(token.dropFirst("full:".count))
        }
        token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        if token.lowercased().contains("://") { return nil }
        if isIPv4OrCIDR(token) {
            return token
        }
        var d = token.lowercased()
        if d.hasPrefix("www.") { d = String(d.dropFirst(4)) }
        guard d.range(of: "^[a-z0-9.-]+\\.[a-z0-9-]+$", options: .regularExpression) != nil else {
            return nil
        }
        return d
    }

    /// User-visible reason when `normalize` fails, or when the input is unsupported.
    static func validationError(for raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return L("Введите домен, адрес IPv4 или подсеть.") }
        if trimmed.lowercased().contains("://") {
            return L("Для загрузки списка по ссылке или из файла используйте «Импорт правил…».")
        }
        if normalize(trimmed) != nil { return nil }
        if trimmed.contains("/") {
            return L("Укажите подсеть IPv4 вида 192.0.2.0/24 (маска 0–32).")
        }
        return L("Введите домен вида example.com, адрес IPv4 или подсеть (без пути и протокола).")
    }

    /// IPv4 address or IPv4/CIDR. A file of these lines is stored as one prefix file.
    static func isPrefix(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && isIPv4OrCIDR(trimmed)
    }

    private static func isIPv4OrCIDR(_ s: String) -> Bool {
        if let slash = s.firstIndex(of: "/") {
            let ipPart = String(s[..<slash])
            let prefixPart = String(s[s.index(after: slash)...])
            guard !prefixPart.isEmpty,
                  prefixPart.allSatisfy({ $0.isNumber }),
                  let prefix = Int(prefixPart),
                  (0...32).contains(prefix) else {
                return false
            }
            return isIPv4Literal(ipPart)
        }
        return isIPv4Literal(s)
    }

    private static func isIPv4Literal(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isNumber }),
                  let n = Int(part), (0...255).contains(n) else { return false }
        }
        return true
    }
}