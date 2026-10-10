import Foundation
import Observation

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case failed(String)

    var title: String {
        switch self {
        case .disconnected: return "Не подключено"
        case .connecting: return "Подключение…"
        case .connected: return "Подключено"
        case .failed: return "Нет связи"
        }
    }
}

struct KeyApplyResult {
    let iface: String
    let endpoint: String
    let address: String
    let handshakeAge: Int?
    var ok: Bool { (handshakeAge ?? Int.max) < 180 }
}

@MainActor
@Observable
final class RouterService {
    var host: String = UserDefaults.standard.string(forKey: "routerHost") ?? "192.168.1.1" {
        didSet { UserDefaults.standard.set(host, forKey: "routerHost") }
    }
    var connection: ConnectionState = .disconnected
    var status: RouterStatus?
    var lastRefresh: Date?
    var devices: [LANDevice] = []
    var domains: [String] = []
    var journal: String = ""
    var discovered: [DiscoveredRouter] = []
    var isScanning = false
    var isBusy = false
    var busyText = ""
    var lastError: String?
    var keyResult: KeyApplyResult?

    private var pollTask: Task<Void, Never>?

    private var ssh: SSHClient { SSHClient(host: host) }

    func start() async {
        await connect()
    }

    // MARK: Connection

    func connect() async {
        connection = .connecting
        lastError = nil
        do {
            let install = "mkdir -p /etc/vpnsplit && cat > \(RouterHelperScript.path) && chmod 755 \(RouterHelperScript.path) && echo installed"
            let r = try await ssh.run(install, stdin: Data(RouterHelperScript.text.utf8))
            guard r.ok, r.out.contains("installed") else {
                throw SSHError.failed(friendly(r.err))
            }
            connection = .connected
            await refresh()
            startPolling()
        } catch {
            connection = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            stopPolling()
        }
    }

    func disconnect() {
        stopPolling()
        connection = .disconnected
        status = nil
    }

    private func startPolling() {
        stopPolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self else { return }
                if !self.isBusy { await self.refresh() }
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: Discovery

    func scan() async {
        isScanning = true
        discovered = await RouterDiscovery.scan(extra: [host])
        isScanning = false
    }

    // MARK: Status

    func refresh() async {
        guard connection == .connected || connection == .connecting else { return }
        do {
            let out = try await ssh.helper("status")
            status = RouterStatus.parse(out)
            lastRefresh = Date()
            connection = .connected
        } catch {
            connection = .failed(error.localizedDescription)
        }
    }

    // MARK: Split tunnel

    func loadSplit() async {
        do {
            async let d = ssh.helper("devices")
            async let dom = ssh.helper("domains")
            devices = LANDevice.parse(try await d)
            domains = (try await dom).split(whereSeparator: \.isNewline).map(String.init)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setBypass(_ device: LANDevice, on: Bool) async {
        await busy(on ? "Пускаю \(device.ip) напрямую…" : "Возвращаю \(device.ip) в туннель…") {
            _ = try await ssh.helper("set-bypass \(device.ip) \(on ? "on" : "off")")
            if let i = devices.firstIndex(where: { $0.ip == device.ip }) {
                devices[i].bypass = on
            }
        }
    }

    func saveDomains(_ list: [String]) async {
        let clean = list.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        await busy("Сохраняю домены…") {
            _ = try await ssh.helper("set-domains", stdin: Data((clean.joined(separator: "\n") + "\n").utf8))
            domains = clean
        }
    }

    // MARK: Keys

    func applyKey(_ config: AWGConfig, to iface: String, originalName: String) async {
        keyResult = nil
        let stamp = Self.stamp()
        let base = originalName
            .replacingOccurrences(of: ".conf", with: "")
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let remote = "/etc/vpnsplit/secrets/\(iface)-\(base)-\(stamp).conf"
        await busy("Ставлю ключ на \(iface)… туннель перезапустится") {
            let upload = "umask 077; mkdir -p /etc/vpnsplit/secrets && cat > \(remote) && sh \(RouterHelperScript.path) apply-key \(iface) \(remote)"
            let r = try await ssh.run(upload, stdin: Data(config.raw.utf8), connectTimeout: 8)
            guard r.ok else { throw SSHError.failed(friendly(r.err)) }
            var kv: [String: String] = [:]
            for line in r.out.split(whereSeparator: \.isNewline) {
                if let eq = line.firstIndex(of: "=") {
                    kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
                }
            }
            let age = Int(kv["hs_age"] ?? "") ?? -1
            keyResult = KeyApplyResult(
                iface: iface,
                endpoint: kv["endpoint"] ?? config.endpoint,
                address: kv["address"] ?? config.address,
                handshakeAge: age >= 0 ? age : nil
            )
            await refresh()
        }
    }

    // MARK: Journal

    func loadJournal() async {
        do {
            journal = try await ssh.helper("journal")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func restartWatchdog() async {
        await busy("Перезапускаю сторож…") {
            _ = try await ssh.helper("restart-watchdog")
            try? await Task.sleep(for: .seconds(2))
            await loadJournal()
            await refresh()
        }
    }

    // MARK: Helpers

    private func busy(_ text: String, _ work: () async throws -> Void) async {
        isBusy = true
        busyText = text
        lastError = nil
        defer { isBusy = false; busyText = "" }
        do {
            try await work()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func friendly(_ err: String) -> String {
        let e = err.trimmingCharacters(in: .whitespacesAndNewlines)
        if e.contains("No route to host") {
            return "Роутер не отвечает по адресу \(host). Проверьте, что Mac в сети роутера, и что к нему не подключены сразу два интерфейса в одной подсети."
        }
        if e.contains("Permission denied") {
            return "Роутер требует пароль. Приложение рассчитано на вход root без пароля или по ключу."
        }
        if e.contains("Connection timed out") || e.contains("Operation timed out") {
            return "Роутер \(host) не ответил вовремя."
        }
        if e.contains("Connection refused") {
            return "На \(host) закрыт SSH (порт 22)."
        }
        return e.isEmpty ? "Неизвестная ошибка" : e
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return f.string(from: Date())
    }
}
