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
    static let minimumCheckingDuration: Duration = .milliseconds(380)
    static let checkmarkHoldDuration: Duration = .milliseconds(700)
    static let minimumConnectSettleDuration: Duration = .milliseconds(260)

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
    @State private var checkStartedAt = Date()
    @State private var probeTask: Task<Void, Never>?
    @State private var transitionTask: Task<Void, Never>?
    @State private var connectTask: Task<Void, Never>?
    @State private var showDropbearHelp = false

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

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 12)

            ZStack {
                stepContent
                    .id(step)
                    .transition(stepTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(
                reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.34, dampingFraction: 0.88),
                value: step
            )
        }
        .background(Color(uiColor: .systemBackground))
        .interactiveDismissDisabled(step == .connecting)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(28)
        .onAppear {
            startHostKeyCheck()
        }
        .onDisappear {
            cleanupOnClose()
        }
        .onChange(of: hostStatus) { _, newStatus in
            handleHostStatusChange(newStatus)
        }
    }

    private var sheetHeader: some View {
        ZStack {
            Text(host)
                .font(.title2.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            HStack {
                Spacer()
                Button(action: cancelAndClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(step == .connecting)
                .accessibilityLabel("Закрыть")
                .accessibilityIdentifier("connectSheet.close")
            }
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .checking:
            checkingStep
        case .newKey:
            newKeyStep
        case .keySaved(let updated):
            checkmarkStep(title: updated ? "Ключ обновлён и сохранён" : "Ключ сохранён")
        case .keyVerified:
            checkmarkStep(title: "Ключ верный")
        case .keyMismatch:
            mismatchStep
        case .keyUnavailable(let message):
            unavailableStep(message: message)
        case .password:
            passwordStep
        case .connecting:
            connectingStep
        }
    }

    // MARK: - Steps

    private var checkingStep: some View {
        VStack(spacing: 24) {
            Text("Проверка SSH‑ключа")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Spacer()

            ThinkingOrb(state: .solving, size: .px64, displaySize: 78)
                .accessibilityLabel("Проверка SSH‑ключа")

            Spacer()

            cancelButton
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    private var newKeyStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Image(systemName: "key.viewfinder")
                        .font(.system(size: 36))
                        .foregroundStyle(.orange)
                    Text(hostStatus == .needsApproval ? "Подтвердите ключ роутера" : "Обнаружен новый ключ")
                        .font(.headline)
                    Text(hostStatus == .needsApproval
                         ? "Ключ совпадает с сохранённым. Подтвердите доверие, чтобы продолжить вход."
                         : "При первом подключении сохраните ключ роутера в Keychain для защиты от подмены.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                fingerprintCard(title: "Ключ роутера", value: presentedFingerprint ?? "Ожидание…", tint: .orange)

                dropbearDisclosure

                VStack(spacing: 10) {
                    Button {
                        trustAndAdvance(updated: false)
                    } label: {
                        Text("Доверять и сохранить")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("connect.trustHostKey")

                    cancelButton
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    private var mismatchStep: some View {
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
                    fingerprintCard(title: "Старый ключ", value: pinnedFingerprint ?? "—", tint: .secondary)
                    fingerprintCard(title: "Новый ключ", value: presentedFingerprint ?? "—", tint: .red)
                }

                dropbearDisclosure

                VStack(spacing: 10) {
                    Button {
                        trustAndAdvance(updated: true)
                    } label: {
                        Text("Обновить ключ")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .accessibilityIdentifier("connect.trustHostKey")

                    cancelButton
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    private func checkmarkStep(title: String) -> some View {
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

    private func unavailableStep(message: String) -> some View {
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
                Button {
                    startHostKeyCheck()
                } label: {
                    Text("Проверить снова")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("connect.retryHostKey")

                cancelButton
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    private var passwordStep: some View {
        @Bindable var service = service
        return VStack(spacing: 16) {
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
                .onSubmit { submitLogin() }

                Toggle("Запомнить пароль", isOn: $service.rememberPassword)
                    .font(.subheadline)

                if case .failed(let why) = service.connection, !service.hostKeyChanged {
                    Label(why, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Spacer(minLength: 8)

            VStack(spacing: 10) {
                Button(action: submitLogin) {
                    Text("Войти")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!ConnectView.canConnect(hostStatus: hostStatus, password: passwordField, connection: service.connection))
                .accessibilityIdentifier("connect.submit")

                cancelButton
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    private var connectingStep: some View {
        VStack(spacing: 24) {
            Text("Подключение к роутеру…")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Spacer()

            ThinkingOrb(state: .connecting, size: .px64, displaySize: 78)
                .accessibilityLabel("Подключение к роутеру…")

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    // MARK: - Subviews

    private var cancelButton: some View {
        Button("Отменить", role: .cancel, action: cancelAndClose)
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .accessibilityIdentifier("connectSheet.cancel")
    }

    private func fingerprintCard(title: String, value: String, tint: Color) -> some View {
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

    private var dropbearDisclosure: some View {
        DisclosureGroup("Проверить ключ на роутере (SSH)", isExpanded: $showDropbearHelp) {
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

    // MARK: - Flow & Actions

    private func startHostKeyCheck() {
        transitionTask?.cancel()
        probeTask?.cancel()
        passwordField = ""
        checkStartedAt = Date()
        step = .checking
        service.selectRouter(host)
        probeTask = Task {
            await service.probeHostKey(for: host, force: true)
            guard !Task.isCancelled else { return }
            handleHostStatusChange(hostStatus)
        }
    }

    private func handleHostStatusChange(_ newStatus: HostKeyState) {
        let next = RouterConnectFlow.step(for: newStatus, currentStep: step)
        if !RouterConnectFlow.allowsPasswordEntry(step: next, hostStatus: newStatus) {
            passwordField = ""
        }
        guard next != step else { return }

        transitionTask?.cancel()
        if step == .checking {
            let elapsed = Date().timeIntervalSince(checkStartedAt)
            let minSeconds = 0.38
            let remaining = max(0, minSeconds - elapsed)
            transitionTask = Task { @MainActor in
                if remaining > 0 {
                    try? await Task.sleep(for: .seconds(remaining))
                }
                guard !Task.isCancelled else { return }
                let latest = RouterConnectFlow.step(for: hostStatus, currentStep: step)
                advance(to: latest)
            }
        } else {
            advance(to: next)
        }
    }

    private func advance(to next: RouterConnectStep) {
        step = next
        if next == .keyVerified {
            scheduleAutoAdvanceToPassword(delay: RouterConnectFlow.checkmarkHoldDuration)
        } else if next == .password {
            prefillSavedPasswordIfAllowed()
        }
    }

    private func trustAndAdvance(updated: Bool) {
        passwordField = ""
        guard service.trustPresentedHostKey(expectedKey: shownKey, for: host) else {
            return
        }
        transitionTask?.cancel()
        step = .keySaved(updated: updated)
        scheduleAutoAdvanceToPassword(delay: RouterConnectFlow.checkmarkHoldDuration)
    }

    private func scheduleAutoAdvanceToPassword(delay: Duration) {
        transitionTask?.cancel()
        transitionTask = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            guard hostStatus == .verified else {
                step = RouterConnectFlow.step(for: hostStatus, currentStep: step)
                return
            }
            prefillSavedPasswordIfAllowed()
            step = .password
        }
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
            let started = Date()
            service.host = host
            await service.connect(with: entered)
            guard !Task.isCancelled else { return }

            if service.connection == .connected {
                let elapsed = Date().timeIntervalSince(started)
                if elapsed < 0.26 {
                    try? await Task.sleep(for: .seconds(0.26 - elapsed))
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
        cleanupOnClose()
        dismiss()
    }

    private func cleanupOnClose() {
        probeTask?.cancel()
        probeTask = nil
        transitionTask?.cancel()
        transitionTask = nil
        connectTask?.cancel()
        connectTask = nil
        if service.connection != .connected || service.host != host {
            passwordField = ""
            service.cancelHostKeyProbe(for: host)
        }
    }
}

private struct AnimatedCheckmarkBadge: View {
    @State private var appeared = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.green.opacity(0.14))
                .frame(width: 84, height: 84)
                .scaleEffect(appeared ? 1 : 0.7)

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)
                .scaleEffect(appeared ? 1 : 0.5)
        }
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                appeared = true
            }
        }
    }
}
#endif
