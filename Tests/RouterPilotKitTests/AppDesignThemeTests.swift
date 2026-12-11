import Testing
import SwiftUI
@testable import RouterPilotKit

@Suite("AppDesignTheme")
struct AppDesignThemeTests {
    @Test("All five themes are exposed in canonical order")
    func allCasesOrder() {
        #expect(AppDesignTheme.allCases == [.standard, .cobalt, .emerald, .indigo, .slate])
        #expect(AppDesignTheme.allCases.count == 5)
    }

    @Test("Resolve falls back to standard for missing or unknown values")
    func resolveFallback() {
        #expect(AppDesignTheme.resolve(nil) == .standard)
        #expect(AppDesignTheme.resolve("") == .standard)
        #expect(AppDesignTheme.resolve("nonexistent") == .standard)
        for theme in AppDesignTheme.allCases {
            #expect(AppDesignTheme.resolve(theme.rawValue) == theme)
        }
    }

    @Test("Standard theme preserves system appearance and system font")
    func standardThemeContract() {
        let standard = AppDesignTheme.standard
        #expect(!standard.isAmbientGlass)
        #expect(!standard.usesCustomFont)
        #expect(standard.preferredColorScheme == nil)
        #expect(standard.accentTint == nil)
        #expect(standard.gradientStops.isEmpty)
        #expect(standard.baseEnvironmentFont == nil)
        #expect(standard.chartPrimaryColor == .green)
        #expect(standard.chartSecondaryColor == .orange)
        #expect(standard.chartTotalColor == .secondary)
    }

    @Test("Ambient glass themes enable dark scheme, gradient stops, accent tint, chart colors, and custom font")
    func ambientGlassThemesContract() {
        let customThemes: [AppDesignTheme] = [.cobalt, .emerald, .indigo, .slate]
        for theme in customThemes {
            #expect(theme.isAmbientGlass)
            #expect(theme.usesCustomFont)
            #expect(theme.preferredColorScheme == .dark)
            #expect(theme.accentTint != nil)
            #expect(theme.gradientStops.count == 4)
            #expect(theme.gradientStops.first?.location == 0.0)
            #expect(theme.gradientStops.last?.location == 1.0)
            #expect(theme.baseEnvironmentFont != nil)
            #expect(theme.chartPrimaryColor != .green)
            #expect(theme.chartSecondaryColor != .orange)
            #expect(theme.chartTotalColor != .secondary)
        }
    }

    @Test("Bundled Manrope font resource exists and registers with CoreText")
    func bundledFontRegisters() {
        #expect(AppThemeFont.bundledFontURL != nil)
        #expect(AppThemeFont.registerIfNeeded())
    }

    @Test("Menu swatch images render cleanly for all five themes")
    func menuSwatchesRender() {
        for theme in AppDesignTheme.allCases {
            #expect(theme.swatchRGBStops.count >= 2)
            _ = theme.menuSwatch
        }
    }

    @Test("Localized titles exist for Russian and English")
    func localizedTitles() {
        RouterPilotLocalization.$localeOverride.withValue(Locale(identifier: "ru")) {
            #expect(AppDesignTheme.standard.title == "Стандартный")
            #expect(AppDesignTheme.cobalt.title == "Кобальт")
            #expect(AppDesignTheme.emerald.title == "Изумруд")
            #expect(AppDesignTheme.indigo.title == "Индиго")
            #expect(AppDesignTheme.slate.title == "Графит")
        }
        RouterPilotLocalization.$localeOverride.withValue(Locale(identifier: "en")) {
            #expect(AppDesignTheme.standard.title == "Standard")
            #expect(AppDesignTheme.cobalt.title == "Cobalt")
            #expect(AppDesignTheme.emerald.title == "Emerald")
            #expect(AppDesignTheme.indigo.title == "Indigo")
            #expect(AppDesignTheme.slate.title == "Slate")
        }
    }
}
