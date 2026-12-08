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

    @MainActor
    func testInterfaceApplyScriptUsesUbusConfigChangeWithoutStartStopDaemon() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var applyCommand = ""
        service.commandRunner = { _, command, _ in
            if command.contains("iface-set") {
                applyCommand = command
                return SSHResult(code: 0, out: "ok\n", err: "")
            }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=0\n", err: "")
            }
            if command.contains("iface-live") || command.contains("iface-state") {
                return SSHResult(code: 0, out: self.line("guest", 1, "static", zone: "lan") + "\tnetifd_present=1\tnetifd_up=1\tnetifd_device=eth2\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let ok = await service.ifaceSet("guest", params: ["proto": "static", "enabled": "1"])
        XCTAssertTrue(ok)
        XCTAssertFalse(applyCommand.contains("start-stop-daemon"), "Must never use BusyBox start-stop-daemon -x /bin/sh")
        XCTAssertTrue(applyCommand.contains("ubus call service event '{\"type\":\"config.change\",\"data\":{\"package\":\"network\"}}'"))
        XCTAssertTrue(applyCommand.contains("ubus call service event '{\"type\":\"config.change\",\"data\":{\"package\":\"firewall\"}}'"))
    }

    @MainActor
    func testPollInterfaceApplyRequiresNetifdUpAndAdoptsLiveDevice() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var netifdReady = false
        service.commandRunner = { _, command, _ in
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=2\ntitle=Настройка интерфейса guest\n", err: "")
            }
            if command.contains("iface-live") {
                let tail = netifdReady
                    ? "\tnetifd_present=1\tnetifd_up=1\tnetifd_device=br-guest"
                    : "\tnetifd_present=0\tnetifd_up=0\tnetifd_device="
                return SSHResult(code: 0, out: self.line("guest", 1, "static", zone: "lan") + tail + "\n", err: "")
            }
            if command.contains("iface-state") && !command.contains("192.168.1.1") {
                return SSHResult(code: 0, out: self.line("guest", 1, "static", zone: "lan") + "\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        // 1. UCI matches, but netifd_present=0: must NOT become .ready; must fail on timeout.
        let ok1 = await service.ifaceSet("guest", params: ["proto": "static", "enabled": "1"])
        XCTAssertTrue(ok1)
        XCTAssertEqual(service.interfaceApplyMark(for: "guest"), .spinning, "UCI match alone without netifd must stay spinning")
        try? await Task.sleep(for: .milliseconds(2500))
        if case .failed(let msg) = service.interfaceApplyMark(for: "guest") {
            XCTAssertFalse(msg.isEmpty)
        } else {
            XCTFail("Expected explicit failure when interface never appears in netifd, got \(String(describing: service.interfaceApplyMark(for: "guest")))")
        }

        // 2. When netifd reports present=1, up=1, l3_device=br-guest, row becomes .ready and adopts device.
        netifdReady = true
        let ok2 = await service.ifaceSet("guest", params: ["proto": "static", "enabled": "1"])
        XCTAssertTrue(ok2)
        XCTAssertEqual(service.interfaceApplyMark(for: "guest"), .ready)
        let guest = service.status?.interfaces.first { $0.name == "guest" }
        XCTAssertEqual(guest?.device, "br-guest")
        XCTAssertEqual(guest?.isUp, true)
    }

    @MainActor
    func testConfirmPendingStaysBlockedUntilSentFieldsMatchNetifd() async throws {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        let staleUp = """
        [{"name":"wan","device":"eth1","isUp":true,"proto":"dhcp","ipAddress":"10.0.0.2","netmask":"255.255.255.0","gateway":"10.0.0.1","broadcast":null,"dnsServers":[],"zone":"wan","isVPN":false,"rxBytes":0,"txBytes":0,"uptime":30,"protection":{"isActiveSession":false,"isDefaultGateway":true,"isSystemCore":false,"canDown":true,"canDelete":false,"reasons":[]}}]
        """
        var commands: [String] = []
        var liveMatches = false
        service.commandRunner = { _, command, _ in
            await MainActor.run { commands.append(command) }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=80\ntitle=Настройка интерфейса wan\n", err: "")
            }
            if command.contains("iface-live") || (command.contains("iface-state") && !command.contains("192.168.1.1")) {
                let proto = liveMatches ? "pptp" : "dhcp"
                let tail = liveMatches
                    ? "\tnetifd_present=1\tnetifd_up=1\tnetifd_device=pptp-wan"
                    : "\tnetifd_present=1\tnetifd_up=1\tnetifd_device=eth1"
                return SSHResult(code: 0, out: self.line("wan", 1, proto, zone: "wan") + tail + "\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let applied = await service.ifaceSet("wan", params: ["proto": "pptp", "enabled": "1", "server": "10.64.0.1"])
        XCTAssertTrue(applied)
        XCTAssertEqual(service.interfaceApplyMark(for: "wan"), .spinning)
        service.status = RouterStatus()
        service.status?.interfaces = try JSONDecoder().decode([NetworkInterfaceInfo].self, from: Data(staleUp.utf8))
        XCTAssertEqual(service.status?.interfaces.first?.isUp, true)

        let pendingID = service.pendingConfirm?.id
        XCTAssertNotNil(pendingID)
        XCTAssertEqual(service.commandDialog()?.kind, .confirm)
        XCTAssertEqual(
            service.commandDialog()?.allowsConfirm,
            false,
            "«Продолжить» must stay disabled until the live port matches the sent fields and netifd"
        )

        commands.removeAll()
        await service.confirmPending(id: pendingID)
        XCTAssertFalse(commands.contains { $0.contains("safe-confirm") }, "safe-confirm must not run while the watch is still spinning")
        XCTAssertEqual(service.pendingConfirm?.id, pendingID)
        XCTAssertEqual(service.interfaceApplyMark(for: "wan"), .spinning, "A stale isUp snapshot must not mark the port ready")

        liveMatches = true
        let matched = await service.ifaceSet("wan", params: ["proto": "pptp", "enabled": "1"])
        XCTAssertTrue(matched)
        XCTAssertEqual(service.interfaceApplyMark(for: "wan"), .ready)
        XCTAssertEqual(service.commandDialog()?.allowsConfirm, true)

        commands.removeAll()
        await service.confirmPending(id: service.pendingConfirm?.id)
        XCTAssertTrue(commands.contains { $0.contains("safe-confirm") })
        XCTAssertNil(service.pendingConfirm)
    }

    @MainActor
    func testConfirmPendingDoesNotConfirmWhileNetifdIsDown() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.status = RouterStatus()
        service.interfaceApplyProgressHold = 0
        var commands: [String] = []
        let liveListJSON = """
        [{"name":"guest","device":"eth2","isUp":false,"proto":"static","ipAddress":"192.168.50.1","netmask":"255.255.255.0","gateway":null,"broadcast":null,"dnsServers":[],"zone":"lan","isVPN":false,"rxBytes":0,"txBytes":0,"uptime":0,"protection":{"isActiveSession":false,"isDefaultGateway":false,"isSystemCore":false,"canDown":true,"canDelete":true,"reasons":[]}}]
        """
        service.commandRunner = { _, command, _ in
            await MainActor.run { commands.append(command) }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=5\ntitle=Настройка интерфейса guest\n", err: "")
            }
            if command.contains("iface-live") {
                return SSHResult(code: 0, out: self.line("guest", 1, "static", zone: "lan") + "\tnetifd_present=0\tnetifd_up=0\tnetifd_device=\n", err: "")
            }
            if command.contains("iface-state") && !command.contains("192.168.1.1") {
                return SSHResult(code: 0, out: self.line("guest", 1, "static", zone: "lan") + "\n", err: "")
            }
            if command.contains("iface-list") {
                return SSHResult(code: 0, out: liveListJSON, err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let ok = await service.ifaceSet("guest", params: ["proto": "static", "enabled": "1"])
        XCTAssertTrue(ok)
        let pendingID = service.pendingConfirm?.id
        XCTAssertNotNil(pendingID)
        XCTAssertEqual(service.interfaceApplyMark(for: "guest"), .spinning)
        XCTAssertEqual(service.commandDialog()?.allowsConfirm, false)

        commands.removeAll()
        await service.confirmPending(id: pendingID)

        XCTAssertFalse(commands.contains { $0.contains("safe-confirm") })
        XCTAssertFalse(commands.contains { $0.contains("iface-list") }, "A netifd miss must not confirm or reload the port as success")
        XCTAssertEqual(service.pendingConfirm?.id, pendingID)
        XCTAssertEqual(service.interfaceApplyMark(for: "guest"), .spinning)
    }

    @MainActor
    func testConfirmPendingAllowedWithWarningAfterInterfaceWatchFails() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.status = RouterStatus()
        service.interfaceApplyProgressHold = 0
        var commands: [String] = []
        service.commandRunner = { _, command, _ in
            await MainActor.run { commands.append(command) }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=80\ntitle=Настройка интерфейса pptp0\n", err: "")
            }
            if command.contains("iface-live") {
                return SSHResult(code: 0, out: self.line("pptp0", 0, "pptp", zone: "vpn") + "\tnetifd_present=0\tnetifd_up=0\tnetifd_device=\n", err: "")
            }
            if command.contains("iface-state") && !command.contains("192.168.1.1") {
                return SSHResult(code: 0, out: self.line("pptp0", 0, "pptp", zone: "vpn") + "\n", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let applied = await service.ifaceSet("pptp0", params: ["proto": "pptp", "enabled": "1", "server": "10.64.0.1"])
        XCTAssertTrue(applied)
        XCTAssertEqual(service.interfaceApplyMark(for: "pptp0"), .spinning)
        XCTAssertEqual(service.commandDialog()?.allowsConfirm, false)

        // When interface watch finishes with .failed (e.g. slow/unresponsive PPTP),
        // «Продолжить» must become enabled with an explicit warning rather than deadlocking.
        service.interfaceApplyWatch?.mark = .failed(RouterService.interfaceWaitError)
        let dialog = service.commandDialog()
        XCTAssertEqual(dialog?.kind, .confirm)
        XCTAssertEqual(dialog?.allowsConfirm, true, "«Продолжить» must be enabled with a warning after interface watch fails")
        XCTAssertTrue(
            dialog?.message.contains("pptp0") == true,
            "Dialog must explicitly warn that pptp0 could not be confirmed"
        )

        commands.removeAll()
        await service.confirmPending(id: service.pendingConfirm?.id)
        XCTAssertTrue(commands.contains { $0.contains("safe-confirm") })
        XCTAssertNil(service.pendingConfirm)
    }

    @MainActor
    func testCreateInterfaceCallsLoadInterfaces() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        service.interfaceApplyProgressHold = 0
        var commands: [String] = []
        let liveListJSON = """
        [{"name":"iot","device":"eth3","isUp":true,"proto":"dhcp","ipAddress":"10.10.0.5","netmask":"255.255.255.0","gateway":null,"broadcast":null,"dnsServers":[],"zone":"lan","isVPN":false,"rxBytes":0,"txBytes":0,"uptime":1,"protection":{"isActiveSession":false,"isDefaultGateway":false,"isSystemCore":false,"canDown":true,"canDelete":true,"reasons":[]}}]
        """
        service.commandRunner = { _, command, _ in
            await MainActor.run { commands.append(command) }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=90\ntitle=Настройка интерфейса iot\n", err: "")
            }
            if command.contains("iface-live") || (command.contains("iface-state") && !command.contains("192.168.1.1")) {
                return SSHResult(code: 0, out: self.line("iot", 1, "dhcp", zone: "lan") + "\tnetifd_present=1\tnetifd_up=1\tnetifd_device=eth3\n", err: "")
            }
            if command.contains("iface-list") {
                return SSHResult(code: 0, out: liveListJSON, err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let ok = await service.createInterface(name: "iot", params: ["proto": "dhcp", "enabled": "1", "zone": "lan"])
        XCTAssertTrue(ok)
        XCTAssertTrue(commands.contains { $0.contains("iface-list") }, "createInterface must call loadInterfaces() after a successful apply")
        let iot = service.status?.interfaces.first { $0.name == "iot" }
        XCTAssertEqual(iot?.device, "eth3")
        XCTAssertEqual(iot?.isUp, true)
    }

    @MainActor
    func testCreateAmneziaWGInterfaceArmsSafeApplyBeforeApplyKey() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
        var commands: [String] = []
        service.commandRunner = { _, command, _ in
            await MainActor.run { commands.append(command) }
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=90\ntitle=Создание VPN awg2\n", err: "")
            }
            if command.contains("apply-key") {
                return SSHResult(code: 0, out: "applied=1\nhandshake=1\nendpoint=1.2.3.4:51820\naddress=10.8.0.2/32\n", err: "")
            }
            if command.contains("iface-list") {
                return SSHResult(code: 0, out: "[]", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let cfg = AWGConfig.parse("""
        [Interface]
        PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=
        Address = 10.8.0.2/32
        Jc = 4
        [Peer]
        PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=
        Endpoint = 1.2.3.4:51820
        """)
        let ok = await service.createAmneziaWGInterface(
            name: "awg2",
            config: cfg,
            originalName: "awg2.conf",
            zone: "vpn"
        )
        XCTAssertTrue(ok)
        guard let armIdx = commands.firstIndex(where: { $0.contains("safe-arm") }),
              let applyIdx = commands.firstIndex(where: { $0.contains("apply-key") }) else {
            return XCTFail("Expected both safe-arm and apply-key commands, got \(commands)")
        }
        XCTAssertLessThan(armIdx, applyIdx, "safe-arm must run BEFORE apply-key for new AmneziaWG interfaces")
        XCTAssertTrue(commands[armIdx].contains("network") && commands[armIdx].contains("firewall"))
        XCTAssertFalse(commands.contains { $0.contains("export-key") }, "New AWG interface must not call export-key backup")
        XCTAssertTrue(commands.contains { $0.contains("iface-list") }, "AWG create must reload interfaces")
    }

    @MainActor
    func testCreateAmneziaWGInterfacePassesFormMTUAndRejectsInvalidMTU() async {
        let suite = "awg-mtu-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return XCTFail("Failed to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = RouterService(defaults: defaults)
        service.host = "awg-mtu-\(UUID().uuidString).invalid"
        service.connection = .connected

        var commands: [String] = []
        service.commandRunner = { _, command, _ in
            commands.append(command)
            if command.contains("safe-status") {
                return SSHResult(code: 0, out: "armed=1\nremaining=80\n", err: "")
            }
            if command.contains("iface-list") {
                return SSHResult(code: 0, out: "[]", err: "")
            }
            return SSHResult(code: 0, out: "ok\n", err: "")
        }

        let cfg = AWGConfig.parse("""
        [Interface]
        PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=
        Address = 10.8.0.2/32
        Jc = 4
        [Peer]
        PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=
        Endpoint = 198.51.100.10:51820
        """)

        let badOk = await service.createAmneziaWGInterface(
            name: "awg2",
            config: cfg,
            originalName: "awg2.conf",
            zone: "wan",
            mtu: "100"
        )
        XCTAssertFalse(badOk)
        XCTAssertTrue(commands.isEmpty)

        let ok = await service.createAmneziaWGInterface(
            name: "awg2",
            config: cfg,
            originalName: "awg2.conf",
            zone: "wan",
            mtu: "1420"
        )
        XCTAssertTrue(ok)
        XCTAssertTrue(commands.contains { $0.contains("apply-key") && $0.contains("1420") })
    }
}
