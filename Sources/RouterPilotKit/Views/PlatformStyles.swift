import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Detects whether the current display hardware supports Extended Dynamic Range (HDR),
/// e.g. Super Retina XDR on iPhone 12 through iPhone 18 Pro (`potentialEDRHeadroom > 1.0`).
/// iOS automatically scales or clamps EDR headroom on older displays, Low Power Mode,
/// thermal throttling, or Accessibility settings.
enum HDRDisplaySupport {
    static func supportsHDR(potentialEDRHeadroom: CGFloat) -> Bool {
        potentialEDRHeadroom > 1.01
    }

    @MainActor
    static var isSupported: Bool {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScreen = scenes.first(where: { $0.activationState == .foregroundActive })?.screen
            ?? scenes.first?.screen
        guard let screen = activeScreen else { return false }
        return supportsHDR(potentialEDRHeadroom: screen.potentialEDRHeadroom)
        #elseif os(macOS)
        let headroom = NSScreen.main?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
        return supportsHDR(potentialEDRHeadroom: headroom)
        #else
        return false
        #endif
    }
}

#if os(iOS)
/// iOS has no link button style; a borderless button reads the same way.
extension PrimitiveButtonStyle where Self == BorderlessButtonStyle {
    static var link: BorderlessButtonStyle { .borderless }
}

/// iOS has no checkbox; a checkmark circle in front of the label keeps the
/// "pick several" look and fits in narrow grid columns, unlike a switch.
struct CheckmarkToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(configuration.isOn ? Color.accentColor : .secondary)
                configuration.label
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension ToggleStyle where Self == CheckmarkToggleStyle {
    static var checkbox: CheckmarkToggleStyle { CheckmarkToggleStyle() }
}
#endif

extension View {
    /// Liquid Glass prominent capsule style matching the login sheet's "Войти" button on iOS,
    /// and `.borderedProminent` on macOS.
    @ViewBuilder
    func primaryActionButtonStyle(controlSize: ControlSize = .regular) -> some View {
        #if os(iOS)
        self
            .font(controlSize == .large ? .headline : .subheadline.weight(.semibold))
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(controlSize)
        #else
        self
            .buttonStyle(.borderedProminent)
            .controlSize(controlSize)
        #endif
    }

    /// Red cancel action style matching `primaryActionButtonStyle` dimensions at the same `controlSize`.
    @ViewBuilder
    func cancelActionButtonStyle(controlSize: ControlSize = .regular) -> some View {
        #if os(iOS)
        self
            .font(controlSize == .large ? .headline : .subheadline.weight(.semibold))
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(controlSize)
            .tint(.red)
        #else
        self
            .buttonStyle(.bordered)
            .controlSize(controlSize)
            .tint(.red)
        #endif
    }

    /// Aligns inline navigation bar titles with system style on iOS 27.2+.
    @ViewBuilder
    func inlineToolbarTitleAlignment() -> some View {
        #if os(iOS)
        if #available(iOS 27.2, *) {
            self.toolbarTitleAlignment(.center)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Reserves consistent icon width for `Label` rows in lists/forms on iOS 26+ / macOS 26+.
    @ViewBuilder
    func reservedIconWidth(_ width: CGFloat = 24) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.labelReservedIconWidth(width)
        } else {
            self
        }
    }

    /// Enables Apple's recommended UI HDR dynamic range (`.constrainedHigh`) on HDR-capable
    /// displays (iPhone 12–18 Pro XDR), falling back cleanly to `.standard` SDR otherwise.
    @MainActor
    @ViewBuilder
    func hdrDynamicRange() -> some View {
        #if os(iOS)
        self.allowedDynamicRange(HDRDisplaySupport.isSupported ? .constrainedHigh : .standard)
        #else
        if #available(macOS 26.0, *) {
            self.allowedDynamicRange(HDRDisplaySupport.isSupported ? .constrainedHigh : .standard)
        } else {
            self
        }
        #endif
    }
}

extension Color {
    /// Applies a subtle HDR exposure boost (in stops) when HDR is enabled on an EDR-capable display.
    func hdrBoost(_ stops: Double, enabled: Bool) -> Color {
        guard enabled, stops > 0 else { return self }
        #if os(iOS)
        return self.exposureAdjust(stops)
        #else
        if #available(macOS 26.0, *) {
            return self.exposureAdjust(stops)
        } else {
            return self
        }
        #endif
    }

    /// Applies a subtle HDR exposure boost on HDR-capable displays (main-actor convenience).
    @MainActor
    func hdrBoost(_ stops: Double) -> Color {
        hdrBoost(stops, enabled: HDRDisplaySupport.isSupported)
    }
}
