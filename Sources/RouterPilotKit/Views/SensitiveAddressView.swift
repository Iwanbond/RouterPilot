import SwiftUI

/// Masks a sensitive network address with an iMessage-style "invisible ink"
/// effect when the "Hide addresses" setting is enabled, reveals it temporarily
/// on tap (when `interactive`), respects Reduce Motion with an opaque frosted
/// fallback, pauses animation outside active scene phase, keeps VoiceOver from
/// reading obscured values aloud, and blocks copying while the setting is active.
private struct SensitiveAddressModifier: ViewModifier {
    @AppStorage(AddressPrivacy.storageKey) private var hideAddresses = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var localController = AddressRevealController()

    let value: String?
    let interactive: Bool
    let externalController: AddressRevealController?

    private var revealController: AddressRevealController {
        externalController ?? localController
    }

    private var isMaskable: Bool {
        if let value {
            return AddressPrivacy.isMaskable(value)
        }
        return true
    }

    private var isHidden: Bool {
        AddressPrivacy.shouldObscure(
            hideEnabled: hideAddresses,
            isRevealed: revealController.isRevealed,
            value: value
        )
    }

    private var allowsCopying: Bool {
        AddressPrivacy.allowsCopying(hideEnabled: hideAddresses)
    }

    private var copyableText: String? {
        AddressPrivacy.copyableString(value, hideEnabled: hideAddresses)
    }

    private var revealAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isHidden
            ? .easeInOut(duration: 0.45)
            : .spring(response: 0.35, dampingFraction: 0.86)
    }

    private var isAnimationPaused: Bool {
        !isHidden || scenePhase != .active
    }

    private var obscuredBlurRadius: CGFloat {
        guard isHidden else { return 0 }
        return reduceMotion ? 10 : 8
    }

    private var obscuredTextOpacity: Double {
        guard isHidden else { return 1 }
        return reduceMotion ? 0 : 0.10
    }

    private func triggerReveal() {
        if reduceMotion {
            revealController.reveal()
        } else {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                revealController.reveal()
            }
        }
    }

    private func triggerHide() {
        if reduceMotion {
            revealController.hide()
        } else {
            withAnimation(.easeInOut(duration: 0.35)) {
                revealController.hide()
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .blur(radius: obscuredBlurRadius)
            .opacity(obscuredTextOpacity)
            .animation(revealAnimation, value: isHidden)
            .accessibilityHidden(isHidden)
            .overlay {
                if hideAddresses && isMaskable {
                    InvisibleInkOverlay(reduceMotion: reduceMotion, isPaused: isAnimationPaused)
                        .opacity(isHidden ? 1 : 0)
                        .scaleEffect(isHidden || reduceMotion ? 1.0 : 1.05)
                        .animation(revealAnimation, value: isHidden)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityHidden(!isHidden)
                        .accessibilityLabel(Text(L("Скрытый адрес")))
                        .accessibilityHint(interactive ? Text(L("Нажмите, чтобы временно показать")) : Text(""))
                        .accessibilityAddTraits(interactive ? .isButton : [])
                        .accessibilityAction {
                            if interactive {
                                triggerReveal()
                            }
                        }
                        .accessibilityAction(named: Text(L("Показать адрес временно"))) {
                            if interactive {
                                triggerReveal()
                            }
                        }
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                TapGesture().onEnded {
                    triggerReveal()
                },
                isEnabled: interactive && hideAddresses && isMaskable
            )
            .modifier(ConditionalTextSelection(enabled: allowsCopying))
            .modifier(ConditionalCopyMenu(copyText: copyableText))
            .modifier(RevealedHideAccessibilityAction(
                enabled: interactive && hideAddresses && isMaskable && !isHidden,
                onHide: triggerHide
            ))
            .privacySensitive(isMaskable)
            .onChange(of: hideAddresses) { _, _ in
                revealController.hide()
            }
            .onDisappear {
                if externalController == nil {
                    revealController.hide()
                }
            }
    }
}

/// Toggles `.textSelection` without duplicating the underlying view branch.
private struct ConditionalTextSelection: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.textSelection(.enabled)
        } else {
            content.textSelection(.disabled)
        }
    }
}

/// Attaches a "Copy" context menu only when copying is permitted and a copyable
/// string was supplied.
private struct ConditionalCopyMenu: ViewModifier {
    let copyText: String?

    func body(content: Content) -> some View {
        if let copyText {
            content.contextMenu {
                Button {
                    AddressPrivacy.copyToClipboard(copyText, hideEnabled: false)
                } label: {
                    Label(L("Скопировать"), systemImage: "doc.on.doc")
                }
            }
        } else {
            content
        }
    }
}

/// Exposes a VoiceOver custom action to immediately re-hide a temporarily revealed address.
private struct RevealedHideAccessibilityAction: ViewModifier {
    let enabled: Bool
    let onHide: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.accessibilityAction(named: Text(L("Скрыть адрес")), onHide)
        } else {
            content
        }
    }
}

/// Animated sparkling particle veil (iMessage invisible-ink style) with a
/// high-contrast static fallback when Reduce Motion is enabled.
struct InvisibleInkOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let reduceMotion: Bool
    var isPaused: Bool = false

    static let frameInterval: TimeInterval = 1.0 / 12.0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        if reduceMotion {
            shape
                .fill(reducedMotionFill)
                .overlay {
                    Canvas { context, size in
                        guard size.width > 4, size.height > 4 else { return }
                        let count = Self.particleCount(for: size)
                        var dots = Path()
                        for i in 0..<count {
                            let sx = Self.hash(i &* 374761393 &+ 668265263)
                            let sy = Self.hash(i &* 1274126177 &+ 2246822519)
                            let r = 0.8 + Self.hash(i &* 2654435761 &+ 3266489917) * 0.9
                            let x = 2 + sx * max(1, size.width - 4)
                            let y = 2 + sy * max(1, size.height - 4)
                            dots.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                        }
                        let dotColor: Color = colorScheme == .dark ? .white : .primary
                        context.fill(dots, with: .color(dotColor.opacity(colorScheme == .dark ? 0.34 : 0.28)))
                    }
                    .clipShape(shape)
                }
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.20), lineWidth: 0.6)
                )
        } else {
            TimelineView(.animation(minimumInterval: Self.frameInterval, paused: isPaused)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                Canvas { context, size in
                    guard size.width > 1, size.height > 1 else { return }
                    let count = Self.particleCount(for: size)
                    let baseColor: Color = colorScheme == .dark ? .white : .primary
                    let scale: Double = colorScheme == .dark ? 0.74 : 0.58

                    // Batch particles into 3 opacity buckets so each Canvas issues 3 fill calls instead of N.
                    var dimPath = Path()
                    var midPath = Path()
                    var brightPath = Path()

                    for i in 0..<count {
                        let seed1 = Self.hash(i &* 374761393 &+ 668265263)
                        let seed2 = Self.hash(i &* 1274126177 &+ 2246822519)
                        let seed3 = Self.hash(i &* 2654435761 &+ 3266489917)

                        let speedX = (seed1 - 0.5) * 14.0
                        let speedY = (seed2 - 0.5) * 10.0

                        let rawX = (seed1 * size.width + t * speedX).truncatingRemainder(dividingBy: size.width)
                        let rawY = (seed2 * size.height + t * speedY).truncatingRemainder(dividingBy: size.height)
                        let x = rawX < 0 ? rawX + size.width : rawX
                        let y = rawY < 0 ? rawY + size.height : rawY

                        let phase = t * (1.8 + seed3 * 2.4) + seed1 * 6.2831853
                        let twinkle = 0.5 + 0.5 * sin(phase)
                        let radius = 0.8 + seed3 * 1.1

                        let rect = CGRect(
                            x: x - radius,
                            y: y - radius,
                            width: radius * 2,
                            height: radius * 2
                        )
                        if twinkle < 0.33 {
                            dimPath.addEllipse(in: rect)
                        } else if twinkle < 0.67 {
                            midPath.addEllipse(in: rect)
                        } else {
                            brightPath.addEllipse(in: rect)
                        }
                    }

                    context.fill(dimPath, with: .color(baseColor.opacity(0.32 * scale)))
                    context.fill(midPath, with: .color(baseColor.opacity(0.60 * scale)))
                    context.fill(brightPath, with: .color(baseColor.opacity(0.90 * scale)))
                }
                .background(
                    animatedFill,
                    in: shape
                )
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
            }
        }
    }

    private var reducedMotionFill: Color {
        if reduceTransparency {
            return colorScheme == .dark
                ? Color(white: 0.22, opacity: 0.96)
                : Color(white: 0.86, opacity: 0.96)
        }
        return colorScheme == .dark
            ? Color(white: 0.22, opacity: 0.88)
            : Color(white: 0.84, opacity: 0.88)
    }

    private var animatedFill: Color {
        if reduceTransparency {
            return colorScheme == .dark
                ? Color(white: 0.20, opacity: 0.92)
                : Color(white: 0.86, opacity: 0.92)
        }
        return colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09)
    }

    static func particleCount(for size: CGSize) -> Int {
        let area = max(0, size.width * size.height)
        return max(12, min(28, Int(area / 90)))
    }

    /// Deterministic [0, 1) hash for particle placement without storing per-frame state.
    private static func hash(_ value: Int) -> Double {
        var x = UInt64(bitPattern: Int64(value))
        x ^= x >> 33
        x &*= 0xff51afd7ed558ccd
        x ^= x >> 33
        x &*= 0xc4ceb9fe1a85ec53
        x ^= x >> 33
        return Double(x & 0x00FF_FFFF) / Double(0x0100_0000)
    }
}

public extension View {
    /// Marks a view as displaying a sensitive network address (IP, MAC, WAN IP,
    /// gateway, DNS, or VPN endpoint) controlled by the "Hide addresses" toggle.
    /// Set `interactive: false` when placed inside a parent `Button` or `NavigationLink`
    /// so tap-to-reveal never fights with the enclosing row action.
    func sensitiveAddress(
        _ value: String? = nil,
        interactive: Bool = true,
        controller: AddressRevealController? = nil
    ) -> some View {
        modifier(SensitiveAddressModifier(
            value: value,
            interactive: interactive,
            externalController: controller
        ))
    }
}

/// Renders `RouterStatus.externalAddressLine` while obscuring only the exit IP
/// address when "Hide addresses" is enabled, keeping country and check age readable.
/// Shares a single `AddressRevealController` across `ViewThatFits` branches so
/// layout reflows (e.g. `59 s` -> `1 min`) never reset temporary reveal state.
struct ExternalAddressLineView: View {
    let status: RouterStatus
    let countryName: String?
    let flag: String?
    var interactive: Bool = true
    @State private var revealController = AddressRevealController()

    private var checkAgeText: String {
        if let age = status.probeAge, age >= 0 {
            return L("проверка Wi‑Fi роутера, \(Format.age(age)) назад")
        }
        return L("время проверки неизвестно")
    }

    private var prefixText: String {
        if let countryName, let flag {
            return L("Внешний: \(flag) \(countryName) ·")
        }
        return L("Внешний:")
    }

    var body: some View {
        if status.exitIP.isEmpty {
            Text(status.externalAddressLine(countryName: countryName, flag: flag))
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(prefixText)
                    Text(status.exitIP)
                        .monospacedDigit()
                        .sensitiveAddress(status.exitIP, interactive: interactive, controller: revealController)
                    Text("· \(checkAgeText)")
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(prefixText)
                        Text(status.exitIP)
                            .monospacedDigit()
                            .sensitiveAddress(status.exitIP, interactive: interactive, controller: revealController)
                    }
                    Text(checkAgeText)
                }
            }
            .onDisappear {
                revealController.hide()
            }
        }
    }
}
