import SwiftUI

/// A change waiting for «Применить» before anything is sent to the router (#9).
struct ApplyRequest: Identifiable, Equatable {
    let id: UUID
    var title: String
    var message: String

    init(id: UUID = UUID(), title: String, message: String) {
        self.id = id
        self.title = title
        self.message = message
    }
}

/// Which stage of a user command the single native dialog shows.
enum CommandDialogKind: Equatable {
    /// «Отменить» / «Применить» before anything is sent.
    case ask
    /// Guarded change applied: «Отменить» rolls back, «Продолжить» keeps it.
    case confirm
    /// Guarded change pending while the session is down.
    case routerWillRevert
    /// Command running. Closes by itself when the router answers.
    case progress
    case success
    case error
}

/// State of the one system alert that walks a user command through
/// ask → progress → (rollback confirm) → result. Only the kind changes;
/// the view never stacks several alerts.
/// https://developer.apple.com/documentation/swiftui/view/alert(_:ispresented:presenting:actions:message:)
struct CommandDialog: Equatable {
    var kind: CommandDialogKind
    var title: String
    var message: String
    /// «Продолжить» may call safe-confirm only while a session is up.
    var allowsConfirm: Bool
    /// The question being answered, for `.ask`.
    var requestID: UUID? = nil
    /// Non-blocking warning shown on `.confirm` when port verification timed out/failed.
    var warning: String? = nil

    /// `.confirm` and `.routerWillRevert` use the compact `SafeApplyConfirmSheet`
    /// so `TimelineView` keeps ticking live every second (#9).
    var usesSafeApplySheet: Bool {
        kind == .confirm || kind == .routerWillRevert
    }

    /// `.progress` uses the orb sheet instead of a system alert (#49).
    var usesProgressOrbSheet: Bool {
        kind == .progress
    }

    /// `.progress`, `.confirm`, and `.routerWillRevert` share one `.sheet` (#50).
    var usesCommandOverlaySheet: Bool {
        switch kind {
        case .progress, .confirm, .routerWillRevert:
            return true
        case .ask, .success, .error:
            return false
        }
    }

    static func current(
        pending: PendingChange?,
        connected: Bool,
        isBusy: Bool,
        stage: CommandExecutionStage,
        lastSuccess: String?,
        lastError: String?,
        hasFailureReport: Bool,
        ask: ApplyRequest? = nil,
        now: Date = Date(),
        interfaceApplyReady: Bool = true,
        interfaceConfirmWarning: String? = nil
    ) -> CommandDialog? {
        if let pending, !connected {
            return CommandDialog(
                kind: .routerWillRevert,
                title: L("Нет связи с Wi‑Fi роутером"),
                message: revertMessage(pending, now: now, offline: true),
                allowsConfirm: false
            )
        }
        if isBusy {
            let (title, text) = progressCopy(stage: stage)
            return CommandDialog(kind: .progress, title: title, message: text, allowsConfirm: false)
        }
        // An error from confirm/rollback must not be hidden behind hasFailureReport or
        // shadowed behind the confirm prompt while pending is kept alive.
        if pending != nil, case .error = stage, let lastError, !lastError.isEmpty {
            return CommandDialog(kind: .error, title: L("Не получилось"), message: lastError, allowsConfirm: false)
        }
        if let pending, !isBusy {
            let base = revertMessage(pending, now: now, offline: false)
            let message = interfaceConfirmWarning.map { "\(base)\n\($0)" } ?? base
            return CommandDialog(
                kind: .confirm,
                title: L("Подтвердите изменения"),
                message: message,
                allowsConfirm: interfaceApplyReady,
                warning: interfaceConfirmWarning
            )
        }
        // A fresh question wins over a stale result from the previous command.
        if let ask {
            return CommandDialog(kind: .ask, title: ask.title, message: ask.message, allowsConfirm: false, requestID: ask.id)
        }
        if let lastError, !lastError.isEmpty, !hasFailureReport {
            let commandError: Bool
            if case .error = stage { commandError = true } else { commandError = false }
            if commandError || connected {
                return CommandDialog(kind: .error, title: L("Не получилось"), message: lastError, allowsConfirm: false)
            }
        }
        if let lastSuccess, !lastSuccess.isEmpty, pending == nil {
            return CommandDialog(kind: .success, title: L("Готово"), message: lastSuccess, allowsConfirm: false)
        }
        return nil
    }

    private static func revertMessage(_ pending: PendingChange, now: Date, offline: Bool) -> String {
        let left = max(Int(pending.deadline.timeIntervalSince(now).rounded(.up)), 0)
        let changed = pending.titles.isEmpty ? L("Настройки изменены.") : pending.titles.joined(separator: "\n")
        let wait: String
        if left > 0 {
            wait = offline
                ? L("Wi‑Fi Роутер сам вернёт прежние настройки через \(left) с. Подтвердить без связи нельзя: таймер на Wi‑Fi роутере продолжается.")
                : L("Без ответа Wi‑Fi роутер вернёт прежние настройки через \(left) с. «Отменить» возвращает их сейчас. «Продолжить» оставляет новые.")
        } else {
            wait = L("Wi‑Fi Роутер возвращает прежние настройки.")
        }
        return changed + "\n" + wait
    }

    private static func progressCopy(stage: CommandExecutionStage) -> (String, String) {
        switch stage {
        case .verifying(let text):
            return (L("Проверка"), text.isEmpty ? L("Проверяю результат…") : text)
        case .executing(let text):
            return (L("Выполняю…"), text.isEmpty ? L("Выполняю команду…") : text)
        case .success(let text):
            return (L("Выполняю…"), text.isEmpty ? L("Выполняю команду…") : text)
        case .error(let text):
            return (L("Выполняю…"), text.isEmpty ? L("Выполняю команду…") : text)
        case .idle:
            return (L("Выполняю…"), L("Выполняю команду…"))
        }
    }

    /// Two different alerts must not be swapped in one update: UIKit drops a
    /// presentation that starts while the previous alert is still closing,
    /// which is how the progress alert got stuck and the confirm never showed.
    static let switchGap: Duration = .milliseconds(550)
    static let switchGapInterval: TimeInterval = 0.55
    static let overlayExitSettleInterval: TimeInterval = 0.25
    static let minimumPresentDuration: TimeInterval = 0.35
}

enum PresentedAlertKind: Equatable {
    case command(CommandDialogKind)
    case failureReport(UUID)
    case dnsmasqInstall(UUID)

    /// Whether this presentation uses the compact Safe Apply `.sheet` rather than `.alert`.
    var isSafeApplySheet: Bool {
        switch self {
        case .command(.confirm), .command(.routerWillRevert):
            return true
        case .command(.ask), .command(.progress), .command(.success), .command(.error), .failureReport, .dnsmasqInstall:
            return false
        }
    }

    /// «Выполняю…» orb sheet (#49).
    var isProgressOrbSheet: Bool {
        if case .command(.progress) = self { return true }
        return false
    }

    /// One overlay sheet hosts progress and Safe Apply without dismissing (#50).
    var isCommandOverlaySheet: Bool {
        switch self {
        case .command(.progress), .command(.confirm), .command(.routerWillRevert):
            return true
        case .command(.ask), .command(.success), .command(.error), .failureReport, .dnsmasqInstall:
            return false
        }
    }

    /// Dialogs that must be re-presented if UIKit drops a colliding presentation.
    var retriesIfDropped: Bool {
        switch self {
        case .command(.ask), .command(.confirm), .command(.progress), .failureReport, .dnsmasqInstall:
            return true
        case .command(.routerWillRevert), .command(.success), .command(.error):
            return false
        }
    }
}

/// Pure transition scheduler for `CommandStatusAlerts`.
/// Records closure timestamps across both direct switches and `nil` gaps,
/// enforces `CommandDialog.switchGap` (plus overlay orb exit settle), caps
/// consecutive dropped-presentation retries, and computes safe sheet dismiss delays.
struct CommandAlertCoordinator: Equatable {
    enum ScheduleDecision: Equatable {
        case noop
        case cleared(recordedCloseAt: Date?)
        case showNow
        case wait(Duration)
    }

    static let maxDroppedRetries = 3

    var shown: PresentedAlertKind?
    var openedAt: Date?
    var closedAt: Date?
    var droppedRetryCount: Int = 0
    private var lastDroppedKind: PresentedAlertKind?

    mutating func reset() {
        shown = nil
        openedAt = nil
        closedAt = nil
        droppedRetryCount = 0
        lastDroppedKind = nil
    }

    mutating func recordExternalClose(at now: Date = Date()) {
        closedAt = now
    }

    mutating func sync(
        to desired: PresentedAlertKind?,
        now: Date = Date(),
        externalClosedAt: Date? = nil,
        overlayExitSettle: TimeInterval = 0,
        isOverlayStillPresented: Bool = false
    ) -> ScheduleDecision {
        guard let kind = desired else {
            let didClose = shown != nil
            let closeAt: Date?
            if didClose {
                let settle = (shown?.isCommandOverlaySheet == true) ? max(overlayExitSettle, 0) : 0
                let recorded = now.addingTimeInterval(settle)
                closedAt = recorded
                closeAt = recorded
            } else {
                closeAt = nil
            }
            shown = nil
            openedAt = nil
            droppedRetryCount = 0
            lastDroppedKind = nil
            return .cleared(recordedCloseAt: closeAt)
        }
        if lastDroppedKind != kind {
            droppedRetryCount = 0
            lastDroppedKind = nil
        }
        if shown == kind {
            return .noop
        }
        if Self.isInSheetContentTransition(from: shown, to: kind) {
            shown = kind
            return .noop
        }
        if isOverlayStillPresented && kind.isCommandOverlaySheet {
            shown = kind
            openedAt = openedAt ?? now
            return .showNow
        }
        let closingNow = shown != nil
        let settle = (shown?.isCommandOverlaySheet == true && !kind.isCommandOverlaySheet)
            ? max(overlayExitSettle, 0)
            : 0
        if closingNow {
            closedAt = now.addingTimeInterval(settle)
        }
        let latestClosedAt = [closedAt, externalClosedAt].compactMap { $0 }.max()
        let gap = CommandDialog.switchGapInterval
        var waitSeconds = closingNow ? (settle + gap) : 0
        if let latestClosedAt {
            let elapsed = now.timeIntervalSince(latestClosedAt)
            if elapsed < gap {
                waitSeconds = max(waitSeconds, gap - elapsed)
            }
        }
        if closingNow, let openedAt {
            // A short-lived alert may still be mid-present when dismissed; wait for
            // both the presentation and dismissal animations to settle.
            let sinceOpen = now.timeIntervalSince(openedAt)
            if sinceOpen < CommandDialog.minimumPresentDuration {
                waitSeconds = max(waitSeconds, (CommandDialog.minimumPresentDuration - sinceOpen) + gap, settle + gap)
            }
        }
        shown = nil
        openedAt = nil
        if waitSeconds <= 0.005 {
            shown = kind
            openedAt = now
            return .showNow
        }
        return .wait(.milliseconds(Int((waitSeconds * 1000).rounded(.up))))
    }

    mutating func completeWait(for kind: PresentedAlertKind, now: Date = Date()) {
        shown = kind
        openedAt = now
    }

    mutating func systemDismissed(stillDesired: PresentedAlertKind?, now: Date = Date()) -> (closedKind: PresentedAlertKind?, shouldRetry: Bool) {
        guard let kind = shown else { return (nil, false) }
        shown = nil
        openedAt = nil
        closedAt = now
        guard stillDesired == kind, kind.retriesIfDropped else {
            droppedRetryCount = 0
            lastDroppedKind = nil
            return (kind, false)
        }
        if lastDroppedKind == kind {
            droppedRetryCount += 1
        } else {
            lastDroppedKind = kind
            droppedRetryCount = 1
        }
        return (kind, droppedRetryCount <= Self.maxDroppedRetries)
    }

    /// Time a host sheet must wait before calling `dismiss()` so any active or
    /// recently-dismissed alert/overlay finishes its UIKit transition first.
    func dismissWaitDuration(
        now: Date = Date(),
        externalClosedAt: Date? = nil,
        isExitingOverlay: Bool = false
    ) -> Duration? {
        if let shown {
            let settle = (shown.isCommandOverlaySheet && isExitingOverlay) ? CommandDialog.overlayExitSettleInterval : 0
            let total = settle + CommandDialog.switchGapInterval
            return .milliseconds(Int((total * 1000).rounded(.up)))
        }
        let latestClosedAt = [closedAt, externalClosedAt].compactMap { $0 }.max()
        if let latestClosedAt {
            let elapsed = now.timeIntervalSince(latestClosedAt)
            let remaining = CommandDialog.switchGapInterval - elapsed
            if remaining > 0.005 {
                return .milliseconds(Int((remaining * 1000).rounded(.up)))
            }
        }
        if isExitingOverlay {
            return .milliseconds(50)
        }
        return nil
    }

    /// Progress, Safe Apply, and offline pending share one `.sheet` — no UIKit swap or switch gap (#50).
    static func isInSheetContentTransition(from: PresentedAlertKind?, to: PresentedAlertKind?) -> Bool {
        guard let from, let to else { return false }
        return from.isCommandOverlaySheet && to.isCommandOverlaySheet
    }
}

private enum PresentedAlert {
    case command(CommandDialog)
    case failureReport(ActionFailure)
    case dnsmasqInstall(DnsmasqInstallPrompt)

    var kind: PresentedAlertKind {
        switch self {
        case .command(let d): return .command(d.kind)
        case .failureReport(let f): return .failureReport(f.event.id)
        case .dnsmasqInstall(let p): return .dnsmasqInstall(p.id)
        }
    }

    var title: String {
        switch self {
        case .command(let d): return d.title
        case .failureReport(let f): return f.title.isEmpty ? L("Ошибка выполнения") : f.title
        case .dnsmasqInstall: return L("Нужен пакет dnsmasq-full")
        }
    }
}

private struct CommandOverlaySheet: Identifiable {
    static let stableID = "command-overlay"
    let dialog: CommandDialog

    var id: String { Self.stableID }
}

/// A filled track. `ProgressView` stays empty inside this sheet.
private struct CommandFillBar: View {
    var fraction: Double

    var body: some View {
        GeometryReader { geo in
            let width = max(8, geo.size.width * fraction)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                Capsule()
                    .fill(Color.white)
                    .frame(width: width)
            }
        }
        .frame(height: 8)
        .accessibilityIdentifier("command.progress.bar")
    }
}

/// Login and command sheets blur the screen behind them by the same amount.
enum CommandBackdrop {
    static let blurRadius: CGFloat = 4.5
}

/// «Выполняю…» orb content (#49).
private struct CommandProgressContent: View {
    @Environment(RouterService.self) private var service
    let dialog: CommandDialog
    let isExiting: Bool

    var body: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 8)

            AnimatedOrbView(state: .working, label: dialog.title, isExiting: isExiting)

            VStack(spacing: 8) {
                Text(dialog.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("command.progress.title")

                if !dialog.message.isEmpty {
                    Text(dialog.message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("command.progress.message")
                }
            }
            .padding(.horizontal, 8)

            if let fraction = service.downloadFraction {
                CommandFillBar(fraction: min(max(fraction, 0), 1))
            }
            if service.canCancelCommand {
                Button {
                    service.cancelCommand()
                } label: {
                    Text(L("Отменить"))
                        .frame(maxWidth: .infinity)
                }
                .cancelActionButtonStyle(controlSize: .large)
                .accessibilityIdentifier("command.progress.cancel")
            }

            Spacer(minLength: 8)
        }
    }
}

/// Progress and Safe Apply in one sheet; content slides right to left (#50).
private struct CommandOverlaySheetHost: View {
    @Environment(RouterService.self) private var service
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let seedDialog: CommandDialog
    let isExiting: Bool
    let onRevert: (UUID?) -> Void
    let onConfirm: (UUID?) -> Void
    let onAcknowledgeOffline: () -> Void
    @State private var lastOverlayDialog: CommandDialog?

    private var phaseTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }

    var body: some View {
        let current = isExiting ? nil : service.commandDialog()
        let live: CommandDialog = {
            if let current, current.usesCommandOverlaySheet {
                return current
            }
            return lastOverlayDialog ?? seedDialog
        }()
        Group {
            switch live.kind {
            case .progress:
                CommandProgressContent(dialog: live, isExiting: isExiting)
                    .transition(phaseTransition)
            case .confirm, .routerWillRevert:
                SafeApplyConfirmContent(
                    dialog: live,
                    onRevert: onRevert,
                    onConfirm: onConfirm,
                    onAcknowledgeOffline: onAcknowledgeOffline
                )
                .transition(phaseTransition)
            default:
                CommandProgressContent(dialog: lastOverlayDialog ?? seedDialog, isExiting: isExiting)
            }
        }
        .onChange(of: current, initial: true) { _, next in
            if let next, next.usesCommandOverlaySheet, next != lastOverlayDialog {
                lastOverlayDialog = next
            }
        }
        .animation(reduceMotion ? .default : .easeInOut(duration: 0.35), value: live.kind)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .hdrDynamicRange()
        .interactiveDismissDisabled(true)
        #if os(iOS)
        .presentationDetents([.height(460), .medium])
        .presentationDragIndicator(.hidden)
        #else
        .frame(width: 400)
        .frame(minHeight: 460)
        #endif
    }
}

/// Safe Apply body hosted inside `CommandOverlaySheetHost` (#9, #50).
struct SafeApplyConfirmContent: View {
    @Environment(RouterService.self) private var service
    let dialog: CommandDialog
    let onRevert: (UUID?) -> Void
    let onConfirm: (UUID?) -> Void
    let onAcknowledgeOffline: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let live = service.commandDialog(at: ctx.date) ?? dialog
            let countdown = countdownDetails(at: ctx.date, fallback: live)

            VStack(spacing: 16) {
                AnimatedOrbView(state: .working, label: live.title, isExiting: false, animateAppear: false)

                VStack(spacing: 8) {
                    Text(live.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)

                    if !countdown.titles.isEmpty {
                        Text(countdown.titles.joined(separator: "\n"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                    }

                    Text(countdown.statusText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .monospacedDigit()

                    if live.kind == .confirm, let warning = live.warning, !warning.isEmpty {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

                Spacer(minLength: 4)

                actionButtons(live: live)
            }
        }
    }

    private func countdownDetails(at now: Date, fallback: CommandDialog) -> (titles: [String], statusText: String) {
        SafeApplyConfirmSheet.countdownDetails(pending: service.pendingConfirm, dialog: fallback, at: now)
    }

}

/// Namespace for Safe Apply countdown helpers used in tests and `SafeApplyConfirmContent`.
enum SafeApplyConfirmSheet {
    static func countdownDetails(
        pending: PendingChange?,
        dialog: CommandDialog,
        at now: Date
    ) -> (titles: [String], statusText: String) {
        guard let pending else {
            return ([], dialog.message)
        }
        let left = max(Int(pending.deadline.timeIntervalSince(now).rounded(.up)), 0)
        let isOffline = dialog.kind == .routerWillRevert
        let statusText: String
        if left > 0 {
            statusText = isOffline
                ? L("Wi‑Fi Роутер сам вернёт прежние настройки через \(left) с. Подтвердить без связи нельзя: таймер на Wi‑Fi роутере продолжается.")
                : L("Без ответа Wi‑Fi роутер вернёт прежние настройки через \(left) с. «Отменить» возвращает их сейчас. «Продолжить» оставляет новые.")
        } else {
            statusText = L("Wi‑Fi Роутер возвращает прежние настройки.")
        }
        return (pending.titles, statusText)
    }
}

extension SafeApplyConfirmContent {
    @ViewBuilder
    fileprivate func actionButtons(live: CommandDialog) -> some View {
        if live.kind == .confirm {
            HStack(spacing: 12) {
                Button {
                    onRevert(service.pendingConfirm?.id)
                } label: {
                    Text(L("Отменить"))
                        .frame(maxWidth: .infinity)
                }
                .cancelActionButtonStyle(controlSize: .large)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("safeApply.revert")

                Button {
                    onConfirm(service.pendingConfirm?.id)
                } label: {
                    Text(L("Продолжить"))
                        .frame(maxWidth: .infinity)
                }
                .primaryActionButtonStyle(controlSize: .large)
                .disabled(!live.allowsConfirm)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("safeApply.confirm")
            }
        } else {
            Button {
                onAcknowledgeOffline()
            } label: {
                Text(L("Понятно"))
                    .frame(maxWidth: .infinity)
            }
            .primaryActionButtonStyle(controlSize: .large)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("safeApply.offline")
        }
    }
}

/// Presents `RouterService.commandDialog` and `pendingActionFailure` through
/// one native `.alert` (for ask, success, error, failureReport),
/// `CommandOverlaySheetHost` (for `.progress`, `.confirm`, and `.routerWillRevert`),
/// coordinated through `CommandAlertCoordinator` with `CommandDialog.switchGap`
/// so UIKit never drops colliding alert/sheet transitions.
private struct CommandStatusAlerts: ViewModifier {
    @Environment(RouterService.self) private var service
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let inSheet: Bool
    let deferConfirm: Bool
    let isClosing: Bool
    let onReadyToDismiss: (() -> Void)?
    let onAfterDisappear: (() -> Void)?
    @State private var scopeID = UUID()
    @State private var coordinator = CommandAlertCoordinator()
    @State private var switchTask: Task<Void, Never>?
    @State private var exitTask: Task<Void, Never>?
    @State private var lastProgressDialog: CommandDialog?
    @State private var exitingProgressDialog: CommandDialog?
    @State private var failureReport: DiagnosticReport?
    @State private var showFailureReportSheet = false
    @State private var pendingReportEvent: ErrorJournalEvent?
    @State private var reportTask: Task<Void, Never>?
    @State private var dismissTask: Task<Void, Never>?
    @State private var didNotifyReadyToDismiss = false

    private var activeScopeID: UUID? {
        inSheet ? scopeID : nil
    }

    private var desiredAlert: PresentedAlert? {
        guard !isClosing, service.isAlertScopeActive(activeScopeID) else { return nil }
        if let dialog = service.commandDialog() {
            if deferConfirm && dialog.kind == .confirm {
                return nil
            }
            return .command(dialog)
        }
        if let failure = service.pendingActionFailure {
            return .failureReport(failure)
        }
        if let prompt = service.dnsmasqInstallPrompt {
            return .dnsmasqInstall(prompt)
        }
        return nil
    }

    func body(content: Content) -> some View {
        let desired = desiredAlert
        let visible = desired.flatMap { $0.kind == coordinator.shown ? $0 : nil }
        let rawVisibleAlert: PresentedAlert? = visible.flatMap { alert -> PresentedAlert? in
            switch alert.kind {
            case .command(.progress), .command(.confirm), .command(.routerWillRevert):
                return nil
            default:
                return alert
            }
        }
        let activeOverlaySheet: CommandOverlaySheet? = visible.flatMap { alert -> CommandOverlaySheet? in
            guard case .command(let dialog) = alert, alert.kind.isCommandOverlaySheet else { return nil }
            return CommandOverlaySheet(dialog: dialog)
        }
        let visibleOverlaySheet: CommandOverlaySheet? = activeOverlaySheet
            ?? exitingProgressDialog.map { CommandOverlaySheet(dialog: $0) }
        // Guarantee at most one presentation is active at any render pass.
        let visibleAlert: PresentedAlert? = visibleOverlaySheet == nil ? rawVisibleAlert : nil
        let isOverlayExiting = activeOverlaySheet == nil && exitingProgressDialog != nil

        content
            .alert(
                visibleAlert?.title ?? "",
                isPresented: Binding(
                    get: { visibleAlert != nil },
                    set: { isShown in
                        guard !isShown else { return }
                        handlePresentationDismissed()
                    }
                ),
                presenting: visibleAlert
            ) { alert in
                actions(for: alert)
            } message: { alert in
                message(for: alert)
            }
            .sheet(
                item: Binding(
                    get: { visibleOverlaySheet },
                    set: { next in
                        if next == nil {
                            handlePresentationDismissed()
                        }
                    }
                )
            ) { presentation in
                CommandOverlaySheetHost(
                    seedDialog: presentation.dialog,
                    isExiting: isOverlayExiting,
                    onRevert: { id in
                        Task { await service.revertPending(id: id) }
                    },
                    onConfirm: { id in
                        Task { await service.confirmPending(id: id) }
                    },
                    onAcknowledgeOffline: {
                        handlePresentationDismissed()
                    }
                )
            }
            .background {
                Color.clear
                    .allowsHitTesting(false)
                    .sheet(isPresented: $showFailureReportSheet, onDismiss: {
                        failureReport = nil
                        if isClosing {
                            scheduleReadyToDismissIfClosing()
                        }
                    }) {
                        if let report = failureReport {
                            DiagnosticReportSheet(report: report)
                        }
                    }
            }
            .onChange(of: desired?.kind, initial: true) { _, kind in
                if case .command(let d) = desired, d.kind == .progress {
                    lastProgressDialog = d
                }
                show(kind)
            }
            .onChange(of: isClosing) { _, closing in
                if closing {
                    show(nil)
                    scheduleReadyToDismissIfClosing()
                } else {
                    dismissTask?.cancel()
                    dismissTask = nil
                    didNotifyReadyToDismiss = false
                }
            }
            .onChange(of: visibleAlert != nil) { _, isAlertVisible in
                schedulePendingFailureReportIfReady(alertVisible: isAlertVisible)
            }
            .onAppear {
                if inSheet {
                    service.pushAlertScope(scopeID)
                }
            }
            .onDisappear {
                switchTask?.cancel()
                switchTask = nil
                exitTask?.cancel()
                exitTask = nil
                reportTask?.cancel()
                reportTask = nil
                dismissTask?.cancel()
                dismissTask = nil
                pendingReportEvent = nil
                exitingProgressDialog = nil
                coordinator.reset()
                if inSheet {
                    service.popAlertScope(scopeID)
                }
                onAfterDisappear?()
            }
    }

    private func handlePresentationDismissed() {
        let now = Date()
        let wasExitingOverlay = exitingProgressDialog != nil
        if wasExitingOverlay {
            exitTask?.cancel()
            exitTask = nil
            exitingProgressDialog = nil
        }
        let outcome = coordinator.systemDismissed(stillDesired: desiredAlert?.kind, now: now)
        if let kind = outcome.closedKind {
            service.lastAlertTransitionAt = now
            closed(kind)
            if outcome.shouldRetry {
                show(desiredAlert?.kind)
            } else if isClosing {
                scheduleReadyToDismissIfClosing()
            }
        } else if wasExitingOverlay {
            coordinator.recordExternalClose(at: now)
            service.lastAlertTransitionAt = now
            if isClosing {
                scheduleReadyToDismissIfClosing()
            } else if let desiredKind = desiredAlert?.kind {
                show(desiredKind)
            }
        }
    }

    @ViewBuilder
    private func actions(for alert: PresentedAlert) -> some View {
        switch alert {
        case .failureReport(let failure):
            Button(L("Создать отчёт")) {
                pendingReportEvent = failure.event
                service.pendingActionFailure = nil
                schedulePendingFailureReportIfReady(alertVisible: false)
            }
            Button(L("Отмена"), role: .cancel) {
                service.dismissPendingFailure()
            }
        case .dnsmasqInstall(let prompt):
            Button(L("Отмена"), role: .cancel) {
                service.answerDnsmasqFullInstall(false, id: prompt.id)
            }
            .accessibilityIdentifier("dnsmasqInstall.cancel")
            Button(L("Установить")) {
                service.answerDnsmasqFullInstall(true, id: prompt.id)
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("dnsmasqInstall.install")
        case .command(let d):
            switch d.kind {
            case .ask:
                Button(L("Отменить"), role: .cancel) {
                    service.answerApply(false, id: d.requestID)
                }
                .accessibilityIdentifier("apply.cancel")
                Button(L("Применить")) {
                    service.answerApply(true, id: d.requestID)
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("apply.apply")
            case .confirm, .routerWillRevert:
                // Presented by `SafeApplyConfirmSheet`, never inside `.alert`.
                EmptyView()
            case .progress:
                // Shown in `CommandProgressSheet`, not in `.alert`.
                EmptyView()
            case .success:
                Button("OK") { clearSuccess() }
                    .accessibilityIdentifier("command.success")
            case .error:
                Button("OK") { clearError() }
                    .accessibilityIdentifier("command.error")
            }
        }
    }

    @ViewBuilder
    private func message(for alert: PresentedAlert) -> some View {
        switch alert {
        case .failureReport(let failure):
            Text(failure.message)
        case .dnsmasqInstall:
            Text(L("Для списков доменов нужен пакет dnsmasq-full. Установить его на Wi‑Fi роутер?"))
        case .command(let d):
            Text(d.message)
        }
    }

    private func show(_ kind: PresentedAlertKind?) {
        if kind == nil && coordinator.shown == nil && exitingProgressDialog != nil {
            switchTask?.cancel()
            switchTask = nil
            if isClosing {
                scheduleReadyToDismissIfClosing()
            }
            return
        }
        switchTask?.cancel()
        switchTask = nil
        let wasExitingOverlay = exitingProgressDialog != nil
        let wasProgress = coordinator.shown == .command(.progress)
        let leavingProgressToNonOverlay = wasProgress && !(kind?.isCommandOverlaySheet ?? false)
        let overlaySettle = (!reduceMotion && lastProgressDialog != nil) ? CommandDialog.overlayExitSettleInterval : 0
        let reusingExitingOverlay = wasExitingOverlay && (kind?.isCommandOverlaySheet == true)

        if reusingExitingOverlay {
            exitTask?.cancel()
            exitTask = nil
            exitingProgressDialog = nil
        } else if leavingProgressToNonOverlay && !reduceMotion, let prev = lastProgressDialog {
            exitTask?.cancel()
            exitingProgressDialog = prev
            exitTask = Task { @MainActor in
                try? await Task.sleep(for: OrbSheetMotion.dismissSettle)
                guard !Task.isCancelled else { return }
                exitingProgressDialog = nil
                exitTask = nil
                if isClosing {
                    scheduleReadyToDismissIfClosing()
                }
            }
        } else if !wasExitingOverlay {
            exitTask?.cancel()
            exitTask = nil
            exitingProgressDialog = nil
        }
        let now = Date()
        let previousClosedAt = coordinator.closedAt
        let decision = coordinator.sync(
            to: kind,
            now: now,
            externalClosedAt: service.lastAlertTransitionAt,
            overlayExitSettle: leavingProgressToNonOverlay ? overlaySettle : 0,
            isOverlayStillPresented: reusingExitingOverlay
        )
        if let closedAt = coordinator.closedAt, closedAt != previousClosedAt {
            service.lastAlertTransitionAt = closedAt
        }
        if isClosing {
            scheduleReadyToDismissIfClosing()
        }
        switch decision {
        case .noop, .cleared, .showNow:
            return
        case .wait(let delay):
            guard let kind else { return }
            switchTask = Task { @MainActor in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, desiredAlert?.kind == kind else { return }
                if !kind.isCommandOverlaySheet, exitingProgressDialog != nil {
                    exitTask?.cancel()
                    exitTask = nil
                    exitingProgressDialog = nil
                    coordinator.recordExternalClose(at: Date())
                    service.lastAlertTransitionAt = coordinator.closedAt
                    try? await Task.sleep(for: CommandDialog.switchGap)
                    guard !Task.isCancelled, desiredAlert?.kind == kind else { return }
                }
                coordinator.completeWait(for: kind)
            }
        }
    }

    private func scheduleReadyToDismissIfClosing() {
        dismissTask?.cancel()
        dismissTask = nil
        guard isClosing, !didNotifyReadyToDismiss else { return }
        reportTask?.cancel()
        reportTask = nil
        pendingReportEvent = nil
        guard !showFailureReportSheet else { return }
        if let wait = coordinator.dismissWaitDuration(
            now: Date(),
            externalClosedAt: service.lastAlertTransitionAt,
            isExitingOverlay: exitingProgressDialog != nil
        ) {
            dismissTask = Task { @MainActor in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, isClosing else { return }
                scheduleReadyToDismissIfClosing()
            }
            return
        }
        guard coordinator.shown == nil, exitingProgressDialog == nil, !showFailureReportSheet else { return }
        didNotifyReadyToDismiss = true
        onReadyToDismiss?()
    }

    /// The system closed the alert (button or swipe). Clears only results
    /// that are still the current stage.
    private func closed(_ kind: PresentedAlertKind) {
        guard desiredAlert?.kind == kind else { return }
        switch kind {
        case .command(.success):
            clearSuccess()
        case .command(.error):
            clearError()
        case .failureReport:
            service.pendingActionFailure = nil
        // The ask buttons answer themselves; the binding may be written
        // before the tapped action runs, so closing must not answer «no».
        case .command(.ask), .command(.confirm), .command(.routerWillRevert), .command(.progress), .dnsmasqInstall:
            break
        }
    }

    private func clearSuccess() {
        service.lastSuccess = nil
        if case .success = service.commandStage {
            service.commandStage = .idle
        }
    }

    private func clearError() {
        service.lastError = nil
        if case .error = service.commandStage {
            service.commandStage = .idle
        }
        if service.pendingActionFailure != nil {
            service.pendingActionFailure = nil
        }
    }

    private func schedulePendingFailureReportIfReady(alertVisible: Bool) {
        guard !isClosing, !alertVisible, pendingReportEvent != nil, reportTask == nil else { return }
        reportTask = Task { @MainActor in
            let delayMs = Int((CommandDialog.switchGapInterval * 1000).rounded(.up))
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled else { return }
            reportTask = nil
            guard !isClosing, let event = pendingReportEvent, desiredAlert == nil else { return }
            pendingReportEvent = nil
            failureReport = service.generateDiagnosticReport(for: event)
            showFailureReportSheet = true
        }
    }
}

extension View {
    /// The system alert for a user command: ask, progress, Safe Apply, result.
    /// Attached at the window root so a dropped session does not take the dialog with it,
    /// and on modal edit sheets so UIKit never dismisses an open sheet behind an alert.
    func commandStatusAlerts(
        inSheet: Bool = false,
        deferConfirm: Bool = false,
        isClosing: Bool = false,
        onReadyToDismiss: (() -> Void)? = nil,
        onAfterDisappear: (() -> Void)? = nil
    ) -> some View {
        modifier(CommandStatusAlerts(
            inSheet: inSheet,
            deferConfirm: deferConfirm,
            isClosing: isClosing,
            onReadyToDismiss: onReadyToDismiss,
            onAfterDisappear: onAfterDisappear
        ))
    }
}
