import SwiftUI
#if os(macOS)
import AppKit
#endif

/// How see-through the window is. Stored in UserDefaults, switchable from
/// the View menu. iOS has no see-through windows and always draws cards.
public enum GlassLevel: Int, CaseIterable, Identifiable {
    case clear = 0      // maximum transparency, almost no card fills
    case light = 1      // light frost
    case solid = 2      // ordinary opaque window

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .clear: return L("Прозрачный")
        case .light: return L("Лёгкое стекло")
        case .solid: return L("Непрозрачный")
        }
    }

    #if os(macOS)
    var material: NSVisualEffectView.Material {
        switch self {
        case .clear: return .fullScreenUI
        case .light: return .hudWindow
        case .solid: return .windowBackground
        }
    }
    #endif

    /// Card fill opacity. Clear mode keeps only a hairline so the content
    /// floats on the glass; solid mode gets a normal grouped background.
    var cardFill: Double {
        switch self {
        case .clear: return 0.0
        case .light: return 0.05
        case .solid: return 0.0
        }
    }

    var cardStroke: Double {
        switch self {
        case .clear: return 0.0
        case .light: return 0.08
        case .solid: return 0.0
        }
    }

    public static let key = "glassLevel"
    static var current: GlassLevel {
        GlassLevel(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .clear
    }
}

#if os(macOS)
/// Window-wide frosted background: the desktop shows through the whole
/// window, the sidebar and the detail area alike.
struct GlassBackground: NSViewRepresentable {
    let level: GlassLevel

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.state = .active
        apply(v)
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        apply(v)
    }

    private func apply(_ v: NSVisualEffectView) {
        v.material = level.material
        v.isEmphasized = level == .clear
        // hudWindow is a dark material; let the system appearance decide the
        // text colours but keep the vibrancy of the glass.
        v.appearance = nil
    }
}

/// Makes the hosting NSWindow transparent so the glass is visible edge to
/// edge, including behind the title bar.
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { apply(v.window) }
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { apply(v.window) }
    }

    private func apply(_ w: NSWindow?) {
        guard let w else { return }
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isMovableByWindowBackground = true
        w.styleMask.insert(.fullSizeContentView)
        w.toolbarStyle = .unifiedCompact
        w.titlebarSeparatorStyle = .none
        w.toolbar?.showsBaselineSeparator = false
    }
}
#endif

extension View {
    /// Card chrome shared by every page. Pass `isEnabled: false` to suppress
    /// card chrome while keeping structural view identity intact (e.g. offscreen pager slides).
    func glassCard(cornerRadius: CGFloat = 12, isEnabled: Bool = true) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, isEnabled: isEnabled))
    }

    /// Insets inside a card: a little roomier on a touch screen.
    func cardPadding() -> some View {
        #if os(iOS)
        padding(.horizontal, 16).padding(.vertical, 14)
        #else
        padding(.horizontal, 14).padding(.vertical, 12)
        #endif
    }

    /// Insets around a page of cards: 16 on a phone, 20 elsewhere.
    func pagePadding() -> some View {
        modifier(PagePadding())
    }

    /// Floating banners / toasts. On iOS: ordinary grouped fill in standard mode,
    /// translucent dark glass in ambient-gradient themes. On Mac: thin material.
    /// `interactive` is unused; kept for call-site stability.
    func floatingGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(FloatingGlassModifier(shape: shape))
    }

    /// Page fill behind cards. On iOS use `containerBackground` so the system
    /// TabView / navigation Liquid Glass can sample scrolling content (Apple:
    /// Adopting Liquid Glass — remove custom plates behind bars).
    func pageBackground() -> some View {
        modifier(PageBackgroundModifier())
    }

    /// Applies translucent list styling when an ambient-gradient theme is active,
    /// leaving `.standard` inset-grouped lists untouched.
    func themedInsetGroupedList() -> some View {
        modifier(ThemedInsetGroupedListModifier())
    }

    /// Applies translucent glass row fill inside a `List` when an ambient-gradient
    /// theme is active, keeping default system row fill in `.standard`.
    func themedListRowBackground() -> some View {
        modifier(ThemedListRowBackgroundModifier())
    }

    /// Action button chrome inside expanded interface cards: native Liquid Glass capsule
    /// in ambient-gradient themes on iOS 26+, keeping `.bordered` rounded rect in `.standard`.
    func interfaceActionChrome(tint: Color? = nil) -> some View {
        modifier(InterfaceActionChromeModifier(tint: tint))
    }
}

/// Groups sibling Liquid Glass cards into a shared sampling container when an
/// ambient-gradient theme is active (and Reduce Transparency is off), avoiding
/// separate per-card backdrop passes.
struct ThemedGlassContainer<Content: View>: View {
    @Environment(\.appDesignTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var spacing: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        if theme.isAmbientGlass && !reduceTransparency {
            #if os(iOS)
            GlassEffectContainer(spacing: spacing) {
                content
            }
            #else
            if #available(macOS 26.0, *) {
                GlassEffectContainer(spacing: spacing) {
                    content
                }
            } else {
                content
            }
            #endif
        } else {
            content
        }
    }
}

private struct InterfaceActionChromeModifier: ViewModifier {
    @Environment(\.appDesignTheme) private var theme
    let tint: Color?

    func body(content: Content) -> some View {
        if theme.isAmbientGlass {
            // Avoid nesting `.buttonStyle(.glass)` inside `.glassCard()` (Liquid Glass
            // cannot sample other glass); use a lightweight high-contrast capsule instead.
            content
                .buttonStyle(AmbientCapsuleActionButtonStyle(tint: tint))
                .controlSize(.small)
        } else {
            content
                .buttonStyle(.bordered)
                .controlSize(.small)
                .buttonBorderShape(.roundedRectangle(radius: 10))
                .tint(tint)
        }
    }
}

private struct AmbientCapsuleActionButtonStyle: ButtonStyle {
    let tint: Color?

    private var foreground: Color {
        switch tint {
        case .red:
            return Color(red: 1.0, green: 0.46, blue: 0.46)
        case .yellow:
            return Color(red: 1.0, green: 0.86, blue: 0.30)
        case let custom?:
            return custom
        case nil:
            return Color.white.opacity(0.95)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background {
                ZStack {
                    Capsule().fill(Color.black.opacity(0.24))
                    Capsule().fill(tint != nil ? foreground.opacity(0.14) : Color.white.opacity(0.09))
                }
            }
            .overlay(
                Capsule()
                    .strokeBorder(
                        tint != nil ? foreground.opacity(0.32) : Color.white.opacity(0.26),
                        lineWidth: 0.65
                    )
            )
            .opacity(configuration.isPressed ? 0.65 : 1.0)
            .contentShape(Capsule())
    }
}

enum PageMetrics {
    /// Inset `pagePadding()` puts around a page. The chart slide uses the same
    /// value so a card leaves at the screen edge, not inside that inset.
    static func inset(compact: Bool) -> CGFloat { compact ? 16 : 20 }
}

private struct PagePadding: ViewModifier {
    @Environment(\.isCompactWidth) private var compact

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27.1, *) {
            content.contentMargins(for: .container, edges: .all)
        } else {
            content.padding(PageMetrics.inset(compact: compact))
        }
        #else
        content.padding(PageMetrics.inset(compact: compact))
        #endif
    }
}

/// Motion contract for the subtle live ambient background canvas.
enum AmbientBackgroundMotion {
    static let cycleDuration: Double = 11.0

    static func shouldAnimate(isAmbientGlass: Bool, reduceMotion: Bool) -> Bool {
        isAmbientGlass && !reduceMotion
    }
}

/// Full-bleed dark-to-glow ambient canvas with a slow, low-power breathing light drift
/// anchored in the lower half so the deep black top stays crisp.
/// Automatically falls back to a static gradient when Reduce Motion is enabled.
struct AmbientBackgroundView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let theme: AppDesignTheme
    @State private var phase = false

    var body: some View {
        ZStack {
            theme.backgroundGradient

            if AmbientBackgroundMotion.shouldAnimate(isAmbientGlass: theme.isAmbientGlass, reduceMotion: reduceMotion) {
                GeometryReader { proxy in
                    let span = max(proxy.size.width, proxy.size.height)
                    ZStack {
                        RadialGradient(
                            colors: [theme.ambientGlowColor.opacity(0.22), .clear],
                            center: UnitPoint(x: phase ? 0.22 : 0.78, y: phase ? 0.88 : 0.74),
                            startRadius: span * 0.04,
                            endRadius: span * 0.62
                        )
                        RadialGradient(
                            colors: [theme.ambientGlowColor.opacity(0.14), .clear],
                            center: UnitPoint(x: phase ? 0.80 : 0.26, y: phase ? 0.68 : 0.94),
                            startRadius: span * 0.02,
                            endRadius: span * 0.52
                        )
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .onAppear {
            guard AmbientBackgroundMotion.shouldAnimate(isAmbientGlass: theme.isAmbientGlass, reduceMotion: reduceMotion) else {
                phase = false
                return
            }
            withAnimation(.easeInOut(duration: AmbientBackgroundMotion.cycleDuration).repeatForever(autoreverses: true)) {
                phase = true
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                withAnimation(nil) { phase = false }
            } else if theme.isAmbientGlass {
                withAnimation(.easeInOut(duration: AmbientBackgroundMotion.cycleDuration).repeatForever(autoreverses: true)) {
                    phase = true
                }
            }
        }
    }
}

private struct PageBackgroundModifier: ViewModifier {
    @Environment(\.appDesignTheme) private var theme

    func body(content: Content) -> some View {
        #if os(iOS)
        if theme.isAmbientGlass {
            content.containerBackground(for: .navigation) {
                AmbientBackgroundView(theme: theme)
            }
        } else {
            content.containerBackground(Color(uiColor: .systemGroupedBackground), for: .navigation)
        }
        #else
        content
        #endif
    }
}

private struct FloatingGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.appDesignTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S

    func body(content: Content) -> some View {
        if theme.isAmbientGlass {
            if reduceTransparency {
                content
                    .background(theme.reducedTransparencyCardFillColor, in: shape)
                    .overlay(shape.stroke(theme.cardBorderGradient, lineWidth: 0.75))
            } else {
                #if os(iOS)
                content
                    .glassEffect(.regular.tint(theme.floatingGlassTint), in: shape)
                    .overlay(shape.stroke(theme.cardBorderGradient, lineWidth: 0.65))
                #else
                if #available(macOS 26.0, *) {
                    content
                        .glassEffect(.regular.tint(theme.floatingGlassTint), in: shape)
                        .overlay(shape.stroke(theme.cardBorderGradient, lineWidth: 0.65))
                } else {
                    content
                        .background(.ultraThinMaterial, in: shape)
                        .background(theme.cardFillColor, in: shape)
                        .overlay(shape.stroke(theme.cardBorderGradient, lineWidth: 0.75))
                }
                #endif
            }
        } else {
            #if os(iOS)
            content.background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
            #else
            content.background(.thinMaterial, in: shape)
            #endif
        }
    }
}

private struct ThemedInsetGroupedListModifier: ViewModifier {
    @Environment(\.appDesignTheme) private var theme

    func body(content: Content) -> some View {
        if theme.isAmbientGlass {
            content
                .scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}

private struct ThemedListRowBackgroundModifier: ViewModifier {
    @Environment(\.appDesignTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if theme.isAmbientGlass {
            content
                .listRowBackground(theme.listRowFillColor(reduceTransparency: reduceTransparency))
                .listRowSeparator(.hidden)
        } else {
            content
        }
    }
}

private struct GlassCardModifier: ViewModifier {
    @Environment(\.appDesignTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    #if os(macOS)
    @AppStorage(GlassLevel.key) private var levelRaw = GlassLevel.clear.rawValue
    private var level: GlassLevel { GlassLevel(rawValue: levelRaw) ?? .clear }
    #endif
    let cornerRadius: CGFloat
    var isEnabled: Bool = true

    func body(content: Content) -> some View {
        // Apply `.glassEffect(...)` directly to `content` (never inside `.background`),
        // otherwise iOS 26/27 Liquid Glass treats the background plate as a separate lens
        // behind `content` and refracts the card's own text along the edges.
        // Using `.identity` when `isEnabled == false` preserves structural view identity.
        if theme.isAmbientGlass {
            #if os(iOS)
            let shape = RoundedRectangle(cornerRadius: cornerRadius + 8, style: .continuous)
            if reduceTransparency {
                content
                    .background(isEnabled ? theme.reducedTransparencyCardFillColor : Color.clear, in: shape)
                    .overlay(shape.strokeBorder(theme.cardBorderGradient, lineWidth: isEnabled ? 0.75 : 0))
            } else {
                content
                    .glassEffect(isEnabled ? .clear.tint(theme.cardGlassTint) : .identity, in: shape)
                    .overlay(shape.strokeBorder(theme.cardBorderGradient, lineWidth: isEnabled ? 0.65 : 0))
            }
            #else
            let shape = RoundedRectangle(cornerRadius: cornerRadius + 4, style: .continuous)
            if reduceTransparency {
                content
                    .background(isEnabled ? theme.reducedTransparencyCardFillColor : Color.clear, in: shape)
                    .overlay(shape.strokeBorder(theme.cardBorderGradient, lineWidth: isEnabled ? 0.75 : 0))
            } else if #available(macOS 26.0, *) {
                content
                    .glassEffect(isEnabled ? .clear.tint(theme.cardGlassTint) : .identity, in: shape)
                    .overlay(shape.strokeBorder(theme.cardBorderGradient, lineWidth: isEnabled ? 0.65 : 0))
            } else {
                content
                    .background {
                        if isEnabled {
                            shape.fill(.ultraThinMaterial)
                            shape.fill(theme.cardFillColor)
                        }
                    }
                    .overlay(shape.strokeBorder(theme.cardBorderGradient, lineWidth: isEnabled ? 0.75 : 0))
            }
            #endif
        } else {
            #if os(iOS)
            content.background(
                isEnabled ? Color(uiColor: .secondarySystemGroupedBackground) : Color.clear,
                in: RoundedRectangle(cornerRadius: cornerRadius + 6, style: .continuous)
            )
            #else
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            content
                .background {
                    if isEnabled {
                        if level == .solid {
                            shape.fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                        } else {
                            shape.fill(Color.primary.opacity(level.cardFill))
                        }
                    }
                }
                .overlay(shape.strokeBorder(Color.primary.opacity(isEnabled ? level.cardStroke : 0), lineWidth: 0.5))
            #endif
        }
    }
}

/// Side by side on a Mac or an iPad, stacked on a phone.
struct AdaptiveStack<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder var content: Content
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        let layout = isCompact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: .top, spacing: spacing))
        layout { content }
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }
}

extension EnvironmentValues {
    /// True on an iPhone-width layout.
    var isCompactWidth: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }
}
