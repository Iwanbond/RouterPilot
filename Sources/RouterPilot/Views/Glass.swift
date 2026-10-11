import SwiftUI
import AppKit

/// How see-through the window is. Stored in UserDefaults, switchable from
/// the View menu.
enum GlassLevel: Int, CaseIterable, Identifiable {
    case clear = 0      // maximum transparency, almost no card fills
    case light = 1      // light frost
    case solid = 2      // ordinary opaque window

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .clear: return "Прозрачный"
        case .light: return "Лёгкое стекло"
        case .solid: return "Непрозрачный"
        }
    }

    var material: NSVisualEffectView.Material {
        switch self {
        case .clear: return .fullScreenUI
        case .light: return .hudWindow
        case .solid: return .windowBackground
        }
    }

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

    static let key = "glassLevel"
    static var current: GlassLevel {
        GlassLevel(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .clear
    }
}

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

extension View {
    /// Card chrome shared by every page. One flat fill and a hairline, no
    /// material and no shadow: the glass behind the window is the only
    /// "texture" on screen.
    func glassCard(cornerRadius: CGFloat = 12) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius))
    }
}

private struct GlassCardModifier: ViewModifier {
    @AppStorage(GlassLevel.key) private var levelRaw = GlassLevel.clear.rawValue
    let cornerRadius: CGFloat

    private var level: GlassLevel { GlassLevel(rawValue: levelRaw) ?? .clear }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return content
            .background {
                if level == .solid {
                    shape.fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                } else {
                    shape.fill(Color.primary.opacity(level.cardFill))
                }
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(level.cardStroke), lineWidth: 0.5))
    }
}
