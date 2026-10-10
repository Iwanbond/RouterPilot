import Foundation

/// Parsed AmneziaWG client file. Only the fields the UI shows are kept; the
/// raw text is sent to the router untouched so no key ever lives in the app.
struct AWGConfig {
    let address: String
    let endpoint: String
    let jc: String
    let hasPrivateKey: Bool
    let hasPublicKey: Bool
    let hasPresharedKey: Bool
    let hasHeaderKey: Bool
    let raw: String

    var isComplete: Bool { hasPrivateKey && hasPublicKey && !address.isEmpty && !endpoint.isEmpty }

    var problems: [String] {
        var p: [String] = []
        if !hasPrivateKey { p.append("нет PrivateKey") }
        if !hasPublicKey { p.append("нет PublicKey пира") }
        if address.isEmpty { p.append("нет Address") }
        if endpoint.isEmpty { p.append("нет Endpoint") }
        if jc.isEmpty { p.append("нет параметров AmneziaWG (Jc)") }
        return p
    }

    static func parse(_ text: String) -> AWGConfig {
        var kv: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let eq = t.firstIndex(of: "=") else { continue }
            let key = t[..<eq].trimmingCharacters(in: .whitespaces)
            let val = t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if kv[key] == nil { kv[key] = val }
        }
        return AWGConfig(
            address: kv["Address"] ?? "",
            endpoint: kv["Endpoint"] ?? "",
            jc: kv["Jc"] ?? "",
            hasPrivateKey: !(kv["PrivateKey"] ?? "").isEmpty,
            hasPublicKey: !(kv["PublicKey"] ?? "").isEmpty,
            hasPresharedKey: !(kv["PresharedKey"] ?? "").isEmpty,
            hasHeaderKey: !(kv["HeaderProtectionKey"] ?? "").isEmpty,
            raw: text
        )
    }
}
