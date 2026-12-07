import XCTest
@testable import RouterPilotKit

/// #9: one dialog walks a user change through ask → progress → (confirm) → result.
@MainActor
final class CommandDialogFlowTests: XCTestCase {
    /// Commands sent to the fake router and the dialog on screen while each ran.
    private final class RouterLog {
        var commands: [String] = []
        var kinds: [String: CommandDialogKind?] = [:]
        func sent(_ fragment: String) -> Bool { commands.contains { $0.contains(fragment) } }
    }

    private func makeService(pendingAfterArm: Bool) -> (RouterService, RouterLog) {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        let log = RouterLog()
        let live = "name=wan\tts=1\tproto=dhcp\tenabled=1\tipaddr=\tnetmask=\tgateway=\tbroadcast=\tdns=\tzone=wan\tmtu=\tmetric=\tmacaddr=\tmssfix=\treqprefix=\tip6addr=\tip6gw=\tip6prefix=\tusername=\n"
        service.commandRunner = { _, command, _ in
            let kind = await MainActor.run { service.commandDialog()?.kind }
            await MainActor.run {
                log.commands.append(command)
                for name in ["iface-set", "set-leds", "safe-confirm", "safe-rollback"] where command.contains(name) {
                    log.kinds[name] = kind
                }
            }
            if command.contains("safe-status") {
                let out = pendingAfterArm ? "armed=1\nremaining=90\ntitle=Настройка интерфейса wan\n" : "armed=0\n"
                return SSHResult(code: 0, out: out, err: "")
            }
            if command.contains("iface-live") || command.contains("iface-state") {
                return SSHResult(code: 0, out: live, err: "")
            }
            return SSHResult(code: 0, out: "[]", err: "")
        }
        return (service, log)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testAskThenCancelSendsNothing() async {
        let (service, log) = makeService(pendingAfterArm: true)
        service.requestApply(description: "Интерфейс wan: новые параметры.") {
            _ = await service.ifaceSet("wan", params: ["proto": "dhcp"])
        }
        await waitUntil { service.applyRequest != nil }

        let ask = service.commandDialog()
        XCTAssertEqual(ask?.kind, .ask)
        XCTAssertEqual(ask?.title, "Применить изменения?")
        XCTAssertEqual(ask?.message, "Интерфейс wan: новые параметры.")
        XCTAssertTrue(log.commands.isEmpty, "Nothing may reach the router before «Применить»")

        service.answerApply(false, id: ask?.requestID)
        try? await Task.sleep(for: .milliseconds(100))

        XCTAssertNil(service.applyRequest)
        XCTAssertNil(service.commandDialog(), "«Отменить» closes the dialog")
        XCTAssertTrue(log.commands.isEmpty, "«Отменить» sends nothing")
        XCTAssertNil(service.pendingConfirm)
    }

    func testPlainChangeGoesAskProgressDoneWithoutSecondQuestion() async {
        let (service, log) = makeService(pendingAfterArm: false)
        let run = Task { @MainActor in
            guard await service.askToApply(description: "Индикаторы на корпусе будут включены.") else { return false }
            await service.setLEDs(true)
            return true
        }
        await waitUntil { service.applyRequest != nil }
        XCTAssertEqual(service.commandDialog()?.kind, .ask)
        XCTAssertTrue(log.commands.isEmpty)

        service.answerApply(true, id: service.applyRequest?.id)
        let ran = await run.value

        XCTAssertTrue(ran)
        XCTAssertTrue(log.sent("set-leds on"))
        XCTAssertEqual(log.kinds["set-leds"], .some(.progress), "«Выполняю…» is shown while the command runs")
        XCTAssertFalse(log.sent("safe-arm"), "A plain change does not arm a rollback")
        XCTAssertNil(service.pendingConfirm)
        let result = service.commandDialog()
        XCTAssertEqual(result?.kind, .success, "Progress is replaced by «Готово» without a tap")
        XCTAssertEqual(result?.title, "Готово")
    }

    func testGuardedChangeGoesAskProgressConfirm() async {
        let (service, log) = makeService(pendingAfterArm: true)
        let run = Task { @MainActor in
            guard await service.askToApply(description: "Интерфейс wan: новые параметры.") else { return false }
            return await service.ifaceSet("wan", params: ["proto": "dhcp"])
        }
        await waitUntil { service.applyRequest != nil }
        XCTAssertTrue(log.commands.isEmpty)

        service.answerApply(true, id: service.applyRequest?.id)
        let ok = await run.value

        XCTAssertTrue(ok)
        XCTAssertTrue(log.sent("safe-arm"))
        XCTAssertEqual(log.kinds["iface-set"], .some(.progress))
        XCTAssertNotNil(service.pendingConfirm)
        XCTAssertFalse(service.isBusy, "Progress must end so the confirm can be shown")
        let confirm = service.commandDialog()
        XCTAssertEqual(confirm?.kind, .confirm, "Progress is replaced by «Отменить» / «Продолжить» right away")
        XCTAssertTrue(confirm?.message.contains("через") == true, "Remaining seconds are shown")
    }

    func testConfirmContinueKeepsTheChange() async {
        let (service, log) = makeService(pendingAfterArm: true)
        _ = await service.ifaceSet("wan", params: ["proto": "dhcp"])
        let id = service.pendingConfirm?.id
        XCTAssertNotNil(id)
        XCTAssertEqual(service.commandDialog()?.kind, .confirm)

        await service.confirmPending(id: id)

        XCTAssertTrue(log.sent("safe-confirm"))
        XCTAssertFalse(log.sent("safe-rollback"))
        XCTAssertEqual(log.kinds["safe-confirm"], .some(.progress))
        XCTAssertNil(service.pendingConfirm)
        XCTAssertEqual(service.commandDialog()?.kind, .success)
    }

    func testConfirmCancelRollsBack() async {
        let (service, log) = makeService(pendingAfterArm: true)
        _ = await service.ifaceSet("wan", params: ["proto": "dhcp"])
        let id = service.pendingConfirm?.id
        XCTAssertNotNil(id)

        await service.revertPending(id: id)

        XCTAssertTrue(log.sent("safe-rollback"))
        XCTAssertFalse(log.sent("safe-confirm"))
        XCTAssertEqual(log.kinds["safe-rollback"], .some(.progress))
        XCTAssertNil(service.pendingConfirm)
    }

    func testOfflinePendingWinsOverEverything() {
        let pending = PendingChange(titles: ["Настройка интерфейса wan"], deadline: Date().addingTimeInterval(60))
        let dialog = CommandDialog.current(
            pending: pending,
            connected: false,
            isBusy: false,
            stage: .idle,
            lastSuccess: "Готово",
            lastError: nil,
            hasFailureReport: false,
            ask: ApplyRequest(title: "Применить изменения?", message: "x")
        )
        XCTAssertEqual(dialog?.kind, .routerWillRevert)
        XCTAssertEqual(dialog?.title, "Нет связи с Wi‑Fi роутером")
    }

    func testProgressIsNotOverriddenByAQuestion() {
        let dialog = CommandDialog.current(
            pending: nil,
            connected: true,
            isBusy: true,
            stage: .executing(description: "Применяю параметры интерфейса wan…"),
            lastSuccess: nil,
            lastError: nil,
            hasFailureReport: false,
            ask: ApplyRequest(title: "Применить изменения?", message: "x")
        )
        XCTAssertEqual(dialog?.kind, .progress)
        XCTAssertEqual(dialog?.title, "Выполняю…")
        XCTAssertEqual(dialog?.message, "Применяю параметры интерфейса wan…")
    }

    func testNewerQuestionAnswersTheOlderOneNo() async {
        let (service, log) = makeService(pendingAfterArm: false)
        let first = Task { @MainActor in await service.askToApply(description: "первый") }
        await waitUntil { service.applyRequest?.message == "первый" }
        let second = Task { @MainActor in await service.askToApply(description: "второй") }
        await waitUntil { service.applyRequest?.message == "второй" }

        let firstAnswer = await first.value
        XCTAssertFalse(firstAnswer)

        // A stale id from the first dialog must not answer the second one.
        service.answerApply(true, id: UUID())
        XCTAssertEqual(service.applyRequest?.message, "второй")

        service.answerApply(true, id: service.applyRequest?.id)
        let secondAnswer = await second.value
        XCTAssertTrue(secondAnswer)
        XCTAssertTrue(log.commands.isEmpty)
    }

    func testFailedConfirmKeepsPendingShowsErrorAndChecksSafeStatus() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        var commands: [String] = []
        service.commandRunner = { _, cmd, _ in
            commands.append(cmd)
            if cmd.contains("safe-confirm") {
                return SSHResult(code: 1, out: "", err: "confirm failed")
            }
            if cmd.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=41\ntitle=Настройка интерфейса wan\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let id = UUID()
        service.pendingConfirm = PendingChange(id: id, titles: ["Настройка интерфейса wan"], deadline: Date().addingTimeInterval(60))
        await service.confirmPending(id: id)

        XCTAssertEqual(service.pendingConfirm?.id, id, "Pending must remain when safe-confirm fails")
        XCTAssertTrue(commands.contains { $0.contains("safe-status") }, "Failed confirm must reconcile via safe-status")
        XCTAssertFalse(commands.contains { $0.contains("dns") }, "Rollback reload must not run while router still arms pending")
        XCTAssertNil(service.pendingActionFailure, "Confirm error must not be hidden behind pendingActionFailure")
        let dialog = service.commandDialog()
        XCTAssertEqual(dialog?.kind, .error, "Explicit error must be shown even when pendingConfirm stays set")
        XCTAssertEqual(dialog?.message, "confirm failed")

        // Also check CommandDialog.current directly when hasFailureReport is true while pending is kept.
        let nonHidden = CommandDialog.current(
            pending: service.pendingConfirm,
            connected: true,
            isBusy: false,
            stage: .error(description: "confirm failed"),
            lastSuccess: nil,
            lastError: "confirm failed",
            hasFailureReport: true
        )
        XCTAssertEqual(nonHidden?.kind, .error)
    }

    func testReconnectAfterSuccessfulConfirmDoesNotReshowPending() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        var armed = true
        var commands: [String] = []
        service.commandRunner = { _, cmd, _ in
            commands.append(cmd)
            if cmd.contains("safe-confirm") {
                armed = false
                return SSHResult(code: 0, out: "confirmed\n", err: "")
            }
            if cmd.contains("safe-status") {
                return SSHResult(code: 0, out: armed ? "armed=1\nremaining=50\ntitle=wan\n" : "armed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        service.pendingConfirm = PendingChange(titles: ["Настройка интерфейса wan"], deadline: Date().addingTimeInterval(60))
        await service.confirmPending()
        XCTAssertNil(service.pendingConfirm)

        // Simulate re-reading router state on reconnect.
        service.connection = .disconnected
        service.connection = .connected
        let synced = await service.syncPending(attempts: 1)
        XCTAssertTrue(synced)
        XCTAssertNil(service.pendingConfirm)
        XCTAssertNotEqual(service.commandDialog()?.kind, .confirm)
        XCTAssertNotEqual(service.commandDialog()?.kind, .routerWillRevert)
    }

    func testFailedRevertKeepsPendingWithoutReloading() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        var commands: [String] = []
        service.commandRunner = { _, cmd, _ in
            commands.append(cmd)
            if cmd.contains("safe-rollback") {
                return SSHResult(code: 1, out: "", err: "rollback error")
            }
            if cmd.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=45\ntitle=Настройка интерфейса wan\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let id = UUID()
        service.pendingConfirm = PendingChange(id: id, titles: ["Настройка интерфейса wan"], deadline: Date().addingTimeInterval(60))
        await service.revertPending(id: id)

        XCTAssertEqual(service.pendingConfirm?.id, id)
        XCTAssertFalse(commands.contains { $0.contains("leases") })
        XCTAssertEqual(service.commandDialog()?.kind, .error)
        XCTAssertEqual(service.commandDialog()?.message, "rollback error")
    }

    func testGuardedChangeDoesNotShowConfirmWhileSafeStatusDoesNotRespond() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("safe-status") {
                return SSHResult(code: 255, out: "", err: "Connection timed out")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        _ = await service.ifaceSet("wan", params: ["proto": "static"])
        XCTAssertNotEqual(service.connection, .connected)
        XCTAssertEqual(service.commandDialog()?.allowsConfirm, false)
        XCTAssertEqual(service.commandDialog()?.kind, .routerWillRevert)
    }

    func testCoordinatorRecordsCloseAcrossNilGapAndWaitsSwitchGap() {
        var coordinator = CommandAlertCoordinator()
        let t0 = Date(timeIntervalSince1970: 1_000)

        XCTAssertEqual(coordinator.sync(to: .command(.ask), now: t0), .showNow)
        XCTAssertEqual(coordinator.shown, .command(.ask))

        // Transitioning through nil (e.g. ask -> nil -> progress, or ifaceSet progress -> nil -> confirm)
        // must record the closure timestamp so the next alert observes switchGap.
        let t1 = t0.addingTimeInterval(2.0)
        XCTAssertEqual(coordinator.sync(to: nil, now: t1), .cleared(recordedCloseAt: t1))
        XCTAssertNil(coordinator.shown)
        XCTAssertEqual(coordinator.closedAt, t1)

        let t2 = t1.addingTimeInterval(0.05)
        let decision = coordinator.sync(to: .command(.confirm), now: t2)
        guard case .wait(let delay) = decision else {
            return XCTFail("Expected switchGap wait after nil gap, got \(decision)")
        }
        XCTAssertGreaterThan(delay, .milliseconds(450))
        XCTAssertNil(coordinator.shown)

        coordinator.completeWait(for: .command(.confirm), now: t2.addingTimeInterval(0.50))
        XCTAssertEqual(coordinator.shown, .command(.confirm))
    }

    func testCoordinatorProgressToConfirmSkipsSwitchGapInSameSheet() {
        var coordinator = CommandAlertCoordinator()
        let t0 = Date(timeIntervalSince1970: 2_000)

        XCTAssertEqual(coordinator.sync(to: .command(.progress), now: t0), .showNow)
        let t1 = t0.addingTimeInterval(0.10)
        XCTAssertEqual(coordinator.sync(to: .command(.confirm), now: t1), .noop)
        XCTAssertEqual(coordinator.shown, .command(.confirm))
        XCTAssertTrue(
            CommandAlertCoordinator.isInSheetContentTransition(from: .command(.progress), to: .command(.confirm))
        )
        XCTAssertTrue(PresentedAlertKind.command(.confirm).isCommandOverlaySheet)
        XCTAssertTrue(PresentedAlertKind.command(.progress).isCommandOverlaySheet)
    }

    func testCoordinatorRetriesConfirmAndAskWhenSystemDropsAlert() {
        var coordinator = CommandAlertCoordinator()
        let t0 = Date(timeIntervalSince1970: 3_000)

        _ = coordinator.sync(to: .command(.confirm), now: t0)
        let droppedConfirm = coordinator.systemDismissed(stillDesired: .command(.confirm), now: t0.addingTimeInterval(0.4))
        XCTAssertEqual(droppedConfirm.closedKind, .command(.confirm))
        XCTAssertTrue(droppedConfirm.shouldRetry)
        XCTAssertNil(coordinator.shown)

        // When user taps «Понятно» on routerWillRevert, pending remains, so it must not reopen.
        _ = coordinator.sync(to: .command(.routerWillRevert), now: t0.addingTimeInterval(2.0))
        let ackOffline = coordinator.systemDismissed(stillDesired: .command(.routerWillRevert), now: t0.addingTimeInterval(2.5))
        XCTAssertEqual(ackOffline.closedKind, .command(.routerWillRevert))
        XCTAssertFalse(ackOffline.shouldRetry)
    }

    func testSheetAlertScopePausesRootAndTransfersTransitionCooldown() {
        let service = RouterService()
        let sheetID = UUID()

        XCTAssertTrue(service.isAlertScopeActive(nil))
        service.pushAlertScope(sheetID)
        XCTAssertFalse(service.isAlertScopeActive(nil))
        XCTAssertTrue(service.isAlertScopeActive(sheetID))

        service.popAlertScope(sheetID)
        XCTAssertTrue(service.isAlertScopeActive(nil))
        XCTAssertNotNil(service.lastAlertTransitionAt)

        var rootCoordinator = CommandAlertCoordinator()
        let decision = rootCoordinator.sync(
            to: .command(.confirm),
            now: service.lastAlertTransitionAt ?? Date(),
            externalClosedAt: service.lastAlertTransitionAt
        )
        guard case .wait = decision else {
            return XCTFail("Root must wait for sheet dismissal cooldown before showing confirm, got \(decision)")
        }
    }

    func testConfirmAlertIsDeferredWhileSheetClosesAndShownOnceOnRoot() {
        let service = RouterService()
        service.connection = .connected
        let sheetID = UUID()
        service.pendingConfirm = PendingChange(
            id: UUID(),
            titles: ["Настройка интерфейса wan"],
            deadline: Date().addingTimeInterval(90)
        )
        service.pushAlertScope(sheetID)

        // While the sheet is closing with deferConfirm = true, the sheet must not
        // present .confirm, and root is paused by the active sheet scope.
        let sheetDialog = service.commandDialog()
        XCTAssertEqual(sheetDialog?.kind, .confirm)
        let deferConfirm = true
        let sheetDesired: PresentedAlertKind? = (service.isAlertScopeActive(sheetID) && !(deferConfirm && sheetDialog?.kind == .confirm))
            ? .command(.confirm)
            : nil
        let rootDesiredWhileSheetOpen: PresentedAlertKind? = service.isAlertScopeActive(nil)
            ? .command(.confirm)
            : nil
        XCTAssertNil(sheetDesired)
        XCTAssertNil(rootDesiredWhileSheetOpen)

        // Once the sheet disappears and pops its scope, root shows .confirm once.
        service.popAlertScope(sheetID)
        XCTAssertTrue(service.isAlertScopeActive(nil))
        XCTAssertEqual(service.commandDialog()?.kind, .confirm)
    }

    func testConfirmAndOfflineUseCompactSafeApplySheetAndLiveCountdownTicks() async {
        let (service, log) = makeService(pendingAfterArm: true)
        let askTask = Task { @MainActor in
            guard await service.askToApply(description: "Интерфейс wan: новые параметры.") else { return false }
            return await service.ifaceSet("wan", params: ["proto": "dhcp"])
        }
        await waitUntil { service.applyRequest != nil }
        let askDialog = service.commandDialog()!
        XCTAssertEqual(askDialog.kind, .ask)
        XCTAssertFalse(askDialog.usesSafeApplySheet)
        XCTAssertFalse(PresentedAlertKind.command(.ask).isSafeApplySheet)
        XCTAssertFalse(PresentedAlertKind.command(.progress).isSafeApplySheet)
        XCTAssertTrue(PresentedAlertKind.command(.progress).isProgressOrbSheet)
        XCTAssertTrue(PresentedAlertKind.command(.progress).isCommandOverlaySheet)
        XCTAssertTrue(CommandDialog(kind: .progress, title: L("Выполняю…"), message: "x", allowsConfirm: false).usesProgressOrbSheet)
        XCTAssertTrue(CommandDialog(kind: .progress, title: L("Выполняю…"), message: "x", allowsConfirm: false).usesCommandOverlaySheet)
        XCTAssertEqual(OrbSheetMotion.appearSpringDuration, 0.48)
        XCTAssertEqual(OrbSheetMotion.dismissScale, 0.35)
        XCTAssertFalse(PresentedAlertKind.command(.success).isSafeApplySheet)
        XCTAssertFalse(PresentedAlertKind.command(.error).isSafeApplySheet)

        service.answerApply(true, id: askDialog.requestID)
        let ok = await askTask.value
        XCTAssertTrue(ok)
        XCTAssertEqual(log.kinds["iface-set"], .some(.progress))

        // Confirm uses the compact Safe Apply sheet and ticks countdown seconds.
        let t0 = Date()
        let pending = PendingChange(
            id: service.pendingConfirm?.id ?? UUID(),
            titles: ["Настройка интерфейса wan"],
            deadline: t0.addingTimeInterval(42)
        )
        service.pendingConfirm = pending
        let confirmDialog = service.commandDialog(at: t0)!
        XCTAssertEqual(confirmDialog.kind, .confirm)
        XCTAssertTrue(confirmDialog.usesSafeApplySheet)
        XCTAssertTrue(confirmDialog.allowsConfirm)
        XCTAssertTrue(PresentedAlertKind.command(.confirm).isSafeApplySheet)

        let details42 = SafeApplyConfirmSheet.countdownDetails(pending: pending, dialog: confirmDialog, at: t0)
        XCTAssertEqual(details42.titles, ["Настройка интерфейса wan"])
        XCTAssertTrue(details42.statusText.contains("через 42 с."))

        let details10 = SafeApplyConfirmSheet.countdownDetails(pending: pending, dialog: confirmDialog, at: t0.addingTimeInterval(32))
        XCTAssertTrue(details10.statusText.contains("через 10 с."))

        // Confirm transitions through progress -> success alert.
        await service.confirmPending(id: pending.id)
        XCTAssertEqual(log.kinds["safe-confirm"], .some(.progress))
        XCTAssertEqual(service.commandDialog()?.kind, .success)
        XCTAssertFalse(service.commandDialog()?.usesSafeApplySheet ?? true)

        // Offline pending uses routerWillRevert sheet with confirm disabled.
        service.connection = .disconnected
        service.pendingConfirm = pending
        let offlineDialog = service.commandDialog(at: t0)!
        XCTAssertEqual(offlineDialog.kind, .routerWillRevert)
        XCTAssertTrue(offlineDialog.usesSafeApplySheet)
        XCTAssertTrue(PresentedAlertKind.command(.routerWillRevert).isSafeApplySheet)
        XCTAssertFalse(offlineDialog.allowsConfirm)
        let offlineDetails = SafeApplyConfirmSheet.countdownDetails(pending: pending, dialog: offlineDialog, at: t0)
        XCTAssertTrue(offlineDetails.statusText.contains("через 42 с."))
        XCTAssertTrue(offlineDetails.statusText.contains("Подтвердить без связи нельзя"))
    }

    func testOrbSheetMotionMatchesSpec() {
        XCTAssertEqual(OrbSheetMotion.appearDelay, .milliseconds(160))
        XCTAssertEqual(OrbSheetMotion.appearSpringDuration, 0.48)
        XCTAssertEqual(OrbSheetMotion.appearBounce, 0.08)
        XCTAssertEqual(OrbSheetMotion.appearScale, 0.35)
        XCTAssertEqual(OrbSheetMotion.dismissScale, 0.35)
        XCTAssertEqual(OrbSheetMotion.dismissEaseDuration, 0.24)
        XCTAssertEqual(OrbSheetMotion.dismissSettle, .milliseconds(250))
        XCTAssertEqual(OrbSheetMotion.standardDisplaySize, 204)
        XCTAssertEqual(CommandDialog.overlayExitSettleInterval, 0.25)
    }

    func testCoordinatorErrorAndFailureReportAfterProgressIncludeOverlayExitSettle() {
        var coordinator = CommandAlertCoordinator()
        let t0 = Date(timeIntervalSince1970: 4_000)
        XCTAssertEqual(coordinator.sync(to: .command(.progress), now: t0), .showNow)

        // Direct switch .progress -> .error waits both orb exit settle (250ms) and switchGap (550ms).
        let t1 = t0.addingTimeInterval(0.40)
        let directDecision = coordinator.sync(
            to: .command(.error),
            now: t1,
            overlayExitSettle: CommandDialog.overlayExitSettleInterval
        )
        guard case .wait(let directDelay) = directDecision else {
            return XCTFail("Expected wait after progress -> error, got \(directDecision)")
        }
        XCTAssertGreaterThanOrEqual(directDelay, .milliseconds(790))
        XCTAssertNil(coordinator.shown)
        XCTAssertEqual(coordinator.closedAt, t1.addingTimeInterval(0.25))

        // Two-step switch .progress -> nil -> .failureReport preserves the exit settle window across nil.
        coordinator.reset()
        XCTAssertEqual(coordinator.sync(to: .command(.progress), now: t0), .showNow)
        let cleared = coordinator.sync(
            to: nil,
            now: t1,
            overlayExitSettle: CommandDialog.overlayExitSettleInterval
        )
        XCTAssertEqual(cleared, .cleared(recordedCloseAt: t1.addingTimeInterval(0.25)))

        let reportKind = PresentedAlertKind.failureReport(UUID())
        let t2 = t1.addingTimeInterval(0.05)
        let reportDecision = coordinator.sync(to: reportKind, now: t2)
        guard case .wait(let reportDelay) = reportDecision else {
            return XCTFail("Expected wait for failureReport while overlay exits, got \(reportDecision)")
        }
        XCTAssertGreaterThanOrEqual(reportDelay, .milliseconds(740))
        XCTAssertNil(coordinator.shown)

        let t3 = t1.addingTimeInterval(0.80)
        coordinator.completeWait(for: reportKind, now: t3)
        XCTAssertEqual(coordinator.shown, reportKind)
    }

    func testCoordinatorReusesOverlaySheetAcrossAllOverlayTransitions() {
        var coordinator = CommandAlertCoordinator()
        let t0 = Date(timeIntervalSince1970: 5_000)

        XCTAssertEqual(coordinator.sync(to: .command(.progress), now: t0), .showNow)
        XCTAssertEqual(coordinator.sync(to: .command(.confirm), now: t0.addingTimeInterval(0.1)), .noop)
        XCTAssertEqual(coordinator.shown, .command(.confirm))
        // Tapping Continue/Cancel switches confirm -> progress inside the same sheet.
        XCTAssertEqual(coordinator.sync(to: .command(.progress), now: t0.addingTimeInterval(0.2)), .noop)
        XCTAssertEqual(coordinator.shown, .command(.progress))
        XCTAssertEqual(coordinator.sync(to: .command(.routerWillRevert), now: t0.addingTimeInterval(0.3)), .noop)
        XCTAssertEqual(coordinator.shown, .command(.routerWillRevert))
        XCTAssertEqual(coordinator.sync(to: .command(.confirm), now: t0.addingTimeInterval(0.4)), .noop)
        XCTAssertEqual(coordinator.shown, .command(.confirm))

        // If .progress cleared briefly to nil (e.g. deferConfirm) while exit animation is still visible,
        // .confirm adopts the already-open sheet immediately instead of dismissing and reopening.
        _ = coordinator.sync(to: nil, now: t0.addingTimeInterval(1.0), overlayExitSettle: 0.25)
        XCTAssertEqual(
            coordinator.sync(to: .command(.confirm), now: t0.addingTimeInterval(1.05), isOverlayStillPresented: true),
            .showNow
        )
        XCTAssertEqual(coordinator.shown, .command(.confirm))
    }

    func testCoordinatorCapsDroppedPresentationRetriesToPreventInfiniteLoop() {
        var coordinator = CommandAlertCoordinator()
        let t0 = Date(timeIntervalSince1970: 6_000)
        XCTAssertEqual(coordinator.sync(to: .command(.confirm), now: t0), .showNow)

        var now = t0
        for attempt in 1...CommandAlertCoordinator.maxDroppedRetries {
            now = now.addingTimeInterval(0.1)
            let res = coordinator.systemDismissed(stillDesired: .command(.confirm), now: now)
            XCTAssertTrue(res.shouldRetry, "Retry \(attempt) should be allowed")
            now = now.addingTimeInterval(0.6)
            XCTAssertEqual(coordinator.sync(to: .command(.confirm), now: now), .showNow)
        }

        // Next consecutive drop exceeds maxDroppedRetries and stops retrying.
        now = now.addingTimeInterval(0.1)
        let exhausted = coordinator.systemDismissed(stillDesired: .command(.confirm), now: now)
        XCTAssertEqual(exhausted.closedKind, .command(.confirm))
        XCTAssertFalse(exhausted.shouldRetry)

        // Clearing desire resets the retry budget for future presentations.
        _ = coordinator.sync(to: nil, now: now.addingTimeInterval(0.1))
        XCTAssertEqual(coordinator.sync(to: .command(.confirm), now: now.addingTimeInterval(0.7)), .showNow)
        let freshDrop = coordinator.systemDismissed(stillDesired: .command(.confirm), now: now.addingTimeInterval(0.8))
        XCTAssertTrue(freshDrop.shouldRetry)
    }

    func testSheetDismissWaitsForActiveAlertAndOverlayBeforeHandingOffToRoot() {
        let service = RouterService()
        service.connection = .connected
        let sheetScopeID = UUID()
        service.pushAlertScope(sheetScopeID)
        XCTAssertFalse(service.isAlertScopeActive(nil))
        XCTAssertTrue(service.isAlertScopeActive(sheetScopeID))

        var sheetCoordinator = CommandAlertCoordinator()
        let t0 = Date(timeIntervalSince1970: 7_000)
        XCTAssertEqual(sheetCoordinator.sync(to: .command(.progress), now: t0), .showNow)

        // Sheet initiates close while .progress overlay is active:
        // coordinator clears shown with overlayExitSettle, and dismissWaitDuration waits 250ms + 550ms.
        let t1 = t0.addingTimeInterval(0.5)
        _ = sheetCoordinator.sync(to: nil, now: t1, overlayExitSettle: CommandDialog.overlayExitSettleInterval)
        XCTAssertNil(sheetCoordinator.shown)
        guard let waitAtStart = sheetCoordinator.dismissWaitDuration(now: t1, isExitingOverlay: true) else {
            return XCTFail("Sheet must not dismiss while overlay exit animation is running")
        }
        XCTAssertGreaterThanOrEqual(waitAtStart, .milliseconds(790))

        // After orb exit finishes (300ms elapsed), UIKit sheet dismissal still needs remaining switchGap.
        let t2 = t1.addingTimeInterval(0.30)
        guard let waitMidDismiss = sheetCoordinator.dismissWaitDuration(now: t2, isExitingOverlay: false) else {
            return XCTFail("Sheet must wait for remaining switchGap before dismissing self")
        }
        XCTAssertGreaterThanOrEqual(waitMidDismiss, .milliseconds(490))

        // After 800ms total, the sheet may safely dismiss.
        XCTAssertNil(sheetCoordinator.dismissWaitDuration(now: t1.addingTimeInterval(0.80), isExitingOverlay: false))

        // Even while exiting overlay is flagged, dismissWaitDuration never returns nil.
        XCTAssertNotNil(sheetCoordinator.dismissWaitDuration(now: t1.addingTimeInterval(1.0), isExitingOverlay: true))

        // Once the sheet disappears, it pops its scope and root waits switchGap before showing .success.
        let popTime = Date()
        service.popAlertScope(sheetScopeID)
        XCTAssertTrue(service.isAlertScopeActive(nil))
        var rootCoordinator = CommandAlertCoordinator()
        let rootDecision = rootCoordinator.sync(
            to: .command(.success),
            now: popTime,
            externalClosedAt: service.lastAlertTransitionAt
        )
        guard case .wait = rootDecision else {
            return XCTFail("Root must wait switchGap after sheet popAlertScope, got \(rootDecision)")
        }

        // Also verify direct .alert (.success) dismiss wait before host sheet closes.
        var alertSheetCoordinator = CommandAlertCoordinator()
        XCTAssertEqual(alertSheetCoordinator.sync(to: .command(.success), now: t0), .showNow)
        _ = alertSheetCoordinator.sync(to: nil, now: t1)
        XCTAssertNotNil(alertSheetCoordinator.dismissWaitDuration(now: t1))
        XCTAssertNil(alertSheetCoordinator.dismissWaitDuration(now: t1.addingTimeInterval(0.56)))
    }

    func testRepeatedInterfaceCreateCyclesResetScopeAndHandleFailureThenSuccess() {
        let service = RouterService()
        service.connection = .connected
        var rootCoordinator = CommandAlertCoordinator()

        // Cycle 1: PPTP interface creation fails during progress -> failureReport -> user cancels sheet.
        let scope1 = UUID()
        service.pushAlertScope(scope1)
        XCTAssertTrue(service.isAlertScopeActive(scope1))
        XCTAssertFalse(service.isAlertScopeActive(nil))

        var sheet1 = CommandAlertCoordinator()
        let t0 = Date(timeIntervalSince1970: 8_000)
        XCTAssertEqual(sheet1.sync(to: .command(.progress), now: t0), .showNow)

        let reportKind = PresentedAlertKind.failureReport(UUID())
        let t1 = t0.addingTimeInterval(0.45)
        guard case .wait(let errDelay) = sheet1.sync(
            to: reportKind,
            now: t1,
            overlayExitSettle: CommandDialog.overlayExitSettleInterval
        ) else {
            return XCTFail("Expected wait before failureReport after progress")
        }
        XCTAssertGreaterThanOrEqual(errDelay, .milliseconds(790))
        sheet1.completeWait(for: reportKind, now: t1.addingTimeInterval(0.80))
        XCTAssertEqual(sheet1.shown, reportKind)

        // Sheet dismisses while failureReport alert was just closed.
        let t2 = t1.addingTimeInterval(1.20)
        _ = sheet1.sync(to: nil, now: t2)
        XCTAssertNotNil(sheet1.dismissWaitDuration(now: t2))
        XCTAssertNil(sheet1.dismissWaitDuration(now: t2.addingTimeInterval(0.60)))
        sheet1.reset()
        service.popAlertScope(scope1)
        XCTAssertTrue(service.isAlertScopeActive(nil))

        // Cycle 2: User re-opens create sheet for L2TP -> progress -> confirm -> progress -> confirm done -> dismiss -> root success.
        let scope2 = UUID()
        service.pushAlertScope(scope2)
        XCTAssertTrue(service.isAlertScopeActive(scope2))
        XCTAssertFalse(service.isAlertScopeActive(nil))

        var sheet2 = CommandAlertCoordinator()
        let t3 = t2.addingTimeInterval(2.0)
        XCTAssertEqual(sheet2.sync(to: .command(.progress), now: t3), .showNow)
        // deferConfirm briefly drops desired to nil while orb exits, then confirm reuses the open sheet.
        _ = sheet2.sync(to: nil, now: t3.addingTimeInterval(0.4), overlayExitSettle: CommandDialog.overlayExitSettleInterval)
        XCTAssertEqual(
            sheet2.sync(to: .command(.confirm), now: t3.addingTimeInterval(0.45), isOverlayStillPresented: true),
            .showNow
        )
        // User taps Continue -> confirm transitions to progress inside the same sheet.
        XCTAssertEqual(sheet2.sync(to: .command(.progress), now: t3.addingTimeInterval(1.5)), .noop)
        XCTAssertEqual(sheet2.shown, .command(.progress))

        // pendingConfirm clears -> sheet requests dismiss instead of presenting .success mid-dismiss.
        let t4 = t3.addingTimeInterval(2.0)
        _ = sheet2.sync(to: nil, now: t4, overlayExitSettle: CommandDialog.overlayExitSettleInterval)
        XCTAssertNotNil(sheet2.dismissWaitDuration(now: t4, isExitingOverlay: true))
        XCTAssertNil(sheet2.dismissWaitDuration(now: t4.addingTimeInterval(0.80), isExitingOverlay: false))
        sheet2.reset()
        service.popAlertScope(scope2)
        XCTAssertTrue(service.alertScopes.isEmpty)
        XCTAssertTrue(service.isAlertScopeActive(nil))

        // Root picks up .success after popAlertScope cooldown.
        let popNow = service.lastAlertTransitionAt ?? Date()
        guard case .wait = rootCoordinator.sync(to: .command(.success), now: popNow, externalClosedAt: service.lastAlertTransitionAt) else {
            return XCTFail("Root must wait switchGap after sheet2 pops")
        }
        rootCoordinator.completeWait(for: .command(.success), now: popNow.addingTimeInterval(0.60))
        XCTAssertEqual(rootCoordinator.shown, .command(.success))
    }

    private func makeRouteListService() -> (RouterService, RouterLog) {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.routingZoneFiles = [RoutingZoneFile(name: "ru-aggregated.zone", target: "direct", count: 2, active: true)]
        service.routingNameFiles = [RoutingNameFile(name: "svc-telegram", target: "vpn", count: 2, active: true)]
        let log = RouterLog()
        service.commandRunner = { _, command, _ in
            await MainActor.run {
                log.commands.append(command)
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=90\ntitle=Список\n", err: "")
            }
            if command.contains("zone-put") || command.contains("name-put") || command.contains("zone-del") || command.contains("name-del") {
                return SSHResult(code: 0, out: "ok 2\n", err: "")
            }
            if command.contains("domains") {
                return SSHResult(code: 0, out: "", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        return (service, log)
    }

    func testInstallCatalogListLeavesConfirmDialogAvailable() async {
        let (service, log) = makeRouteListService()
        let item = RouteCatalog.Item(
            id: "prefixes:de-aggregated.zone",
            title: "de-aggregated.zone",
            fileName: "de-aggregated.zone",
            group: .prefixes,
            resources: [URL(string: "https://example.com/de-aggregated.zone")!]
        )

        let ok = await RouteCatalog.$fetchOverride.withValue({ _, onProgress in
            onProgress?(0.5)
            onProgress?(1.0)
            return "1.0.0.0/24\n2.0.0.0/24\n"
        }) {
            await service.installCatalogList(item, target: "direct")
        }

        XCTAssertTrue(ok)
        XCTAssertTrue(log.sent("safe-arm 90 rules"))
        XCTAssertTrue(log.sent("zone-put"))
        XCTAssertFalse(log.sent("safe-rollback"))
        XCTAssertNotNil(service.pendingConfirm)
        XCTAssertEqual(service.commandDialog()?.kind, .confirm)
    }

    func testSaveRouteListLeavesConfirmDialogAvailable() async {
        let (service, log) = makeRouteListService()

        let ok = await service.saveRouteList(
            name: "ru-aggregated.zone",
            target: "vpn",
            lines: ["5.1.0.0/16", "9.0.0.0/8"]
        )

        XCTAssertTrue(ok)
        XCTAssertTrue(log.sent("safe-arm 90 rules"))
        XCTAssertTrue(log.sent("zone-put"))
        XCTAssertFalse(log.sent("safe-rollback"))
        XCTAssertNotNil(service.pendingConfirm)
        XCTAssertEqual(service.commandDialog()?.kind, .confirm)
    }

    func testDeleteRouteListLeavesConfirmDialogAvailable() async {
        let (service, log) = makeRouteListService()

        let ok = await service.deleteRouteList(name: "ru-aggregated.zone")

        XCTAssertTrue(ok)
        XCTAssertTrue(log.sent("safe-arm 90 rules"))
        XCTAssertTrue(log.sent("zone-del"))
        XCTAssertFalse(log.sent("safe-rollback"))
        XCTAssertNotNil(service.pendingConfirm)
        XCTAssertEqual(service.commandDialog()?.kind, .confirm)
    }

    func testClosingSheetScopeDoesNotTriggerRollback() async {
        let (service, log) = makeRouteListService()
        let sheetScopeID = UUID()
        service.pushAlertScope(sheetScopeID)
        XCTAssertFalse(service.isAlertScopeActive(nil))

        // Sheet dismisses without submitting or after handing off to root.
        service.popAlertScope(sheetScopeID)
        XCTAssertTrue(service.isAlertScopeActive(nil))

        let ok = await service.saveRouteList(
            name: "ru-aggregated.zone",
            target: "direct",
            lines: ["5.1.0.0/16"]
        )
        XCTAssertTrue(ok)
        XCTAssertFalse(log.sent("safe-rollback"), "Sheet dismissal must never trigger safe-rollback")
        XCTAssertEqual(service.commandDialog()?.kind, .confirm)
    }

    func testMissingNftsetShowsInstallPromptWithoutFailureReport() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        let log = RouterLog()
        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("name-put") {
                return SSHResult(code: 1, out: "", err: "dnsmasq does not support nftset; install dnsmasq-full\n")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let item = RouteCatalog.Item(
            id: "services:svc-vk",
            title: "VK",
            fileName: "svc-vk",
            group: .services,
            resources: [URL(string: "https://example.com/vk.lst")!]
        )
        let ok = await RouteCatalog.$fetchOverride.withValue({ _, _ in "vk.com\n" }) {
            await service.installCatalogList(item, target: "direct")
        }

        XCTAssertFalse(ok)
        XCTAssertNil(service.pendingActionFailure, "Missing dnsmasq-full must never show «Создать отчёт»")
        XCTAssertNil(service.lastError)
        XCTAssertEqual(service.dnsmasqSupportsNftset, false)
        XCTAssertNotNil(service.dnsmasqInstallPrompt, "Must ask user whether to install dnsmasq-full")
        XCTAssertFalse(log.sent("dnsmasq-install"), "Must never install automatically without tapping «Установить»")
        XCTAssertTrue(log.sent("safe-rollback"), "Failed list apply rolls back armed snapshot")

        // Tapping «Отмена» dismisses the prompt without installing anything.
        service.answerDnsmasqFullInstall(false, id: service.dnsmasqInstallPrompt?.id)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(service.dnsmasqInstallPrompt)
        XCTAssertFalse(log.sent("dnsmasq-install"))
    }

    func testDnsmasqInstallRunsOnlyOnTapAndRetriesPendingList() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        let log = RouterLog()
        var nftsetInstalled = false
        var safeArmed = false

        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("safe-arm") {
                safeArmed = true
                return SSHResult(code: 0, out: "remaining=90\n", err: "")
            }
            if command.contains("safe-confirm") {
                safeArmed = false
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("safe-rollback") {
                safeArmed = false
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: safeArmed ? "armed=1\nremaining=90\ntitle=Список\n" : "armed=0\n", err: "")
            }
            if command.contains("dnsmasq-install") {
                if command.contains("verify") {
                    nftsetInstalled = true
                    return SSHResult(code: 0, out: "ok step=verify running=1 enabled=1 nftset=1\n", err: "")
                }
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("name-put") {
                if !nftsetInstalled {
                    return SSHResult(code: 1, out: "", err: "dnsmasq does not support nftset; install dnsmasq-full\n")
                }
                return SSHResult(code: 0, out: "ok name=svc-vk count=1\n", err: "")
            }
            if command.contains("domains") {
                return SSHResult(code: 0, out: nftsetInstalled ? "dnsmasq_nftset=1\n" : "dnsmasq_nftset=0\n", err: "")
            }
            if command.contains("pkg-status") {
                return SSHResult(code: 0, out: "manager=opkg\npkg:dnsmasq-full|1|2.90\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let item = RouteCatalog.Item(
            id: "services:svc-vk",
            title: "VK",
            fileName: "svc-vk",
            group: .services,
            resources: [URL(string: "https://example.com/vk.lst")!]
        )

        // Wrap both initial attempt and retry with fetchOverride.
        await RouteCatalog.$fetchOverride.withValue({ _, _ in "vk.com\n" }) {
            let initialOK = await service.installCatalogList(item, target: "direct")
            XCTAssertFalse(initialOK)
            guard let prompt = service.dnsmasqInstallPrompt else {
                return XCTFail("Expected dnsmasq-full prompt")
            }

            // Explicit user tap on «Установить» runs 4 steps and reaches Safe Apply confirmation.
            service.answerDnsmasqFullInstall(true, id: prompt.id)
            await waitUntil { service.pendingConfirm != nil && !service.isBusy }

            XCTAssertTrue(log.sent("dnsmasq-install 'check'") || log.sent("dnsmasq-install check"))
            XCTAssertTrue(log.sent("dnsmasq-install 'download'") || log.sent("dnsmasq-install download"))
            XCTAssertTrue(log.sent("dnsmasq-install 'swap'") || log.sent("dnsmasq-install swap"))
            XCTAssertTrue(log.sent("dnsmasq-install 'verify'") || log.sent("dnsmasq-install verify"))
            XCTAssertEqual(service.dnsmasqSupportsNftset, true)
            XCTAssertEqual(service.commandDialog()?.kind, .confirm)

            // Confirming Safe Apply automatically retries the pending list apply!
            let namePutCountBefore = log.commands.filter { $0.contains("name-put") }.count
            await service.confirmPending(id: service.pendingConfirm?.id)
            let namePutCountAfter = log.commands.filter { $0.contains("name-put") }.count
            XCTAssertEqual(namePutCountAfter, namePutCountBefore + 1, "Pending domain list must be retried automatically after confirming dnsmasq-full")
            XCTAssertNotNil(service.pendingConfirm, "Retried list apply reaches Safe Apply confirm")
        }
    }

    func testDnsmasqInstallVerifyFailureReportsStepAndKeepsNftsetFalse() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.dnsmasqSupportsNftset = false
        let log = RouterLog()

        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("dnsmasq-install") && command.contains("verify") {
                return SSHResult(code: 1, out: "", err: "step=verify: installed dnsmasq does not support nftset\n")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let ok = await service.installDnsmasqFull()
        XCTAssertFalse(ok)
        XCTAssertEqual(service.dnsmasqSupportsNftset, false)
        XCTAssertTrue(log.sent("safe-rollback"))
        XCTAssertNotNil(service.pendingActionFailure)
        XCTAssertTrue(service.lastError?.contains("Шаг 4") == true, "Must report the failed step, got: \(service.lastError ?? "nil")")
    }

    func testDnsmasqInstallTransientDownloadErrorRollsBackAndDoesNotShowSuccess() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.dnsmasqSupportsNftset = false
        let log = RouterLog()

        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("dnsmasq-install") && command.contains("download") {
                return SSHResult(code: 1, out: "", err: "Operation timed out\n")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let ok = await service.installDnsmasqFull()
        XCTAssertFalse(ok)
        XCTAssertNil(service.pendingConfirm, "Aborted download must not enter Safe Apply confirmation")
        XCTAssertNil(service.lastSuccess, "Aborted download must never show Готово")
        XCTAssertEqual(service.dnsmasqSupportsNftset, false)
        XCTAssertTrue(log.sent("safe-rollback"))
        XCTAssertFalse(log.sent("safe-confirm"))
        XCTAssertTrue(service.lastError?.contains("Шаг 2") == true, "Expected step 2 error, got: \(service.lastError ?? "nil")")
    }

    func testDnsmasqInstallRequiresVerifyOutputWithRunningAndEnabled() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.dnsmasqSupportsNftset = false
        let log = RouterLog()

        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("dnsmasq-install") && command.contains("verify") {
                return SSHResult(code: 0, out: "ok step=verify nftset=1\n", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let ok = await service.installDnsmasqFull()
        XCTAssertFalse(ok)
        XCTAssertNil(service.pendingConfirm)
        XCTAssertNil(service.lastSuccess)
        XCTAssertEqual(service.dnsmasqSupportsNftset, false)
        XCTAssertTrue(log.sent("safe-rollback"))
        XCTAssertTrue(service.lastError?.contains("Шаг 4") == true, "Expected step 4 error, got: \(service.lastError ?? "nil")")
    }

    func testDnsmasqInstallEarlyExitsWhenAlreadySupportedOnCheck() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.dnsmasqSupportsNftset = false
        let log = RouterLog()

        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("dnsmasq-install") && command.contains("check") {
                return SSHResult(code: 0, out: "ok already_supported=1 running=1 enabled=1\n", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=90\ntitle=Пакет dnsmasq-full\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let ok = await service.installDnsmasqFull()
        XCTAssertTrue(ok)
        XCTAssertEqual(service.dnsmasqSupportsNftset, true)
        XCTAssertTrue(log.sent("dnsmasq-install 'check'") || log.sent("dnsmasq-install check"))
        XCTAssertFalse(log.sent("download"))
        XCTAssertFalse(log.sent("swap"))
        XCTAssertFalse(log.sent("verify"))
    }

    func testDnsmasqInstallRetriesSaveDomainListsAfterConfirm() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        let log = RouterLog()
        var nftsetInstalled = false
        var safeArmed = false

        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("safe-arm") {
                safeArmed = true
                return SSHResult(code: 0, out: "remaining=90\n", err: "")
            }
            if command.contains("safe-confirm") {
                safeArmed = false
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("safe-rollback") {
                safeArmed = false
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: safeArmed ? "armed=1\nremaining=90\ntitle=Список\n" : "armed=0\n", err: "")
            }
            if command.contains("dnsmasq-install") {
                if command.contains("verify") {
                    nftsetInstalled = true
                    return SSHResult(code: 0, out: "ok step=verify running=1 enabled=1 nftset=1\n", err: "")
                }
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("set-domains") {
                if !nftsetInstalled {
                    return SSHResult(code: 1, out: "", err: "dnsmasq does not support nftset; install dnsmasq-full\n")
                }
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("domains") {
                return SSHResult(code: 0, out: nftsetInstalled ? "dnsmasq_nftset=1\n" : "dnsmasq_nftset=0\n", err: "")
            }
            if command.contains("pkg-status") {
                return SSHResult(code: 0, out: "manager=opkg\npkg:dnsmasq-full|1|2.90\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let initialOK = await service.saveDomainLists(direct: ["example.ru"], vpn: ["youtube.com"])
        XCTAssertFalse(initialOK)
        guard let prompt = service.dnsmasqInstallPrompt else {
            return XCTFail("Expected dnsmasq-full prompt")
        }

        service.answerDnsmasqFullInstall(true, id: prompt.id)
        await waitUntil { service.pendingConfirm != nil && !service.isBusy }
        XCTAssertEqual(service.dnsmasqSupportsNftset, true)

        let setDomainsBefore = log.commands.filter { $0.contains("set-domains") }.count
        await service.confirmPending(id: service.pendingConfirm?.id)
        let setDomainsAfter = log.commands.filter { $0.contains("set-domains") }.count
        XCTAssertEqual(setDomainsAfter, setDomainsBefore + 1, "Pending saveDomainLists must be retried after confirming dnsmasq-full")
        XCTAssertEqual(service.domains, ["example.ru"])
        XCTAssertEqual(service.vpnDomains, ["youtube.com"])
    }

    func testInstallPackagesFiltersAllowlistHandlesFailureAndUpdatesReports() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        let log = RouterLog()

        // 1. Disallowed-only list does not call helper
        let rejectedOnly = await service.installPackages(["evil-pkg"])
        XCTAssertFalse(rejectedOnly)
        XCTAssertTrue(log.commands.isEmpty)

        // 2. Allowlisted packages pass, missing "ok " fails
        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("pkg-add") {
                return SSHResult(code: 0, out: "done without confirmation\n", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let noOk = await service.installPackages(["xl2tpd", "not-allowed"])
        XCTAssertFalse(noOk)
        let pkgAddCmd = try? XCTUnwrap(log.commands.first { $0.contains("pkg-add") })
        XCTAssertTrue(pkgAddCmd?.contains("xl2tpd") == true)
        XCTAssertFalse(pkgAddCmd?.contains("not-allowed") == true)

        // 3. Valid "ok " refreshes packageReports
        log.commands.removeAll()
        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("pkg-add") {
                return SSHResult(code: 0, out: "ok packages=xl2tpd\n", err: "")
            }
            if command.contains("pkg-status") {
                return SSHResult(code: 0, out: "manager=opkg\npkg:xl2tpd|1|1.3.18\n", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let ok = await service.installPackages(["xl2tpd"])
        XCTAssertTrue(ok)
        XCTAssertEqual(service.packageManager, "opkg")
        XCTAssertEqual(service.packageReports.first(where: { $0.name == "xl2tpd" })?.installed, true)
    }
}
