import SwiftUI

/// Modernized confirmation sheet for applying or saving an AmneziaWG configuration,
/// aligned with Figma design (Sheet ConfirmKey).
struct ConfirmKeySheet: View {
    @Environment(\.appDesignTheme) private var theme
    let headerTitle: String
    let title: String
    let rows: [(String, String)]
    let isPrimary: Bool
    let vpnName: String?
    let warning: String?
    let action: String
    let confirm: () -> Void
    let cancel: () -> Void

    init(
        headerTitle: String = L("Конфигурация"),
        title: String,
        rows: [(String, String)],
        isPrimary: Bool = false,
        vpnName: String? = nil,
        warning: String? = nil,
        action: String,
        confirm: @escaping () -> Void,
        cancel: @escaping () -> Void
    ) {
        self.headerTitle = headerTitle
        self.title = title
        self.rows = rows
        self.isPrimary = isPrimary
        self.vpnName = vpnName
        self.warning = warning
        self.action = action
        self.confirm = confirm
        self.cancel = cancel
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            sheetContent
            ScrollView {
                sheetContent
            }
        }
        #if os(macOS)
        .frame(width: 440)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private var sheetContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            headerBar

            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            parameterCard

            warningBlock

            bottomActions
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 24)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            Button(action: cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            #if os(iOS)
                            .fill(Color(uiColor: .tertiarySystemFill))
                            #else
                            .fill(Color.primary.opacity(0.12))
                            #endif
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                            )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Закрыть"))

            Spacer()

            Text(headerTitle)
                .font(.headline)
                .foregroundStyle(.primary)

            Spacer()

            // Invisible spacer balancing the dismiss button to keep the header title centered
            Color.clear
                .frame(width: 36, height: 36)
        }
    }

    // MARK: - Parameter Card

    private var parameterCard: some View {
        VStack(spacing: 12) {
            ForEach(rows, id: \.0) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.0)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    if isSensitiveAddress(row.0) {
                        Text(row.1)
                            .font(isMonospace(row.0) ? .subheadline.monospaced() : .subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .sensitiveAddress(row.1)
                    } else {
                        Text(row.1)
                            .font(isMonospace(row.0) ? .subheadline.monospaced() : .subheadline)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .privacySensitive()
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ConfirmKeyCardChrome(isAmbientGlass: theme.isAmbientGlass))
    }

    private func isMonospace(_ label: String) -> Bool {
        label == L("Сервер") || label == L("Адрес") || label == L("Адрес в VPN") || label == L("Параметры AWG")
    }

    private func isSensitiveAddress(_ label: String) -> Bool {
        label == L("Сервер") || label == L("Адрес") || label == L("Адрес в VPN")
    }

    // MARK: - Warning Block

    private var warningMessage: String? {
        if let warning { return warning }
        if let vpnName, !vpnName.isEmpty {
            let cap = vpnName.prefix(1).uppercased() + vpnName.dropFirst()
            return L("\(cap) перезапустится, интернет пропадёт на несколько секунд.")
        }
        if isPrimary {
            return L("Основной VPN перезапустится, интернет пропадёт на несколько секунд.")
        }
        return nil
    }

    @ViewBuilder
    private var warningBlock: some View {
        if let warningMessage {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.subheadline)
                    .padding(.top, 1)

                Text(warningMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Bottom Actions

    private var bottomActions: some View {
        HStack(spacing: 12) {
            #if os(iOS)
            Button(action: cancel) {
                Text(L("Отмена"))
                    .frame(maxWidth: .infinity)
            }
            .font(.headline)
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.red)
            .keyboardShortcut(.cancelAction)

            Button(action: confirm) {
                Text(action)
                    .frame(maxWidth: .infinity)
            }
            .primaryActionButtonStyle(controlSize: .large)
            .keyboardShortcut(.defaultAction)
            #else
            Button(L("Отмена"), action: cancel)
                .buttonStyle(SheetPillButtonStyle(isProminent: false))
                .keyboardShortcut(.cancelAction)

            Button(action, action: confirm)
                .buttonStyle(SheetPillButtonStyle(isProminent: true))
                .keyboardShortcut(.defaultAction)
            #endif
        }
    }
}

/// Full-width prominent pill button style matching iOS sheet actions.
private struct ConfirmKeyCardChrome: ViewModifier {
    let isAmbientGlass: Bool

    func body(content: Content) -> some View {
        if isAmbientGlass {
            content.glassCard(cornerRadius: 10)
        } else {
            content.background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    #if os(iOS)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    #else
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.7))
                    #endif
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
            )
        }
    }
}

struct SheetPillButtonStyle: ButtonStyle {
    let isProminent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(isProminent ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background {
                if isProminent {
                    Capsule()
                        .fill(Color.accentColor)
                } else {
                    Capsule()
                        #if os(iOS)
                        .fill(Color(uiColor: .tertiarySystemFill))
                        #else
                        .fill(Color.primary.opacity(0.12))
                        #endif
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                        )
                }
            }
            .opacity(configuration.isPressed ? 0.75 : 1.0)
            .contentShape(Capsule())
    }
}
