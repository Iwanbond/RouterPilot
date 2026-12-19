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
            let locale = RouterPilotLocalization.effectiveLocale
            let lang = locale.language.languageCode?.identifier ?? "ru"
            if lang == "ru" {
                return Self.shortRU[code] ?? Locale(identifier: "ru_RU").localizedString(forRegionCode: code) ?? code
            }
            if let short = Self.shortEN[code] { return short }
            return locale.localizedString(forRegionCode: code) ?? code
        }

        /// The usual short names where the full one does not fit a line.
        private static let shortRU = [
            "US": "США", "GB": "Великобритания", "AE": "ОАЭ", "CZ": "Чехия",
            "KR": "Южная Корея", "HK": "Гонконг", "MD": "Молдова",
        ]

        private static let shortEN = [
            "US": "USA", "GB": "UK", "AE": "UAE", "KR": "South Korea", "HK": "Hong Kong",
        ]
    }

    private static let storeKey = "exitCountryByIP"
    private static var cache: [String: String] = UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String] ?? [:]
    private static var inFlight: [String: Task<String?, Never>] = [:]

    static func cached(_ ip: String) -> Info? {
        if let demo = DemoMode.offlineCountryInfo(for: ip) { return demo }
        if DemoMode.isOfflineActive { return nil }
        return cache[ip].map(Info.init(code:))
    }

    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    static func lookup(_ ip: String) async -> Info? {
        guard !ip.isEmpty, ip.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return nil }
        if let demo = DemoMode.offlineCountryInfo(for: ip) { return demo }
        if DemoMode.isOfflineActive { return nil }
        if let c = cache[ip] { return Info(code: c) }
        let isOwner = inFlight[ip] == nil
        let task = inFlight[ip] ?? Task.detached(priority: .utility) { await fetch(ip) }
        if isOwner { inFlight[ip] = task }
        defer { if isOwner { inFlight[ip] = nil } }
        let code = await task.value
        guard !Task.isCancelled, let code else { return nil }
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

    nonisolated static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: RedirectBlocker(), delegateQueue: nil)
    }

    private nonisolated static func fetch(_ ip: String) async -> String? {
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        for s in sources {
            if Task.isCancelled { return nil }
            guard let url = URL(string: String(format: s.url, ip)) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 6)
            req.httpShouldHandleCookies = false
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await session.data(for: req),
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
