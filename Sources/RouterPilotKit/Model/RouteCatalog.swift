import Foundation

/// Published routing lists the phone downloads, splits, and stores as router files.
/// The addresses here are list sources. They are never used as reachability probes.
enum RouteCatalog {
    enum Group: String, CaseIterable, Sendable {
        case prefixes
        case services
        case names

        var title: String {
            switch self {
            case .prefixes: return L("Файлы подсетей")
            case .services: return L("Списки сервисов")
            case .names: return L("Списки имён")
            }
        }

        /// Name of the collection the person taps. ipdeny stays as the source name.
        var sourceName: String {
            switch self {
            case .prefixes: return "ipdeny"
            case .services: return L("Сервисы")
            case .names: return L("Имена сайтов")
            }
        }

        var sourceNote: String {
            switch self {
            case .prefixes: return L("Подсети. Это списки адресов, не служба.")
            case .services: return L("Сайты и адреса известных программ. Это списки адресов, не служба.")
            case .names: return L("Только имена сайтов. Это списки адресов, не служба.")
            }
        }
    }

    struct Item: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let fileName: String
        let group: Group
        let resources: [URL]

        var displayTitle: String { RouteCatalogLabels.listTitle(fileName) }
    }

    struct LineGroup: Identifiable, Equatable, Sendable {
        var id: String
        var title: String
        var lines: [String]
    }

    struct Split: Equatable, Sendable {
        var names: [String]
        var prefixes: [String]
        var skipped: Int
    }

    private struct TreeNode: Decodable {
        let name: String
        let type: String
        let files: [TreeNode]?
    }

    private struct TreeRoot: Decodable {
        let files: [TreeNode]
    }

    static let lineLimit = 50_000
    static let byteLimit = 1_000_000

    static func split(_ text: String) -> Split {
        var names: [String] = []
        var prefixes: [String] = []
        var seenNames = Set<String>()
        var seenPrefixes = Set<String>()
        var skipped = 0
        for rawLine in text.split(whereSeparator: \.isNewline) {
            if names.count + prefixes.count >= lineLimit { break }
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("include:") || lower.hasPrefix("keyword:") || lower.hasPrefix("regexp:")
                || lower.hasPrefix("geosite:") || lower.hasPrefix("geoip:") || lower.hasPrefix("domain:") {
                skipped += 1
                continue
            }
            if lower.hasPrefix("full:") {
                line = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            }
            if lower.contains("in-addr.arpa") || lower.contains("ip6.arpa") {
                skipped += 1
                continue
            }
            guard let token = RoutingRuleEntry.normalize(line) else {
                skipped += 1
                continue
            }
            if RoutingRuleEntry.isPrefix(token) {
                if seenPrefixes.insert(token).inserted { prefixes.append(token) }
            } else if seenNames.insert(token).inserted {
                names.append(token)
            }
        }
        return Split(names: names, prefixes: prefixes, skipped: skipped)
    }

    /// Subnets share a first number (`5.…`). Names share a site (`telegram.org`).
    static func lineGroups(_ lines: [String]) -> [LineGroup] {
        struct Bucket {
            var title: String
            var lines: [String]
            var rank: Int
            var sort: String
        }
        var map: [String: Bucket] = [:]
        var order: [String] = []
        for line in lines {
            let meta = groupMeta(line)
            if map[meta.id] == nil {
                order.append(meta.id)
                map[meta.id] = Bucket(title: meta.title, lines: [], rank: meta.rank, sort: meta.sort)
            }
            map[meta.id]?.lines.append(line)
        }
        return order.compactMap { id -> (String, Bucket)? in
            guard let bucket = map[id] else { return nil }
            return (id, bucket)
        }
        .sorted { lhs, rhs in
            if lhs.1.rank != rhs.1.rank { return lhs.1.rank < rhs.1.rank }
            return lhs.1.sort.localizedStandardCompare(rhs.1.sort) == .orderedAscending
        }
        .map { LineGroup(id: $0.0, title: $0.1.title, lines: $0.1.lines) }
    }

    private static func groupMeta(_ line: String) -> (id: String, title: String, rank: Int, sort: String) {
        if RoutingRuleEntry.isPrefix(line) {
            let head = line.split(separator: ".").first.map(String.init) ?? "0"
            let number = Int(head) ?? 0
            return (
                "p:\(head)",
                String(format: L("Адреса %lld.…"), Int64(number)),
                0,
                String(format: "%03d", number)
            )
        }
        let parts = line.split(separator: ".").map(String.init)
        let site = parts.count >= 2 ? parts.suffix(2).joined(separator: ".") : line
        return ("n:\(site)", site, 1, site)
    }

    static func loadIndex() async throws -> [Item] {
        async let services = fetchText(serviceIndex)
        async let categories = fetchText(nameIndex)
        async let zones = fetchText(prefixIndex)
        let serviceItems = items(fromAllowDomains: try await services)
        let nameItems = items(fromV2Fly: try await categories)
        let prefixItems = items(fromIpdeny: try await zones)
        return serviceItems + nameItems + prefixItems
    }

    @TaskLocal static var fetchOverride: (@Sendable (Item, (@Sendable (Double) -> Void)?) async throws -> String)?

    static func fetch(_ item: Item, onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> String {
        if let fetchOverride {
            return try await fetchOverride(item, onProgress)
        }
        var parts: [String] = []
        let total = max(item.resources.count, 1)
        for (index, url) in item.resources.enumerated() {
            let data = try await fetchData(url, limit: byteLimit) { fraction in
                guard let onProgress else { return }
                onProgress(min(1, (Double(index) + fraction) / Double(total)))
            }
            parts.append(String(decoding: data, as: UTF8.self))
            onProgress?(min(1, Double(index + 1) / Double(total)))
        }
        guard !parts.isEmpty else { throw CatalogError.empty }
        return parts.joined(separator: "\n")
    }

    enum CatalogError: Error {
        case empty
        case tooLarge
        case badResponse
    }

    static func items(fromAllowDomains json: String) -> [Item] {
        guard let data = json.data(using: .utf8),
              let root = try? JSONDecoder().decode(TreeRoot.self, from: data) else { return [] }
        var services: [String: String] = [:]
        var subnets: [String: String] = [:]
        func walk(_ nodes: [TreeNode], prefix: String) {
            for node in nodes {
                let path = prefix.isEmpty ? node.name : prefix + "/" + node.name
                if node.type == "directory" {
                    walk(node.files ?? [], prefix: path)
                } else if node.type == "file" {
                    let stem = (node.name as NSString).deletingPathExtension
                    guard node.name.hasSuffix(".lst"), safeToken(stem) != nil else { continue }
                    if path.hasPrefix("Services/") {
                        remember(&services, stem: stem, file: node.name)
                    } else if path.hasPrefix("Subnets/IPv4/") {
                        remember(&subnets, stem: stem, file: node.name)
                    }
                }
            }
        }
        walk(root.files, prefix: "")
        let stems = Set(services.keys).union(subnets.keys).sorted()
        return stems.compactMap { stem in
            guard let fileName = routerFileName("svc-" + stem) else { return nil }
            var urls: [URL] = []
            if let file = services[stem], let url = serviceURL(file) { urls.append(url) }
            if let file = subnets[stem], let url = subnetURL(file) { urls.append(url) }
            guard !urls.isEmpty else { return nil }
            return Item(id: "svc-" + stem, title: stem, fileName: fileName, group: .services, resources: urls)
        }
    }

    static func items(fromV2Fly json: String) -> [Item] {
        guard let data = json.data(using: .utf8),
              let root = try? JSONDecoder().decode(TreeRoot.self, from: data),
              let dataDir = root.files.first(where: { $0.name == "data" && $0.type == "directory" }) else {
            return []
        }
        return (dataDir.files ?? []).compactMap { node in
            guard node.type == "file", !node.name.contains("."), let token = safeToken(node.name),
                  let fileName = routerFileName("names-" + token),
                  let url = nameURL(node.name) else { return nil }
            return Item(id: "names-" + token, title: node.name, fileName: fileName, group: .names, resources: [url])
        }
    }

    static func items(fromIpdeny html: String) -> [Item] {
        let pattern = #"href="([a-z0-9-]+-aggregated\.zone)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var seen = Set<String>()
        var items: [Item] = []
        for match in regex.matches(in: html, range: range) {
            guard let hit = Range(match.range(at: 1), in: html) else { continue }
            let name = String(html[hit])
            guard seen.insert(name).inserted, let fileName = routerFileName(name), let url = prefixURL(name) else { continue }
            items.append(Item(id: name, title: name, fileName: fileName, group: .prefixes, resources: [url]))
        }
        return items
    }

    private static func remember(_ map: inout [String: String], stem: String, file: String) {
        let key = stem.lowercased()
        if let existing = map[key], existing == existing.lowercased() { return }
        map[key] = file
    }

    static func routerFileName(_ raw: String) -> String? {
        let name = RouterService.zoneFileName(raw)
        return name.isEmpty ? nil : name
    }

    private static func safeToken(_ raw: String) -> String? {
        guard raw.range(of: "^[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil,
              !raw.hasPrefix("-"), !raw.hasPrefix(".") else { return nil }
        return raw
    }

    private static let serviceIndex = URL(string: "https://data.jsdelivr.com/v1/packages/gh/itdoginfo/allow-domains@main")!
    private static let nameIndex = URL(string: "https://data.jsdelivr.com/v1/packages/gh/v2fly/domain-list-community@master")!
    private static let prefixIndex = URL(string: "https://www.ipdeny.com/ipblocks/data/aggregated/")!

    private static func serviceURL(_ file: String) -> URL? {
        URL(string: "https://cdn.jsdelivr.net/gh/itdoginfo/allow-domains@main/Services/\(file)")
    }

    private static func subnetURL(_ file: String) -> URL? {
        URL(string: "https://cdn.jsdelivr.net/gh/itdoginfo/allow-domains@main/Subnets/IPv4/\(file)")
    }

    private static func nameURL(_ file: String) -> URL? {
        URL(string: "https://cdn.jsdelivr.net/gh/v2fly/domain-list-community@master/data/\(file)")
    }

    private static func prefixURL(_ file: String) -> URL? {
        URL(string: "https://www.ipdeny.com/ipblocks/data/aggregated/\(file)")
    }

    private static func fetchText(_ url: URL) async throws -> String {
        let data = try await fetchData(url, limit: 4_000_000)
        return String(decoding: data, as: UTF8.self)
    }

    private static func fetchData(
        _ url: URL,
        limit: Int,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.setValue("RouterPilot", forHTTPHeaderField: "User-Agent")
        if onProgress == nil {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw CatalogError.badResponse
            }
            guard data.count <= limit else { throw CatalogError.tooLarge }
            return data
        }
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CatalogError.badResponse
        }
        let expected = response.expectedContentLength
        var data = Data()
        if expected > 0 { data.reserveCapacity(min(Int(expected), limit)) }
        var pending = [UInt8]()
        pending.reserveCapacity(16_384)
        var count = 0
        for try await byte in bytes {
            try Task.checkCancellation()
            pending.append(byte)
            if pending.count >= 16_384 {
                data.append(contentsOf: pending)
                count += pending.count
                pending.removeAll(keepingCapacity: true)
                if data.count > limit { throw CatalogError.tooLarge }
                if expected > 0 {
                    onProgress?(min(1, Double(count) / Double(expected)))
                } else {
                    onProgress?(min(0.9, Double(count) / Double(count + 65_536)))
                }
            }
        }
        if !pending.isEmpty {
            data.append(contentsOf: pending)
        }
        guard data.count <= limit else { throw CatalogError.tooLarge }
        onProgress?(1)
        return data
    }
}

/// Allowlisted router packages the settings screen can install.
struct RouterPackageReport: Identifiable, Hashable, Sendable {
    let name: String
    let installed: Bool
    let version: String
    var id: String { name }

    static func parse(_ text: String) -> (manager: String, packages: [RouterPackageReport]) {
        var manager = ""
        var packages: [RouterPackageReport] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let raw = String(line)
            if raw.hasPrefix("manager=") {
                manager = String(raw.dropFirst("manager=".count))
                continue
            }
            guard raw.hasPrefix("pkg:") else { continue }
            let parts = raw.dropFirst(4).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2,
                  parts[0].range(of: "^[A-Za-z0-9_.+-]{1,64}$", options: .regularExpression) != nil,
                  parts[1] == "0" || parts[1] == "1" else { continue }
            packages.append(RouterPackageReport(
                name: parts[0],
                installed: parts[1] == "1",
                version: parts.count > 2 ? parts[2] : ""
            ))
        }
        return (manager, packages)
    }
}

struct RouterAppOffer: Identifiable, Sendable {
    let id: String
    let title: String
    let packages: [String]

    var heading: String {
        switch id {
        case "amneziawg": return L("VPN AmneziaWG")
        case "xray": return L("VPN Xray")
        case "adblock": return L("Блокировка рекламы")
        case "banip": return L("Защита от вредных адресов")
        case "doh": return L("Зашифрованный DNS")
        default: return title
        }
    }

    var detail: String {
        switch id {
        case "amneziawg":
            return L("Ставит программу VPN AmneziaWG на роутер. Сам VPN этим не включается.")
        case "xray":
            return L("Ставит программу Xray. Сам VPN и маршруты этим не настраиваются.")
        case "adblock":
            return L("Прячет рекламу для всех в сети. Программа ставится, но сама не включается.")
        case "banip":
            return L("Не пускает известные вредные адреса. Программа ставится, но сама не включается.")
        case "doh":
            return L("Спрашивает имена сайтов через защищённый канал. Программа ставится, но сама не включается.")
        default:
            return ""
        }
    }

    static let all: [RouterAppOffer] = [
        RouterAppOffer(
            id: "amneziawg",
            title: "AmneziaWG",
            packages: ["kmod-amneziawg", "amneziawg-tools", "luci-proto-amneziawg"]
        ),
        RouterAppOffer(
            id: "xray",
            title: "Xray",
            packages: ["xray-core", "kmod-tun"]
        ),
        RouterAppOffer(
            id: "adblock",
            title: "adblock-fast",
            packages: ["adblock-fast"]
        ),
        RouterAppOffer(
            id: "banip",
            title: "banip",
            packages: ["banip"]
        ),
        RouterAppOffer(
            id: "doh",
            title: "https-dns-proxy",
            packages: ["https-dns-proxy"]
        ),
    ]

    /// nil when the router did not report every package in the offer.
    func installed(_ reports: [RouterPackageReport]) -> Bool? {
        let known = Dictionary(uniqueKeysWithValues: reports.map { ($0.name, $0.installed) })
        var saw = false
        var allOn = true
        for name in packages {
            guard let flag = known[name] else { return nil }
            saw = true
            if !flag { allOn = false }
        }
        return saw ? allOn : nil
    }
}
