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
    }
}
