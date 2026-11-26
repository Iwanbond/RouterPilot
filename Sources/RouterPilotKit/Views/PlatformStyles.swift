import SwiftUI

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

    /// Red cancel action style so "Отменить" / "Отмена" buttons are consistently red instead of accent blue.
    @ViewBuilder
    func cancelActionButtonStyle() -> some View {
        #if os(iOS)
        self
            .font(.subheadline.weight(.semibold))
            .tint(.red)
        #else
        self
            .tint(.red)
        #endif
    }
}
