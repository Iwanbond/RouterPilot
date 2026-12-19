import Testing
import SwiftUI
@testable import RouterPilotKit

@Suite("AppDesignTheme")
struct AppDesignThemeTests {
    @Test("All six themes are exposed in canonical order")
    func allCasesOrder() {
        #expect(AppDesignTheme.allCases == [.standard, .cobalt, .emerald, .indigo, .slate, .amberWood])
        #expect(AppDesignTheme.allCases.count == 6)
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

    @Test("Ambient glass themes enable dark scheme, 5 deep-black-top gradient stops, dark glass tints, and custom font")
    func ambientGlassThemesContract() {
        let customThemes: [AppDesignTheme] = [.cobalt, .emerald, .indigo, .slate, .amberWood]
        for theme in customThemes {
            #expect(theme.isAmbientGlass)
            #expect(theme.usesCustomFont)
            #expect(theme.preferredColorScheme == .dark)
            #expect(theme.accentTint != nil)
            #expect(theme.gradientStops.count == 5)
            #expect(theme.gradientStops.first?.location == 0.0)
            #expect(theme.gradientStops[1].location >= 0.25)
            #expect(theme.gradientStops.last?.location == 1.0)
            #expect(theme.ambientGlowColor != .clear)
            #expect(theme.cardGlassTint == Color.black.opacity(0.36))
            #expect(theme.floatingGlassTint == Color.black.opacity(0.52))
            #expect(theme.cardFillColor == Color.black.opacity(0.38))
            #expect(theme.listRowFillColor == Color.black.opacity(0.40))
            #expect(theme.baseEnvironmentFont != nil)
            #expect(theme.chartPrimaryColor != .green)
            #expect(theme.chartSecondaryColor != .orange)
            #expect(theme.chartTotalColor != .secondary)
        }
    }

    @Test("AmbientBackgroundMotion respects Reduce Motion and skips standard theme")
    func ambientBackgroundMotionContract() {
        #expect(AmbientBackgroundMotion.shouldAnimate(isAmbientGlass: true, reduceMotion: false))
        #expect(!AmbientBackgroundMotion.shouldAnimate(isAmbientGlass: true, reduceMotion: true))
        #expect(!AmbientBackgroundMotion.shouldAnimate(isAmbientGlass: false, reduceMotion: false))
        #expect(!AmbientBackgroundMotion.shouldAnimate(isAmbientGlass: false, reduceMotion: true))
        #expect(AmbientBackgroundMotion.cycleDuration >= 8.0)
    }

    @Test("Bundled Manrope font resource exists and registers with CoreText")
    func bundledFontRegisters() {
        #expect(AppThemeFont.bundledFontURL != nil)
        #expect(AppThemeFont.registerIfNeeded())
    }

    @Test("Menu swatch images render cleanly for all six themes")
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
            #expect(AppDesignTheme.amberWood.title == "Янтарное дерево")
        }
        RouterPilotLocalization.$localeOverride.withValue(Locale(identifier: "en")) {
            #expect(AppDesignTheme.standard.title == "Standard")
            #expect(AppDesignTheme.cobalt.title == "Cobalt")
            #expect(AppDesignTheme.emerald.title == "Emerald")
            #expect(AppDesignTheme.indigo.title == "Indigo")
            #expect(AppDesignTheme.slate.title == "Slate")
            #expect(AppDesignTheme.amberWood.title == "Amber Wood")
        }
    }

    @Test("Reduce Transparency resolves opaque high-contrast fills distinct from translucent glass fills")
    func reduceTransparencyFills() {
        for theme in AppDesignTheme.allCases where theme.isAmbientGlass {
            #expect(theme.cardFillColor(reduceTransparency: false) == theme.cardFillColor)
            #expect(theme.cardFillColor(reduceTransparency: true) == theme.reducedTransparencyCardFillColor)
            #expect(theme.cardFillColor(reduceTransparency: true) != theme.cardFillColor)
            #expect(theme.listRowFillColor(reduceTransparency: false) == theme.listRowFillColor)
            #expect(theme.listRowFillColor(reduceTransparency: true) == theme.reducedTransparencyListRowFillColor)
            #expect(theme.listRowFillColor(reduceTransparency: true) != theme.listRowFillColor)
        }
    }

    @Test("FlowRowLayoutMath avoids hardcoded 400 width and clamps oversized children under trailing alignment")
    func flowRowLayoutMath() {
        // Empty returns zero.
        #expect(FlowRowLayoutMath.measure(sizes: [], maxWidth: nil, spacing: 6) == .zero)

        // Unspecified width returns actual natural width (not hardcoded 400).
        let natural = FlowRowLayoutMath.measure(
            sizes: [CGSize(width: 60, height: 24), CGSize(width: 50, height: 24)],
            maxWidth: nil,
            spacing: 6
        )
        #expect(natural == CGSize(width: 116, height: 24))

        // Wrapping respects finite maxWidth and returns actual max row width.
        let wrapped = FlowRowLayoutMath.measure(
            sizes: [CGSize(width: 80, height: 24), CGSize(width: 70, height: 24), CGSize(width: 90, height: 24)],
            maxWidth: 160,
            spacing: 6
        )
        #expect(wrapped == CGSize(width: 156, height: 54))

        // Oversized child (e.g. Dynamic Type) is clamped to bounds.width and trailing alignment stays >= bounds.minX.
        let bounds = CGRect(x: 20, y: 10, width: 120, height: 100)
        let placements = FlowRowLayoutMath.place(
            sizes: [CGSize(width: 240, height: 32), CGSize(width: 40, height: 24)],
            in: bounds,
            spacing: 6,
            alignment: .trailing
        )
        #expect(placements.count == 2)
        #expect(placements[0].size.width == 120)
        #expect(placements[0].origin.x == bounds.minX)
        #expect(placements[1].origin.x == bounds.maxX - 40)
        #expect(placements.allSatisfy { $0.origin.x >= bounds.minX })
    }
}
