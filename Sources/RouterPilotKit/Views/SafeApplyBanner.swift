import SwiftUI

/// Which native command dialog is in front. Only one is presented.
enum CommandDialogKind: Equatable {
    case confirm
    case routerWillRevert
    case progress
    case success
    case error
}

/// Copy and actions for the system alert that replaced the bottom command banner.
/// The dialog is SwiftUI `alert`, the centered system confirmation on iOS and macOS.
/// https://developer.apple.com/documentation/swiftui/view/alert(_:ispresented:actions:message:)
struct CommandDialog: Equatable {
    var kind: CommandDialogKind
    var title: String
    var message: String
    /// «Продолжить» may call safe-confirm only while a session is up.
    var allowsConfirm: Bool

    static func current(
        pending: PendingChange?,
        connected: Bool,
        isBusy: Bool,
        stage: CommandExecutionStage,
        lastSuccess: String?,
        lastError: String?,
        hasFailureReport: Bool,
        now: Date = Date()
    ) -> CommandDialog? {
        if let pending, !connected {
            return CommandDialog(
                kind: .routerWillRevert,
                title: "Нет связи с роутером",
                message: revertMessage(pending, now: now, offline: true),
                allowsConfirm: false
            )
        }
        if let pending, !isBusy {
            return CommandDialog(
                kind: .confirm,
                title: "Подтвердите изменения",
                message: revertMessage(pending, now: now, offline: false),
                allowsConfirm: true
            )
        }
        if isBusy {
            let (title, text) = progressCopy(stage: stage)
            return CommandDialog(kind: .progress, title: title, message: text, allowsConfirm: false)
        }
        if let lastError, !lastError.isEmpty, !hasFailureReport {
            let commandError: Bool
            if case .error = stage { commandError = true } else { commandError = false }
            if commandError || connected {
                return CommandDialog(kind: .error, title: "Не получилось", message: lastError, allowsConfirm: false)
            }
        }
        if let lastSuccess, !lastSuccess.isEmpty, pending == nil {
            return CommandDialog(kind: .success, title: "Готово", message: lastSuccess, allowsConfirm: false)
        }
        return nil
    }

    private static func revertMessage(_ pending: PendingChange, now: Date, offline: Bool) -> String {
        let left = max(Int(pending.deadline.timeIntervalSince(now).rounded(.up)), 0)
        let changed = pending.titles.isEmpty ? "Настройки изменены." : pending.titles.joined(separator: "\n")
        let wait: String
        if left > 0 {
            wait = offline
                ? "Роутер сам вернёт прежние настройки через \(left) с. Подтвердить без связи нельзя: таймер на роутере продолжается."
                : "Без ответа роутер вернёт прежние настройки через \(left) с. «Отменить» возвращает их сейчас. «Продолжить» оставляет новые."
        } else {
            wait = "Роутер возвращает прежние настройки."
        }
        return changed + "\n" + wait
    }

    private static func progressCopy(stage: CommandExecutionStage) -> (String, String) {
        switch stage {
        case .verifying(let text):
            return ("Проверка", text.isEmpty ? "Проверяю результат…" : text)
        case .executing(let text):
            return ("Выполнение", text.isEmpty ? "Выполняю команду…" : text)
        case .success(let text):
            return ("Выполнение", text.isEmpty ? "Выполняю команду…" : text)
        case .error(let text):
            return ("Выполнение", text.isEmpty ? "Выполняю команду…" : text)
        case .idle:
            return ("Выполнение", "Выполняю команду…")
        }
    }
}

private struct CommandStatusAlerts: ViewModifier {
    @Environment(RouterService.self) private var service

    func body(content: Content) -> some View {
        let dialog = CommandDialog.current(
            pending: service.pendingConfirm,
            connected: service.connection == .connected,
            isBusy: service.isBusy,
            stage: service.commandStage,
            lastSuccess: service.lastSuccess,
            lastError: service.lastError,
            hasFailureReport: service.pendingActionFailure != nil,
            now: Date()
        )
        content
            .alert(
                "Подтвердите изменения",
                isPresented: presented(.confirm, dialog)
            ) {
                Button("Отменить", role: .cancel) {
                    let id = service.pendingConfirm?.id
                    Task { await service.revertPending(id: id) }
                }
                .accessibilityIdentifier("safeApply.revert")
                Button("Продолжить") {
                    let id = service.pendingConfirm?.id
                    Task { await service.confirmPending(id: id) }
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("safeApply.confirm")
            } message: {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(live(.confirm, now: ctx.date))
                }
            }
            .alert(
                "Нет связи с роутером",
                isPresented: presented(.routerWillRevert, dialog)
            ) {
                Button("Понятно") {}
                    .accessibilityIdentifier("safeApply.offline")
            } message: {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(live(.routerWillRevert, now: ctx.date))
                }
            }
            .alert(
                dialog?.kind == .progress ? dialog?.title ?? "Выполнение" : "Выполнение",
                isPresented: presented(.progress, dialog)
            ) {
                Button("Выполняется…") {}
                    .accessibilityIdentifier("command.progress")
            } message: {
                Text(dialog?.kind == .progress ? dialog?.message ?? "" : "")
            }
            .alert(
                "Готово",
                isPresented: presented(.success, dialog)
            ) {
                Button("OK") { clearSuccess() }
                    .accessibilityIdentifier("command.success")
            } message: {
                Text(service.lastSuccess ?? "")
            }
            .alert(
                "Не получилось",
                isPresented: presented(.error, dialog)
            ) {
                Button("OK") { clearError() }
                    .accessibilityIdentifier("command.error")
            } message: {
                Text(service.lastError ?? "")
            }
    }

    private func live(_ kind: CommandDialogKind, now: Date) -> String {
        let dialog = CommandDialog.current(
            pending: service.pendingConfirm,
            connected: service.connection == .connected,
            isBusy: service.isBusy,
            stage: service.commandStage,
            lastSuccess: service.lastSuccess,
            lastError: service.lastError,
            hasFailureReport: service.pendingActionFailure != nil,
            now: now
        )
        return dialog?.kind == kind ? dialog?.message ?? "" : ""
    }

    private func presented(_ kind: CommandDialogKind, _ dialog: CommandDialog?) -> Binding<Bool> {
        Binding(
            get: { dialog?.kind == kind },
            set: { isShown in
                if isShown { return }
                switch kind {
                case .success: clearSuccess()
                case .error: clearError()
                case .confirm, .routerWillRevert, .progress:
                    break
                }
            }
        )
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
    }
}

extension View {
    /// System alerts for a user command: progress, result, and Safe Apply.
    /// Attached at the window root so a dropped session does not take the dialog with it.
    func commandStatusAlerts() -> some View {
        modifier(CommandStatusAlerts())
    }
}
