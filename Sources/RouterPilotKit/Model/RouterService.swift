import Foundation
import Observation

private enum RouterOperation {
    @TaskLocal static var session: UUID?
}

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
public final class RouterService {
    var host: String = UserDefaults.standard.string(forKey: "routerHost") ?? "192.168.1.1" {
        didSet {
            if host != oldValue {
                invalidateSession()
                if commandRunner == nil { SSHClient(host: oldValue, password: password).dropMaster() }
                password = nil
                clearRouterData()
            }
            UserDefaults.standard.set(host, forKey: "routerHost")
        }
    }
    var connection: ConnectionState = .disconnected
    /// Set when the router refused a blank login: the Connect page asks for one.
    var needsPassword = false
    /// Set when the router presents a different SSH host key than before.
    var hostKeyChanged = false
    var password: String? = nil
    var rememberPassword: Bool = UserDefaults.standard.object(forKey: "rememberPassword") as? Bool ?? true {
        didSet { UserDefaults.standard.set(rememberPassword, forKey: "rememberPassword") }
    }
    var status: RouterStatus?
    var settings: RouterSettings?
    /// Read-only feature inventory for the selected router, restored from disk.
    var capabilities: RouterCapabilities?
    var dns: DNSSettings?
    var lastRefresh: Date?
    var devices: [LANDevice] = []
    var registeredMACs: Set<String> = []
    var ports: [NetworkPort] = []
    var portLimits: [String: PortLimit] = [:]
    var wanConnections: [WANConnection] = []
    var devicesRefreshedAt: Date?
    var portsRefreshedAt: Date?
    var onlineDeviceCount: Int? { devicesRefreshedAt.map { _ in devices.filter(\.online).count } }
    var onlineWiFiCount: Int? { devicesRefreshedAt.map { _ in devices.filter { $0.online && $0.link.hasPrefix("wifi") }.count } }
    var domains: [String] = []          // user list: bypass the tunnel
    var vpnDomains: [String] = []       // user list: force through the tunnel
    var builtinDomains: [String] = []   // read-only rules shipped with the router
    var journal: String = ""
    var discovered: [DiscoveredRouter] = []
    var isScanning = false
    var isBusy = false
    var busyText = ""
    var lastError: String?
    var lastSuccess: String?
    var keyResult: KeyApplyResult?
    var activity: [ActivityEntry] = []
    var savedKeys: [SavedKey] = []
    var rates: [RatePoint] = []
    var latestStats: StatsSample?
    var usage: UsageReport?
    var usageLoadedAt: Date?
    var deviceTraffic: DeviceTraffic?
    var deviceTrafficLoadedAt: Date?
    var leases: [StaticLease] = []
    var adblock: AdblockStatus?
    /// Channel load and neighbours per radio (`loadAir`).
    var air: WiFiAir?
    /// What devices announce about themselves, by MAC (`identity(for:)`).
    var deviceInfo: [String: DeviceInfo] = [:]
    /// The router remembers DHCP vendor classes (`setVendorHook`).
    var vendorHook = false
    /// Speed limits, daily time and schedules per device (`loadLimits`).
    var limits = DeviceLimitsState()
    private var deviceInfoAt: Date?
    /// Applied changes the router will roll back unless confirmed in time.
    var pendingConfirm: PendingChange?

    /// How long the router waits for "keep" before restoring the old settings.
    nonisolated static let confirmSeconds = 90

    private var pollTask: Task<Void, Never>?
    private var pendingTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private var successTask: Task<Void, Never>?
    private var pollFailures = 0
    private var previousStats: StatsSample?
    private let maxRatePoints = 240   // 240 × 3 s = 12 minutes on screen

    private var sessionID = UUID()
    @ObservationIgnored var commandRunner: ((String, String, Data?) async throws -> SSHResult)?
    private var ssh: SSHClient {
        let expected = RouterOperation.session ?? sessionID
        let destination = host
        let runner = commandRunner
        return SSHClient(host: destination, password: password, validateSession: { [weak self] in
            guard self?.sessionID == expected else { throw CancellationError() }
        }, commandRunner: runner.map { execute in { command, data, _, _ in
            try await execute(destination, command, data)
        } })
    }
    private var backgroundedAt: Date?

    /// Last answers on disk, so pages show data before the router replies.
    private var cache = RouterCache()
    private var cacheHost = ""
    /// Output of `caps`: model, firmware, packages, radio abilities. Fetched
    /// again only when the router's caps_key changes or on request.
    private var capsText = ""
    private var capabilityFingerprint = ""
    var helperReady = false
    /// When `caps` was last read from the router (from the cache until then).
    var capsUpdatedAt: Date?
    private var settingsLoadedAt: Date?
    private var settingsTask: Task<Void, Never>?
    private var splitTask: Task<Void, Never>?

    public init() {}

    private func invalidateSession() {
        sessionID = UUID()
        stopPolling()
        settingsTask?.cancel(); settingsTask = nil
        splitTask?.cancel(); splitTask = nil
        pendingTask?.cancel(); pendingTask = nil
        successTask?.cancel(); successTask = nil
        pendingConfirm = nil; lastSuccess = nil; lastError = nil
        isBusy = false; busyText = ""
        connection = .disconnected
    }

    private func clearRouterData() {
        status = nil; settings = nil; capabilities = nil; devices = []; registeredMACs = []; ports = []; portLimits = [:]; wanConnections = []; leases = []; dns = nil; adblock = nil; air = nil
        deviceInfo = [:]; vendorHook = false; deviceInfoAt = nil
        domains = []; vpnDomains = []; builtinDomains = []; savedKeys = []; journal = ""
        rates = []; usage = nil; usageLoadedAt = nil; deviceTraffic = nil; deviceTrafficLoadedAt = nil; latestStats = nil; previousStats = nil
        limits = DeviceLimitsState(); keyResult = nil; lastRefresh = nil; devicesRefreshedAt = nil; portsRefreshedAt = nil
        cacheHost = ""; capsText = ""; capabilityFingerprint = ""; helperReady = false
        capsUpdatedAt = nil; settingsLoadedAt = nil
        WidgetSnapshotStore.clear()
    }

    public func start() async {
        if password == nil, rememberPassword { password = Keychain.password(for: host) }
        restoreCache()
        await connect()
    }

    /// Fills the pages from the last session with this router.
    private func restoreCache() {
        guard cacheHost != host else { return }
        cacheHost = host
        cache = RouterCache.load(host: host)
        capabilityFingerprint = cache["capability-key"] ?? ""
        if let text = cache["capabilities"] {
            capabilities = RouterCapabilities.parse(text, fingerprint: capabilityFingerprint,
                                                    at: cache.times["capabilities"] ?? .distantPast)
        }
        capsText = cache["caps"] ?? ""
        capsUpdatedAt = cache.times["caps"]
        settingsLoadedAt = nil
        if let t = cache["settings"] { settings = RouterSettings.parse(t + "\n" + capsText) }
        if let t = cache["status"] { status = RouterStatus.parse(t); lastRefresh = cache.times["status"] }
        if let t = cache["devices"] {
            let at = cache.times["devices"] ?? Date()
            devices = LANDevice.parse(t, at: at)
            devicesRefreshedAt = at
        }
        if let text = cache["registered-list"] { registeredMACs = Self.parseRegisteredMACs(text) }
        if let text = cache["ports"] {
            ports = NetworkPort.parse(text)
            portsRefreshedAt = cache.times["ports"]
        }
        if let text = cache["port-limits"] { portLimits = PortLimit.parse(text) }
        if let t = cache["domains"] { applyDomains(t) }
        if let t = cache["leases"] { leases = StaticLease.parse(t) }
        if let t = cache["dns"] { dns = DNSSettings.parse(t) }
        if let t = cache["adblock"] { adblock = AdblockStatus.parse(t) }
        if let t = cache["wifi-air"] { air = WiFiAir.parse(t, at: cache.times["wifi-air"] ?? Date()) }
        deviceInfoAt = nil
        if let t = cache["device-info"] { applyDeviceInfo(t) }
        // Cached status is better than an empty widget until SSH answers.
        if status != nil { publishWidgetSnapshot() }
    }

    private func remember(_ command: String, _ text: String) {
        cache.store(command, text)
        cache.save(host: cacheHost)
    }

    #if os(iOS)
    /// iOS freezes the app in the background and the router drops the idle
    /// TCP session meanwhile. Start over with a fresh connection instead of
    /// waiting for the stale one to time out.
    public func didEnterBackground() {
        backgroundedAt = Date()
    }

    public func didBecomeActive() async {
        guard let since = backgroundedAt else { return }
        backgroundedAt = nil
        guard Date().timeIntervalSince(since) > 5 else { return }
        SSHClient.dropAllConnections()
        await resumeAfterPause(attempts: 1)
    }
    #endif

    #if os(macOS)
    /// After sleep the router may have dropped the idle SSH session. Open a
    /// fresh one, giving Wi-Fi a few seconds to come back.
    public func didWake() async {
        ssh.dropMaster()
        await resumeAfterPause(attempts: 4)
    }

    /// The rollback timer keeps running on the router while the app is in
    /// the background, and another device may have kept or undone the change.
    public func didBecomeActive() async {
        guard connection == .connected else { return }
        await syncPending(attempts: 1)
    }
    #endif

    private func resumeAfterPause(attempts: Int) async {
        let generation = sessionID
        switch connection {
        case .connected:
            // A Wi‑Fi change may have sent the user away while the
            // rollback timer kept running on the router.
            await syncPending(attempts: attempts)
            guard generation == sessionID else { return }
            await refresh()
        case .failed where !needsPassword: await connect()
        default: break
        }
    }

    /// The router was reflashed or replaced: trust the key it presents now.
    func trustNewHostKey() async {
        SSHClient.forgetHostKey(host)
        hostKeyChanged = false
        note(.info, "Ключ роутера \(host) сброшен", "новый ключ будет запомнен при подключении")
        await connect()
    }

    // MARK: Connection

    /// Tries the stored password (or none). If the router wants a password we
    /// do not have, stops with `needsPassword` so the user can type one.
    func connect(with typed: String? = nil) async {
        invalidateSession()
        let generation = sessionID
        await RouterOperation.$session.withValue(generation) {
            await connectSession(with: typed, generation: generation)
        }
    }

    private func connectSession(with typed: String?, generation: UUID) async {
        if cacheHost != host {
            status = nil; settings = nil; devices = []; registeredMACs = []; ports = []; wanConnections = []; leases = []; dns = nil; adblock = nil; air = nil
            deviceInfo = [:]; vendorHook = false
            domains = []; vpnDomains = []; builtinDomains = []
            restoreCache()
        }
        connection = .connecting
        lastError = nil
        needsPassword = false
        hostKeyChanged = false
        pollFailures = 0
        if let typed { password = typed.isEmpty ? nil : typed }
        if password == nil, rememberPassword { password = Keychain.password(for: host) }
        do {
            // Authentication and feature discovery never modify the router.
            // Installation is a separate, explicit action below.
            var r = try await ssh.run("sh -s", stdin: Data(RouterCapabilities.fingerprintScript.utf8))
            if r.authFailed, password != nil {
                // Stored password is stale or the router currently has none.
                // Blank login is only a session fallback — keep the Keychain
                // copy so the user can type the same password again.
                var blank = ssh
                blank.password = nil
                let r2 = try await blank.run("sh -s", stdin: Data(RouterCapabilities.fingerprintScript.utf8))
                if r2.ok { password = nil; r = r2 }
            }
            if r.authFailed {
                needsPassword = true
                if password != nil { Keychain.delete(for: host) }
                password = nil
                connection = .failed("Роутер требует пароль.")
                note(.info, "Роутер \(host) требует пароль", "введите его на странице «Подключение»")
                stopPolling()
                return
            }
            if r.hostKeyChanged {
                hostKeyChanged = true
                throw SSHError.failed("Роутер \(host) предъявил другой ключ SSH, чем раньше. Так бывает после перепрошивки или замены роутера — или если в сети кто-то выдаёт себя за него.")
            }
            guard r.ok, let fingerprint = r.out.split(whereSeparator: \.isNewline).first.map(String.init),
                  !fingerprint.isEmpty else {
                throw SSHError.failed(friendly(r.err))
            }
            try await readCapabilities(fingerprint: fingerprint)
            guard generation == sessionID else { return }
            if let pw = password {
                if rememberPassword { Keychain.save(pw, for: host) } else { Keychain.delete(for: host) }
            }
            connection = .connected
            note(.info, "Подключено к \(host)", helperReady ? "помощник RouterPilot обнаружен" : "доступен базовый обзор роутера")
            await loadPorts()
            guard generation == sessionID else { return }
            if helperReady {
                await syncPending(attempts: 1)
                guard generation == sessionID else { return }
                await refresh()
                guard generation == sessionID else { return }
                await loadSplit()
                guard generation == sessionID else { return }
                await loadRegistry()
                guard generation == sessionID else { return }
                if capabilities?.deviceUsage == .available { await loadDeviceTraffic() }
                guard generation == sessionID else { return }
                startPolling()
                startStats()
            }
        } catch {
            guard !(error is CancellationError) else { return }
            connection = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            note(.fail, "Подключение к \(host)", error.localizedDescription)
            stopPolling()
        }
    }

    /// A lightweight fingerprint is read at connect. The detailed list is
    /// requested only when it changes or when the user explicitly refreshes.
    private func readCapabilities(fingerprint: String, force: Bool = false) async throws {
        if !force, fingerprint == capabilityFingerprint, let capabilities {
            helperReady = capabilities.canUseHelper
            return
        }
        let result = try await ssh.run("sh -s", stdin: Data(RouterCapabilities.probeScript.utf8))
        guard result.ok, let found = RouterCapabilities.parse(result.out, fingerprint: fingerprint) else {
            throw SSHError.failed(friendly(result.err.isEmpty ? "Не удалось проверить возможности роутера" : result.err))
        }
        capabilities = found
        capabilityFingerprint = fingerprint
        helperReady = found.canUseHelper
        remember("capability-key", fingerprint)
        remember("capabilities", result.out)
    }

    func recheckCapabilities() async {
        guard connection == .connected else { return }
        do {
            let key = try await ssh.run("sh -s", stdin: Data(RouterCapabilities.fingerprintScript.utf8))
            guard key.ok, let fingerprint = key.out.split(whereSeparator: \.isNewline).first.map(String.init) else {
                throw SSHError.failed("Не удалось проверить изменения на роутере")
            }
            try await readCapabilities(fingerprint: fingerprint, force: true)
        } catch { fail("Проверка возможностей", error) }
    }

    /// Port inventory is separate from clients: empty ports are still shown.
    func loadPorts() async {
        guard connection == .connected else { return }
        let generation = sessionID
        do {
            let result = try await ssh.run("sh -s", stdin: Data(NetworkPort.probeScript.utf8))
            guard result.ok else { throw SSHError.failed(friendly(result.err)) }
            guard generation == sessionID else { return }
            ports = NetworkPort.parse(result.out)
            portsRefreshedAt = Date()
            remember("ports", result.out)
            if helperReady { await loadPortLimits() }
        } catch {
            guard !(error is CancellationError) else { return }
            fail("Сетевые порты", error)
        }
    }

    func loadPortLimits() async {
        guard connection == .connected, helperReady else { return }
        let generation = sessionID
        do {
            let text = try await ssh.helper("port-limits")
            guard generation == sessionID else { return }
            portLimits = PortLimit.parse(text)
            remember("port-limits", text)
        } catch {
            guard !(error is CancellationError) else { return }
            fail("Ограничения портов", error)
        }
    }

    func setPortLimit(_ port: String, downKbit: Int, upKbit: Int) async {
        guard connection == .connected, helperReady else {
            lastError = "Чтобы ограничить порт, установите помощник RouterPilot"
            return
        }
        guard port.range(of: #"^lan[0-9]+$"#, options: .regularExpression) != nil else { return }
        let body = "down=\(downKbit)\nup=\(upKbit)\n"
        let ok = await busy("Ограничение порта \(port)", "Применяю ограничение…") {
            let result = try await ssh.helper("port-limit-set", port, stdin: Data(body.utf8))
            guard result.contains("ok") else { throw SSHError.failed("Роутер не подтвердил ограничение порта") }
        }
        if ok { await loadPortLimits() }
    }

    private var busiestDeviceLabel: String? {
        guard let best = deviceTraffic?.busiest(), best.volume.total > 0 else { return nil }
        let name = devices.first { $0.mac.lowercased() == best.mac }?.displayName ?? best.mac
        return "\(name) · \(Format.bytes(best.volume.total))"
    }

    /// Standard OpenWrt WAN inventory. The probe omits all credentials.
    func loadWAN() async {
        guard connection == .connected else { return }
        let generation = sessionID
        do {
            let result = try await ssh.run("sh -s", stdin: Data(WANConnection.probeScript.utf8))
            guard result.ok else { throw SSHError.failed(friendly(result.err)) }
            guard generation == sessionID else { return }
            wanConnections = WANConnection.parse(result.out)
        } catch {
            guard !(error is CancellationError) else { return }
            fail("Интернет-подключение", error)
        }
    }

    /// WAN writes are always guarded by a router-side rollback timer. The
    /// live router is never changed by opening or inspecting this editor.
    func setWAN(_ change: WANChange) async {
        guard connection == .connected, helperReady else {
            lastError = "Для изменения WAN установите помощник RouterPilot"
            return
        }
        guard change.isValid else {
            lastError = "Проверьте параметры интернет-подключения"
            return
        }
        let payload = Data(change.stdin.utf8)
        let applied = await guarded(["network"], "Интернет-подключение", "Применяю настройки WAN…") {
            let result = try await ssh.helper("set-wan", stdin: payload)
            guard result.contains("ok") else { throw SSHError.failed("Роутер не подтвердил настройку WAN") }
        }
        if applied { await loadWAN() }
    }

    /// The only path that uploads the helper; never invoked by connect().
    func installHelper() async {
        guard connection == .connected else { return }
        let install = #"""
        set -e
        mkdir -p /etc/vpnsplit
        tmp=$(mktemp /etc/vpnsplit/.pilot.XXXXXX)
        trap 'rm -f "$tmp"' EXIT
        cat > "$tmp"
        sh -n "$tmp"
        chmod 755 "$tmp"
        if [ -f /etc/vpnsplit/pilot.sh ]; then
            cp -p /etc/vpnsplit/pilot.sh "/etc/vpnsplit/pilot.sh.backup.$(date +%s).$$"
        fi
        mv "$tmp" /etc/vpnsplit/pilot.sh
        echo installed
        """#
        do {
            let result = try await ssh.run(install, stdin: Data(RouterHelperScript.text.utf8))
            guard result.ok, result.out.contains("installed") else {
                throw SSHError.failed(friendly(result.err))
            }
            await recheckCapabilities()
            guard helperReady else { throw SSHError.failed("Установленный помощник не прошёл проверку версии") }
            await refresh()
            startPolling()
            startStats()
            note(.ok, "Помощник RouterPilot установлен", "")
        } catch { fail("Установка помощника", error) }
    }

    /// Sets (or clears, when empty) the router's root password. If a password
    /// is already set, `old` must match it. The app then re-authenticates
    /// with the new one so the session is never lost.
    @discardableResult
    func setRouterPassword(_ new: String, old: String = "") async -> Bool {
        if settings?.passwordSet == true, old.isEmpty {
            lastError = "Введите текущий пароль."
            note(.fail, new.isEmpty ? "Пароль роутера снят" : "Пароль роутера установлен", lastError ?? "")
            return false
        }
        let title = new.isEmpty ? "Пароль роутера снят" : (settings?.passwordSet == true ? "Пароль роутера изменён" : "Пароль роутера установлен")
        let ok = await busy(title, new.isEmpty ? "Снимаю пароль…" : "Ставлю пароль…") {
            let payload = old + "\n" + new + "\n"
            _ = try await ssh.helper("set-password", stdin: Data(payload.utf8))
        }
        guard ok else { return false }
        ssh.dropMaster()
        password = new.isEmpty ? nil : new
        if let pw = password, rememberPassword { Keychain.save(pw, for: host) } else { Keychain.delete(for: host) }
        await loadSettings(force: true)
        return true
    }

    func disconnect() {
        if commandRunner == nil { ssh.dropMaster() }
        invalidateSession()
        clearRouterData()
        note(.info, "Отключено", "")
    }

    /// Pushes VPN / speed / protection into the App Group for Home Screen widgets.
    private func publishWidgetSnapshot() {
        WidgetSnapshotStore.publish(
            status: status,
            rate: rates.last,
            connected: connection == .connected,
            routerModel: capabilities?.model ?? settings?.model,
            firmware: capabilities?.firmware ?? settings?.firmware,
            exitCountry: status.flatMap { ExitCountry.cached($0.exitIP) }.map { "\($0.flag) \($0.name)" },
            connectedDevices: onlineDeviceCount,
            watchdogInstalled: capabilities?.watchdog == .available,
            busiestDevice: busiestDeviceLabel
        )
    }

    // MARK: Live stats (every 3 s, cheap)

    private func startStats() {
        statsTask?.cancel()
        previousStats = nil
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.connection == .connected, !self.isBusy {
                    await self.sampleStats()
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func sampleStats() async {
        guard let out = try? await ssh.helper("stats"), let s = StatsSample.parse(out) else { return }
        defer { previousStats = s; latestStats = s }
        guard let p = previousStats else { return }
        let dt = s.time.timeIntervalSince(p.time)
        guard dt > 0.5 else { return }
        func mbps(_ a: Int, _ b: Int) -> Double {
            let d = Double(max(0, a - b))
            return d * 8 / dt / 1_000_000
        }
        let vpnDown = mbps(s.rx["awg0"] ?? 0, p.rx["awg0"] ?? 0) + mbps(s.rx["awg1"] ?? 0, p.rx["awg1"] ?? 0)
        let vpnUp = mbps(s.tx["awg0"] ?? 0, p.tx["awg0"] ?? 0) + mbps(s.tx["awg1"] ?? 0, p.tx["awg1"] ?? 0)
        let wanDown = mbps(s.rx["wan"] ?? 0, p.rx["wan"] ?? 0)
        let wanUp = mbps(s.tx["wan"] ?? 0, p.tx["wan"] ?? 0)
        let busy = Double(s.cpuBusy - p.cpuBusy)
        let idle = Double(s.cpuIdle - p.cpuIdle)
        let cpu = busy + idle > 0 ? busy / (busy + idle) * 100 : 0
        let mem = s.memTotalKB > 0 ? Double(s.memTotalKB - s.memAvailKB) / Double(s.memTotalKB) * 100 : 0
        rates.append(RatePoint(
            time: s.time,
            vpnDown: vpnDown, vpnUp: vpnUp,
            directDown: max(0, wanDown - vpnDown), directUp: max(0, wanUp - vpnUp),
            cpuPercent: cpu, memUsedPercent: mem, load1: s.load1, tempC: s.tempC, conns: s.conns
        ))
        if rates.count > maxRatePoints { rates.removeFirst(rates.count - maxRatePoints) }
        publishWidgetSnapshot()
    }

    func loadUsage() async {
        do {
            let out = try await ssh.helper("usage")
            let parts = out.components(separatedBy: "\n---\n")
            guard parts.count == 2 else { throw SSHError.failed("vnstat вернул неожиданный ответ") }
            usage = UsageReport.parse(daily: Data(parts[0].utf8), monthly: Data(parts[1].utf8))
            usageLoadedAt = Date()
        } catch {
            fail("Статистика потребления", error)
        }
    }

    /// Optional per-MAC accounting. This does not change nlbwmon settings or
    /// force a database commit on the router.
    func loadDeviceTraffic(force: Bool = false) async {
        guard connection == .connected, capabilities?.deviceUsage == .available else { return }
        if !force, let deviceTrafficLoadedAt, Date().timeIntervalSince(deviceTrafficLoadedAt) < 60 { return }
        let generation = sessionID
        do {
            let result = try await ssh.run("sh -s", stdin: Data(DeviceTraffic.probeScript.utf8))
            guard result.ok else { throw SSHError.failed(friendly(result.err)) }
            guard generation == sessionID else { return }
            deviceTraffic = DeviceTraffic.parse(result.out)
            deviceTrafficLoadedAt = Date()
            publishWidgetSnapshot()
        } catch {
            guard !(error is CancellationError) else { return }
            fail("Трафик устройств", error)
        }
    }

    private func startPolling() {
        stopPolling()
        pollTask = Task { [weak self] in
            var cycles = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self else { return }
                if !self.isBusy {
                    await self.refresh()
                    cycles += 1
                    if cycles.isMultiple(of: 3), self.connection == .connected { await self.loadSplit() }
                }
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        statsTask?.cancel()
        statsTask = nil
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
        guard capabilities == nil || helperReady else { return }
        do {
            let out = try await ssh.helper("status")
            status = RouterStatus.parse(out)
            lastRefresh = Date()
            remember("status", out)
            if connection != .connected {
                note(.info, "Связь с роутером восстановлена", "")
            }
            connection = .connected
            pollFailures = 0
            publishWidgetSnapshot()
        } catch {
            guard !(error is CancellationError) else { return }
            pollFailures += 1
            if pollFailures >= 3 || status == nil {
                let msg = friendly(error.localizedDescription)
                if connection == .connected {
                    note(.fail, "Потеряна связь с роутером", msg)
                }
                connection = .failed(msg)
                publishWidgetSnapshot()
            }
        }
    }

    // MARK: Split tunnel

    /// Several pages ask for the device list as they appear together; they
    /// share one request instead of queueing their own.
    /// `force` after a change: a request already under way may predate it.
    func loadSplit(force: Bool = false) async {
        guard connection == .connected, helperReady else { return }
        guard RouterOperation.session == nil || RouterOperation.session == sessionID else { return }
        let generation = sessionID
        if let running = splitTask {
            await running.value
            guard generation == sessionID else { return }
            if !force { return }
        }
        let task = Task { await fetchSplit() }
        splitTask = task
        await task.value
        if generation == sessionID { splitTask = nil }
    }

    private func fetchSplit() async {
        let generation = sessionID
        let ssh = self.ssh
        do {
            async let d = ssh.helper("devices")
            async let dom = ssh.helper("domains")
            async let info: Void = refreshDeviceInfo()
            let devText = try await d, domText = try await dom
            await info
            guard generation == sessionID else { return }
            devices = LANDevice.parse(devText)
            devicesRefreshedAt = Date()
            applyDomains(domText)
            remember("devices", devText)
            remember("domains", domText)
            publishWidgetSnapshot()
            note(.info, "Список устройств обновлён", "\(devices.count) устройств, \(devices.filter(\.online).count) в сети")
        } catch {
            fail("Список устройств и доменов", error)
        }
    }

    private static func parseRegisteredMACs(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { $0.range(of: "^([0-9a-f]{2}:){5}[0-9a-f]{2}$", options: .regularExpression) != nil })
    }

    func loadRegistry() async {
        guard connection == .connected, helperReady else { return }
        let generation = sessionID
        do {
            let output = try await ssh.helper("registered-list")
            guard generation == sessionID else { return }
            registeredMACs = Self.parseRegisteredMACs(output)
            remember("registered-list", output)
        } catch { fail("Реестр устройств", error) }
    }

    /// Registration is a label only. It has no firewall or access effect.
    func setRegistered(_ mac: String, on: Bool) async {
        guard connection == .connected, helperReady else { return }
        let normalized = mac.lowercased()
        guard Self.parseRegisteredMACs(normalized).contains(normalized) else {
            lastError = "Неизвестный MAC-адрес"
            return
        }
        let title = on ? "Устройство зарегистрировано" : "Регистрация устройства снята"
        let ok = await busy(title, "Сохраняю метку устройства…") {
            let result = try await ssh.helper("registered-set", normalized, on ? "on" : "off")
            guard result.contains("ok") else { throw SSHError.failed("Роутер не сохранил метку") }
        }
        if ok { await loadRegistry() }
    }

    // MARK: Device model and picture

    /// Maker, model, kind and SF Symbol of a device (see DeviceIdentity).
    func identity(for device: LANDevice) -> DeviceIdentity {
        DeviceIdentity.resolve(device, info: deviceInfo[device.mac.lowercased()])
    }

    /// Writes this client's `utsname.machine` onto the router, keyed by the
    /// SSH peer's LAN MAC (`set-self-model`). No-op on the simulator.
    private func reportSelfModel() async {
        guard let code = SelfDevice.modelCode else { return }
        _ = try? await ssh.helper("set-self-model", code)
    }

    /// Re-reads `device-info` at most once a minute; the router itself asks
    /// each device at most once a day (a silent one once an hour).
    private func refreshDeviceInfo(force: Bool = false) async {
        let generation = sessionID
        if !force, let at = deviceInfoAt, Date().timeIntervalSince(at) < 60 { return }
        deviceInfoAt = Date()
        guard let out = try? await ssh.helper("device-info") else {
            if generation == sessionID { deviceInfoAt = nil }
            return
        }
        applyDeviceInfo(out)
        remember("device-info", out)
    }

    private func applyDeviceInfo(_ text: String) {
        let parsed = DeviceInfo.parse(text)
        deviceInfo = parsed.devices
        vendorHook = parsed.vendorHook
    }

    /// Turns the DHCP vendor class hook on or off (a hotplug script in
    /// /etc/hotplug.d/dhcp; dnsmasq and its config stay untouched).
    func setVendorHook(_ on: Bool) async {
        _ = await busy(on ? "Класс DHCP устройств: запоминать" : "Класс DHCP устройств: не запоминать",
                       on ? "Ставлю обработчик DHCP…" : "Убираю обработчик DHCP…") {
            _ = try await ssh.helper("set-vendor-hook", on ? "on" : "off")
            await refreshDeviceInfo(force: true)
        }
    }

    // MARK: Device limits

    func loadLimits() async {
        do {
            limits = DeviceLimitsState.parse(try await ssh.helper("ctl-list"))
        } catch {
            fail("Ограничения устройств", error)
        }
    }

    /// Saves one device's limits; an empty `DeviceLimits` removes them.
    func setLimits(_ l: DeviceLimits, name: String) async {
        let body = l.isEmpty ? "clear=1\n" : l.body
        _ = await busy(l.isEmpty ? "\(name): ограничения сняты" : "\(name): ограничения сохранены", "Сохраняю ограничения…") {
            _ = try await ssh.helper("ctl-set", l.mac.lowercased(), stdin: Data(body.utf8))
            await loadLimits()
        }
    }

    private func applyDomains(_ text: String) {
        var direct: [String] = [], vpn: [String] = [], builtin: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let c = line.firstIndex(of: ":") else { continue }
            let kind = line[..<c], name = String(line[line.index(after: c)...])
            switch kind {
            case "direct": direct.append(name)
            case "vpn": vpn.append(name)
            case "builtin": builtin.append(name)
            default: break
            }
        }
        domains = direct
        vpnDomains = vpn
        builtinDomains = builtin
    }

    func saveDomainLists(direct: [String], vpn: [String]) async {
        func clean(_ l: [String]) -> [String] {
            var seen = Set<String>()
            return l.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        let d = clean(direct), v = clean(vpn).filter { !d.contains($0) }
        var body = ""
        for x in d { body += "direct=\(x)\n" }
        for x in v { body += "vpn=\(x)\n" }
        _ = await busy("Домены: напрямую \(d.count), через VPN \(v.count)", "Сохраняю списки доменов…") {
            _ = try await ssh.helper("set-domains", stdin: Data(body.utf8))
            domains = d
            vpnDomains = v
        }
    }

    // MARK: DNS

    func loadDNS() async {
        do {
            let out = try await ssh.helper("dns")
            dns = DNSSettings.parse(out)
            remember("dns", out)
        } catch {
            fail("Настройки DNS", error)
        }
    }

    func saveDNS(ru: [String], global: [String]) async {
        let body = "ru=\(ru.joined(separator: " "))\nglobal=\(global.joined(separator: " "))\n"
        _ = await busy("DNS: российские \(ru.count), глобальные \(global.count)", "Применяю DNS… dnsmasq перезапустится") {
            _ = try await ssh.helper("set-dns", stdin: Data(body.utf8))
            await loadDNS()
            await refresh()
        }
    }

    func setBypass(_ device: LANDevice, on: Bool) async {
        let generation = sessionID
        // Flip the switch right away; put it back if the router says no.
        let idx = index(of: device)
        if let idx { devices[idx].bypass = on }
        let title = on ? "\(device.displayName) (\(device.ip)) → напрямую" : "\(device.displayName) (\(device.ip)) → через VPN"
        let ok = await busy(title, on ? "Пускаю \(device.ip) напрямую…" : "Возвращаю \(device.ip) в туннель…") {
            let out = try await ssh.helper("set-bypass", device.ip, on ? "on" : "off")
            if let n = out.split(separator: "=").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), n > 0 {
                note(.info, "Сброшено соединений устройства: \(n)", "они переоткроются уже по новому пути")
            }
        }
        guard generation == sessionID else { return }
        if let current = index(of: device) { devices[current].bypass = ok ? on : device.bypass }
    }

    // MARK: Keys

    func applyKey(_ config: AWGConfig, to iface: String, originalName: String) async {
        guard config.isComplete else { lastError = config.problems.joined(separator: ", "); return }
        keyResult = nil
        let stamp = Self.stamp()
        let base = originalName
            .replacingOccurrences(of: ".conf", with: "")
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let remote = "/etc/vpnsplit/secrets/\(iface)-\(base)-\(stamp).conf"
        _ = await busy("Новая конфигурация для \(iface) из \(originalName)", "Ставлю конфигурацию на \(iface)… туннель перезапустится") {
            if !savedKeys.contains(where: { $0.activeOn.contains(iface) }) {
                _ = try? await ssh.helper("export-key", iface, "\(iface)-before-\(stamp)")
            }
            let q = SSHClient.quote
            let upload = "umask 077; mkdir -p /etc/vpnsplit/secrets && set -C && cat > \(q(remote)) && \(SSHClient.helperCommand) apply-key \(q(iface)) \(q(remote))"
            let r = try await ssh.run(upload, stdin: Data(config.raw.utf8), connectTimeout: 8)
            guard r.ok else { throw SSHError.failed(friendly(r.err)) }
            keyResult = Self.parseApply(r.out, iface: iface, fallbackEndpoint: config.endpoint, fallbackAddress: config.address)
            await loadKeys()
            await refresh()
        }
    }

    /// Stores a config on the router without applying it to any tunnel.
    func saveKeyOnly(_ config: AWGConfig, originalName: String) async {
        guard config.isComplete else { lastError = config.problems.joined(separator: ", "); return }
        let base = originalName
            .replacingOccurrences(of: ".conf", with: "")
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let remote = "/etc/vpnsplit/secrets/\(base)-\(Self.stamp()).conf"
        _ = await busy("Сохранена конфигурация «\(base)»", "Сохраняю конфигурацию на роутер…") {
            let upload = "umask 077; mkdir -p /etc/vpnsplit/secrets && set -C && cat > \(SSHClient.quote(remote)) && echo ok"
            let r = try await ssh.run(upload, stdin: Data(config.raw.utf8))
            guard r.ok else { throw SSHError.failed(friendly(r.err)) }
            await loadKeys()
        }
    }

    func loadKeys() async {
        do {
            savedKeys = SavedKey.parse(try await ssh.helper("keys"))
        } catch {
            fail("Список сохранённых конфигураций", error)
        }
    }

    /// Switches a tunnel to a config already stored on the router.
    func useKey(_ key: SavedKey, on iface: String) async {
        keyResult = nil
        _ = await busy("\(iface) ← «\(key.title)»", "Переключаю \(iface) на «\(key.title)»… туннель перезапустится") {
            // Keep the current config retrievable before replacing it.
            if !savedKeys.contains(where: { $0.activeOn.contains(iface) }) {
                _ = try? await ssh.helper("export-key", iface, "\(iface)-before-\(Self.stamp())")
            }
            let out = try await ssh.helper("apply-key", iface, "/etc/vpnsplit/secrets/\(key.file)")
            keyResult = Self.parseApply(out, iface: iface, fallbackEndpoint: key.endpoint, fallbackAddress: key.address)
            await loadKeys()
            await refresh()
        }
    }

    func deleteKey(_ key: SavedKey) async {
        _ = await busy("Удалить «\(key.title)»", "Удаляю конфигурацию…") {
            _ = try await ssh.helper("delete-key", key.file)
            await loadKeys()
        }
    }

    func restartTunnel(_ iface: String) async {
        _ = await busy("Перезапуск \(iface)", "Перезапускаю туннель \(iface)…") {
            let out = try await ssh.helper("restart-tunnel", iface)
            let age = Int(out.split(separator: "=").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? -1
            note(.info, "\(iface) после перезапуска", age >= 0 && age < 180 ? "рукопожатие есть" : "рукопожатия пока нет")
            await refresh()
        }
    }

    func setBlocked(_ device: LANDevice, on: Bool) async {
        let generation = sessionID
        let idx = index(of: device)
        if let idx { devices[idx].blocked = on }
        let title = on ? "\(device.displayName) (\(device.ip)): интернет выключен" : "\(device.displayName) (\(device.ip)): интернет включён"
        let ok = await busy(title, on ? "Выключаю интернет для \(device.ip)…" : "Включаю интернет для \(device.ip)…") {
            let out = try await ssh.helper("set-block", device.ip, device.mac.isEmpty ? "-" : device.mac, on ? "on" : "off")
            if let n = out.split(separator: "=").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), n > 0 {
                note(.info, "Сброшено соединений устройства: \(n)", "")
            }
        }
        guard generation == sessionID, let current = index(of: device) else { return }
        devices[current].blocked = ok ? on : device.blocked
        if ok { devices[current].blockedBy = on ? (device.mac.isEmpty ? "ip" : "mac") : "" }
    }

    private func index(of device: LANDevice) -> Int? {
        devices.firstIndex { device.mac.isEmpty ? ($0.mac.isEmpty && $0.ip == device.ip) : $0.mac.lowercased() == device.mac.lowercased() }
    }

    /// Removes an offline device from the router's memory. Deleting its
    /// reservation changes the DHCP config, so that case runs under safe apply.
    func forgetDevice(_ device: LANDevice) async {
        let generation = sessionID
        let title = "\(device.displayName) (\(device.ip)) забыто"
        let work: () async throws -> Void = { [self] in
            let out = try await ssh.helper("forget-device", device.mac.isEmpty ? "-" : device.mac, device.ip)
            if out.contains("direct-kept") {
                note(.info, "Адрес \(device.ip) оставлен в списке «напрямую»", "его уже занимает другое устройство")
            }
            devices.removeAll { $0.ip == device.ip }
        }
        if device.staticName.isEmpty {
            _ = await busy(title, "Удаляю записи об устройстве…", work)
        } else {
            _ = await guarded(["dhcp"], title, "Удаляю записи об устройстве и закрепление адреса…", work)
        }
        guard generation == sessionID else { return }
        await loadSplit(force: true)
        guard generation == sessionID else { return }
        if !device.staticName.isEmpty { await loadLeases() }
    }

    /// Devices associated to one Wi‑Fi radio right now (`WiFiRadio.id`).
    func devices(onRadio id: Int) -> [LANDevice] {
        devices.filter { $0.online && $0.radioID == id }
    }

    /// Blocks made before MAC blocking existed are keyed by IP and would be
    /// lost when DHCP hands the device another address.
    var devicesBlockedByIP: [LANDevice] { devices.filter { $0.blocked && $0.blockedBy == "ip" } }

    func migrateBlocks() async {
        _ = await busy("Блокировки переведены на MAC-адреса", "Перевожу блокировки на MAC-адреса…") {
            let out = try await ssh.helper("migrate-block")
            if out.contains("kept="), !out.contains("kept=0") {
                note(.info, "Часть блокировок осталась по IP", "для этих адресов роутер не знает MAC")
            }
            await loadSplit(force: true)
        }
    }

    /// The app's own name for a device, stored on the router by MAC. Empty
    /// clears it and the automatic name shows again.
    func renameDevice(_ device: LANDevice, to name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = n.isEmpty ? "\(device.ip): своё имя убрано" : "\(device.ip) → «\(n)»"
        _ = await busy(title, "Сохраняю имя устройства…") {
            _ = try await ssh.helper("set-alias", device.mac, n)
            if let i = devices.firstIndex(where: { $0.ip == device.ip }) { devices[i].alias = n }
        }
    }

    private static func parseApply(_ out: String, iface: String, fallbackEndpoint: String, fallbackAddress: String) -> KeyApplyResult {
        var kv: [String: String] = [:]
        for line in out.split(whereSeparator: \.isNewline) {
            if let eq = line.firstIndex(of: "=") {
                kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
            }
        }
        let age = Int(kv["hs_age"] ?? "") ?? -1
        return KeyApplyResult(
            iface: iface,
            endpoint: kv["endpoint"] ?? fallbackEndpoint,
            address: kv["address"] ?? fallbackAddress,
            handshakeAge: age >= 0 ? age : nil
        )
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

    /// Pages opening together share one request, and an answer younger than
    /// a few seconds is reused. `force` after a change made by the app.
    func loadSettings(force: Bool = false) async {
        guard connection != .connected || helperReady else { return }
        guard RouterOperation.session == nil || RouterOperation.session == sessionID else { return }
        let generation = sessionID
        if let running = settingsTask {
            await running.value
            guard generation == sessionID else { return }
            if !force { return }
        }
        if !force, let at = settingsLoadedAt, Date().timeIntervalSince(at) < 3 { return }
        let task = Task { await fetchSettings(refreshCaps: false) }
        settingsTask = task
        await task.value
        if generation == sessionID { settingsTask = nil }
    }

    /// Reads model, firmware, packages and radio abilities again even though
    /// the router says nothing changed.
    func refreshCapabilities() async {
        guard RouterOperation.session == nil || RouterOperation.session == sessionID else { return }
        let generation = sessionID
        if let running = settingsTask { await running.value }
        guard generation == sessionID else { return }
        let task = Task { await fetchSettings(refreshCaps: true) }
        settingsTask = task
        await task.value
        if generation == sessionID { settingsTask = nil }
    }

    private func fetchSettings(refreshCaps: Bool) async {
        let ssh = self.ssh
        do {
            let text = try await ssh.helper("settings")
            if refreshCaps || capsText.isEmpty || Self.value("caps_key", in: text) != Self.value("caps_key", in: capsText) {
                capsText = try await ssh.helper("caps")
                capsUpdatedAt = Date()
                remember("caps", capsText)
            }
            settings = RouterSettings.parse(text + "\n" + capsText)
            settingsLoadedAt = Date()
            remember("settings", text)
        } catch {
            fail("Настройки роутера", error)
        }
    }

    private static func value(_ key: String, in text: String) -> String? {
        let prefix = key + "="
        return text.split(whereSeparator: \.isNewline).first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    func setMode(_ mode: PathMode) async {
        _ = await busy("Режим: \(mode.title)", "Переключаю маршрутизацию…") {
            let reply = try await ssh.helper("set-mode", mode.rawValue)
            guard Self.value("mode", in: reply) == mode.rawValue else {
                throw SSHError.failed("Роутер не подтвердил применение режима. Обновите подключение и повторите попытку.")
            }
            if mode == .full {
                let state = Self.value("state", in: reply)
                guard state == "awg0" || state == "awg1" else {
                    throw SSHError.failed("Правила «Всё через VPN» применены, но VPN-туннель пока не активен. Проверьте состояние туннелей.")
                }
            }
            settings?.mode = mode
            try? await Task.sleep(for: .seconds(2))
            await refresh()
        }
    }

    func saveWiFi(_ radio: WiFiRadio) async {
        var body = "on=\(radio.on ? 1 : 0)\n"
        body += "ssid=\(radio.ssid)\n"
        if !radio.key.isEmpty { body += "key=\(radio.key)\n" }
        if !radio.channel.isEmpty { body += "channel=\(radio.channel)\n" }
        if !radio.htmode.isEmpty { body += "htmode=\(radio.htmode)\n" }
        if !radio.encryption.isEmpty { body += "encryption=\(radio.encryption)\n" }
        body += "hidden=\(radio.hidden ? 1 : 0)\n"
        body += "txpower=\(radio.txpower)\n"
        _ = await guarded(["wireless"], "Wi‑Fi \(radio.bandTitle): «\(radio.ssid)», \(radio.on ? "включена" : "выключена")", "Применяю настройки Wi‑Fi…") {
            _ = try await ssh.helper("set-wifi", String(radio.id), stdin: Data(body.utf8))
            try? await Task.sleep(for: .seconds(3))
            await loadSettings(force: true)
        }
    }

    // MARK: Wi‑Fi air

    /// Channel load, allowed channels and neighbours. Takes about
    /// `seconds` + 1 s: the router samples air time over that window.
    /// Read-only, clients notice nothing.
    func loadAir(seconds: Int = 2) async {
        do {
            let out = try await ssh.helper("wifi-air", String(min(max(seconds, 1), 10)))
            air = WiFiAir.parse(out)
            remember("wifi-air", out)
        } catch {
            fail("Загрузка каналов Wi‑Fi", error)
        }
    }

    /// Full scan of every channel on one radio, then `loadAir`. The radio
    /// leaves its channel for a few dozen ms per channel, so video calls
    /// and games on that band may stutter for a few seconds: ask the user
    /// first.
    func scanAir(radio: Int) async {
        let band = air?.radios.first { $0.id == radio }?.bandTitle ?? "Wi‑Fi"
        _ = await busy("Сканирование эфира \(band)", "Сканирую каналы \(band)… связь может на миг прерваться") {
            _ = try await ssh.helper("wifi-scan", String(radio))
            await loadAir(seconds: 1)
        }
    }

    /// Moves a radio to another channel (and width, when `width` differs)
    /// through set-wifi with a rollback armed: clients reconnect, and if the
    /// app loses the router the old channel comes back by itself.
    func setChannel(radio: Int, channel: Int, width: Int? = nil) async {
        let generation = sessionID
        guard let r = settings?.radios.first(where: { $0.id == radio }) else { return }
        var body = "channel=\(channel)\n"
        var title = "Wi‑Fi \(r.bandTitle): канал \(channel)"
        if let width, let mode = Self.htmode(r, width: width), mode != r.htmode {
            body += "htmode=\(mode)\n"
            title += ", \(width) МГц"
        }
        _ = await guarded(["wireless"], title, "Переключаю канал… устройства на миг отключатся от Wi‑Fi") {
            _ = try await ssh.helper("set-wifi", String(radio), stdin: Data(body.utf8))
            try? await Task.sleep(for: .seconds(3))
            await loadSettings(force: true)
        }
        guard generation == sessionID else { return }
        await loadAir(seconds: 1)
    }

    func applyRecommendation(_ rec: WiFiAir.Radio.Recommendation, radio: Int) async {
        await setChannel(radio: radio, channel: rec.channel, width: rec.width)
    }

    /// htmode for `width` MHz in the standard the radio uses now (HE80 → HE20).
    private static func htmode(_ r: WiFiRadio, width: Int) -> String? {
        let prefix = r.htmode.prefix { $0.isLetter }
        let p = prefix.isEmpty ? (r.htmodes.contains { $0.hasPrefix("HE") } ? "HE" : "VHT") : String(prefix)
        let mode = "\(p)\(width)"
        return r.htmodes.isEmpty || r.htmodes.contains(mode) ? mode : nil
    }

    func setHostname(_ name: String) async {
        guard name.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil else {
            lastError = "Имя роутера: только латинские буквы, цифры и дефис, без пробелов."
            return
        }
        _ = await guarded(["system"], "Имя роутера: \(name)", "Меняю имя роутера…") {
            _ = try await ssh.helper("set-hostname", name)
            await loadSettings(force: true)
            await refresh()
        }
    }

    func setTimeZone(_ tz: TimeZoneChoice) async {
        _ = await busy("Часовой пояс: \(tz.title)", "Меняю часовой пояс…") {
            _ = try await ssh.helper("set-timezone", tz.zonename, tz.tz)
            await loadSettings(force: true)
        }
    }

    func setWatchdogEnabled(_ on: Bool) async {
        _ = await busy(on ? "Сторож включён" : "Сторож выключен", on ? "Включаю сторож…" : "Выключаю сторож…") {
            _ = try await ssh.helper("set-watchdog", on ? "on" : "off")
            try? await Task.sleep(for: .seconds(1))
            await loadSettings(force: true)
            await refresh()
        }
    }

    func setWatchdogParams(interval: Int, fails: Int, oks: Int) async {
        _ = await busy("Сторож: проверка раз в \(interval) с, переключение после \(fails) промахов, возврат после \(oks) успехов", "Меняю настройки сторожа…") {
            _ = try await ssh.helper("set-watchdog-params", String(interval), String(fails), String(oks))
            await loadSettings(force: true)
        }
    }

    // MARK: Home network

    func loadLeases() async {
        do {
            let out = try await ssh.helper("leases")
            leases = StaticLease.parse(out)
            remember("leases", out)
        } catch {
            fail("Закреплённые адреса", error)
        }
    }

    func addLease(name: String, mac: String, ip: String) async {
        _ = await busy("\(name): закреплён адрес \(ip)", "Закрепляю адрес…") {
            _ = try await ssh.helper("set-name", ip, mac, name)
            await loadLeases()
        }
    }

    func deleteLease(_ lease: StaticLease) async {
        _ = await guarded(["dhcp"], "\(lease.name): адрес \(lease.ip) больше не закреплён", "Снимаю закрепление…") {
            _ = try await ssh.helper("delete-lease", lease.mac)
            await loadLeases()
        }
    }

    func setDHCP(start: Int, limit: Int, lease: String) async {
        _ = await guarded(["dhcp"], "Раздача адресов: с .\(start), \(limit) шт., аренда \(lease)", "Меняю настройки DHCP…") {
            _ = try await ssh.helper("set-dhcp", String(start), String(limit), lease)
            await loadSettings(force: true)
        }
    }

    func setUPnP(_ on: Bool) async {
        _ = await guarded(["upnpd"], on ? "UPnP включён" : "UPnP выключен", on ? "Включаю UPnP…" : "Выключаю UPnP…") {
            _ = try await ssh.helper("set-upnp", on ? "on" : "off")
            await loadSettings(force: true)
        }
    }

    // MARK: Ad blocking

    func loadAdblock() async {
        do {
            let out = try await ssh.helper("adblock")
            adblock = AdblockStatus.parse(out)
            remember("adblock", out)
        } catch {
            fail("Блокировка рекламы", error)
        }
    }

    func saveAdblock(enabled: Bool, lists: Set<Int>) async {
        let body = lists.sorted().map(String.init).joined(separator: "\n") + "\n"
        let title = enabled ? "Блокировка рекламы: включена, списков \(lists.count)" : "Блокировка рекламы выключена"
        _ = await busy(title, enabled ? "Скачиваю списки и перезапускаю DNS… это может занять минуту" : "Выключаю блокировку рекламы…") {
            _ = try await ssh.helper("set-adblock", enabled ? "on" : "off", stdin: Data(body.utf8))
            await loadAdblock()
        }
    }

    // MARK: System

    func setLEDs(_ on: Bool) async {
        _ = await busy(on ? "Индикаторы включены" : "Индикаторы погашены", on ? "Включаю индикаторы…" : "Гашу индикаторы…") {
            _ = try await ssh.helper("set-leds", on ? "on" : "off")
            await loadSettings(force: true)
        }
    }

    func setRebootSchedule(_ s: RebootSchedule) async {
        let args = s.enabled ? [String(s.minute), String(s.hour), s.weekday.map(String.init) ?? "*"] : ["off"]
        let when = s.weekday.map { "каждое \(RebootSchedule.weekdays[$0])" } ?? "каждый день"
        let title = s.enabled ? "Плановая перезагрузка: \(when) в \(String(format: "%02d:%02d", s.hour, s.minute))" : "Плановая перезагрузка выключена"
        _ = await busy(title, "Сохраняю расписание…") {
            _ = try await ssh.helper(["set-reboot-schedule"] + args)
            await loadSettings(force: true)
        }
    }

    /// Full settings archive from `sysupgrade -b`. Nil on failure.
    func downloadBackup() async -> Data? {
        var data: Data?
        _ = await busy("Резервная копия настроек", "Собираю архив настроек на роутере…") {
            let out = try await ssh.helper("backup")
            guard let d = Data(base64Encoded: out.replacingOccurrences(of: "\n", with: "")), !d.isEmpty else {
                throw SSHError.failed("Роутер вернул пустой архив.")
            }
            data = d
        }
        return data
    }

    // MARK: Diagnostics

    /// Runs ping / traceroute / nslookup on the router and returns its output.
    func diagnose(_ kind: String, host: String, via: String) async -> String? {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard h.range(of: "^[A-Za-z0-9.:-]+$", options: .regularExpression) != nil, !h.hasPrefix("-") else {
            lastError = "Адрес: латиница, цифры, точки и дефис, без http:// и пути."
            return nil
        }
        do {
            let out = try await ssh.helper(["diag", kind, h] + (via.isEmpty ? [] : [via]))
            note(.info, "Диагностика: \(kind) \(h)" + (via.isEmpty ? "" : " через \(via)"), "")
            return out
        } catch {
            fail("Диагностика \(kind) \(h)", error)
            return nil
        }
    }

    func checkPath(_ host: String) async -> PathCheck? {
        guard let out = await diagnose("path", host: host, via: "") else { return nil }
        return PathCheck.parse(out, host: host)
    }

    func restartWiFi() async {
        _ = await busy("Перезапуск Wi‑Fi", "Перезапускаю Wi‑Fi…") {
            _ = try await ssh.helper("restart-wifi")
        }
    }

    func rebootRouter() async {
        let generation = sessionID
        let ok = await busy("Перезагрузка роутера", "Отправляю команду перезагрузки…") {
            _ = try await ssh.helper("reboot")
        }
        guard ok else { return }
        stopPolling()
        if commandRunner == nil { ssh.dropMaster() }
        status = nil
        settings = nil
        connection = .connecting
        busyText = "Роутер перезагружается, жду его возвращения…"
        isBusy = true
        defer { if generation == sessionID { isBusy = false; busyText = "" } }
        try? await Task.sleep(for: .seconds(25))
        for _ in 0..<20 {
            guard generation == sessionID else { return }
            let probe = try? await ssh.run("echo up", connectTimeout: 4, retry: false)
            if probe?.ok == true { break }
            try? await Task.sleep(for: .seconds(5))
        }
        guard generation == sessionID else { return }
        await connect()
    }

    // MARK: Safe apply

    /// Runs a change that can cut the app off from the router (Wi‑Fi, DHCP…)
    /// with an automatic rollback armed on the router first. The user then has
    /// `confirmSeconds` to keep it; silence or a lost connection restores the
    /// old settings.
    @discardableResult
    private func guarded(_ configs: [String], _ title: String, _ text: String, _ work: () async throws -> Void) async -> Bool {
        let generation = sessionID
        let wasPending = pendingConfirm != nil
        var armed = false
        var dropped = false
        let ok = await busy(title, text) {
            _ = try await ssh.helper(["safe-arm", String(Self.confirmSeconds)] + configs, stdin: Data((title + "\n").utf8))
            armed = true
            do {
                try await work()
            } catch where SSHClient.isTransient(error.localizedDescription) {
                // The change itself can drop the link (new Wi‑Fi settings).
                dropped = true
            }
        }
        guard generation == sessionID else { return false }
        if ok {
            await syncPending(attempts: dropped ? 10 : 1)
        } else if armed {
            // The router rejected the values before changing anything.
            if wasPending { await syncPending(attempts: 1) } else { _ = try? await ssh.helper("safe-rollback") }
        }
        return ok
    }

    /// Reads what the router is waiting to roll back. Retries while the
    /// connection comes back after a change.
    func syncPending(attempts: Int) async {
        let generation = sessionID
        let ssh = self.ssh
        for i in 0..<max(attempts, 1) {
            guard generation == sessionID else { return }
            if let out = try? await ssh.helper("safe-status") {
                let now = PendingChange.parse(out)
                if now == nil, let old = pendingConfirm {
                    // Settled while we were away: rolled back on timeout, or
                    // kept from another device. Show whatever is there now.
                    setPending(nil)
                    note(.info, "Роутер больше не ждёт подтверждения", old.titles.joined(separator: "; "))
                    await reloadAfterRollback()
                } else {
                    setPending(now)
                }
                return
            }
            if i < attempts - 1 { try? await Task.sleep(for: .seconds(3)) }
        }
    }

    func confirmPending() async {
        let generation = sessionID
        guard let p = pendingConfirm else { return }
        let ok = await busy("Изменения оставлены: \(p.titles.joined(separator: "; "))", "Подтверждаю изменения…") {
            let out = try await ssh.helper("safe-confirm")
            if out.contains("nothing pending") {
                throw SSHError.failed("Не успели: роутер уже вернул прежние настройки.")
            }
        }
        guard generation == sessionID else { return }
        setPending(nil)
        if !ok { await reloadAfterRollback() }
    }

    func revertPending() async {
        let generation = sessionID
        guard let p = pendingConfirm else { return }
        _ = await busy("Возвращены прежние настройки: \(p.titles.joined(separator: "; "))", "Возвращаю как было…") {
            _ = try await ssh.helper("safe-rollback")
        }
        guard generation == sessionID else { return }
        setPending(nil)
        await reloadAfterRollback()
    }

    private func setPending(_ p: PendingChange?) {
        pendingConfirm = p
        pendingTask?.cancel()
        guard let p else { return }
        pendingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(p.deadline.timeIntervalSinceNow, 0) + 3))
            guard !Task.isCancelled, let self, self.pendingConfirm == p else { return }
            self.pendingConfirm = nil
            self.note(.info, "Роутер вернул прежние настройки", p.titles.joined(separator: "; ") + " — изменения не подтвердили вовремя")
            await self.reloadAfterRollback()
        }
    }

    private func reloadAfterRollback() async {
        let generation = sessionID
        try? await Task.sleep(for: .seconds(3))
        guard generation == sessionID else { return }
        await loadSettings(force: true)
        guard generation == sessionID else { return }
        await loadLeases()
    }

    // MARK: Helpers

    /// Wraps a router action: shows the busy banner, records the outcome in the
    /// activity log, flashes a success toast. Returns whether it succeeded.
    @discardableResult
    private func busy(_ title: String, _ text: String, _ work: () async throws -> Void) async -> Bool {
        let generation = sessionID
        guard RouterOperation.session == nil || RouterOperation.session == generation else { return false }
        guard !isBusy else { return false }
        isBusy = true
        busyText = text
        lastError = nil
        defer { if generation == sessionID { isBusy = false; busyText = "" } }
        let started = Date()
        do {
            try await RouterOperation.$session.withValue(generation) { try await work() }
            guard generation == sessionID else { return false }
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
        guard !(error is CancellationError) else { return }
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
            #if os(iOS)
            return "Роутер не отвечает по адресу \(host). Проверьте, что iPhone подключён к Wi‑Fi роутера и что приложению разрешён доступ к локальной сети (Настройки → Конфиденциальность → Локальная сеть)."
            #else
            return "Роутер не отвечает по адресу \(host). Проверьте, что Mac в сети роутера, и что к нему не подключены сразу два интерфейса в одной подсети."
            #endif
        }
        if e.contains("current password is wrong") {
            return "Текущий пароль неверный."
        }
        if e.contains("current password required") {
            return "Введите текущий пароль."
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
        UUID().uuidString
    }
}
