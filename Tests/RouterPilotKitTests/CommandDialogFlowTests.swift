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
        XCTAssertEqual(dialog?.title, "Нет связи с роутером")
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
}
