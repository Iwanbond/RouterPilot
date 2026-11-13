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
    func testApplySendsEditAndOnePortRewriteTogether() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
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
        let apply = commands.first { $0.0.contains("iface-set") }
        XCTAssertTrue(apply?.0.contains("iface-set lan") == true)
        XCTAssertTrue(apply?.0.contains("iface-state 192.168.1.1 lan") == true)
        XCTAssertTrue(apply?.0.contains("PILOT_SKIP_RELOAD=1") == true)
        XCTAssertFalse(apply?.0.contains("|| true") == true)
        XCTAssertFalse(apply?.0.contains("wan") == true)
        XCTAssertTrue(apply?.1.contains("proto=static") == true)
        XCTAssertTrue(apply?.1.contains("password=secret") == true)
        XCTAssertFalse(apply?.0.contains("secret") == true)
        let extraRewrite = commands.filter { $0.0.contains("iface-state") && !$0.0.contains("iface-set") && $0.0.contains("192.168.1.1") }
        XCTAssertTrue(extraRewrite.isEmpty, "A matching file is not rewritten again")
    }

    @MainActor
    func testWrongFileShowsLivePortAndRewritesOnce() async {
        let service = RouterService()
        service.host = "192.168.1.1"
        service.connection = .connected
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
        XCTAssertEqual(service.interfaceLiveCorrection?.port, "lan")
        XCTAssertEqual(service.interfaceLiveCorrection?.seed.proto, "static")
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
        XCTAssertFalse(commands.contains { $0.contains("iface-state 192.168.1.1") && !$0.contains("iface-set") })
        XCTAssertEqual(service.status?.interfaces.map(\.name), ["wan", "lan"])
        XCTAssertEqual(service.status?.interfaces.first { $0.name == "wan" }?.proto, "dhcp")
    }
}
