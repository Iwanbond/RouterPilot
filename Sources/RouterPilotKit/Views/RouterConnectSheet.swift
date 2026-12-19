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
    case keyCompare
    case keyUnavailable(String)
    case password
    case connecting
    case connected
}

/// Pure transition rules for `RouterConnectSheet` so step routing is unit-testable on all platforms.
enum RouterConnectFlow {
    static var isRunningTests: Bool {
        NSClassFromString("XCTest") != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static let minimumCheckingDuration: Duration = .milliseconds(1350)
    static let checkmarkHoldDuration: Duration = .milliseconds(1250)
    static let connectedCheckmarkHoldDuration: Duration = .milliseconds(950)
    static let postPasswordAnimationDuration: Duration = .milliseconds(2500)
    static let minimumConnectSettleDuration: Duration = .milliseconds(2500)

    static func step(for hostStatus: HostKeyState, currentStep: RouterConnectStep) -> RouterConnectStep {
        if currentStep == .connected {
            return .connected
        }
        switch hostStatus {
        case .awaitingResponse:
            switch currentStep {
            case .password, .connecting:
                return currentStep
            default:
                return .checking
            }
        case .needsRegistration, .needsApproval:
            switch currentStep {
            case .connecting:
                return currentStep
            default:
                return .newKey
            }
        case .differs:
            if currentStep == .keyCompare { return .keyCompare }
            return .keyMismatch
        case .unavailable(let message):
            switch currentStep {
            case .connecting:
                return currentStep
            default:
                return .keyUnavailable(message)
            }
        case .verified:
            switch currentStep {
            case .password, .connecting, .connected, .keySaved, .keyVerified, .keyCompare:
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
    @Environment(\.appDesignTheme) private var theme

    let host: String
    var onBeginWorkspaceReveal: (() -> Void)? = nil
    var onDeclinedNewKey: ((String) -> Void)? = nil

    @State private var step: RouterConnectStep = .checking
    @State private var passwordField = ""
    @State private var showPassword = false
    @State private var probeRunID = 0
    @State private var connectTask: Task<Void, Never>?
    @State private var isOrbExiting = false
    @State private var isFirstConnectionSession: Bool?
    @State private var didConfigureRememberPassword = false
    @State private var alertScopeID = UUID()
    @FocusState private var isPasswordFocused: Bool

    private var hostStatus: HostKeyState {
        _ = service.hostKeyProbeRevision
        return service.hostStatus(for: host)
    }

    private var isFirstConnection: Bool {
        isFirstConnectionSession ?? service.isFirstConnection(for: host)
    }

    private var isDemoTarget: Bool {
        DemoMode.isDemoHost(host)
    }

    private var sheetTitle: String {
        if isDemoTarget {
            return L("Демо-режим")
        }
        if isFirstConnection {
            return host.isEmpty ? L("Wi‑Fi роутер") : L("Wi‑Fi роутер: \(host)")
        }
        return service.connectSheetTitle(for: host)
    }

    private var sheetSubtitle: String? {
        if isDemoTarget {
            return host
        }
        guard !isFirstConnection else { return nil }
        guard let remembered = service.routerName(for: host),
              !remembered.isEmpty,
              remembered != host else { return nil }
        return host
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
            insertion: .opacity.combined(with: .scale(scale: 0.96)),
            removal: .opacity.combined(with: .scale(scale: 1.02))
        )
    }

    private var isSuccessFloodStep: Bool {
        switch step {
        case .keyVerified, .keySaved, .connected:
            return true
        default:
            return false
        }
    }

    private var isFailureFloodStep: Bool {
        step == .keyMismatch
    }

    private var isFloodStep: Bool {
        isSuccessFloodStep || isFailureFloodStep
    }

    private var sheetDetents: Set<PresentationDetent> {
        switch step {
        case .password:
            return [.height(failureMessage == nil ? (isDemoTarget ? 276 : 312) : (isDemoTarget ? 316 : 352))]
        case .newKey, .keyCompare:
            return [.medium, .large]
        default:
            return [.medium]
        }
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
        ZStack {
            if theme.isAmbientGlass {
                AmbientBackgroundView(theme: theme)
                    .ignoresSafeArea()
            } else {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()
            }

            if isSuccessFloodStep {
                SuccessFloodBackground(reduceMotion: reduceMotion, color: Self.successFlood)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            } else if isFailureFloodStep {
                SuccessFloodBackground(reduceMotion: reduceMotion, color: Self.failureFlood)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            VStack(spacing: 0) {
                SheetHeaderView(
                    title: sheetTitle,
                    subtitle: sheetSubtitle,
                    canClose: step != .connecting && step != .connected,
                    isInverted: isFloodStep,
                    onClose: cancelAndClose
                )
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 10)

                ZStack {
                    stepContent(rememberPassword: $service.rememberPassword)
                        .id(step)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .animation(
                    reduceMotion ? .easeInOut(duration: 0.24) : .spring(duration: 0.44, bounce: 0.08),
                    value: step
                )
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.3), value: isFloodStep)
        .hdrDynamicRange()
        .interactiveDismissDisabled(step == .connecting || step == .connected)
        .presentationDetents(sheetDetents)
        .presentationDragIndicator(.hidden)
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
            enterPasswordStep()
        }
        .task(id: step) {
            guard step == .password else {
                isPasswordFocused = false
                return
            }
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 50 : 280))
            guard !Task.isCancelled, step == .password else { return }
            isPasswordFocused = true
        }
        .onChange(of: hostStatus) { _, newStatus in
            handleOutOfBandHostStatusChange(newStatus)
        }
        .onAppear {
            service.pushAlertScope(alertScopeID)
            if isFirstConnectionSession == nil {
                isFirstConnectionSession = service.isFirstConnection(for: host)
            }
            if !didConfigureRememberPassword {
                didConfigureRememberPassword = true
                if isDemoTarget {
                    // Never read or mutate rememberPassword defaults for Demo Mode.
                } else {
                    let isFirst = isFirstConnectionSession ?? service.isFirstConnection(for: host)
                    if isFirst {
                        service.rememberPassword = false
                    } else {
                        service.rememberPassword = service.defaults.object(forKey: "rememberPassword.\(host)") as? Bool
                            ?? service.defaults.object(forKey: "rememberPassword") as? Bool
                            ?? true
                    }
                }
            }
        }
        .onDisappear {
            service.popAlertScope(alertScopeID)
            service.isConnectingInSheet = false
            connectTask?.cancel()
            connectTask = nil
            isOrbExiting = false
            isPasswordFocused = false
            if service.connection != .connected || service.host != host {
                passwordField = ""
                service.cancelHostKeyProbe(for: host)
                if isDemoTarget {
                    service.cancelDemoHostSelectionIfNeeded()
                } else if service.connection != .connected && !service.hasAuthorizedConnection(for: host) {
                    service.forgetUntrustedHostKey(for: host)
                }
                service.clearPresentedLoginFailure()
            }
        }
    }

    @ViewBuilder
    private func stepContent(rememberPassword: Binding<Bool>) -> some View {
        switch step {
        case .checking:
            CheckingKeyStepView(isExiting: isOrbExiting, onCancel: cancelAndClose)
                .transition(.identity)
        case .newKey:
            NewKeyStepView(
                needsApproval: hostStatus == .needsApproval,
                presentedFingerprint: presentedFingerprint,
                onTrust: { trustAndAdvance(updated: false) },
                onCancel: cancelAndClose
            )
            .transition(stepTransition)
        case .keySaved(let updated):
            CheckmarkStepView(title: updated ? L("SSH ключ обновлён") : L("Ключ сохранён"))
                .transition(stepTransition)
        case .keyVerified:
            CheckmarkStepView(title: L("Ключ верный"))
                .transition(stepTransition)
        case .keyMismatch:
            KeyRejectedStepView(onShowKeys: { step = .keyCompare })
                .transition(stepTransition)
        case .keyCompare:
            KeyCompareStepView(
                pinnedFingerprint: pinnedFingerprint,
                presentedFingerprint: presentedFingerprint,
                onSave: { trustAndAdvance(updated: true) },
                onCancel: declineNewKey
            )
            .transition(stepTransition)
        case .keyUnavailable(let message):
            UnavailableKeyStepView(
                message: message,
                onRetry: retryHostKeyCheck,
                onCancel: cancelAndClose
            )
            .transition(stepTransition)
        case .password:
            PasswordStepView(
                passwordField: $passwordField,
                showPassword: $showPassword,
                rememberPassword: rememberPassword,
                showsRememberPassword: !isDemoTarget,
                isPasswordFocused: $isPasswordFocused,
                canConnect: ConnectView.canConnect(
                    hostStatus: hostStatus,
                    password: passwordField,
                    connection: service.connection,
                    host: host
                ),
                failureMessage: failureMessage,
                onSubmit: submitLogin,
                onCancel: cancelAndClose
            )
            .transition(stepTransition)
        case .connecting:
            ConnectingStepView(isExiting: isOrbExiting)
                .transition(.identity)
        case .connected:
            CheckmarkStepView(title: L("Подключено"))
                .transition(stepTransition)
        }
    }

    private var failureMessage: String? {
        if case .failed(let why) = service.connection, !service.hostKeyChanged {
            return why
        }
        return nil
    }

    // MARK: - Flow & Actions

    private func transitionFromOrb(to next: RouterConnectStep) async {
        guard next != step else { return }
        if !reduceMotion && !RouterConnectFlow.isRunningTests && (step == .checking || step == .connecting) {
            withAnimation(.easeIn(duration: OrbSheetMotion.dismissEaseDuration)) {
                isOrbExiting = true
            }
            try? await Task.sleep(for: OrbSheetMotion.dismissSettle)
            guard !Task.isCancelled else { return }
        }
        isOrbExiting = false
        step = next
    }

    private func runHostKeyProbe() async {
        if isDemoTarget {
            passwordField = ""
            isOrbExiting = false
            service.selectRouter(host)
            await service.probeHostKey(for: host, force: true)
            guard !Task.isCancelled else { return }
            step = .password
            return
        }
        let clock = ContinuousClock()
        let started = clock.now
        passwordField = ""
        isOrbExiting = false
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
        await transitionFromOrb(to: next)
    }

    private func retryHostKeyCheck() {
        passwordField = ""
        step = .checking
        probeRunID += 1
    }

    private func handleOutOfBandHostStatusChange(_ newStatus: HostKeyState) {
        guard step != .checking && step != .connecting else { return }
        let next = RouterConnectFlow.step(for: newStatus, currentStep: step)
        if !RouterConnectFlow.allowsPasswordEntry(step: next, hostStatus: newStatus) {
            passwordField = ""
            isPasswordFocused = false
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

    private func enterPasswordStep() {
        passwordField = ""
        step = .password
    }

    private func submitLogin() {
        guard RouterConnectFlow.allowsPasswordEntry(step: step, hostStatus: hostStatus),
              !passwordField.isEmpty else { return }
        let entered = passwordField
        isPasswordFocused = false
        step = .connecting
        service.isConnectingInSheet = true
        connectTask?.cancel()
        connectTask = Task { @MainActor in
            let clock = ContinuousClock()
            let started = clock.now
            service.host = host

            let fixedDuration: Duration = if RouterConnectFlow.isRunningTests {
                .zero
            } else if isDemoTarget {
                .milliseconds(350)
            } else {
                RouterConnectFlow.postPasswordAnimationDuration
            }

            async let connectAction: Void = service.connect(with: entered)
            async let timerAction: Void = {
                if fixedDuration > .zero {
                    try? await Task.sleep(for: fixedDuration)
                }
            }()

            _ = await (connectAction, timerAction)
            guard !Task.isCancelled else { return }

            if service.connection == .connected {
                await transitionFromOrb(to: .connected)
                guard !Task.isCancelled else { return }
                if !RouterConnectFlow.isRunningTests {
                    try? await Task.sleep(for: isDemoTarget ? .milliseconds(550) : RouterConnectFlow.connectedCheckmarkHoldDuration)
                }
                guard !Task.isCancelled else { return }
                dismiss()
                if let onBeginWorkspaceReveal {
                    onBeginWorkspaceReveal()
                } else {
                    service.isConnectingInSheet = false
                }
            } else if service.hostKeyChanged || hostStatus == .differs {
                service.isConnectingInSheet = false
                passwordField = ""
                await transitionFromOrb(to: RouterConnectFlow.step(for: hostStatus, currentStep: .checking))
            } else {
                service.isConnectingInSheet = false
                // If the password was wrong or connection failed:
                // Always spin the connecting animation for at least 3 seconds,
                // then return to the password step with error.
                let elapsed = clock.now - started
                let wrongPasswordSpinDuration: Duration = if RouterConnectFlow.isRunningTests {
                    .zero
                } else if isDemoTarget {
                    .milliseconds(350)
                } else {
                    .seconds(3)
                }
                if elapsed < wrongPasswordSpinDuration {
                    try? await Task.sleep(for: wrongPasswordSpinDuration - elapsed)
                }
                guard !Task.isCancelled else { return }
                passwordField = ""
                await transitionFromOrb(to: .password)
            }
        }
    }

    private func cancelAndClose() {
        service.isConnectingInSheet = false
        connectTask?.cancel()
        connectTask = nil
        isOrbExiting = false
        isPasswordFocused = false
        passwordField = ""
        service.cancelHostKeyProbe(for: host)
        if isDemoTarget {
            service.cancelDemoHostSelectionIfNeeded()
        } else if service.connection != .connected && !service.hasAuthorizedConnection(for: host) {
            service.forgetUntrustedHostKey(for: host)
        }
        service.clearPresentedLoginFailure()
        dismiss()
    }

    private func declineNewKey() {
        let declinedHost = host
        cancelAndClose()
        onDeclinedNewKey?(declinedHost)
    }

    private static let successFlood = Color(red: 0.16, green: 0.78, blue: 0.36)
    private static let failureFlood = Color(red: 0.86, green: 0.16, blue: 0.18)
}

// MARK: - Dedicated Step Subviews (isolated invalidation boundaries)

private struct SheetHeaderView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let subtitle: String?
    let canClose: Bool
    let isInverted: Bool
    let onClose: () -> Void

    var body: some View {
        ZStack {
            VStack(spacing: 2) {
                Text(title)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(isInverted ? Color.white : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(isInverted ? Color.white.opacity(0.90) : Color.primary.opacity(0.68))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 44)

            HStack {
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(isInverted ? Color.white.opacity(0.85) : Color.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .opacity(canClose ? 1 : 0)
                .disabled(!canClose)
                .accessibilityLabel(L("Закрыть"))
                .accessibilityIdentifier("connectSheet.close")
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isInverted)
    }
}

private struct SuccessFloodBackground: View {
    let reduceMotion: Bool
    let color: Color
    @State private var expanded = false

    var body: some View {
        GeometryReader { geo in
            let diameter = hypot(geo.size.width, geo.size.height) * 1.15
            Circle()
                .fill(color)
                .frame(width: diameter, height: diameter)
                .scaleEffect(expanded || reduceMotion ? 1.0 : 0.01)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .onAppear {
            if reduceMotion {
                expanded = true
            } else {
                withAnimation(.easeInOut(duration: 0.52)) {
                    expanded = true
                }
            }
        }
    }
}

private struct CheckingKeyStepView: View {
    let isExiting: Bool
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text(L("Проверка SSH‑ключа"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .opacity(isExiting ? 0 : 1)

            Spacer()

            AnimatedOrbView(state: .solving, label: L("Проверка SSH‑ключа"), isExiting: isExiting)

            Spacer()

            SheetCancelButton(action: onCancel)
                .opacity(isExiting ? 0 : 1)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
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
                VStack(spacing: 8) {
                    Image(systemName: "key.viewfinder")
                        .font(.system(size: 36))
                        .foregroundStyle(.orange)
                    Text(needsApproval ? L("Подтвердите ключ Wi‑Fi роутера") : L("Обнаружен новый ключ"))
                        .font(.title3.weight(.semibold))
                    Text(needsApproval
                         ? L("Ключ совпадает с сохранённым. Подтвердите доверие, чтобы продолжить вход.")
                         : L("При первом подключении сохраните ключ Wi‑Fi роутера в связке ключей для защиты от подмены."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                FingerprintCard(title: L("Ключ Wi‑Fi роутера"), value: presentedFingerprint ?? L("Ожидание…"), tint: .orange)

                DropbearDisclosure()

                VStack(spacing: 8) {
                    Button(L("Доверять и сохранить"), action: onTrust)
                        .font(.headline)
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .accessibilityIdentifier("connect.trustHostKey")

                    SheetCancelButton(action: onCancel)
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct KeyRejectedStepView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onShowKeys: () -> Void
    @State private var titleVisible = false

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            AnimatedCrossBadge()
            Text(L("Ключ неверный"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .opacity(titleVisible || reduceMotion ? 1 : 0)
                .offset(y: titleVisible || reduceMotion ? 0 : 8)
            Button(action: onShowKeys) {
                Text(L("Показать SSH‑ключ"))
                    .font(.headline)
                    .foregroundStyle(Color(red: 0.72, green: 0.10, blue: 0.12))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("connect.showHostKey")
            .opacity(titleVisible || reduceMotion ? 1 : 0)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .onAppear {
            if reduceMotion {
                titleVisible = true
            } else {
                withAnimation(.easeOut(duration: 0.35).delay(0.28)) {
                    titleVisible = true
                }
            }
        }
    }
}

private struct KeyCompareStepView: View {
    let pinnedFingerprint: String?
    let presentedFingerprint: String?
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text(L("Сохранить новый ключ?"))
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)

                Text(L("Сохранённый ключ отличается от ключа Wi‑Fi роутера. Это бывает после перепрошивки или сброса, либо при подмене сети."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                VStack(spacing: 10) {
                    FingerprintCard(title: L("Ключ на устройстве"), value: pinnedFingerprint ?? "—", tint: .secondary)
                    FingerprintCard(title: L("Новый ключ"), value: presentedFingerprint ?? "—", tint: .red)
                }

                DropbearDisclosure()

                VStack(spacing: 8) {
                    Button(L("Сохранить"), action: onSave)
                        .font(.headline)
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .accessibilityIdentifier("connect.trustHostKey")

                    Button(L("Отмена"), action: onCancel)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("connect.declineHostKey")
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct CheckmarkStepView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    @State private var titleVisible = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            AnimatedCheckmarkBadge()
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .opacity(titleVisible || reduceMotion ? 1 : 0)
                .offset(y: titleVisible || reduceMotion ? 0 : 8)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .onAppear {
            if reduceMotion {
                titleVisible = true
            } else {
                withAnimation(.easeOut(duration: 0.35).delay(0.28)) {
                    titleVisible = true
                }
            }
        }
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
                Text(L("Не удалось проверить ключ"))
                    .font(.title3.weight(.semibold))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Spacer()

            VStack(spacing: 8) {
                Button(L("Проверить снова"), action: onRetry)
                    .font(.headline)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .accessibilityIdentifier("connect.retryHostKey")

                SheetCancelButton(action: onCancel)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }
}

private struct PasswordStepView: View {
    @Binding var passwordField: String
    @Binding var showPassword: Bool
    @Binding var rememberPassword: Bool
    var showsRememberPassword: Bool = true
    var isPasswordFocused: FocusState<Bool>.Binding
    let canConnect: Bool
    let failureMessage: String?
    let onSubmit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("Введите пароль:"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)

                    SecretField(
                        prompt: L("Пароль администратора"),
                        text: $passwordField,
                        revealed: $showPassword,
                        submitLabel: .go,
                        id: "connect.password"
                    )
                    .focused(isPasswordFocused)
                    .onSubmit(onSubmit)
                    .onChange(of: passwordField) { oldValue, newValue in
                        if showsRememberPassword && oldValue.isEmpty && newValue.count >= 4 && !showPassword {
                            onSubmit()
                        }
                    }

                    if showsRememberPassword {
                        Toggle(L("Запомнить пароль"), isOn: $rememberPassword)
                            .font(.subheadline)
                            .padding(.top, 2)
                    }

                    if let failureMessage {
                        Label(failureMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                VStack(spacing: 8) {
                    Button(L("Войти"), action: onSubmit)
                        .font(.headline)
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .disabled(!canConnect)
                        .accessibilityIdentifier("connect.submit")

                    SheetCancelButton(action: onCancel)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct ConnectingStepView: View {
    let isExiting: Bool

    var body: some View {
        VStack(spacing: 20) {
            Text(L("Подключение к Wi‑Fi роутеру…"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .opacity(isExiting ? 0 : 1)

            Spacer()

            AnimatedOrbView(state: .connecting, label: L("Подключение к Wi‑Fi роутеру…"), isExiting: isExiting)

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }
}

private struct SheetCancelButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(L("Отменить"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.red)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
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
        DisclosureGroup(L("Проверить ключ на Wi‑Fi роутере (SSH)"), isExpanded: $isExpanded) {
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

private struct CheckmarkStrokeShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let start = CGPoint(x: rect.minX + rect.width * 0.28, y: rect.minY + rect.height * 0.52)
        let mid = CGPoint(x: rect.minX + rect.width * 0.44, y: rect.minY + rect.height * 0.67)
        let end = CGPoint(x: rect.minX + rect.width * 0.74, y: rect.minY + rect.height * 0.35)
        path.move(to: start)
        path.addLine(to: mid)
        path.addLine(to: end)
        return path
    }
}

private struct AnimatedCheckmarkBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var badgeScale: CGFloat = 0.72
    @State private var badgeOpacity: Double = 0
    @State private var checkProgress: CGFloat = 0
    @State private var popped = false

    private var badgeFill: Color {
        colorScheme == .dark ? .black : Color.white.hdrBoost(0.25)
    }

    private var checkStroke: Color {
        colorScheme == .dark ? Color.white.hdrBoost(0.45) : .black
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(badgeFill.opacity(0.22))
                .frame(width: 108, height: 108)
                .scaleEffect(popped ? 1.0 : 0.88)

            Circle()
                .fill(badgeFill)
                .frame(width: 92, height: 92)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.12), radius: 12, y: 4)

            CheckmarkStrokeShape()
                .trim(from: 0, to: checkProgress)
                .stroke(
                    checkStroke,
                    style: StrokeStyle(lineWidth: 5.5, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 92, height: 92)
        }
        .opacity(badgeOpacity)
        .scaleEffect(popped ? 1.04 : badgeScale)
        .sensoryFeedback(.success, trigger: popped)
        .task {
            if reduceMotion {
                badgeScale = 1
                badgeOpacity = 1
                checkProgress = 1
                popped = true
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                badgeScale = 1
                badgeOpacity = 1
            }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                checkProgress = 1
            }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.56)) {
                popped = true
            }
        }
    }
}

private struct CrossStrokeShape: Shape {
    var rising: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if rising {
            path.move(to: CGPoint(x: rect.minX + rect.width * 0.32, y: rect.minY + rect.height * 0.68))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.68, y: rect.minY + rect.height * 0.32))
        } else {
            path.move(to: CGPoint(x: rect.minX + rect.width * 0.32, y: rect.minY + rect.height * 0.32))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.68, y: rect.minY + rect.height * 0.68))
        }
        return path
    }
}

private struct AnimatedCrossBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var badgeScale: CGFloat = 0.72
    @State private var badgeOpacity: Double = 0
    @State private var strokeProgress: CGFloat = 0
    @State private var popped = false

    private var badgeFill: Color {
        colorScheme == .dark ? .black : Color.white.hdrBoost(0.25)
    }

    private var stroke: Color {
        colorScheme == .dark ? Color.white.hdrBoost(0.45) : .black
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(badgeFill.opacity(0.22))
                .frame(width: 108, height: 108)
                .scaleEffect(popped ? 1.0 : 0.88)

            Circle()
                .fill(badgeFill)
                .frame(width: 92, height: 92)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.12), radius: 12, y: 4)

            CrossStrokeShape(rising: false)
                .trim(from: 0, to: strokeProgress)
                .stroke(stroke, style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                .frame(width: 92, height: 92)
            CrossStrokeShape(rising: true)
                .trim(from: 0, to: strokeProgress)
                .stroke(stroke, style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                .frame(width: 92, height: 92)
        }
        .opacity(badgeOpacity)
        .scaleEffect(popped ? 1.04 : badgeScale)
        .sensoryFeedback(.error, trigger: popped)
        .task {
            if reduceMotion {
                badgeScale = 1
                badgeOpacity = 1
                strokeProgress = 1
                popped = true
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                badgeScale = 1
                badgeOpacity = 1
            }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                strokeProgress = 1
            }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.56)) {
                popped = true
            }
        }
    }
}
#endif
