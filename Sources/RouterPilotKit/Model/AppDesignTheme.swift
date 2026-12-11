import SwiftUI
import CoreText

/// User-selectable visual design theme stored in `UserDefaults`.
/// Five options: the default system appearance plus four dark ambient-gradient glass themes.
public enum AppDesignTheme: String, CaseIterable, Identifiable, Sendable {
    case standard
    case cobalt
    case emerald
    case indigo
    case slate

    public static let storageKey = "appDesignTheme"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standard: return L("Стандартный")
        case .cobalt: return L("Кобальт")
        case .emerald: return L("Изумруд")
        case .indigo: return L("Индиго")
        case .slate: return L("Графит")
        }
    }

    /// True for the four ambient-gradient translucent glass themes.
    public var isAmbientGlass: Bool {
        self != .standard
    }

    /// The bundled open-source Manrope font (SIL OFL 1.1) is bound strictly to the four new themes.
    public var usesCustomFont: Bool {
        isAmbientGlass
    }

    /// The four ambient-gradient themes are dark-canvas by design so white text and status dots
    /// maintain high contrast across the full gradient.
    public var preferredColorScheme: ColorScheme? {
        isAmbientGlass ? .dark : nil
    }

    /// Resolves a stored raw value, falling back to `.standard` for missing or unknown values.
    public static func resolve(_ raw: String?) -> AppDesignTheme {
        guard let raw, let theme = AppDesignTheme(rawValue: raw) else {
            return .standard
        }
        return theme
    }

    /// Gradient stops (top -> bottom) for the ambient background. Empty for `.standard`.
    public var gradientStops: [Gradient.Stop] {
        switch self {
        case .standard:
            return []
        case .cobalt:
            return [
                .init(color: Color(red: 0.020, green: 0.027, blue: 0.047), location: 0.00), // #05070C
                .init(color: Color(red: 0.039, green: 0.086, blue: 0.239), location: 0.34), // #0A163D
                .init(color: Color(red: 0.106, green: 0.310, blue: 0.820), location: 0.74), // #1B4FD1
                .init(color: Color(red: 0.220, green: 0.518, blue: 0.961), location: 1.00), // #3884F5
            ]
        case .emerald:
            return [
                .init(color: Color(red: 0.020, green: 0.039, blue: 0.039), location: 0.00), // #050A0A
                .init(color: Color(red: 0.031, green: 0.141, blue: 0.169), location: 0.34), // #08242B
                .init(color: Color(red: 0.047, green: 0.369, blue: 0.408), location: 0.74), // #0C5E68
                .init(color: Color(red: 0.094, green: 0.596, blue: 0.580), location: 1.00), // #189894
            ]
        case .indigo:
            return [
                .init(color: Color(red: 0.027, green: 0.024, blue: 0.051), location: 0.00), // #07060D
                .init(color: Color(red: 0.090, green: 0.067, blue: 0.231), location: 0.34), // #17113B
                .init(color: Color(red: 0.247, green: 0.157, blue: 0.588), location: 0.74), // #3F2896
                .init(color: Color(red: 0.420, green: 0.325, blue: 0.800), location: 1.00), // #6B53CC
            ]
        case .slate:
            return [
                .init(color: Color(red: 0.024, green: 0.027, blue: 0.035), location: 0.00), // #060709
                .init(color: Color(red: 0.071, green: 0.086, blue: 0.122), location: 0.34), // #12161F
                .init(color: Color(red: 0.137, green: 0.173, blue: 0.235), location: 0.74), // #232C3C
                .init(color: Color(red: 0.224, green: 0.278, blue: 0.369), location: 1.00), // #39475E
            ]
        }
    }

    /// Ambient full-bleed background gradient for the four custom themes.
    public var backgroundGradient: LinearGradient {
        LinearGradient(stops: gradientStops, startPoint: .top, endPoint: .bottom)
    }

    /// Subtle translucent card fill over the ambient gradient.
    var cardFillColor: Color {
        Color.white.opacity(0.09)
    }

    /// Translucent list row fill matching `cardFillColor` on inset-grouped lists.
    var listRowFillColor: Color {
        Color.white.opacity(0.09)
    }

    /// High-contrast accent tint for interactive icons, links, and pickers over each gradient.
    /// `nil` in `.standard` keeps the platform default accent color.
    public var accentTint: Color? {
        switch self {
        case .standard: return nil
        case .cobalt:   return Color(red: 0.56, green: 0.78, blue: 1.00) // #8EC7FF icy sky
        case .emerald:  return Color(red: 0.48, green: 0.91, blue: 0.87) // #7AE8DE bright mint
        case .indigo:   return Color(red: 0.77, green: 0.71, blue: 0.99) // #C4B5FD bright lavender
        case .slate:    return Color(red: 0.80, green: 0.84, blue: 0.90) // #CCD6E6 cool silver
        }
    }

    /// Primary bar/legend color (VPN / Download). Luminous mint-emerald in ambient glass themes
    /// so bars stay vivid instead of muddying against blue/indigo gradients.
    public var chartPrimaryColor: Color {
        isAmbientGlass ? Color(red: 0.22, green: 0.91, blue: 0.64) : .green
    }

    /// Secondary bar/legend color (Direct / Upload). Clean luminous amber-gold in ambient glass
    /// themes so orange never turns brownish over cool blue backgrounds.
    public var chartSecondaryColor: Color {
        isAmbientGlass ? Color(red: 1.00, green: 0.73, blue: 0.25) : .orange
    }

    /// Total legend dot color («Всего»). Crisp translucent white on dark gradients.
    public var chartTotalColor: Color {
        isAmbientGlass ? Color.white.opacity(0.85) : .secondary
    }

    /// Bar fill color for primary usage series (full opacity in ambient glass avoids muddy blending).
    var chartPrimaryBarColor: Color {
        isAmbientGlass ? chartPrimaryColor : Color.green.opacity(0.8)
    }

    /// Bar fill color for secondary usage series (full opacity in ambient glass avoids muddy blending).
    var chartSecondaryBarColor: Color {
        isAmbientGlass ? chartSecondaryColor : Color.orange.opacity(0.75)
    }

    /// Specular top-to-bottom hairline border for translucent glass cards.
    var cardBorderGradient: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(0.24), Color.white.opacity(0.07)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Base environment font when this theme is active (`nil` preserves system SF Pro).
    var baseEnvironmentFont: Font? {
        guard usesCustomFont else { return nil }
        AppThemeFont.registerIfNeeded()
        #if os(iOS)
        return .custom(AppThemeFont.familyName, size: 17, relativeTo: .body)
        #else
        return .custom(AppThemeFont.familyName, size: 13.5, relativeTo: .body)
        #endif
    }

    /// Resolves a themed font for explicit text styles when custom typography is active.
    func font(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        guard usesCustomFont else {
            return .system(style).weight(weight)
        }
        AppThemeFont.registerIfNeeded()
        return .custom(AppThemeFont.postScriptName(for: weight), size: Self.pointSize(for: style), relativeTo: style)
    }

    private static func pointSize(for style: Font.TextStyle) -> CGFloat {
        #if os(iOS)
        switch style {
        case .largeTitle: return 34
        case .title: return 28
        case .title2: return 22
        case .title3: return 20
        case .headline: return 17
        case .subheadline: return 15
        case .body: return 17
        case .callout: return 16
        case .footnote: return 13
        case .caption: return 12
        case .caption2: return 11
        @unknown default: return 17
        }
        #else
        switch style {
        case .largeTitle: return 26
        case .title: return 22
        case .title2: return 17
        case .title3: return 15
        case .headline: return 13.5
        case .subheadline: return 12
        case .body: return 13.5
        case .callout: return 12.5
        case .footnote: return 11.5
        case .caption: return 11
        case .caption2: return 10
        @unknown default: return 13.5
        }
        #endif
    }
}

/// Registers the bundled SIL OFL 1.1 Manrope variable font from `Bundle.module` once per process.
public enum AppThemeFont {
    public static let familyName = "Manrope"
    public static let resourceName = "Manrope"
    public static let resourceExtension = "ttf"

    private static let registered: Bool = {
        guard let url = bundledFontURL else { return false }
        var error: Unmanaged<CFError>?
        let ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        if ok { return true }
        // Already registered in this process is not an error.
        if let err = error?.takeRetainedValue() {
            let code = CFErrorGetCode(err)
            if code == CTFontManagerError.alreadyRegistered.rawValue {
                return true
            }
        }
        return false
    }()

    public static var bundledFontURL: URL? {
        Bundle.module.url(forResource: resourceName, withExtension: resourceExtension)
            ?? Bundle.module.url(forResource: resourceName, withExtension: resourceExtension, subdirectory: "Fonts")
    }

    @discardableResult
    public static func registerIfNeeded() -> Bool {
        registered
    }

    static func postScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .ultraLight, .thin: return "Manrope-ExtraLight"
        case .light: return "Manrope-Light"
        case .medium: return "Manrope-Medium"
        case .semibold: return "Manrope-SemiBold"
        case .bold: return "Manrope-Bold"
        case .heavy, .black: return "Manrope-ExtraBold"
        default: return "Manrope-Regular"
        }
    }
}

private struct AppDesignThemeKey: EnvironmentKey {
    static let defaultValue: AppDesignTheme = .standard
}

extension EnvironmentValues {
    public var appDesignTheme: AppDesignTheme {
        get { self[AppDesignThemeKey.self] }
        set { self[AppDesignThemeKey.self] = newValue }
    }
}
