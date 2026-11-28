import XCTest
@testable import RouterPilotKit

final class InterfaceStateFileTests: XCTestCase {
    private func line(_ name: String, _ ts: Int, _ proto: String, zone: String) -> String {
        [
            "name=\(name)", "ts=\(ts)", "proto=\(proto)", "enabled=1",
            "ipaddr=", "netmask=", "gateway=", "broadcast=", "dns=",
            "zone=\(zone)", "mtu=", "metric=", "macaddr=", "mssfix=",
            "reqprefix=", "ip6addr=", "ip6gw=", "ip6prefix=", "username="
        ].joined(separator: "\t")
    }

    func testParseKeepsEveryPortAndItsTimestamp() {
        let text = line("wan", 111, "dhcp", zone: "wan") + "\n" + line("lan", 222, "static", zone: "lan") + "\n"
        let rows = InterfaceStateFile.parse(text)
        XCTAssertEqual(rows.map(\.name), ["wan", "lan"])
        XCTAssertEqual(rows.map(\.timestamp), [111, 222])
        XCTAssertEqual(rows[0].proto, "dhcp")
        XCTAssertEqual(rows[1].proto, "static")
    }

    func testMatchIgnoresTimestampAndSeesProtocol() {
        let file = InterfaceStateFile.parseLine(line("wan", 111, "dhcp", zone: "wan"))
        let liveSame = InterfaceStateFile.parseLine(line("wan", 999, "dhcp", zone: "wan"))
        let liveStatic = InterfaceStateFile.parseLine(line("wan", 999, "static", zone: "wan"))
        XCTAssertEqual(file?.matches(liveSame!), true)
        XCTAssertEqual(file?.matches(liveStatic!), false)
    }

    func testRewriteBodyNamesNoSecondPortAndNoPassword() {
        let row = InterfaceStateFile.parseLine(line("lan", 1, "static", zone: "lan"))!
        let body = row.stdinBody()
        let keys = body.split(whereSeparator: \.isNewline).map { line in
            String(line.split(separator: "=", maxSplits: 1).first ?? "")
        }
        XCTAssertFalse(keys.contains("name"), "The port is a command argument, not a name= field")
        XCTAssertTrue(keys.contains("username"))
        XCTAssertFalse(body.contains("password="))
        XCTAssertFalse(body.contains("wan"))
        XCTAssertTrue(body.contains("proto=static"))
        XCTAssertFalse(InterfaceStateRow.isOnePort("wan lan"))
        XCTAssertFalse(InterfaceStateRow.isOnePort("wan\nlan"))
        XCTAssertTrue(InterfaceStateRow.isOnePort("wan6"))
    }

    func testMissingTimestampStaysStale() {
        let unlabeled = InterfaceStateFile.parseLine(line("lan", 0, "static", zone: "lan"))
        XCTAssertNil(unlabeled?.confirmedAt)
        let missing = InterfaceStateFile.parseLine("name=lan\tproto=static\tzone=lan")
        XCTAssertEqual(missing?.timestamp, 0)
        XCTAssertNil(missing?.confirmedAt)
        let labeled = InterfaceStateFile.parseLine(line("lan", 222, "static", zone: "lan"))
        XCTAssertEqual(labeled?.confirmedAt, Date(timeIntervalSince1970: 222))
    }

    func testEditorSeedUsesLiveProtocol() {
        let live = InterfaceStateFile.parseLine(line("wan", 0, "static", zone: "wan"))!
        XCTAssertEqual(InterfaceEditorSeed(live: live).proto, "static")
        let dhcp = InterfaceStateFile.parseLine(line("wan6", 0, "dhcpv6", zone: "wan"))!
        XCTAssertEqual(InterfaceEditorSeed(live: dhcp).proto, "dhcpv6")
    }

    @MainActor
    func testApplySendsEditAndSkipsRewriteWhenTheFileAlreadyMatches() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        XCTAssertGreaterThanOrEqual(RouterService().interfaceApplyProgressHold, 3)
        XCTAssertLessThanOrEqual(RouterService().interfaceApplyProgressHold, 5)
        var commands: [(String, String)] = []
        service.commandRunner = { _, command, stdin in
            let text = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            commands.append((command, text))
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            if command.contains("iface-live") {
                return SSHResult(code: 0, out: self.line("lan", 0, "static", zone: "lan") + "\n", err: "")
            }
            if command.contains("iface-set") {
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("iface-state") {
                return SSHResult(code: 0, out: self.line("wan", 111, "dhcp", zone: "wan") + "\n" + self.line("lan", 5, "static", zone: "lan") + "\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let ok = await service.ifaceSet("lan", params: ["proto": "static", "password": "secret"])
        XCTAssertTrue(ok)
        XCTAssertEqual(service.interfaceApplyMark(for: "lan"), .ready)
        XCTAssertNil(service.lastSuccess, "«Готово» is the port mark, not a dialog before the live port matches")
        XCTAssertNotEqual(service.commandDialog()?.kind, .success)
        let apply = commands.first { $0.0.contains("iface-set") }
        XCTAssertTrue(apply?.0.contains("iface-set lan") == true)
        XCTAssertFalse(apply?.0.contains("iface-state") == true, "The apply command does not rewrite before comparing")
        XCTAssertTrue(apply?.0.contains("PILOT_SKIP_RELOAD=1") == true)
        XCTAssertFalse(apply?.0.contains("while ") == true, "The progress dialog does not wait on network reload")
        XCTAssertFalse(apply?.0.contains("sleep ") == true)
        XCTAssertFalse(apply?.0.contains("|| true") == true)
        XCTAssertFalse(apply?.0.contains("wan") == true)
        XCTAssertTrue(apply?.1.contains("proto=static") == true)
        XCTAssertTrue(apply?.1.contains("password=secret") == true)
        XCTAssertFalse(apply?.0.contains("secret") == true)
        let rewrite = commands.filter { $0.0.contains("iface-state") && $0.0.contains("192.168.1.1") }
        XCTAssertTrue(rewrite.isEmpty, "A matching file is not rewritten")
    }

    @MainActor
    func testWrongFileShowsLivePortAndRewritesOnce() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var status = RouterStatus()
        let wan = NetworkInterfaceInfo(name: "wan", isUp: true, proto: "dhcp", zone: "wan")
        var staleWAN = wan
        staleWAN.isStale = false
        status.interfaces = [
            staleWAN,
            NetworkInterfaceInfo(name: "lan", isUp: true, proto: "dhcp", ipAddress: "192.168.1.1", zone: "lan")
        ]
        service.status = status
        final class Log: @unchecked Sendable {
            var commands: [(String, String)] = []
        }
        let log = Log()
        service.commandRunner = { _, command, stdin in
            let text = stdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            log.commands.append((command, text))
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            if command.contains("iface-live") {
                return SSHResult(code: 0, out: self.line("lan", 0, "static", zone: "lan") + "\n", err: "")
            }
            if command.contains("iface-set") {
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("iface-state 192.168.1.1") {
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("iface-state") {
                return SSHResult(code: 0, out: self.line("wan", 111, "dhcp", zone: "wan") + "\n" + self.line("lan", 5, "dhcp", zone: "lan") + "\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let ok = await service.ifaceSet("lan", params: ["proto": "static"])
        XCTAssertTrue(ok)
        XCTAssertFalse(service.isBusy)
        XCTAssertNotEqual(service.commandDialog()?.kind, .progress)
        XCTAssertNotEqual(service.commandDialog()?.kind, .success)
        XCTAssertNil(service.lastSuccess)
        XCTAssertEqual(service.interfaceApplyMark(for: "lan"), .ready)
        XCTAssertFalse(service.interfaceEditIsLocked("lan"))
        XCTAssertEqual(service.status?.interfaces.first { $0.name == "lan" }?.proto, "static")
        let keptWAN = service.status?.interfaces.first { $0.name == "wan" }
        XCTAssertEqual(keptWAN?.proto, "dhcp")
        XCTAssertEqual(keptWAN?.isStale, false)

        for _ in 0..<20 where !log.commands.contains(where: { $0.0.contains("iface-state 192.168.1.1 lan") && !$0.0.contains("iface-set") }) {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(20))
        }
        let rewrites = log.commands.filter { $0.0.contains("iface-state 192.168.1.1 lan") && !$0.0.contains("iface-set") }
        XCTAssertEqual(rewrites.count, 1)
        XCTAssertTrue(rewrites[0].0.contains("iface-state 192.168.1.1 lan"))
        XCTAssertFalse(rewrites[0].0.contains("wan"))
        XCTAssertTrue(rewrites[0].1.contains("proto=static"))
        let keys = rewrites[0].1.split(whereSeparator: \.isNewline).map { line in
            String(line.split(separator: "=", maxSplits: 1).first ?? "")
        }
        XCTAssertFalse(keys.contains("name"), "The port is named by the command. username= is a field, not a second port.")
        XCTAssertTrue(keys.contains("username"))
        XCTAssertFalse(rewrites[0].1.contains("wan"))
    }

    @MainActor
    func testSSHDropClearsProgressAndDoesNotRewrite() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var status = RouterStatus()
        status.interfaces = [
            NetworkInterfaceInfo(name: "wan", isUp: true, proto: "dhcp", zone: "wan"),
            NetworkInterfaceInfo(name: "lan", isUp: true, proto: "static", zone: "lan")
        ]
        service.status = status
        var commands: [String] = []
        service.commandRunner = { _, command, _ in
            commands.append(command)
            if command.contains("iface-set") {
                return SSHResult(code: 255, out: "", err: "Connection timed out")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let ok = await service.ifaceSet("lan", params: ["proto": "dhcp"])
        XCTAssertFalse(ok)
        XCTAssertFalse(service.isBusy)
        XCTAssertNotEqual(service.commandDialog()?.kind, .progress)
        if case .connected = service.connection {
            XCTFail("A dropped apply must leave the session")
        }
        XCTAssertNil(service.interfaceLiveCorrection)
        XCTAssertNil(service.interfaceApplyMark(for: "lan"), "A dropped session is not a spinner and not «Готово»")
        XCTAssertNotEqual(service.commandDialog()?.kind, .success)
        XCTAssertNil(service.lastSuccess)
        XCTAssertFalse(commands.contains { $0.contains("iface-state 192.168.1.1") && !$0.contains("iface-set") })
        XCTAssertEqual(service.status?.interfaces.map(\.name), ["wan", "lan"])
        XCTAssertEqual(service.status?.interfaces.first { $0.name == "wan" }?.proto, "dhcp")
    }

    func testSentFieldsMatchIgnoringPassword() {
        let live = InterfaceStateFile.parseLine(line("lan", 9, "pppoe", zone: "wan"))!
        XCTAssertTrue(live.matchesSent(["proto": "pppoe", "password": "secret"]))
        XCTAssertFalse(live.matchesSent(["proto": "static"]))
        XCTAssertFalse(InterfaceEditView.sessionCarryMessage.contains("VPN"))
    }

    @MainActor
    func testSessionPortIsNotSent() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        var status = RouterStatus()
        status.interfaces = [
            NetworkInterfaceInfo(
                name: "lan",
                isUp: true,
                proto: "static",
                zone: "lan",
                protection: InterfaceProtection(isActiveSession: true, canDown: false, canDelete: false)
            )
        ]
        service.status = status
        var commands: [String] = []
        service.commandRunner = { _, command, _ in
            commands.append(command)
            return SSHResult(code: 0, out: "", err: "")
        }
        let ok = await service.ifaceSet("lan", params: ["proto": "dhcp"])
        XCTAssertFalse(ok)
        XCTAssertTrue(service.interfaceCarriesSession("lan"))
        XCTAssertTrue(commands.isEmpty, "Apply does not send for the SSH session port")
        XCTAssertNil(service.interfaceApplyMark(for: "lan"))
        XCTAssertNil(service.pendingConfirm)
    }

    @MainActor
    func testSpinnerStaysUntilLiveMatchesThenBlocksReopen() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        final class Gate: @unchecked Sendable {
            var proto = "dhcp"
        }
        let gate = Gate()
        service.commandRunner = { _, command, _ in
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=30\ntitle=Настройка интерфейса lan\n", err: "")
            }
            let row = self.line("lan", 1, gate.proto, zone: "lan") + "\n"
            if command.contains("iface-live") || (command.contains("iface-state") && !command.contains("192.168.1.1")) {
                return SSHResult(code: 0, out: row, err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let task = Task { @MainActor in
            await service.ifaceSet("lan", params: ["proto": "static"])
        }
        for _ in 0..<50 where service.interfaceApplyMark(for: "lan") != .spinning {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(service.interfaceApplyMark(for: "lan"), .spinning)
        XCTAssertTrue(service.interfaceEditIsLocked("lan"))
        XCTAssertFalse(service.isBusy, "«Выполняю…» has closed")
        XCTAssertNotEqual(service.commandDialog()?.kind, .success)
        XCTAssertNil(service.lastSuccess)
        gate.proto = "static"
        let ok = await task.value
        XCTAssertTrue(ok)
        for _ in 0..<40 where service.interfaceApplyMark(for: "lan") != .ready {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(service.interfaceApplyMark(for: "lan"), .ready)
        XCTAssertFalse(service.interfaceEditIsLocked("lan"))
        XCTAssertNil(service.lastSuccess)
    }

    @MainActor
    func testUnconfirmedPortBecomesTheWaitErrorInsideTheSafeApplyWindow() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var commands: [String] = []
        service.commandRunner = { _, command, _ in
            commands.append(command)
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=3\ntitle=Настройка интерфейса lan\n", err: "")
            }
            if command.contains("iface-live") || command.contains("iface-state") {
                return SSHResult(code: 0, out: self.line("lan", 1, "dhcp", zone: "lan") + "\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }
        let ok = await service.ifaceSet("lan", params: ["proto": "static"])
        XCTAssertTrue(ok)
        XCTAssertEqual(service.interfaceApplyMark(for: "lan"), .spinning)
        XCTAssertTrue(service.interfaceEditIsLocked("lan"))
        for _ in 0..<50 where service.interfaceApplyMark(for: "lan") != .failed(RouterService.interfaceWaitError) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(service.interfaceApplyMark(for: "lan"), .failed(RouterService.interfaceWaitError))
        XCTAssertFalse(service.interfaceEditIsLocked("lan"))
        XCTAssertNotEqual(service.commandDialog()?.kind, .success)
        XCTAssertNil(service.lastSuccess)
        XCTAssertFalse(commands.contains { $0.contains("iface-state 192.168.1.1") }, "A live port that is not the sent one is not rewritten")
        XCTAssertFalse(commands.contains { $0.contains("safe-rollback") }, "Rollback stays on the Safe Apply timer")
    }

    @MainActor
    func testMatchedApplyWithZeroLiveTimestampIsFreshAndTransientReadKeepsSession() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var status = RouterStatus()
        status.interfaces = [
            NetworkInterfaceInfo(name: "wan", isUp: true, proto: "dhcp", zone: "wan", isStale: true)
        ]
        service.status = status
        final class State: @unchecked Sendable {
            var stateReads = 0
        }
        let state = State()
        service.commandRunner = { _, command, _ in
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=60\ntitle=Настройка интерфейса wan\n", err: "")
            }
            if command.contains("iface-state") && !command.contains("192.168.1.1") {
                state.stateReads += 1
                if state.stateReads == 1 {
                    return SSHResult(code: 255, out: "", err: "Connection timed out")
                }
                return SSHResult(code: 0, out: self.line("wan", 0, "static", zone: "wan") + "\n", err: "")
            }
            if command.contains("iface-live") {
                return SSHResult(code: 0, out: self.line("wan", 0, "static", zone: "wan") + "\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let ok = await service.ifaceSet("wan", params: ["proto": "static"])
        XCTAssertTrue(ok)
        XCTAssertEqual(service.connection, .connected, "Single transient iface-state read must not drop the session when safe-status answers")
        for _ in 0..<50 where service.interfaceApplyMark(for: "wan") != .ready {
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(service.interfaceApplyMark(for: "wan"), .ready)
        let wan = service.status?.interfaces.first { $0.name == "wan" }
        XCTAssertEqual(wan?.isStale, false, "Matched apply must not stay stale only because iface-live prints ts=0")
        XCTAssertNotNil(wan?.lastConfirmedAt)
    }

    @MainActor
    func testRefreshReplacesStaleCachedInterfacesWithFreshTimestamp() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        var cached = RouterStatus()
        let oldDate = Date(timeIntervalSince1970: 100)
        cached.interfaces = [
            NetworkInterfaceInfo(name: "wan", isUp: true, proto: "dhcp", zone: "wan", isStale: true, lastConfirmedAt: oldDate)
        ]
        service.status = cached
        service.commandRunner = { _, command, _ in
            if command.contains("status") {
                return SSHResult(code: 0, out: "mode=auto\ninternet=ok\n", err: "")
            }
            if command.contains("iface-list") {
                return SSHResult(
                    code: 0,
                    out: #"[{"name":"wan","isUp":true,"proto":"dhcp","zone":"wan","isVPN":false,"dnsServers":[]}]"#,
                    err: ""
                )
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        let before = Date()
        await service.refresh()

        let wan = service.status?.interfaces.first { $0.name == "wan" }
        XCTAssertEqual(wan?.isStale, false)
        XCTAssertNotNil(wan?.lastConfirmedAt)
        XCTAssertGreaterThanOrEqual(wan?.lastConfirmedAt ?? .distantPast, before)
    }

    func testParseLiveStampsZeroTimestampAsFresh() {
        let before = Int(Date().timeIntervalSince1970) - 1
        let live = InterfaceStateFile.parseLive(line("wan", 0, "dhcp", zone: "wan"), port: "wan")
        XCTAssertNotNil(live)
        XCTAssertNotNil(live?.confirmedAt)
        XCTAssertGreaterThanOrEqual(live?.timestamp ?? 0, before)
    }

    @MainActor
    func testInterfaceApplyRevertsWhenFollowUpSetDHCPFallsBackOnError() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var status = RouterStatus()
        status.interfaces = [
            NetworkInterfaceInfo(name: "lan", isUp: true, proto: "static", ipAddress: "192.168.1.1", netmask: "255.255.255.0", zone: "lan")
        ]
        service.status = status

        @MainActor
        final class Log {
            var commands: [String] = []
        }
        let log = Log()
        service.commandRunner = { _, command, _ in
            await MainActor.run { log.commands.append(command) }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=80\ntitle=Настройка интерфейса lan\n", err: "")
            }
            if command.contains("iface-live") || (command.contains("iface-state") && !command.contains("192.168.1.1")) {
                return SSHResult(code: 0, out: self.line("lan", 1, "static", zone: "lan") + "\n", err: "")
            }
            if command.contains("set-dhcp") {
                return SSHResult(code: 1, out: "", err: "dhcp commit rejected")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let applyTask = Task { @MainActor in
            await InterfaceEditView.performSave(
                interfaceName: "lan",
                hasChanges: true,
                liveLoaded: true,
                carriesSession: false,
                changedParams: ["ipaddr": "192.168.2.1"],
                withDHCP: true,
                dhcpStart: 100,
                dhcpLimit: 50,
                dhcpLease: "12h",
                service: service
            )
        }
        for _ in 0..<50 where service.applyRequest == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        service.answerApply(true, id: service.applyRequest?.id)
        let result = await applyTask.value

        XCTAssertFalse(result.ok, "Partial apply (ifaceSet ok, setDHCP failed) must report failure")
        XCTAssertNil(result.correction)
        XCTAssertTrue(log.commands.contains { $0.contains("set-dhcp") })
        XCTAssertTrue(log.commands.contains { $0.contains("safe-rollback") }, "Failure of follow-up setDHCP must revert earlier ifaceSet changes")
    }
}
