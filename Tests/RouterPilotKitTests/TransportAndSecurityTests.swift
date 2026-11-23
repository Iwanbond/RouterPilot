import XCTest
@testable import RouterPilotKit
@testable import RouterPilotSSH

final class TransportAndSecurityTests: XCTestCase {
    func testSSHClientQuoteHandlesTrailingNewline() {
        XCTAssertEqual(SSHClient.quote("plain-arg_1.2"), "plain-arg_1.2")
        XCTAssertEqual(SSHClient.quote("arg\n"), "'arg\n'")
        XCTAssertEqual(SSHClient.quote("a'b"), "'a'\\''b'")
        XCTAssertEqual(SSHClient.quote(""), "''")
    }

    func testSSHClientLaneAllowlistBlocksRedirectionsAndVariables() {
        let prefix = SSHClient.helperCommand
        XCTAssertTrue(SSHClient.isCommandAllowed("\(prefix) health", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) health > /tmp/x", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) health < /tmp/x", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) health $HOME", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) health\r", lane: "poll"))
        XCTAssertFalse(SSHClient.isCommandAllowed("\(prefix) stats $FOO", lane: "stats"))
    }

    func testSSHClientShouldRetryBlocksMutatingSubcommandsAfterStart() {
        let startedTimeout = SSHResult(
            code: 255,
            out: "",
            err: "Connection timed out",
            transportKind: .timeout,
            commandMayHaveStarted: true
        )
        let prefix = SSHClient.helperCommand
        for sub in ["set-dns", "set-domains", "iface-set", "ctl-set", "delete-key", "restart-tunnel", "reboot", "safe-confirm", "safe-rollback", "update-zapret"] {
            XCTAssertFalse(
                SSHClient.shouldRetry(command: "\(prefix) \(sub)", result: startedTimeout, retry: true),
                "Expected \(sub) not to retry when commandMayHaveStarted is true"
            )
        }
        // 2-arg iface-state mutates `/tmp/pilot-ifaces`; 0-arg iface-state is read-only.
        XCTAssertFalse(SSHClient.shouldRetry(command: "\(prefix) iface-state 192.168.1.1 wan", result: startedTimeout, retry: true))
        XCTAssertTrue(SSHClient.shouldRetry(command: "\(prefix) iface-state", result: startedTimeout, retry: true))
    }

    func testSSHSessionPoolTimeoutPreservesActiveChannelWhenOthersInFlight() {
        let timeout = SSHSessionPool.execOutcome(SSHTransportError.timeout)
        XCTAssertTrue(timeout.timeout)
        XCTAssertFalse(SSHSessionPool.shouldCloseConnection(outcome: timeout, channelActive: true, othersInFlight: true))
        XCTAssertTrue(SSHSessionPool.shouldCloseConnection(outcome: timeout, channelActive: true, othersInFlight: false))
        XCTAssertTrue(SSHSessionPool.shouldCloseConnection(outcome: timeout, channelActive: false, othersInFlight: true))
    }

    func testErrorSanitizerHandlesQuotedSpacesURLUserinfoAndLongestFirst() {
        let sample = """
        uci set network.wan.password='my secret pass'
        option password plainsecret
        curl https://admin:topsecret@example.com/list.txt
        Authorization: Bearer abc123==
        passphrase="hello, world; 123"
        """
        let clean = ErrorSanitizer.sanitize(sample, knownSecrets: ["pass", "password123"])
        XCTAssertFalse(clean.contains("my secret pass"))
        XCTAssertFalse(clean.contains("plainsecret"))
        XCTAssertFalse(clean.contains("topsecret"))
        XCTAssertFalse(clean.contains("abc123=="))
        XCTAssertFalse(clean.contains("hello, world; 123"))
        XCTAssertTrue(clean.contains("https://admin:(hidden)@example.com/list.txt"))

        let ordered = ErrorSanitizer.sanitize("failed with password123", knownSecrets: ["pass", "password123"])
        XCTAssertEqual(ordered, "failed with (hidden)")
    }

    func testRulesImporterRejectsSSRFAndUserinfoURLs() {
        let blocked = [
            "http://example.com/rules.txt",
            "https://user:pass@example.com/rules.txt",
            "https://localhost/rules.txt",
            "https://router.local/rules.txt",
            "https://127.0.0.1/rules.txt",
            "https://10.0.0.1/rules.txt",
            "https://172.16.5.1/rules.txt",
            "https://192.168.1.1/rules.txt",
            "https://169.254.169.254/latest/meta-data",
            "https://[::1]/rules.txt",
            "https://[fe80::1]/rules.txt",
            "https://[fc00::1]/rules.txt",
        ]
        for raw in blocked {
            let url = URL(string: raw)!
            XCTAssertFalse(RulesImporter.isAllowedRemoteURL(url), "Should block \(raw)")
        }
        XCTAssertTrue(RulesImporter.isAllowedRemoteURL(URL(string: "https://raw.githubusercontent.com/org/repo/main/list.txt")!))
    }
}
