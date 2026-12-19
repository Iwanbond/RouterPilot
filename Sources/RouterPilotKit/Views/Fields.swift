import SwiftUI

/// What a text field holds. On iOS it picks the keyboard, capitalisation,
/// autocorrection and AutoFill; a Mac ignores it.
enum FieldKind {
    /// A name a person reads, such as a device alias.
    case name
    /// Latin letters, digits and hyphens: router or DHCP host names.
    case hostname
    /// Wi‑Fi network name.
    case ssid
    /// An IP address, or a host typed in its place.
    case address
    /// A site or host name, maybe an address.
    case domain
    /// A password that already exists: the router login, the current one.
    case password
    /// A password being set: the router's new one, a Wi‑Fi key.
    case newPassword
}

extension View {
    /// The one look for text fields: a filled rounded field on iOS, the
    /// bordered field on a Mac.
    func inputField(_ kind: FieldKind) -> some View {
        modifier(InputField(kind: kind))
    }

    /// Keyboard and AutoFill for `kind` without the field chrome, for fields
    /// the system draws itself, such as one in an alert.
    func inputTraits(_ kind: FieldKind) -> some View {
        modifier(InputTraits(kind: kind))
    }
}

private struct InputField: ViewModifier {
    @Environment(\.appDesignTheme) private var theme
    let kind: FieldKind

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .inputTraits(kind)
            .modifier(FieldChromeModifier())
        #else
        if theme.isAmbientGlass {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            content
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    ZStack {
                        shape.fill(Color.black.opacity(0.24))
                        shape.fill(Color.white.opacity(0.06))
                    }
                }
                .overlay(shape.strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
        } else {
            content.textFieldStyle(.roundedBorder)
        }
        #endif
    }
}

private struct InputTraits: ViewModifier {
    let kind: FieldKind

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        let base = content
            .keyboardType(keyboard)
            .textInputAutocapitalization(kind == .name ? .sentences : .never)
            .autocorrectionDisabled()
            .submitLabel(.done)
        if let contentType {
            base.textContentType(contentType)
        } else {
            base
        }
        #else
        content
        #endif
    }

    #if os(iOS)
    private var keyboard: UIKeyboardType {
        switch kind {
        case .name, .ssid, .password, .newPassword: return .default
        case .hostname: return .asciiCapable
        // The decimal pad has a comma instead of a dot in Russian.
        case .address: return .numbersAndPunctuation
        case .domain: return .URL
        }
    }

    private var contentType: UITextContentType? {
        switch kind {
        case .password: return .password
        case .newPassword: return .newPassword
        default: return nil
        }
    }
    #endif
}

#if os(iOS)
private struct FieldChromeModifier: ViewModifier {
    @Environment(\.appDesignTheme) private var theme

    func body(content: Content) -> some View {
        if theme.isAmbientGlass {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            content
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    ZStack {
                        shape.fill(Color.black.opacity(0.24))
                        shape.fill(Color.white.opacity(0.06))
                    }
                }
                .overlay(shape.strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
                .contentShape(shape)
        } else {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            content
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .tertiarySystemFill), in: shape)
                .contentShape(shape)
        }
    }
}
#endif

/// A password with an eye button that shows it. The eye sits inside the
/// field on iOS and next to it on a Mac.
struct SecretField: View {
    @Environment(\.appDesignTheme) private var theme
    let prompt: String
    @Binding var text: String
    var kind: FieldKind = .password
    /// Shared between fields of one form, so the repeat field follows.
    @Binding var revealed: Bool
    var showsToggle = true
    var submitLabel: SubmitLabel = .done
    /// Accessibility identifier of the field; the eye gets `<id>.reveal`.
    var id: String?

    var body: some View {
        #if os(iOS)
        let shape = RoundedRectangle(cornerRadius: theme.isAmbientGlass ? 14 : 18, style: .continuous)
        HStack(spacing: 4) {
            field
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
                .padding(.leading, 14)
                .padding(.vertical, 11)
                .padding(.trailing, showsToggle ? 4 : 14)
                .inputTraits(kind)
                .submitLabel(submitLabel)
            if showsToggle {
                eye
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .padding(.trailing, 4)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background {
            if theme.isAmbientGlass {
                ZStack {
                    shape.fill(Color.black.opacity(0.24))
                    shape.fill(Color.white.opacity(0.06))
                }
            } else {
                shape.fill(Color(uiColor: .tertiarySystemFill))
            }
        }
        .overlay(
            shape.strokeBorder(
                theme.isAmbientGlass ? Color.white.opacity(0.20) : Color(uiColor: .separator).opacity(0.35),
                lineWidth: theme.isAmbientGlass ? 0.75 : 0.5
            )
        )
        .clipShape(shape)
        .contentShape(shape)
        #else
        if theme.isAmbientGlass {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            HStack(spacing: 6) {
                field
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                if showsToggle {
                    eye
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 6)
                }
            }
            .background {
                ZStack {
                    shape.fill(Color.black.opacity(0.24))
                    shape.fill(Color.white.opacity(0.06))
                }
            }
            .overlay(shape.strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
        } else {
            HStack {
                field.textFieldStyle(.roundedBorder)
                if showsToggle { eye }
            }
        }
        #endif
    }

    private var field: some View {
        Group {
            if revealed {
                TextField(prompt, text: $text)
                    .autocorrectionDisabled()
            } else {
                SecureField(prompt, text: $text)
            }
        }
        .privacySensitive()
        .accessibilityIdentifier(id ?? "")
    }

    private var eye: some View {
        Button {
            revealed.toggle()
        } label: {
            Image(systemName: revealed ? "eye.slash" : "eye")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(revealed ? L("Скрыть пароль") : L("Показать пароль"))
        .accessibilityIdentifier(id.map { $0 + ".reveal" } ?? "")
    }
}
