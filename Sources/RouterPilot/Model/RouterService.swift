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
    var settings: RouterSettings?
    var lastRefresh: Date?
    var devices: [LANDevice] = []
    var domains: [String] = []
    var journal: String = ""
    var discovered: [DiscoveredRouter] = []
    var isScanning = false
    var isBusy = false
    var busyText = ""
    var lastError: String?
    var lastSuccess: String?
    var keyResult: KeyApplyResult?
    var activity: [ActivityEntry] = []

    private var pollTask: Task<Void, Never>?
    private var successTask: Task<Void, Never>?
    private var pollFailures = 0

    private var ssh: SSHClient { SSHClient(host: host) }

    func start() async {
        await connect()
    }

    // MARK: Connection

    func connect() async {
        connection = .connecting
        lastError = nil
        pollFailures = 0
        do {
            let install = "mkdir -p /etc/vpnsplit && cat > \(RouterHelperScript.path) && chmod 755 \(RouterHelperScript.path) && echo installed"
            let r = try await ssh.run(install, stdin: Data(RouterHelperScript.text.utf8))
            guard r.ok, r.out.contains("installed") else {
                throw SSHError.failed(friendly(r.err))
            }
            connection = .connected
            note(.info, "Подключено к \(host)", "помощник pilot.sh обновлён на роутере")
            await refresh()
            startPolling()
        } catch {
            connection = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            note(.fail, "Подключение к \(host)", error.localizedDescription)
            stopPolling()
        }
    }

    func disconnect() {
        stopPolling()
        ssh.dropMaster()
        connection = .disconnected
        status = nil
        settings = nil
        note(.info, "Отключено", "")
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
        note(.info, "Поиск роутера", discovered.isEmpty ? "ничего не найдено" : discovered.map(\.host).joined(separator: ", "))
    }

    // MARK: Status

    /// One failed poll is not a lost router: the Mac has two interfaces in the
    /// same subnet and occasionally picks the wrong one. Three in a row is.
    /// A later success always brings the state back without user action.
    func refresh() async {
        guard connection != .disconnected else { return }
        do {
            let out = try await ssh.helper("status")
            status = RouterStatus.parse(out)
            lastRefresh = Date()
            if connection != .connected {
                note(.info, "Связь с роутером восстановлена", "")
            }
            connection = .connected
            pollFailures = 0
        } catch {
            pollFailures += 1
            if pollFailures >= 3 || status == nil {
                let msg = friendly(error.localizedDescription)
                if connection == .connected {
                    note(.fail, "Потеряна связь с роутером", msg)
                }
                connection = .failed(msg)
            }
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
            fail("Список устройств и доменов", error)
        }
    }

    func setBypass(_ device: LANDevice, on: Bool) async {
        // Flip the switch right away; put it back if the router says no.
        let idx = devices.firstIndex(where: { $0.ip == device.ip })
        if let idx { devices[idx].bypass = on }
        let title = on ? "\(device.displayName) (\(device.ip)) → напрямую" : "\(device.displayName) (\(device.ip)) → через VPN"
        let ok = await busy(title, on ? "Пускаю \(device.ip) напрямую…" : "Возвращаю \(device.ip) в туннель…") {
            let out = try await ssh.helper("set-bypass \(device.ip) \(on ? "on" : "off")")
            if let n = out.split(separator: "=").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), n > 0 {
                note(.info, "Сброшено соединений устройства: \(n)", "они переоткроются уже по новому пути")
            }
        }
        if !ok, let idx { devices[idx].bypass = !on }
    }

    func saveDomains(_ list: [String]) async {
        let clean = list.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        _ = await busy("Домены напрямую: \(clean.count) шт.", "Сохраняю домены…") {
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
        _ = await busy("Новый ключ для \(iface) из \(originalName)", "Ставлю ключ на \(iface)… туннель перезапустится") {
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
            fail("Журнал сторожа", error)
        }
    }

    func restartWatchdog() async {
        _ = await busy("Перезапуск сторожа", "Перезапускаю сторож…") {
            _ = try await ssh.helper("restart-watchdog")
            try? await Task.sleep(for: .seconds(2))
            await loadJournal()
            await refresh()
        }
    }

    // MARK: Settings

    func loadSettings() async {
        do {
            settings = RouterSettings.parse(try await ssh.helper("settings"))
        } catch {
            fail("Настройки роутера", error)
        }
    }

    func setMode(_ mode: PathMode) async {
        _ = await busy("Режим: \(mode.title)", "Переключаю режим… сторож перезапустится") {
            _ = try await ssh.helper("set-mode \(mode.rawValue)")
            settings?.mode = mode
            try? await Task.sleep(for: .seconds(2))
            await refresh()
        }
    }

    func saveWiFi(_ radio: WiFiRadio) async {
        var body = "on=\(radio.on ? 1 : 0)\n"
        body += "ssid=\(radio.ssid)\n"
        if !radio.key.isEmpty { body += "key=\(radio.key)\n" }
        _ = await busy("Wi‑Fi \(radio.bandTitle): «\(radio.ssid)», \(radio.on ? "включена" : "выключена")", "Применяю настройки Wi‑Fi…") {
            _ = try await ssh.helper("set-wifi \(radio.id)", stdin: Data(body.utf8))
            try? await Task.sleep(for: .seconds(3))
            await loadSettings()
        }
    }

    func setHostname(_ name: String) async {
        _ = await busy("Имя роутера: \(name)", "Меняю имя роутера…") {
            _ = try await ssh.helper("set-hostname \(name)")
            await loadSettings()
            await refresh()
        }
    }

    func setTimeZone(_ tz: TimeZoneChoice) async {
        _ = await busy("Часовой пояс: \(tz.title)", "Меняю часовой пояс…") {
            _ = try await ssh.helper("set-timezone \(tz.zonename) '\(tz.tz)'")
            await loadSettings()
        }
    }

    func setWatchdogEnabled(_ on: Bool) async {
        _ = await busy(on ? "Сторож включён" : "Сторож выключен", on ? "Включаю сторож…" : "Выключаю сторож…") {
            _ = try await ssh.helper("set-watchdog \(on ? "on" : "off")")
            try? await Task.sleep(for: .seconds(1))
            await loadSettings()
            await refresh()
        }
    }

    func restartWiFi() async {
        _ = await busy("Перезапуск Wi‑Fi", "Перезапускаю Wi‑Fi…") {
            _ = try await ssh.helper("restart-wifi")
        }
    }

    func rebootRouter() async {
        let ok = await busy("Перезагрузка роутера", "Отправляю команду перезагрузки…") {
            _ = try await ssh.helper("reboot")
        }
        guard ok else { return }
        stopPolling()
        ssh.dropMaster()
        status = nil
        settings = nil
        connection = .connecting
        busyText = "Роутер перезагружается, жду его возвращения…"
        isBusy = true
        defer { isBusy = false; busyText = "" }
        try? await Task.sleep(for: .seconds(25))
        for _ in 0..<20 {
            let probe = try? await ssh.run("echo up", connectTimeout: 4, retry: false)
            if probe?.ok == true { break }
            try? await Task.sleep(for: .seconds(5))
        }
        await connect()
    }

    // MARK: Helpers

    /// Wraps a router action: shows the busy banner, records the outcome in the
    /// activity log, flashes a success toast. Returns whether it succeeded.
    @discardableResult
    private func busy(_ title: String, _ text: String, _ work: () async throws -> Void) async -> Bool {
        isBusy = true
        busyText = text
        lastError = nil
        defer { isBusy = false; busyText = "" }
        let started = Date()
        do {
            try await work()
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            note(.ok, title, "выполнено за \(ms < 1000 ? "\(ms) мс" : String(format: "%.1f с", Double(ms) / 1000))")
            flashSuccess(title)
            return true
        } catch {
            fail(title, error)
            return false
        }
    }

    private func fail(_ title: String, _ error: Error) {
        let msg = friendly(error.localizedDescription)
        lastError = msg
        note(.fail, title, msg)
    }

    private func note(_ kind: ActivityEntry.Kind, _ title: String, _ detail: String) {
        activity.append(ActivityEntry(time: Date(), kind: kind, title: title, detail: detail))
        if activity.count > 500 { activity.removeFirst(activity.count - 500) }
    }

    private func flashSuccess(_ text: String) {
        successTask?.cancel()
        lastSuccess = text
        successTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.lastSuccess = nil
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
