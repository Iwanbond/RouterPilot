import SwiftUI
import RouterPilotSSH

/// Steps inside the iOS modal router connection sheet.
/// Password entry is unreachable until the router's SSH host key is verified or explicitly trusted.
public enum RouterConnectStep: Hashable, Sendable {
    case checking
    case newKey
    case keySaved(updated: Bool)
    case keyVerified
    case keyMismatch
    case keyUnavailable(String)
    case password
    case connecting
}

/// Pure transition rules for `RouterConnectSheet` so step routing is unit-testable on all platforms.
enum RouterConnectFlow {
    static let minimumCheckingDuration: Duration = .milliseconds(1350)
    static let checkmarkHoldDuration: Duration = .milliseconds(1250)
    static let minimumConnectSettleDuration: Duration = .milliseconds(1150)

    static func step(for hostStatus: HostKeyState, currentStep: RouterConnectStep) -> RouterConnectStep {
        switch hostStatus {
        case .awaitingResponse:
            return .checking
        case .needsRegistration, .needsApproval:
            return .newKey
        case .differs:
            return .keyMismatch
        case .unavailable(let message):
            return .keyUnavailable(message)
        case .verified:
            switch currentStep {
            case .password, .connecting, .keySaved, .keyVerified:
                return currentStep
            case .checking, .newKey, .keyMismatch, .keyUnavailable:
                return .keyVerified
            }
        }
    }

    static func allowsPasswordEntry(step: RouterConnectStep, hostStatus: HostKeyState) -> Bool {
        step == .password && hostStatus == .verified
    }
}

#if os(iOS)
/// Single-window modal sheet on iOS handling SSH host-key verification behind `ThinkingOrb`
/// animations, explicit key registration/update on mismatch, and password login.
struct RouterConnectSheet: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let host: String

    @State private var step: RouterConnectStep = .checking
    @State private var passwordField = ""
    @State private var showPassword = false
    @State private var probeRunID = 0
    @State private var connectTask: Task<Void, Never>?

    private var hostStatus: HostKeyState {
        _ = service.hostKeyProbeRevision
        return service.hostStatus(for: host)
    }

    private var shownKey: String? {
        service.presentedHostKey(for: host)
    }

    private var pinnedFingerprint: String? {
        service.pinnedHostKeyFingerprint(for: host)
    }

    private var presentedFingerprint: String? {
        shownKey.flatMap { SSHSessionPool.dropbearFingerprint(openSSHPublicKey: $0) }
    }

    private var stepTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }

    /// Drives the automatic checkmark-to-password timer only during checkmark steps.
    private var autoAdvanceStep: RouterConnectStep? {
        switch step {
        case .keyVerified, .keySaved:
            return step
        default:
            return nil
        }
    }

    var body: some View {
        @Bindable var service = service
        VStack(spacing: 0) {
            SheetHeaderView(
                host: host,
                canClose: step != .connecting,
                onClose: cancelAndClose
            )
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            ZStack {
                stepContent(rememberPassword: $service.rememberPassword)
                    .id(step)
                    .transition(stepTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(
                reduceMotion ? .easeInOut(duration: 0.25) : .spring(response: 0.45, dampingFraction: 0.86),
                value: step
            )
        }
        .background(Color(uiColor: .systemBackground))
        .interactiveDismissDisabled(step == .connecting)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(28)
        .task(id: probeRunID) {
            await runHostKeyProbe()
        }
        .task(id: autoAdvanceStep) {
            guard autoAdvanceStep != nil else { return }
            try? await Task.sleep(for: RouterConnectFlow.checkmarkHoldDuration)
            guard !Task.isCancelled else { return }
            guard hostStatus == .verified else {
                step = RouterConnectFlow.step(for: hostStatus, currentStep: step)
                return
            }
            prefillSavedPasswordIfAllowed()
            step = .password
        }
        .onChange(of: hostStatus) { _, newStatus in
            handleOutOfBandHostStatusChange(newStatus)
        }
        .onDisappear {
            connectTask?.cancel()
            connectTask = nil
            if service.connection != .connected || service.host != host {
                passwordField = ""
                service.cancelHostKeyProbe(for: host)
            }
        }
    }

    @ViewBuilder
    private func stepContent(rememberPassword: Binding<Bool>) -> some View {
        switch step {
        case .checking:
            CheckingKeyStepView(onCancel: cancelAndClose)
        case .newKey:
            NewKeyStepView(
                needsApproval: hostStatus == .needsApproval,
                presentedFingerprint: presentedFingerprint,
                onTrust: { trustAndAdvance(updated: false) },
                onCancel: cancelAndClose
            )
        case .keySaved(let updated):
            CheckmarkStepView(title: updated ? "Ключ обновлён и сохранён" : "Ключ сохранён")
        case .keyVerified:
            CheckmarkStepView(title: "Ключ верный")
        case .keyMismatch:
            MismatchKeyStepView(
                pinnedFingerprint: pinnedFingerprint,
                presentedFingerprint: presentedFingerprint,
                onUpdate: { trustAndAdvance(updated: true) },
                onCancel: cancelAndClose
            )
        case .keyUnavailable(let message):
            UnavailableKeyStepView(
                message: message,
                onRetry: retryHostKeyCheck,
                onCancel: cancelAndClose
            )
        case .password:
            PasswordStepView(
                passwordField: $passwordField,
                showPassword: $showPassword,
                rememberPassword: rememberPassword,
                canConnect: ConnectView.canConnect(
                    hostStatus: hostStatus,
                    password: passwordField,
                    connection: service.connection
                ),
                failureMessage: failureMessage,
                onSubmit: submitLogin,
                onCancel: cancelAndClose
            )
        case .connecting:
            ConnectingStepView()
        }
    }

    private var failureMessage: String? {
        if case .failed(let why) = service.connection, !service.hostKeyChanged {
            return why
        }
        return nil
    }

    // MARK: - Flow & Actions

    private func runHostKeyProbe() async {
        let clock = ContinuousClock()
        let started = clock.now
        passwordField = ""
        step = .checking
        service.selectRouter(host)
        await service.probeHostKey(for: host, force: true)
        guard !Task.isCancelled else { return }

        let elapsed = clock.now - started
        if elapsed < RouterConnectFlow.minimumCheckingDuration {
            try? await Task.sleep(for: RouterConnectFlow.minimumCheckingDuration - elapsed)
        }
        guard !Task.isCancelled else { return }

        let next = RouterConnectFlow.step(for: hostStatus, currentStep: .checking)
        if !RouterConnectFlow.allowsPasswordEntry(step: next, hostStatus: hostStatus) {
            passwordField = ""
        }
        step = next
    }

    private func retryHostKeyCheck() {
        passwordField = ""
        step = .checking
        probeRunID += 1
    }

    private func handleOutOfBandHostStatusChange(_ newStatus: HostKeyState) {
        guard step != .checking else { return }
        let next = RouterConnectFlow.step(for: newStatus, currentStep: step)
        if !RouterConnectFlow.allowsPasswordEntry(step: next, hostStatus: newStatus) {
            passwordField = ""
        }
        if next != step {
            step = next
        }
    }

    private func trustAndAdvance(updated: Bool) {
        passwordField = ""
        guard service.trustPresentedHostKey(expectedKey: shownKey, for: host) else {
            return
        }
        step = .keySaved(updated: updated)
    }

    private func prefillSavedPasswordIfAllowed() {
        guard hostStatus == .verified, service.rememberPassword else {
            passwordField = ""
            return
        }
        if passwordField.isEmpty {
            passwordField = Keychain.password(for: host) ?? ""
        }
    }

    private func submitLogin() {
        guard RouterConnectFlow.allowsPasswordEntry(step: step, hostStatus: hostStatus),
              !passwordField.isEmpty else { return }
        let entered = passwordField
        step = .connecting
        connectTask?.cancel()
        connectTask = Task { @MainActor in
            let clock = ContinuousClock()
            let started = clock.now
            service.host = host
            await service.connect(with: entered)
            guard !Task.isCancelled else { return }

            if service.connection == .connected {
                let elapsed = clock.now - started
                if elapsed < RouterConnectFlow.minimumConnectSettleDuration {
                    try? await Task.sleep(for: RouterConnectFlow.minimumConnectSettleDuration - elapsed)
                }
                guard !Task.isCancelled else { return }
                dismiss()
            } else if service.hostKeyChanged || hostStatus != .verified {
                passwordField = ""
                step = RouterConnectFlow.step(for: hostStatus, currentStep: .checking)
            } else {
                step = .password
            }
        }
    }

    private func cancelAndClose() {
        connectTask?.cancel()
        connectTask = nil
        passwordField = ""
        service.cancelHostKeyProbe(for: host)
        dismiss()
    }
}

// MARK: - Dedicated Step Subviews (isolated invalidation boundaries)

private struct SheetHeaderView: View {
    let host: String
    let canClose: Bool
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Text(host)
                .font(.title2.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            HStack {
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!canClose)
                .accessibilityLabel("Закрыть")
                .accessibilityIdentifier("connectSheet.close")
            }
        }
    }
}

private struct CheckingKeyStepView: View {
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Text("Проверка SSH‑ключа")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Spacer()

            ThinkingOrb(state: .solving, size: .px64, displaySize: 148)
                .accessibilityLabel("Проверка SSH‑ключа")

            Spacer()

            SheetCancelButton(action: onCancel)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

private struct NewKeyStepView: View {
    let needsApproval: Bool
    let presentedFingerprint: String?
    let onTrust: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Image(systemName: "key.viewfinder")
                        .font(.system(size: 36))
                        .foregroundStyle(.orange)
                    Text(needsApproval ? "Подтвердите ключ роутера" : "Обнаружен новый ключ")
                        .font(.headline)
                    Text(needsApproval
                         ? "Ключ совпадает с сохранённым. Подтвердите доверие, чтобы продолжить вход."
                         : "При первом подключении сохраните ключ роутера в Keychain для защиты от подмены.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                FingerprintCard(title: "Ключ роутера", value: presentedFingerprint ?? "Ожидание…", tint: .orange)

                DropbearDisclosure()

                VStack(spacing: 10) {
                    Button(action: onTrust) {
                        Text("Доверять и сохранить")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("connect.trustHostKey")

                    SheetCancelButton(action: onCancel)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }
}

private struct MismatchKeyStepView: View {
    let pinnedFingerprint: String?
    let presentedFingerprint: String?
    let onUpdate: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.red)
                    Text("Ключ неверный или устарел")
                        .font(.headline)
                        .foregroundStyle(.red)
                    Text("Сохранённый ключ отличается от ключа роутера. Это бывает после перепрошивки или сброса, либо при подмене сети.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 10) {
                    FingerprintCard(title: "Старый ключ", value: pinnedFingerprint ?? "—", tint: .secondary)
                    FingerprintCard(title: "Новый ключ", value: presentedFingerprint ?? "—", tint: .red)
                }

                DropbearDisclosure()

                VStack(spacing: 10) {
                    Button(action: onUpdate) {
                        Text("Обновить ключ")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .accessibilityIdentifier("connect.trustHostKey")

                    SheetCancelButton(action: onCancel)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }
}

private struct CheckmarkStepView: View {
    let title: String

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            AnimatedCheckmarkBadge()
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

private struct UnavailableKeyStepView: View {
    let message: String
    let onRetry: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 38))
                    .foregroundStyle(.orange)
                Text("Не удалось проверить ключ")
                    .font(.headline)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Spacer()

            VStack(spacing: 10) {
                Button(action: onRetry) {
                    Text("Проверить снова")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("connect.retryHostKey")

                SheetCancelButton(action: onCancel)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

private struct PasswordStepView: View {
    @Binding var passwordField: String
    @Binding var showPassword: Bool
    @Binding var rememberPassword: Bool
    let canConnect: Bool
    let failureMessage: String?
    let onSubmit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Введите пароль:")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            VStack(alignment: .leading, spacing: 12) {
                SecretField(
                    prompt: "пароль администратора",
                    text: $passwordField,
                    revealed: $showPassword,
                    id: "connect.password"
                )
                .onSubmit(onSubmit)

                Toggle("Запомнить пароль", isOn: $rememberPassword)
                    .font(.subheadline)

                if let failureMessage {
                    Label(failureMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Spacer(minLength: 8)

            VStack(spacing: 10) {
                Button(action: onSubmit) {
                    Text("Войти")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canConnect)
                .accessibilityIdentifier("connect.submit")

                SheetCancelButton(action: onCancel)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

private struct ConnectingStepView: View {
    var body: some View {
        VStack(spacing: 24) {
            Text("Подключение к роутеру…")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Spacer()

            ThinkingOrb(state: .connecting, size: .px64, displaySize: 148)
                .accessibilityLabel("Подключение к роутеру…")

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

private struct SheetCancelButton: View {
    let action: () -> Void

    var body: some View {
        Button("Отменить", role: .cancel, action: action)
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .accessibilityIdentifier("connectSheet.cancel")
    }
}

private struct FingerprintCard: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(tint)
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct DropbearDisclosure: View {
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup("Проверить ключ на роутере (SSH)", isExpanded: $isExpanded) {
            HStack(spacing: 8) {
                Text("dropbearkey -y -f /etc/dropbear/dropbear_ed25519_host_key")
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                Spacer()
                Button {
                    UIPasteboard.general.string = "dropbearkey -y -f /etc/dropbear/dropbear_ed25519_host_key"
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
            .padding(8)
            .background(Color(uiColor: .tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct AnimatedCheckmarkBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ringProgress: CGFloat = 0
    @State private var badgeAppeared = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.green.opacity(0.12))
                .frame(width: 88, height: 88)
                .scaleEffect(badgeAppeared ? 1 : 0.72)

            Circle()
                .trim(from: 0, to: ringProgress)
                .stroke(Color.green.opacity(0.45), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .frame(width: 88, height: 88)
                .rotationEffect(.degrees(-90))

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)
                .scaleEffect(badgeAppeared ? 1 : 0.45)
        }
        .opacity(badgeAppeared ? 1 : 0)
        .onAppear {
            if reduceMotion {
                ringProgress = 1
                badgeAppeared = true
                return
            }
            withAnimation(.spring(response: 0.48, dampingFraction: 0.68)) {
                badgeAppeared = true
            }
            withAnimation(.easeOut(duration: 0.52).delay(0.08)) {
                ringProgress = 1
            }
        }
    }
}
#endif
