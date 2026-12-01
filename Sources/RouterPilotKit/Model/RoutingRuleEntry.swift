import Foundation

/// User routing-policy tokens stored in `user-direct.conf` / `user-vpn.conf` on the router.
enum RoutingRuleEntry {
    /// Normalizes a domain or IPv4 literal for lists sent via `set-domains`.
    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().contains("://") { return nil }
        if isIPv4Literal(trimmed) {
            return trimmed
        }
        var d = trimmed.lowercased()
        if d.hasPrefix("www.") { d = String(d.dropFirst(4)) }
        guard d.range(of: "^[a-z0-9.-]+\\.[a-z0-9-]+$", options: .regularExpression) != nil else {
            return nil
        }
        return d
    }

    /// User-visible reason when `normalize` fails, or when the input is unsupported.
    static func validationError(for raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return L("Введите домен или адрес IPv4.") }
        if trimmed.lowercased().contains("://") {
            return L("Для загрузки списка по ссылке или из файла используйте «Импорт правил…».")
        }
        if trimmed.contains("/") {
            return L("Подсети пока не поддерживаются — укажите домен или один адрес IPv4.")
        }
        if normalize(trimmed) != nil { return nil }
        return L("Введите домен вида example.com или адрес IPv4 (без пути и протокола).")
    }

    private static func isIPv4Literal(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard let n = Int(part), (0...255).contains(n) else { return false }
        }
        return true
    }
}