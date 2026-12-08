import Foundation

/// Errors raised when fetching or parsing an Xray subscription.
public enum XraySubscriptionError: LocalizedError, Equatable, Sendable {
    case emptyResponse
    case hwidRequired(String?)
    case serverMessage(String)
    case unsupportedFormat
    case noProfiles
    case invalidProfileConfig(String)

    public var errorDescription: String? {
        switch self {
        case .emptyResponse:
            return L("Подписка вернула пустой ответ.")
        case .hwidRequired(let hint):
            if let hint, !hint.isEmpty {
                return L("Сервер требует HWID устройства: \(hint)")
            }
            return L("Сервер подписки требует HWID. Повторите загрузку — роутер передаёт HWID автоматически.")
        case .serverMessage(let message):
            return message
        case .unsupportedFormat:
            return L("Формат подписки не поддерживается.")
        case .noProfiles:
            return L("В подписке нет доступных серверов.")
        case .invalidProfileConfig(let reason):
            return L("Некорректный профиль Xray: \(reason)")
        }
    }
}

/// Sendable, Codable JSON value for storing parsed Xray config sections without losing fields.
public enum JSONValue: Codable, Sendable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .bool(let b): try c.encode(b)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        case .null: try c.encodeNil()
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var intValue: Int? {
        if case .int(let i) = self { return i }
        if case .double(let d) = self { return Int(d) }
        if case .string(let s) = self { return Int(s) }
        return nil
    }
}

public struct XrayProfile: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let remarks: String
    public let flag: String?
    public let displayName: String
    public let protocolSummary: String
    public let rawConfig: [String: JSONValue]

    public init(
        id: String,
        remarks: String,
        flag: String?,
        displayName: String,
        protocolSummary: String,
        rawConfig: [String: JSONValue]
    ) {
        self.id = id
        self.remarks = remarks
        self.flag = flag
        self.displayName = displayName
        self.protocolSummary = protocolSummary
        self.rawConfig = rawConfig
    }
}

public struct XraySubscription: Sendable, Equatable {
    public let title: String?
    public let updateIntervalHours: Int?
    public let profiles: [XrayProfile]

    public init(title: String?, updateIntervalHours: Int?, profiles: [XrayProfile]) {
        self.title = title
        self.updateIntervalHours = updateIntervalHours
        self.profiles = profiles
    }

    /// Parses a subscription response body + optional HTTP headers (`profile-title`, `profile-update-interval`).
    /// Ignores `announce` and `subscription-userinfo` in v1.
    ///
    /// Supported bodies: a JSON array of Xray configs, one Xray object, sing-box JSON,
    /// Clash YAML (`proxies:`), and a plain or base64 list of `vless://`, `hysteria2://`,
    /// `hy2://`, and `trojan://` links. `vmess://` and `ss://` are not parsed. Any other
    /// body throws `unsupportedFormat` and must not be written to the router.
    public static func parse(
        data: Data,
        headers: [String: String] = [:],
        httpStatus: Int? = nil
    ) throws -> XraySubscription {
        let rawText = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let httpStatus, httpStatus >= 400 {
            if !rawText.isEmpty,
               (rawText.hasPrefix("{") || rawText.hasPrefix("[")),
               let jsonVal = try? JSONDecoder().decode(JSONValue.self, from: Data(rawText.utf8)),
               case .object(let obj) = jsonVal {
                let textFields = ["message", "error", "detail", "title", "description", "info"]
                    .compactMap { obj[$0]?.stringValue }
                    .joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if looksLikeHWIDPrompt(textFields) {
                    throw XraySubscriptionError.hwidRequired(textFields.isEmpty ? nil : textFields)
                }
                if !textFields.isEmpty {
                    throw XraySubscriptionError.serverMessage(L("Сервер подписки (HTTP \(httpStatus)): \(textFields)"))
                }
            }
            if !rawText.isEmpty,
               !(rawText.hasPrefix("<") && (rawText.lowercased().contains("<html") || rawText.lowercased().contains("<!doctype"))) {
                if looksLikeHWIDPrompt(rawText) {
                    throw XraySubscriptionError.hwidRequired(String(rawText.prefix(200)))
                }
                throw XraySubscriptionError.serverMessage(L("Сервер подписки (HTTP \(httpStatus)): \(String(rawText.prefix(200)))"))
            }
            throw XraySubscriptionError.serverMessage(L("Сервер подписки вернул ошибку HTTP \(httpStatus)."))
        }
        guard !rawText.isEmpty else {
            throw XraySubscriptionError.emptyResponse
        }

        let normalizedHeaders = Dictionary(
            uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) }
        )
        let title = decodeProfileTitle(normalizedHeaders["profile-title"])
        let interval = normalizedHeaders["profile-update-interval"]
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }

        if rawText.hasPrefix("<") && (rawText.lowercased().contains("<html") || rawText.lowercased().contains("<!doctype")) {
            throw XraySubscriptionError.unsupportedFormat
        }

        if rawText.hasPrefix("[") || rawText.hasPrefix("{") {
            if let jsonVal = try? JSONDecoder().decode(JSONValue.self, from: Data(rawText.utf8)) {
                if let profiles = try parseJSON(jsonVal, fallbackTitle: title) {
                    return XraySubscription(title: title, updateIntervalHours: interval, profiles: profiles)
                }
            }
        }

        // Clash YAML (`proxies:`)
        if rawText.contains("proxies:") {
            let profiles = parseClashYAML(rawText)
            if !profiles.isEmpty {
                return XraySubscription(title: title, updateIntervalHours: interval, profiles: profiles)
            }
        }

        // Plain or base64 URI list
        let uriText: String = {
            if containsVPNScheme(rawText) { return rawText }
            if let decoded = decodeBase64String(rawText), containsVPNScheme(decoded) {
                return decoded
            }
            return ""
        }()
        if !uriText.isEmpty {
            let profiles = parseURIList(uriText)
            if !profiles.isEmpty {
                return XraySubscription(title: title, updateIntervalHours: interval, profiles: profiles)
            }
        }

        if looksLikeHWIDPrompt(rawText) {
            throw XraySubscriptionError.hwidRequired(nil)
        }
        throw XraySubscriptionError.unsupportedFormat
    }

    public static func decodeProfileTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("base64:") {
            let b64 = String(trimmed.dropFirst("base64:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let decoded = decodeBase64String(b64), !decoded.isEmpty {
                return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return trimmed
    }

    // MARK: - JSON (Xray array, Xray bundle, sing-box, HWID prompt)

    private static func parseJSON(_ value: JSONValue, fallbackTitle: String?) throws -> [XrayProfile]? {
        if case .array(let items) = value {
            var profiles: [XrayProfile] = []
            if items.count == 1, let obj = items[0].objectValue {
                profiles = expandXrayProfiles(from: obj, index: 0, fallbackName: nil)
            } else {
                for (idx, item) in items.enumerated() {
                    guard let obj = item.objectValue else { continue }
                    if let p = makeXrayProfile(from: obj, index: idx, fallbackName: nil) {
                        profiles.append(p)
                    }
                }
            }
            if profiles.isEmpty {
                throw XraySubscriptionError.noProfiles
            }
            return profiles
        }

        if case .object(let obj) = value {
            // Check for HWID prompt JSON (no outbounds, message/error/detail mentioning hwid).
            if obj["outbounds"] == nil {
                let textFields = ["message", "error", "detail", "title", "description", "info"]
                    .compactMap { obj[$0]?.stringValue }
                    .joined(separator: " ")
                if looksLikeHWIDPrompt(textFields) {
                    throw XraySubscriptionError.hwidRequired(textFields)
                }
                if let rawData = try? JSONEncoder().encode(value),
                   let rawStr = String(data: rawData, encoding: .utf8),
                   looksLikeHWIDPrompt(rawStr) {
                    throw XraySubscriptionError.hwidRequired(nil)
                }
                if !textFields.isEmpty {
                    throw XraySubscriptionError.serverMessage(textFields)
                }
                return nil
            }

            // sing-box JSON detection: outbounds have "type" instead of "protocol"
            if isSingBoxConfig(obj) {
                let profiles = parseSingBoxOutbounds(obj)
                if !profiles.isEmpty { return profiles }
                throw XraySubscriptionError.noProfiles
            }

            // Short Xray bundle (single config object)
            let profiles = expandXrayProfiles(from: obj, index: 0, fallbackName: fallbackTitle ?? "Xray")
            if !profiles.isEmpty {
                return profiles
            }
            throw XraySubscriptionError.noProfiles
        }

        return nil
    }

    private static func isProxyOutbound(_ ob: [String: JSONValue]) -> Bool {
        let proto = (ob["protocol"]?.stringValue ?? "").lowercased()
        return !proto.isEmpty && proto != "freedom" && proto != "blackhole" && proto != "dns"
    }

    private static func expandXrayProfiles(
        from obj: [String: JSONValue],
        index: Int,
        fallbackName: String?
    ) -> [XrayProfile] {
        guard let base = makeXrayProfile(from: obj, index: index, fallbackName: fallbackName),
              let outbounds = obj["outbounds"]?.arrayValue else {
            return []
        }
        let outboundObjs = outbounds.compactMap(\.objectValue)
        let proxyOutbounds = outboundObjs.filter(isProxyOutbound)
        guard proxyOutbounds.count > 1 else {
            return [base]
        }

        let autoTitle = "\(base.displayName) · \(L("Автовыбор"))"
        let autoProfile = XrayProfile(
            id: base.id,
            remarks: base.remarks,
            flag: base.flag,
            displayName: autoTitle,
            protocolSummary: "\(base.protocolSummary) · \(proxyOutbounds.count)",
            rawConfig: obj
        )

        let nonProxyOutbounds = outboundObjs.filter { !isProxyOutbound($0) }.map { JSONValue.object($0) }
        var expanded: [XrayProfile] = [autoProfile]

        for (subIdx, ob) in proxyOutbounds.enumerated() {
            let tag = ob["tag"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let vnextAddr = ob["settings"]?.objectValue?["vnext"]?.arrayValue?.first?.objectValue?["address"]?.stringValue
            let nodeName = (tag?.isEmpty == false ? tag! : (vnextAddr?.isEmpty == false ? vnextAddr! : "Server \(subIdx + 1)"))
            let (flag, display) = splitFlagAndName(nodeName)

            var nodeConfig: [String: JSONValue] = [
                "outbounds": .array([.object(ob)] + nonProxyOutbounds),
            ]
            if let routing = obj["routing"]?.objectValue {
                var cleanedRouting = routing
                cleanedRouting.removeValue(forKey: "balancers")
                if let rules = routing["rules"]?.arrayValue {
                    cleanedRouting["rules"] = .array(rules.filter { $0.objectValue?["balancerTag"] == nil })
                }
                nodeConfig["routing"] = .object(cleanedRouting)
            }

            expanded.append(XrayProfile(
                id: "\(index).\(subIdx):\(nodeName)",
                remarks: nodeName,
                flag: flag,
                displayName: display,
                protocolSummary: summarizeXrayOutbounds([.object(ob)]),
                rawConfig: nodeConfig
            ))
        }
        return expanded
    }

    private static func makeXrayProfile(
        from obj: [String: JSONValue],
        index: Int,
        fallbackName: String?
    ) -> XrayProfile? {
        guard let outbounds = obj["outbounds"]?.arrayValue, !outbounds.isEmpty else { return nil }
        let rawRemarks = obj["remarks"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let remarks = (rawRemarks?.isEmpty == false ? rawRemarks! : (fallbackName ?? "Server \(index + 1)"))
        let (flag, display) = splitFlagAndName(remarks)
        let summary = summarizeXrayOutbounds(outbounds)
        return XrayProfile(
            id: "\(index):\(remarks)",
            remarks: remarks,
            flag: flag,
            displayName: display,
            protocolSummary: summary,
            rawConfig: obj
        )
    }

    private static func summarizeXrayOutbounds(_ outbounds: [JSONValue]) -> String {
        let proxyOutbounds = outbounds.compactMap(\.objectValue).filter { ob in
            let proto = (ob["protocol"]?.stringValue ?? "").lowercased()
            return !proto.isEmpty && proto != "freedom" && proto != "blackhole" && proto != "dns"
        }
        guard let first = proxyOutbounds.first else { return "Xray" }
        let proto = (first["protocol"]?.stringValue ?? "").lowercased()
        let protoLabel: String = {
            switch proto {
            case "vless": return "VLESS"
            case "vmess": return "VMess"
            case "trojan": return "Trojan"
            case "shadowsocks": return "SS"
            case "hysteria", "hysteria2": return "Hysteria2"
            default: return proto.uppercased()
            }
        }()

        if proto == "hysteria" || proto == "hysteria2" {
            return proxyOutbounds.count > 1 ? "\(protoLabel) · \(proxyOutbounds.count)" : protoLabel
        }

        let stream = first["streamSettings"]?.objectValue
        let network = (stream?["network"]?.stringValue ?? "tcp").uppercased()
        let security = (stream?["security"]?.stringValue ?? "").lowercased()
        let secLabel: String = {
            switch security {
            case "reality": return "Reality"
            case "tls": return "TLS"
            case "none", "": return ""
            default: return security.uppercased()
            }
        }()
        let parts = [protoLabel, network, secLabel].filter { !$0.isEmpty }
        return parts.joined(separator: " | ")
    }

    // MARK: - sing-box JSON

    private static func isSingBoxConfig(_ obj: [String: JSONValue]) -> Bool {
        guard let outbounds = obj["outbounds"]?.arrayValue else { return false }
        return outbounds.contains { ob in
            guard let dict = ob.objectValue else { return false }
            return dict["type"] != nil && dict["protocol"] == nil
        }
    }

    private static func parseSingBoxOutbounds(_ obj: [String: JSONValue]) -> [XrayProfile] {
        guard let outbounds = obj["outbounds"]?.arrayValue else { return [] }
        var profiles: [XrayProfile] = []
        for (idx, item) in outbounds.enumerated() {
            guard let ob = item.objectValue,
                  let typ = ob["type"]?.stringValue?.lowercased() else { continue }
            let tag = ob["tag"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Node \(idx + 1)"
            if typ == "vless" {
                guard let server = ob["server"]?.stringValue,
                      let port = ob["server_port"]?.intValue,
                      let uuid = ob["uuid"]?.stringValue else { continue }
                let tls = ob["tls"]?.objectValue
                let reality = tls?["reality"]?.objectValue
                let transport = ob["transport"]?.objectValue
                let net = (transport?["type"]?.stringValue ?? "tcp").lowercased()
                let security: String = {
                    if reality?["enabled"] == .bool(true) { return "reality" }
                    if tls?["enabled"] == .bool(true) { return "tls" }
                    return "none"
                }()
                let xrayOb = buildVLESSOutbound(
                    server: server,
                    port: port,
                    uuid: uuid,
                    flow: ob["flow"]?.stringValue ?? "",
                    network: net,
                    security: security,
                    sni: tls?["server_name"]?.stringValue ?? "",
                    fp: tls?["utls"]?.objectValue?["fingerprint"]?.stringValue ?? "chrome",
                    pbk: reality?["public_key"]?.stringValue ?? "",
                    sid: reality?["short_id"]?.stringValue ?? "",
                    wsPath: transport?["path"]?.stringValue ?? "/",
                    wsHost: transport?["headers"]?.objectValue?["Host"]?.stringValue ?? ""
                )
                let (flag, display) = splitFlagAndName(tag)
                let summary = ["VLESS", net.uppercased(), security == "reality" ? "Reality" : (security == "tls" ? "TLS" : "")]
                    .filter { !$0.isEmpty }.joined(separator: " | ")
                profiles.append(XrayProfile(
                    id: "\(idx):\(tag)",
                    remarks: tag,
                    flag: flag,
                    displayName: display,
                    protocolSummary: summary,
                    rawConfig: ["remarks": .string(tag), "outbounds": .array([xrayOb, directOutbound])]
                ))
            } else if typ == "hysteria2" {
                guard let server = ob["server"]?.stringValue,
                      let port = ob["server_port"]?.intValue,
                      let password = ob["password"]?.stringValue else { continue }
                let tls = ob["tls"]?.objectValue
                let xrayOb = buildHysteria2Outbound(
                    server: server,
                    port: port,
                    password: password,
                    sni: tls?["server_name"]?.stringValue ?? ""
                )
                let (flag, display) = splitFlagAndName(tag)
                profiles.append(XrayProfile(
                    id: "\(idx):\(tag)",
                    remarks: tag,
                    flag: flag,
                    displayName: display,
                    protocolSummary: "Hysteria2",
                    rawConfig: ["remarks": .string(tag), "outbounds": .array([xrayOb, directOutbound])]
                ))
            }
        }
        return profiles
    }

    // MARK: - Clash YAML (minimal proxies: parser)

    private static func parseClashYAML(_ text: String) -> [XrayProfile] {
        let lines = text.components(separatedBy: .newlines)
        var inProxies = false
        var itemMaps: [[String: String]] = []
        var current: [String: String]? = nil
        var itemIndent: Int? = nil

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).count
            if indent == 0 && !rawLine.hasPrefix("-") {
                if inProxies {
                    if let c = current { itemMaps.append(c); current = nil }
                    break
                }
                if trimmed == "proxies:" || trimmed.hasPrefix("proxies:") {
                    inProxies = true
                }
                continue
            }
            guard inProxies else { continue }
            if trimmed.hasPrefix("- {") && trimmed.hasSuffix("}") && (itemIndent == nil || indent <= itemIndent!) {
                itemIndent = itemIndent ?? indent
                if let c = current { itemMaps.append(c); current = nil }
                let inner = String(trimmed.dropFirst(3).dropLast(1))
                itemMaps.append(parseInlineYAMLMap(inner))
            } else if trimmed.hasPrefix("- ") && (itemIndent == nil || indent <= itemIndent!) {
                itemIndent = itemIndent ?? indent
                if let c = current { itemMaps.append(c) }
                current = [:]
                let rest = String(trimmed.dropFirst(2))
                if let (k, v) = splitYAMLKV(rest) {
                    current?[k] = v
                }
            } else if current != nil, let (k, v) = splitYAMLKV(trimmed) {
                current?[k] = v
            }
        }
        if let c = current { itemMaps.append(c) }

        var profiles: [XrayProfile] = []
        for (idx, map) in itemMaps.enumerated() {
            guard let typ = map["type"]?.lowercased(),
                  let name = map["name"], !name.isEmpty,
                  let server = map["server"], !server.isEmpty,
                  let portStr = map["port"], let port = Int(portStr) else { continue }
            let (flag, display) = splitFlagAndName(name)
            if typ == "vless", let uuid = map["uuid"] {
                let net = (map["network"] ?? "tcp").lowercased()
                let hasReality = !(map["public-key"] ?? "").isEmpty || map["reality-opts"] != nil
                let security = hasReality ? "reality" : ((map["tls"] == "true") ? "tls" : "none")
                let xrayOb = buildVLESSOutbound(
                    server: server,
                    port: port,
                    uuid: uuid,
                    flow: map["flow"] ?? "",
                    network: net,
                    security: security,
                    sni: map["servername"] ?? map["sni"] ?? "",
                    fp: map["client-fingerprint"] ?? "chrome",
                    pbk: map["public-key"] ?? "",
                    sid: map["short-id"] ?? "",
                    wsPath: map["path"] ?? "/",
                    wsHost: map["Host"] ?? ""
                )
                let summary = ["VLESS", net.uppercased(), security == "reality" ? "Reality" : (security == "tls" ? "TLS" : "")]
                    .filter { !$0.isEmpty }.joined(separator: " | ")
                profiles.append(XrayProfile(
                    id: "\(idx):\(name)",
                    remarks: name,
                    flag: flag,
                    displayName: display,
                    protocolSummary: summary,
                    rawConfig: ["remarks": .string(name), "outbounds": .array([xrayOb, directOutbound])]
                ))
            } else if typ == "hysteria2", let password = map["password"] {
                let xrayOb = buildHysteria2Outbound(
                    server: server,
                    port: port,
                    password: password,
                    sni: map["sni"] ?? ""
                )
                profiles.append(XrayProfile(
                    id: "\(idx):\(name)",
                    remarks: name,
                    flag: flag,
                    displayName: display,
                    protocolSummary: "Hysteria2",
                    rawConfig: ["remarks": .string(name), "outbounds": .array([xrayOb, directOutbound])]
                ))
            }
        }
        return profiles
    }

    private static func parseInlineYAMLMap(_ s: String) -> [String: String] {
        var result: [String: String] = [:]
        // Split on commas outside braces/quotes
        var depth = 0
        var inQuote: Character? = nil
        var token = ""
        var tokens: [String] = []
        for ch in s {
            if let q = inQuote {
                if ch == q { inQuote = nil }
                token.append(ch)
            } else if ch == "\"" || ch == "'" {
                inQuote = ch
                token.append(ch)
            } else if ch == "{" || ch == "[" {
                depth += 1
                token.append(ch)
            } else if ch == "}" || ch == "]" {
                depth = max(0, depth - 1)
                token.append(ch)
            } else if ch == "," && depth == 0 {
                tokens.append(token)
                token = ""
            } else {
                token.append(ch)
            }
        }
        if !token.isEmpty { tokens.append(token) }

        for t in tokens {
            guard let (k, v) = splitYAMLKV(t) else { continue }
            if v.hasPrefix("{") && v.hasSuffix("}") {
                result[k] = v
                let nested = parseInlineYAMLMap(String(v.dropFirst().dropLast()))
                for (nk, nv) in nested where result[nk] == nil {
                    result[nk] = nv
                }
            } else {
                result[k] = v
            }
        }
        return result
    }

    private static func splitYAMLKV(_ s: String) -> (String, String)? {
        guard let colon = s.firstIndex(of: ":") else { return nil }
        let k = s[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
        var v = s[s.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) {
            v = String(v.dropFirst().dropLast())
        }
        return k.isEmpty ? nil : (k, v)
    }

    // MARK: - URI list (vless://, hysteria2://, hy2://, trojan://, vmess://, ss://)

    private static func parseURIList(_ text: String) -> [XrayProfile] {
        var profiles: [XrayProfile] = []
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for (idx, line) in lines.enumerated() {
            if line.hasPrefix("vless://"), let p = parseVLESSURI(line, index: idx) {
                profiles.append(p)
            } else if line.hasPrefix("hysteria2://") || line.hasPrefix("hy2://"),
                      let p = parseHysteria2URI(line, index: idx) {
                profiles.append(p)
            } else if line.hasPrefix("trojan://"), let p = parseTrojanURI(line, index: idx) {
                profiles.append(p)
            }
        }
        return profiles
    }

    private static func parseVLESSURI(_ uri: String, index: Int) -> XrayProfile? {
        guard let comp = URLComponents(string: uri),
              let host = comp.host, !host.isEmpty,
              let port = comp.port,
              let uuid = comp.user, !uuid.isEmpty else { return nil }
        let params = Dictionary(uniqueKeysWithValues: (comp.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") })
        let remarks = (comp.fragment?.removingPercentEncoding).flatMap { $0.isEmpty ? nil : $0 } ?? host
        let net = (params["type"] ?? "tcp").lowercased()
        let security = (params["security"] ?? "none").lowercased()
        let xrayOb = buildVLESSOutbound(
            server: host,
            port: port,
            uuid: uuid,
            flow: params["flow"] ?? "",
            network: net,
            security: security,
            sni: params["sni"] ?? "",
            fp: params["fp"] ?? "chrome",
            pbk: params["pbk"] ?? "",
            sid: params["sid"] ?? "",
            wsPath: params["path"] ?? "/",
            wsHost: params["host"] ?? ""
        )
        let (flag, display) = splitFlagAndName(remarks)
        let summary = ["VLESS", net.uppercased(), security == "reality" ? "Reality" : (security == "tls" ? "TLS" : "")]
            .filter { !$0.isEmpty }.joined(separator: " | ")
        return XrayProfile(
            id: "\(index):\(remarks)",
            remarks: remarks,
            flag: flag,
            displayName: display,
            protocolSummary: summary,
            rawConfig: ["remarks": .string(remarks), "outbounds": .array([xrayOb, directOutbound])]
        )
    }

    private static func parseHysteria2URI(_ uri: String, index: Int) -> XrayProfile? {
        let normalized = uri.hasPrefix("hy2://") ? "hysteria2://" + uri.dropFirst("hy2://".count) : uri
        guard let comp = URLComponents(string: normalized),
              let host = comp.host, !host.isEmpty,
              let password = comp.user, !password.isEmpty else { return nil }
        let port = comp.port ?? 443
        let params = Dictionary(uniqueKeysWithValues: (comp.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") })
        let remarks = (comp.fragment?.removingPercentEncoding).flatMap { $0.isEmpty ? nil : $0 } ?? host
        let xrayOb = buildHysteria2Outbound(server: host, port: port, password: password, sni: params["sni"] ?? "")
        let (flag, display) = splitFlagAndName(remarks)
        return XrayProfile(
            id: "\(index):\(remarks)",
            remarks: remarks,
            flag: flag,
            displayName: display,
            protocolSummary: "Hysteria2",
            rawConfig: ["remarks": .string(remarks), "outbounds": .array([xrayOb, directOutbound])]
        )
    }

    private static func parseTrojanURI(_ uri: String, index: Int) -> XrayProfile? {
        guard let comp = URLComponents(string: uri),
              let host = comp.host, !host.isEmpty,
              let password = comp.user, !password.isEmpty else { return nil }
        let port = comp.port ?? 443
        let params = Dictionary(uniqueKeysWithValues: (comp.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") })
        let remarks = (comp.fragment?.removingPercentEncoding).flatMap { $0.isEmpty ? nil : $0 } ?? host
        let sni = params["sni"] ?? host
        let xrayOb: JSONValue = .object([
            "tag": .string("proxy"),
            "protocol": .string("trojan"),
            "settings": .object([
                "servers": .array([.object([
                    "address": .string(host),
                    "port": .int(port),
                    "password": .string(password),
                ])]),
            ]),
            "streamSettings": .object([
                "network": .string("tcp"),
                "security": .string("tls"),
                "tlsSettings": .object(["serverName": .string(sni)]),
            ]),
        ])
        let (flag, display) = splitFlagAndName(remarks)
        return XrayProfile(
            id: "\(index):\(remarks)",
            remarks: remarks,
            flag: flag,
            displayName: display,
            protocolSummary: "Trojan | TCP | TLS",
            rawConfig: ["remarks": .string(remarks), "outbounds": .array([xrayOb, directOutbound])]
        )
    }

    // MARK: - Outbound builders

    private static let directOutbound: JSONValue = .object([
        "tag": .string("direct"),
        "protocol": .string("freedom"),
    ])

    private static func buildVLESSOutbound(
        server: String,
        port: Int,
        uuid: String,
        flow: String,
        network: String,
        security: String,
        sni: String,
        fp: String,
        pbk: String,
        sid: String,
        wsPath: String,
        wsHost: String
    ) -> JSONValue {
        var user: [String: JSONValue] = [
            "id": .string(uuid),
            "encryption": .string("none"),
        ]
        if !flow.isEmpty { user["flow"] = .string(flow) }

        var stream: [String: JSONValue] = [
            "network": .string(network),
            "security": .string(security),
        ]
        if security == "reality" {
            stream["realitySettings"] = .object([
                "serverName": .string(sni),
                "fingerprint": .string(fp.isEmpty ? "chrome" : fp),
                "publicKey": .string(pbk),
                "shortId": .string(sid),
            ])
        } else if security == "tls" {
            stream["tlsSettings"] = .object([
                "serverName": .string(sni.isEmpty ? server : sni),
                "fingerprint": .string(fp.isEmpty ? "chrome" : fp),
            ])
        }
        if network == "ws" {
            var ws: [String: JSONValue] = ["path": .string(wsPath.isEmpty ? "/" : wsPath)]
            if !wsHost.isEmpty {
                ws["headers"] = .object(["Host": .string(wsHost)])
            }
            stream["wsSettings"] = .object(ws)
        }

        return .object([
            "tag": .string("proxy"),
            "protocol": .string("vless"),
            "settings": .object([
                "vnext": .array([.object([
                    "address": .string(server),
                    "port": .int(port),
                    "users": .array([.object(user)]),
                ])]),
            ]),
            "streamSettings": .object(stream),
        ])
    }

    private static func buildHysteria2Outbound(
        server: String,
        port: Int,
        password: String,
        sni: String
    ) -> JSONValue {
        var stream: [String: JSONValue] = [
            "network": .string("hysteria"),
            "security": .string("tls"),
            "hysteriaSettings": .object(["version": .int(2)]),
        ]
        if !sni.isEmpty {
            stream["tlsSettings"] = .object(["serverName": .string(sni)])
        }
        return .object([
            "tag": .string("proxy"),
            "protocol": .string("hysteria"),
            "settings": .object([
                "version": .int(2),
                "servers": .array([.object([
                    "address": .string(server),
                    "port": .int(port),
                    "password": .string(password),
                ])]),
            ]),
            "streamSettings": .object(stream),
        ])
    }

    // MARK: - Helpers

    private static func containsVPNScheme(_ s: String) -> Bool {
        ["vless://", "vmess://", "trojan://", "ss://", "hysteria2://", "hy2://"]
            .contains { s.contains($0) }
    }

    private static func looksLikeHWIDPrompt(_ s: String) -> Bool {
        s.range(of: "hwid", options: .caseInsensitive) != nil
    }

    private static func decodeBase64String(_ raw: String) -> String? {
        var b64 = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem != 0 { b64 += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Splits a leading regional-indicator flag emoji (e.g. "🇩🇪 Германия") into `(flag, name)`.
    public static func splitFlagAndName(_ remarks: String) -> (String?, String) {
        let trimmed = remarks.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalars = Array(trimmed.unicodeScalars)
        if scalars.count >= 2,
           (0x1F1E6...0x1F1FF).contains(scalars[0].value),
           (0x1F1E6...0x1F1FF).contains(scalars[1].value) {
            var flagScalars = String.UnicodeScalarView()
            flagScalars.append(scalars[0])
            flagScalars.append(scalars[1])
            let flag = String(flagScalars)
            let rest = String(trimmed.dropFirst(flag.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (flag, rest.isEmpty ? trimmed : rest)
        }
        return (nil, trimmed)
    }
}

/// Builds a router-ready Xray config JSON (`tun-in`, profile `outbounds` + `burstObservatory`,
/// `routing` without `geoip:`/`geosite:` rules, no `dns`).
public enum XrayRouterConfig {
    public static func build(
        profile: XrayProfile,
        tunName: String = "xray0",
        mtu: Int = 1500
    ) throws -> Data {
        guard let outbounds = profile.rawConfig["outbounds"]?.arrayValue, !outbounds.isEmpty else {
            throw XraySubscriptionError.invalidProfileConfig("missing outbounds")
        }

        var result: [String: JSONValue] = [
            "inbounds": .array([
                .object([
                    "tag": .string("tun-in"),
                    "protocol": .string("tun"),
                    "settings": .object([
                        "name": .string(tunName),
                        "MTU": .int(mtu),
                    ]),
                ]),
            ]),
            "outbounds": .array(outbounds),
        ]

        if let obs = profile.rawConfig["burstObservatory"] {
            result["burstObservatory"] = obs
        }
        if let obs = profile.rawConfig["observatory"] {
            result["observatory"] = obs
        }

        if let routing = profile.rawConfig["routing"]?.objectValue {
            var cleanedRouting = routing
            if let rules = routing["rules"]?.arrayValue {
                let filtered = rules.filter { !ruleUsesGeo($0) }
                cleanedRouting["rules"] = .array(filtered)
            }
            result["routing"] = .object(cleanedRouting)

            if result["burstObservatory"] == nil,
               result["observatory"] == nil,
               let balancers = routing["balancers"]?.arrayValue,
               !balancers.isEmpty {
                var selectors: [String] = []
                for b in balancers {
                    if let arr = b.objectValue?["selector"]?.arrayValue {
                        for item in arr {
                            if let s = item.stringValue, !s.isEmpty, !selectors.contains(s) {
                                selectors.append(s)
                            }
                        }
                    }
                }
                if !selectors.isEmpty {
                    result["burstObservatory"] = .object([
                        "subjectSelector": .array(selectors.map { .string($0) }),
                        "pingConfig": .object([
                            "destination": .string("http://www.gstatic.com/generate_204"),
                            "interval": .string("5m"),
                            "sampling": .int(2),
                            "timeout": .string("5s"),
                        ]),
                    ])
                }
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(JSONValue.object(result))
    }

    private static func ruleUsesGeo(_ rule: JSONValue) -> Bool {
        guard let obj = rule.objectValue else { return false }
        for key in ["domain", "ip", "source"] {
            if let arr = obj[key]?.arrayValue {
                for item in arr {
                    if let s = item.stringValue?.lowercased(),
                       s.hasPrefix("geosite:") || s.hasPrefix("geoip:") {
                        return true
                    }
                }
            }
        }
        return false
    }
}

/// Arguments for `xray-fetch`. Defaults to `RouterPilot/<version> (OpenWrt; Linux)` unless
/// the user explicitly configured a validated custom User-Agent.
enum XraySubscriptionFetch {
    static var defaultUserAgent: String {
        "\(AppBuildInfo.userAgent) (OpenWrt; Linux)"
    }

    /// Validates a custom User-Agent: printable ASCII (`0x20...0x7E`), 1...160 chars,
    /// no newlines, quotes, or backslashes.
    static func validateUserAgent(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 160 else { return nil }
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            guard v >= 0x20 && v <= 0x7E else { return nil }
            if v == 0x22 || v == 0x27 || v == 0x5C { return nil }
        }
        return trimmed
    }

    static func helperArguments(userAgent: String? = nil) -> [String] {
        let resolved: String
        if let userAgent, let valid = validateUserAgent(userAgent) {
            resolved = valid
        } else {
            resolved = defaultUserAgent
        }
        return ["xray-fetch", resolved]
    }

    /// SSH command that runs `xray-fetch` with the resolved User-Agent.
    static func commandLine(userAgent: String? = nil) -> String {
        SSHClient.helperCommand + " " + helperArguments(userAgent: userAgent).map(SSHClient.quote).joined(separator: " ")
    }
}
