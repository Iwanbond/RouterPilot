import SwiftUI

/// Masks a sensitive network address with an iMessage-style "invisible ink"
/// effect when the "Hide addresses" setting is enabled, reveals it temporarily
/// on tap, respects Reduce Motion with a static fallback, and blocks copying
/// while the setting is active.
private struct SensitiveAddressModifier: ViewModifier {
    @AppStorage(AddressPrivacy.storageKey) private var hideAddresses = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealController = AddressRevealController()

    let value: String?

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
            ? .easeInOut(duration: 0.55)
            : .spring(response: 0.38, dampingFraction: 0.85)
    }

    func body(content: Content) -> some View {
        content
            .blur(radius: isHidden ? 6 : 0)
            .opacity(isHidden ? 0.22 : 1)
            .animation(revealAnimation, value: isHidden)
            .overlay {
                if hideAddresses && isMaskable {
                    InvisibleInkOverlay(reduceMotion: reduceMotion)
                        .compositingGroup()
                        .opacity(isHidden ? 1 : 0)
                        .scaleEffect(isHidden || reduceMotion ? 1.0 : 1.08)
                        .blur(radius: isHidden || reduceMotion ? 0 : 6)
                        .animation(revealAnimation, value: isHidden)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                TapGesture().onEnded {
                    if reduceMotion {
                        revealController.reveal()
                    } else {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
                            revealController.reveal()
                        }
                    }
                },
                isEnabled: hideAddresses && isMaskable
            )
            .modifier(ConditionalTextSelection(enabled: allowsCopying))
            .modifier(ConditionalCopyMenu(copyText: copyableText))
            .modifier(ConditionalHiddenAccessibility(isHidden: isHidden))
            .privacySensitive(isMaskable)
            .onChange(of: hideAddresses) { _, _ in
                revealController.hide()
            }
            .onDisappear {
                revealController.hide()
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

/// Replaces the accessibility label with "Hidden address" while obscured so
/// VoiceOver does not read hidden IP/MAC values aloud.
private struct ConditionalHiddenAccessibility: ViewModifier {
    let isHidden: Bool

    func body(content: Content) -> some View {
        if isHidden {
            content
                .accessibilityLabel(Text(L("Скрытый адрес")))
                .accessibilityHint(Text(L("Нажмите, чтобы временно показать")))
        } else {
            content
        }
    }
}

/// Animated sparkling particle veil (iMessage invisible-ink style) with a
/// static frosted fallback when Reduce Motion is enabled.
struct InvisibleInkOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    let reduceMotion: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        if reduceMotion {
            shape
                .fill(.ultraThinMaterial)
                .overlay(
                    shape.fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                )
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                )
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                Canvas { context, size in
                    guard size.width > 1, size.height > 1 else { return }
                    let area = size.width * size.height
                    let count = max(24, min(110, Int(area / 28)))
                    let baseColor: Color = colorScheme == .dark ? .white : .primary

                    for i in 0..<count {
                        // Deterministic pseudo-random seeds per particle.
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
                        let twinkle = 0.25 + 0.65 * (0.5 + 0.5 * sin(phase))
                        let radius = 0.75 + seed3 * 1.15

                        let rect = CGRect(
                            x: x - radius,
                            y: y - radius,
                            width: radius * 2,
                            height: radius * 2
                        )
                        context.fill(
                            Path(ellipseIn: rect),
                            with: .color(baseColor.opacity(twinkle * (colorScheme == .dark ? 0.72 : 0.55)))
                        )
                    }
                }
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                )
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
            }
        }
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
    func sensitiveAddress(_ value: String? = nil) -> some View {
        modifier(SensitiveAddressModifier(value: value))
    }
}

/// Renders `RouterStatus.externalAddressLine` while obscuring only the exit IP
/// address when "Hide addresses" is enabled, keeping country and check age readable.
struct ExternalAddressLineView: View {
    let status: RouterStatus
    let countryName: String?
    let flag: String?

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
                        .sensitiveAddress(status.exitIP)
                    Text("· \(checkAgeText)")
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(prefixText)
                        Text(status.exitIP)
                            .monospacedDigit()
                            .sensitiveAddress(status.exitIP)
                    }
                    Text(checkAgeText)
                }
            }
        }
    }
}
