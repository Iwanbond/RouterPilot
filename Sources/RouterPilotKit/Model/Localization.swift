import Foundation

/// Central localization helpers backed by `RouterPilotKit`'s resource bundle (`Bundle.module`).
/// In production apps and extensions, strings resolve via `Bundle.module` using the OS / per-app
/// preferred language. Under `swift test` / `xctest`, localization defaults to `"ru"` unless
/// overridden via `withLocale(_:perform:)` so existing Russian-asserting unit tests stay
/// independent of the host Mac's language settings.
public enum RouterPilotLocalization {
    public static var bundle: Bundle { .module }

    private static let isTestProcess: Bool = {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil {
            return true
        }
        let ext = Bundle.main.bundleURL.pathExtension
        if ext == "xctest" { return true }
        let processName = ProcessInfo.processInfo.processName
        if processName == "xctest" || processName == "swiftpm-testing-helper" {
            return true
        }
        if ext != "app" && ext != "appex" && NSClassFromString("XCTestCase") != nil {
            return true
        }
        return false
    }()

    @TaskLocal public static var localeOverride: Locale?

    public static func withLocale<T>(_ locale: Locale, perform body: () throws -> T) rethrows -> T {
        try $localeOverride.withValue(locale, operation: body)
    }

    public static var effectiveLocale: Locale {
        if let localeOverride { return localeOverride }
        if isTestProcess { return Locale(identifier: "ru") }
        if let preferred = Bundle.module.preferredLocalizations.first {
            return Locale(identifier: preferred)
        }
        return .current
    }

    public static var isEnglish: Bool {
        effectiveLocale.language.languageCode?.identifier == "en"
    }

    private static func localizedBundle(for locale: Locale) -> Bundle {
        let code = locale.language.languageCode?.identifier ?? locale.identifier
        let candidates = [locale.identifier, code]
        for candidate in candidates {
            if let url = Bundle.module.url(forResource: candidate, withExtension: "lproj"),
               let lproj = Bundle(url: url) {
                return lproj
            }
        }
        return .module
    }

    public static func string(_ key: String.LocalizationValue) -> String {
        if let localeOverride {
            return String(localized: key, bundle: localizedBundle(for: localeOverride), locale: localeOverride)
        }
        if isTestProcess {
            let ru = Locale(identifier: "ru")
            return String(localized: key, bundle: localizedBundle(for: ru), locale: ru)
        }
        return String(localized: key, bundle: .module)
    }

    public static func resource(_ key: String.LocalizationValue) -> LocalizedStringResource {
        if let localeOverride {
            var res = LocalizedStringResource(key, bundle: .atURL(localizedBundle(for: localeOverride).bundleURL))
            res.locale = localeOverride
            return res
        }
        if isTestProcess {
            let ru = Locale(identifier: "ru")
            var res = LocalizedStringResource(key, bundle: .atURL(localizedBundle(for: ru).bundleURL))
            res.locale = ru
            return res
        }
        return LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
    }
}

/// Shorthand for resolving a localized string from `RouterPilotKit`'s String Catalog.
public func L(_ key: String.LocalizationValue) -> String {
    RouterPilotLocalization.string(key)
}

/// Shorthand for creating a `LocalizedStringResource` backed by `RouterPilotKit`'s bundle.
public func LR(_ key: String.LocalizationValue) -> LocalizedStringResource {
    RouterPilotLocalization.resource(key)
}
