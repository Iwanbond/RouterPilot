import Foundation

/// Country of the exit address the router reports. The app asks a public
/// geo-IP service itself; the router is not involved. Answers are kept per
/// address, so a known address shows its country at once after a relaunch.
@MainActor
enum ExitCountry {
    struct Info: Equatable {
        let code: String

        var flag: String {
            String(code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map(Character.init))
        }

        var name: String {
            Self.short[code] ?? Locale(identifier: "ru_RU").localizedString(forRegionCode: code) ?? code
        }

        /// The usual short names where the full one does not fit a line.
        private static let short = [
            "US": "США", "GB": "Великобритания", "AE": "ОАЭ", "CZ": "Чехия",
            "KR": "Южная Корея", "HK": "Гонконг", "MD": "Молдова",
        ]
    }

    private static let storeKey = "exitCountryByIP"
    private static var cache: [String: String] = UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String] ?? [:]
    private static var inFlight: [String: Task<String?, Never>] = [:]

    static func cached(_ ip: String) -> Info? {
        cache[ip].map(Info.init(code:))
    }

    static func lookup(_ ip: String) async -> Info? {
        guard !ip.isEmpty, ip.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return nil }
        if let c = cache[ip] { return Info(code: c) }
        let task = inFlight[ip] ?? Task { await fetch(ip) }
        inFlight[ip] = task
        let code = await task.value
        inFlight[ip] = nil
        guard let code else { return nil }
        cache[ip] = code
        // Exit addresses change rarely; a few dozen entries is plenty.
        if cache.count > 32 { cache = [ip: code] }
        UserDefaults.standard.set(cache, forKey: storeKey)
        return Info(code: code)
    }

    // nonisolated: read from `fetch` off the main actor.
    private nonisolated static let sources: [(url: String, key: String)] = [
        ("https://api.country.is/%@", "country"),
        ("https://ipwho.is/%@?fields=country_code", "country_code"),
    ]

    private nonisolated static func fetch(_ ip: String) async -> String? {
        for s in sources {
            guard let url = URL(string: String(format: s.url, ip)) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 6)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let code = obj[s.key] as? String,
                  code.count == 2, code.allSatisfy(\.isLetter)
            else { continue }
            return code.uppercased()
        }
        return nil
    }
}
