import Foundation
import Observation
import CryptoKit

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
    /// Multi-router store. Z6 binds a selector to `profiles` / `selectProfile`.
    let deviceManager = DeviceManager()

    /// Host of the selected profile (ConnectView and legacy call sites).
    var host: String {
        get { deviceManager.selected.endpoint.host }
        set { deviceManager.updateSelectedHost(newValue) }
    }

    /// SSH/HTTPS endpoint of the selected profile.
    var selectedEndpoint: RouterEndpoint { deviceManager.selected.endpoint }

    /// Saved routers for the Z6 profile selector.
    var profiles: [RouterProfile] { deviceManager.profiles }

    var selectedProfileID: UUID { deviceManager.selectedID }

    var selectedProfile: RouterProfile { deviceManager.selected }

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
    var dns: DNSSettings?
    var lastRefresh: Date?
    var devices: [LANDevice] = []
    var devicesRefreshedAt: Date?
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
    var leases: [StaticLease] = []
    var adblock: AdblockStatus?
    /// Catalog modules over opkg/apk (`loadModules`). Сторож is not included.
    var modules: PackageCatalogState?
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
    static let confirmSeconds = 90

    private var pollTask: Task<Void, Never>?
    private var pendingTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private var successTask: Task<Void, Never>?
    private var pollFailures = 0
    private var previousStats: StatsSample?
    private let maxRatePoints = 240   // 240 × 3 s = 12 minutes on screen

    /// Live transport for the selected profile (SSH today; HTTPS seam throws).
    private var transport: any RouterTransport {
        let ep = deviceManager.selected.endpoint
        switch ep.kind {
        case .ssh:
            return SSHTransport(endpoint: ep, password: password)
        case .https:
            return UbusHTTPSTransport(endpoint: ep, password: password)
        }
    }

    private var backgroundedAt: Date?

    /// Last answers on disk, so pages show data before the router replies.
    private var cache = RouterCache()
    private var cacheHost = ""
    /// Output of `caps`: model, firmware, packages, radio abilities. Fetched
    /// again only when the router's caps_key changes or on request.
    private var capsText = ""
    /// Parsed capabilities engine snapshot (Z3). Nil until caps (or cache) load.
    var capabilities: RouterCapabilities?
    /// When `caps` was last read from the router (from the cache until then).
    var capsUpdatedAt: Date?
    private var settingsLoadedAt: Date?
    private var settingsTask: Task<Void, Never>?
    private var splitTask: Task<Void, Never>?

    public init() {}

    public func start() async {
        if password == nil, rememberPassword {
            password = Keychain.password(forProfile: deviceManager.selectedID)
        }
        restoreCache()
        await connect()
    }

    // MARK: - Profile API (Z6 selector)

    /// Switches the active router. Drops the old session and reconnects.
    func selectProfile(_ id: UUID, reconnect: Bool = true) async {
        guard id != deviceManager.selectedID else { return }
        disconnect()
        deviceManager.select(id)
        password = rememberPassword ? Keychain.password(forProfile: id) : nil
        cacheHost = ""
        restoreCache()
        if reconnect { await connect() }
    }

    @discardableResult
    func addProfile(
        name: String? = nil,
        host: String,
        port: Int = 22,
        username: String = "root",
        kind: RouterTransportKind = .ssh
    ) -> RouterProfile {
        deviceManager.addProfile(name: name, host: host, port: port, username: username, kind: kind)
    }

    func renameProfile(_ id: UUID, to name: String) {
        deviceManager.rename(id, to: name)
    }

    @discardableResult
    func removeProfile(_ id: UUID) async -> Bool {
        let wasSelected = id == deviceManager.selectedID
        guard deviceManager.remove(id) else { return false }
        if wasSelected {
            password = rememberPassword ? Keychain.password(forProfile: deviceManager.selectedID) : nil
            cacheHost = ""
            restoreCache()
            await connect()
        }
        return true
    }

    /// Updates SSH user/port (or transport kind) on the selected profile.
    func updateSelectedEndpoint(
        host: String? = nil,
        port: Int? = nil,
        username: String? = nil,
        kind: RouterTransportKind? = nil
    ) {
        deviceManager.updateSelectedEndpoint(host: host, port: port, username: username, kind: kind)
    }

    /// Fills the pages from the last session with this router.
    private func restoreCache() {
        guard cacheHost != host else { return }
        cacheHost = host
        cache = RouterCache.load(host: host)
        capsText = cache["caps"] ?? ""
        capsUpdatedAt = cache.times["caps"]
        settingsLoadedAt = nil
        if !capsText.isEmpty {
            var caps = RouterCapabilities.parse(capsText)
            if let t = cache["settings"] { caps.apply(settings: t) }
            capabilities = caps
        } else {
            capabilities = nil
        }
        if let t = cache["settings"] { settings = RouterSettings.parse(t + "\n" + capsText) }
        if let t = cache["status"] { status = RouterStatus.parse(t); lastRefresh = cache.times["status"] }
        if let t = cache["devices"] {
            let at = cache.times["devices"] ?? Date()
            devices = LANDevice.parse(t, at: at)
            devicesRefreshedAt = at
        }
        if let t = cache["domains"] { applyDomains(t) }
        if let t = cache["leases"] { leases = StaticLease.parse(t) }
        if let t = cache["dns"] { dns = DNSSettings.parse(t) }
        if let t = cache["adblock"] { adblock = AdblockStatus.parse(t) }
        if let t = cache["pkg-status"] { modules = PackageCatalogState.parse(t) }
        if let t = cache["wifi-air"] { air = WiFiAir.parse(t, at: cache.times["wifi-air"] ?? Date()) }
        deviceInfoAt = nil
        if let t = cache["device-info"] { applyDeviceInfo(t) }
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
    /// After sleep the control master still holds a TCP session the router
    /// dropped long ago; requests riding on it would hang until keepalives
    /// give up. Open a fresh one, giving Wi‑Fi a few seconds to come back.
    public func didWake() async {
        transport.dropMaster()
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
        switch connection {
        case .connected:
            // A Wi‑Fi change may have sent the user away while the
            // rollback timer kept running on the router.
            await syncPending(attempts: attempts)
            await refresh()
        case .failed where !needsPassword: await connect()
        default: break
        }
    }

    /// The router was reflashed or replaced: trust the key it presents now.
    func trustNewHostKey() async {
        SSHClient.forgetHostKey(host, port: selectedEndpoint.port)
        hostKeyChanged = false
        note(.info, "Ключ роутера \(host) сброшен", "новый ключ будет запомнен при подключении")
        await connect()
    }

    // MARK: Connection

    /// Tries the stored password (or none). If the router wants a password we
    /// do not have, stops with `needsPassword` so the user can type one.
    func connect(with typed: String? = nil) async {
        if cacheHost != host {
            status = nil; settings = nil; devices = []; leases = []; dns = nil; adblock = nil; air = nil
            capabilities = nil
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
        if password == nil, rememberPassword {
            password = Keychain.password(forProfile: deviceManager.selectedID)
        }
        do {
            let layout = VPNBackends.current
            let install = "mkdir -p \(layout.root) && cat > \(RouterHelperScript.path) && chmod 755 \(RouterHelperScript.path) && echo installed"
            var r = try await transport.exec(install, stdin: Data(RouterHelperScript.text.utf8), connectTimeout: 6, retry: true)
            if r.authFailed, password != nil {
                // Stored password is stale or the router currently has none.
                // Blank login is only a session fallback — keep the Keychain
                // copy so the user can type the same password again.
                let blank = SSHTransport(endpoint: selectedEndpoint, password: nil)
                let r2 = try await blank.exec(install, stdin: Data(RouterHelperScript.text.utf8), connectTimeout: 6, retry: true)
                if r2.ok { password = nil; r = r2 }
            }
            if r.authFailed {
                needsPassword = true
                if password != nil { Keychain.delete(forProfile: deviceManager.selectedID) }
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
            guard r.ok, r.out.contains("installed") else {
                throw SSHError.failed(friendly(r.err))
            }
            if let pw = password {
                if rememberPassword {
                    Keychain.save(pw, forProfile: deviceManager.selectedID)
                } else {
                    Keychain.delete(forProfile: deviceManager.selectedID)
                }
            }
            connection = .connected
            note(.info, "Подключено к \(host)", password == nil ? "вход без пароля, помощник pilot.sh обновлён" : "вход по паролю, помощник pilot.sh обновлён")
            // iPhone/iPad never put their product id into mDNS; tell the
            // router ours so device-info / DeviceArt can show the right picture.
            await reportSelfModel()
            await syncPending(attempts: 1)
            await refresh()
            startPolling()
            startStats()
        } catch {
            connection = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            note(.fail, "Подключение к \(host)", error.localizedDescription)
            stopPolling()
        }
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
            _ = try await transport.helper("set-password", stdin: Data(payload.utf8))
        }
        guard ok else { return false }
        transport.dropMaster()
        password = new.isEmpty ? nil : new
        if let pw = password, rememberPassword {
            Keychain.save(pw, forProfile: deviceManager.selectedID)
        } else {
            Keychain.delete(forProfile: deviceManager.selectedID)
        }
        await loadSettings(force: true)
        return true
    }

    func forgetPassword() {
        Keychain.delete(forProfile: deviceManager.selectedID)
        note(.info, "Сохранённый пароль удалён", "при следующем запуске приложение спросит его снова")
    }

    func disconnect() {
        stopPolling()
        transport.dropMaster()
        connection = .disconnected
        status = nil
        settings = nil
        latestStats = nil
        previousStats = nil
        note(.info, "Отключено", "")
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
        guard let out = try? await transport.helper("stats"), let s = StatsSample.parse(out) else { return }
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
    }

    func loadUsage() async {
        do {
            let out = try await transport.helper("usage")
            let parts = out.components(separatedBy: "\n---\n")
            guard parts.count == 2 else { throw SSHError.failed("vnstat вернул неожиданный ответ") }
            usage = UsageReport.parse(daily: Data(parts[0].utf8), monthly: Data(parts[1].utf8))
            usageLoadedAt = Date()
        } catch {
            fail("Статистика потребления", error)
        }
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
        do {
            let out = try await transport.helper("status")
            status = RouterStatus.parse(out)
            lastRefresh = Date()
            remember("status", out)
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

    /// Several pages ask for the device list as they appear together; they
    /// share one request instead of queueing their own.
    /// `force` after a change: a request already under way may predate it.
    func loadSplit(force: Bool = false) async {
        if let running = splitTask {
            await running.value
            if !force { return }
        }
        let task = Task { await fetchSplit() }
        splitTask = task
        await task.value
        splitTask = nil
    }

    private func fetchSplit() async {
        do {
            async let d = transport.helper("devices")
            async let dom = transport.helper("domains")
            async let info: Void = refreshDeviceInfo()
            let devText = try await d, domText = try await dom
            await info
            devices = LANDevice.parse(devText)
            devicesRefreshedAt = Date()
            applyDomains(domText)
            remember("devices", devText)
            remember("domains", domText)
            note(.info, "Список устройств обновлён", "\(devices.count) устройств, \(devices.filter(\.online).count) в сети")
        } catch {
            fail("Список устройств и доменов", error)
        }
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
        _ = try? await transport.helper("set-self-model", code)
    }

    /// Re-reads `device-info` at most once a minute; the router itself asks
    /// each device at most once a day (a silent one once an hour).
    private func refreshDeviceInfo(force: Bool = false) async {
        if !force, let at = deviceInfoAt, Date().timeIntervalSince(at) < 60 { return }
        deviceInfoAt = Date()
        guard let out = try? await transport.helper("device-info") else { deviceInfoAt = nil; return }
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
            _ = try await transport.helper("set-vendor-hook", on ? "on" : "off")
            await refreshDeviceInfo(force: true)
        }
    }

    // MARK: Device limits

    func loadLimits() async {
        do {
            limits = DeviceLimitsState.parse(try await transport.helper("ctl-list"))
        } catch {
            fail("Ограничения устройств", error)
        }
    }

    /// Saves one device's limits; an empty `DeviceLimits` removes them.
    func setLimits(_ l: DeviceLimits, name: String) async {
        let body = l.isEmpty ? "clear=1\n" : l.body
        _ = await busy(l.isEmpty ? "\(name): ограничения сняты" : "\(name): ограничения сохранены", "Сохраняю ограничения…") {
            _ = try await transport.helper("ctl-set", l.mac.lowercased(), stdin: Data(body.utf8))
            await loadLimits()
        }
    }

    /// Lifts every device limit at once.
    func clearAllLimits() async {
        _ = await busy("Все ограничения устройств сняты", "Снимаю ограничения…") {
            _ = try await transport.helper("ctl-clear")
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
            _ = try await transport.helper("set-domains", stdin: Data(body.utf8))
            domains = d
            vpnDomains = v
        }
    }

    // MARK: DNS

    func loadDNS() async {
        do {
            let out = try await transport.helper("dns")
            dns = DNSSettings.parse(out)
            remember("dns", out)
        } catch {
            fail("Настройки DNS", error)
        }
    }

    func saveDNS(ru: [String], global: [String]) async {
        let body = "ru=\(ru.joined(separator: " "))\nglobal=\(global.joined(separator: " "))\n"
        _ = await busy("DNS: российские \(ru.count), глобальные \(global.count)", "Применяю DNS… dnsmasq перезапустится") {
            _ = try await transport.helper("set-dns", stdin: Data(body.utf8))
            await loadDNS()
            await refresh()
        }
    }

    func setBypass(_ device: LANDevice, on: Bool) async {
        // Flip the switch right away; put it back if the router says no.
        let idx = devices.firstIndex(where: { $0.ip == device.ip })
        if let idx { devices[idx].bypass = on }
        let title = on ? "\(device.displayName) (\(device.ip)) → напрямую" : "\(device.displayName) (\(device.ip)) → через VPN"
        let ok = await busy(title, on ? "Пускаю \(device.ip) напрямую…" : "Возвращаю \(device.ip) в туннель…") {
            let out = try await transport.helper("set-bypass", device.ip, on ? "on" : "off")
            if let n = out.split(separator: "=").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), n > 0 {
                note(.info, "Сброшено соединений устройства: \(n)", "они переоткроются уже по новому пути")
            }
        }
        if !ok, let idx { devices[idx].bypass = !on }
    }

    // MARK: Keys

    func applyKey(_ config: AWGConfig, to iface: String, originalName: String) async {
        keyResult = nil
        let stamp = Self.stamp()
        let base = originalName
            .replacingOccurrences(of: ".conf", with: "")
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let secrets = VPNBackends.current.secretsDir
        let remote = "\(secrets)/\(iface)-\(base)-\(stamp).conf"
        _ = await busy("Новая конфигурация для \(iface) из \(originalName)", "Ставлю конфигурацию на \(iface)… туннель перезапустится") {
            if !savedKeys.contains(where: { $0.activeOn.contains(iface) }) {
                _ = try? await transport.helper("export-key", iface, "\(iface)-before-\(stamp)")
            }
            let q = SSHClient.quote
            let upload = "umask 077; mkdir -p \(secrets) && cat > \(q(remote)) && \(SSHClient.helperCommand) apply-key \(q(iface)) \(q(remote))"
            let r = try await transport.exec(upload, stdin: Data(config.raw.utf8), connectTimeout: 8)
            guard r.ok else { throw SSHError.failed(friendly(r.err)) }
            keyResult = Self.parseApply(r.out, iface: iface, fallbackEndpoint: config.endpoint, fallbackAddress: config.address)
            await loadKeys()
            await refresh()
        }
    }

    /// Stores a config on the router without applying it to any tunnel.
    func saveKeyOnly(_ config: AWGConfig, originalName: String) async {
        let base = originalName
            .replacingOccurrences(of: ".conf", with: "")
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let secrets = VPNBackends.current.secretsDir
        let remote = "\(secrets)/\(base).conf"
        _ = await busy("Сохранена конфигурация «\(base)»", "Сохраняю конфигурацию на роутер…") {
            let upload = "umask 077; mkdir -p \(secrets) && cat > \(SSHClient.quote(remote)) && echo ok"
            let r = try await transport.exec(upload, stdin: Data(config.raw.utf8))
            guard r.ok else { throw SSHError.failed(friendly(r.err)) }
            await loadKeys()
        }
    }

    func loadKeys() async {
        do {
            savedKeys = SavedKey.parse(try await transport.helper("keys"))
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
                _ = try? await transport.helper("export-key", iface, "\(iface)-before-\(Self.stamp())")
            }
            let out = try await transport.helper("apply-key", iface, "\(VPNBackends.current.secretsDir)/\(key.file)")
            keyResult = Self.parseApply(out, iface: iface, fallbackEndpoint: key.endpoint, fallbackAddress: key.address)
            await loadKeys()
            await refresh()
        }
    }

    func deleteKey(_ key: SavedKey) async {
        _ = await busy("Удалить «\(key.title)»", "Удаляю конфигурацию…") {
            _ = try await transport.helper("delete-key", key.file)
            await loadKeys()
        }
    }

    func restartTunnel(_ iface: String) async {
        _ = await busy("Перезапуск \(iface)", "Перезапускаю туннель \(iface)…") {
            let out = try await transport.helper("restart-tunnel", iface)
            let age = Int(out.split(separator: "=").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? -1
            note(.info, "\(iface) после перезапуска", age >= 0 && age < 180 ? "рукопожатие есть" : "рукопожатия пока нет")
            await refresh()
        }
    }

    func setBlocked(_ device: LANDevice, on: Bool) async {
        let idx = devices.firstIndex(where: { $0.ip == device.ip })
        if let idx { devices[idx].blocked = on }
        let title = on ? "\(device.displayName) (\(device.ip)): интернет выключен" : "\(device.displayName) (\(device.ip)): интернет включён"
        let ok = await busy(title, on ? "Выключаю интернет для \(device.ip)…" : "Включаю интернет для \(device.ip)…") {
            let out = try await transport.helper("set-block", device.ip, device.mac.isEmpty ? "-" : device.mac, on ? "on" : "off")
            if let n = out.split(separator: "=").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), n > 0 {
                note(.info, "Сброшено соединений устройства: \(n)", "")
            }
        }
        if !ok, let idx { devices[idx].blocked = !on }
        if ok, let idx { devices[idx].blockedBy = on ? (device.mac.isEmpty ? "ip" : "mac") : "" }
    }

    /// Removes an offline device from the router's memory. Deleting its
    /// reservation changes the DHCP config, so that case runs under safe apply.
    func forgetDevice(_ device: LANDevice) async {
        let title = "\(device.displayName) (\(device.ip)) забыто"
        let work: () async throws -> Void = { [self] in
            let out = try await transport.helper("forget-device", device.mac.isEmpty ? "-" : device.mac, device.ip)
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
        await loadSplit(force: true)
        if !device.staticName.isEmpty { await loadLeases() }
    }

    /// Devices associated to one Wi‑Fi radio right now (`WiFiRadio.id`).
    func devices(onRadio id: Int) -> [LANDevice] {
        devices.filter { $0.online && $0.radioID == id }
    }

    /// Devices seen on a LAN port right now.
    var wiredDevices: [LANDevice] { devices.filter { $0.online && $0.isWired } }

    /// Blocks made before MAC blocking existed are keyed by IP and would be
    /// lost when DHCP hands the device another address.
    var devicesBlockedByIP: [LANDevice] { devices.filter { $0.blocked && $0.blockedBy == "ip" } }

    func migrateBlocks() async {
        _ = await busy("Блокировки переведены на MAC-адреса", "Перевожу блокировки на MAC-адреса…") {
            let out = try await transport.helper("migrate-block")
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
            _ = try await transport.helper("set-alias", device.mac, n)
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
            journal = try await transport.helper("journal")
        } catch {
            fail("Журнал сторожа", error)
        }
    }

    func restartWatchdog() async {
        guard capabilities?.watchdog.present != false else {
            note(.info, "Сторож не установлен", "Перезапускать нечего")
            return
        }
        _ = await busy("Перезапуск сторожа", "Перезапускаю сторож…") {
            _ = try await transport.helper("restart-watchdog")
            try? await Task.sleep(for: .seconds(2))
            await loadJournal()
            await refresh()
        }
    }

    // MARK: Settings

    /// Pages opening together share one request, and an answer younger than
    /// a few seconds is reused. `force` after a change made by the app.
    func loadSettings(force: Bool = false) async {
        if let running = settingsTask {
            await running.value
            if !force { return }
        }
        if !force, let at = settingsLoadedAt, Date().timeIntervalSince(at) < 3 { return }
        let task = Task { await fetchSettings(refreshCaps: false) }
        settingsTask = task
        await task.value
        settingsTask = nil
    }

    /// Reads model, firmware, packages and radio abilities again even though
    /// the router says nothing changed.
    func refreshCapabilities() async {
        if let running = settingsTask { await running.value }
        let task = Task { await fetchSettings(refreshCaps: true) }
        settingsTask = task
        await task.value
        settingsTask = nil
    }

    private func fetchSettings(refreshCaps: Bool) async {
        do {
            let text = try await transport.helper("settings")
            if refreshCaps || capsText.isEmpty || Self.value("caps_key", in: text) != Self.value("caps_key", in: capsText) {
                capsText = try await transport.helper("caps")
                capsUpdatedAt = Date()
                remember("caps", capsText)
                deviceManager.setLastCaps(capsText)
            }
            var caps = RouterCapabilities.parse(capsText)
            caps.apply(settings: text, statusRunning: status?.watchdogRunning)
            capabilities = caps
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
        let hasWatchdog = capabilities?.watchdog.present == true
        let busyHint = hasWatchdog
            ? "Переключаю политику маршрутизации… Сторож перезапустится, если есть"
            : "Переключаю политику маршрутизации…"
        _ = await busy("Режим: \(mode.title)", busyHint) {
            _ = try await transport.helper("set-mode", mode.rawValue)
            settings?.mode = mode
            try? await Task.sleep(for: .seconds(2))
            await refresh()
        }
    }

    /// Live VPN readiness from caps (VPN tab always usable; CTAs when not ready).
    var vpnSupportStatus: VPNSupportStatus {
        capabilities?.vpnSupport ?? .unsupported(reason: "Сведения о роутере ещё не загружены")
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
            _ = try await transport.helper("set-wifi", String(radio.id), stdin: Data(body.utf8))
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
            let out = try await transport.helper("wifi-air", String(min(max(seconds, 1), 10)))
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
            _ = try await transport.helper("wifi-scan", String(radio))
            await loadAir(seconds: 1)
        }
    }

    /// Moves a radio to another channel (and width, when `width` differs)
    /// through set-wifi with a rollback armed: clients reconnect, and if the
    /// app loses the router the old channel comes back by itself.
    func setChannel(radio: Int, channel: Int, width: Int? = nil) async {
        guard let r = settings?.radios.first(where: { $0.id == radio }) else { return }
        var body = "channel=\(channel)\n"
        var title = "Wi‑Fi \(r.bandTitle): канал \(channel)"
        if let width, let mode = Self.htmode(r, width: width), mode != r.htmode {
            body += "htmode=\(mode)\n"
            title += ", \(width) МГц"
        }
        _ = await guarded(["wireless"], title, "Переключаю канал… устройства на миг отключатся от Wi‑Fi") {
            _ = try await transport.helper("set-wifi", String(radio), stdin: Data(body.utf8))
            try? await Task.sleep(for: .seconds(3))
            await loadSettings(force: true)
        }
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
            _ = try await transport.helper("set-hostname", name)
            await loadSettings(force: true)
            await refresh()
        }
    }

    func setTimeZone(_ tz: TimeZoneChoice) async {
        _ = await busy("Часовой пояс: \(tz.title)", "Меняю часовой пояс…") {
            _ = try await transport.helper("set-timezone", tz.zonename, tz.tz)
            await loadSettings(force: true)
        }
    }

    func setWatchdogEnabled(_ on: Bool) async {
        guard capabilities?.watchdog.present != false else {
            note(.info, "Сторож не установлен", "На этом роутере нет Сторожа — включать нечего")
            return
        }
        _ = await busy(on ? "Сторож включён" : "Сторож выключен", on ? "Включаю сторож…" : "Выключаю сторож…") {
            _ = try await transport.helper("set-watchdog", on ? "on" : "off")
            try? await Task.sleep(for: .seconds(1))
            await loadSettings(force: true)
            await refresh()
        }
    }

    func setWatchdogParams(interval: Int, fails: Int, oks: Int) async {
        _ = await busy("Сторож: проверка раз в \(interval) с, переключение после \(fails) промахов, возврат после \(oks) успехов", "Меняю настройки сторожа…") {
            _ = try await transport.helper("set-watchdog-params", String(interval), String(fails), String(oks))
            await loadSettings(force: true)
        }
    }

    // MARK: Home network

    func loadLeases() async {
        do {
            let out = try await transport.helper("leases")
            leases = StaticLease.parse(out)
            remember("leases", out)
        } catch {
            fail("Закреплённые адреса", error)
        }
    }

    func addLease(name: String, mac: String, ip: String) async {
        _ = await busy("\(name): закреплён адрес \(ip)", "Закрепляю адрес…") {
            _ = try await transport.helper("set-name", ip, mac, name)
            await loadLeases()
        }
    }

    func deleteLease(_ lease: StaticLease) async {
        _ = await guarded(["dhcp"], "\(lease.name): адрес \(lease.ip) больше не закреплён", "Снимаю закрепление…") {
            _ = try await transport.helper("delete-lease", lease.mac)
            await loadLeases()
        }
    }

    func setDHCP(start: Int, limit: Int, lease: String) async {
        _ = await guarded(["dhcp"], "Раздача адресов: с .\(start), \(limit) шт., аренда \(lease)", "Меняю настройки DHCP…") {
            _ = try await transport.helper("set-dhcp", String(start), String(limit), lease)
            await loadSettings(force: true)
        }
    }

    func setUPnP(_ on: Bool) async {
        _ = await guarded(["upnpd"], on ? "UPnP включён" : "UPnP выключен", on ? "Включаю UPnP…" : "Выключаю UPnP…") {
            _ = try await transport.helper("set-upnp", on ? "on" : "off")
            await loadSettings(force: true)
        }
    }

    // MARK: Ad blocking

    func loadAdblock() async {
        do {
            let out = try await transport.helper("adblock")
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
            _ = try await transport.helper("set-adblock", enabled ? "on" : "off", stdin: Data(body.utf8))
            await loadAdblock()
        }
    }

    // MARK: Modules (opkg / apk)

    /// Catalog status + overlay free. Read-only; safe to poll.
    func loadModules() async {
        do {
            let out = try await transport.helper("pkg-status")
            modules = PackageCatalogState.parse(out)
            remember("pkg-status", out)
        } catch {
            fail("Модули", error)
        }
    }

    /// Dry-run install: resolves deps without writing flash.
    func previewInstallModule(_ module: CatalogModule) async -> PackageActionResult? {
        await packageAction("pkg-install", module, apply: false,
                            title: "Проверка установки: \(module.title)",
                            busy: "Проверяю пакеты…")
    }

    /// Dry-run remove.
    func previewRemoveModule(_ module: CatalogModule) async -> PackageActionResult? {
        await packageAction("pkg-remove", module, apply: false,
                            title: "Проверка удаления: \(module.title)",
                            busy: "Проверяю удаление…")
    }

    /// Real install after the user confirms in the UI.
    @discardableResult
    func installModule(_ module: CatalogModule) async -> Bool {
        let r = await packageAction("pkg-install", module, apply: true,
                                    title: "Установлен модуль «\(module.title)»",
                                    busy: "Устанавливаю «\(module.title)»… нужен интернет, может занять несколько минут")
        return r?.ok == true
    }

    /// Real remove after confirmation.
    @discardableResult
    func removeModule(_ module: CatalogModule) async -> Bool {
        let r = await packageAction("pkg-remove", module, apply: true,
                                    title: "Удалён модуль «\(module.title)»",
                                    busy: "Удаляю «\(module.title)»…")
        return r?.ok == true
    }

    private func packageAction(_ cmd: String, _ module: CatalogModule, apply: Bool,
                               title: String, busy busyText: String) async -> PackageActionResult? {
        var parsed: PackageActionResult?
        let ok = await busy(title, busyText) {
            let out = try await transport.helper(cmd, module.rawValue, apply ? "apply" : "dry-run")
            let r = PackageActionResult.parse(out)
            parsed = r
            guard r.ok else {
                throw SSHError.failed(r.detail.isEmpty ? "Операция с пакетом не удалась" : r.detail)
            }
            await loadModules()
            // Package set changed → refresh caps fingerprint next settings load.
            await refreshCapabilities()
        }
        return ok ? parsed : nil
    }

    // MARK: System

    func setLEDs(_ on: Bool) async {
        _ = await busy(on ? "Индикаторы включены" : "Индикаторы погашены", on ? "Включаю индикаторы…" : "Гашу индикаторы…") {
            _ = try await transport.helper("set-leds", on ? "on" : "off")
            await loadSettings(force: true)
        }
    }

    func setRebootSchedule(_ s: RebootSchedule) async {
        let args = s.enabled ? [String(s.minute), String(s.hour), s.weekday.map(String.init) ?? "*"] : ["off"]
        let when = s.weekday.map { "каждое \(RebootSchedule.weekdays[$0])" } ?? "каждый день"
        let title = s.enabled ? "Плановая перезагрузка: \(when) в \(String(format: "%02d:%02d", s.hour, s.minute))" : "Плановая перезагрузка выключена"
        _ = await busy(title, "Сохраняю расписание…") {
            _ = try await transport.helper(["set-reboot-schedule"] + args)
            await loadSettings(force: true)
        }
    }

    /// Full settings archive from `sysupgrade -b`. Nil on failure.
    func downloadBackup() async -> Data? {
        var data: Data?
        _ = await busy("Резервная копия настроек", "Собираю архив настроек на роутере…") {
            let out = try await transport.helper("backup")
            guard let d = Data(base64Encoded: out.replacingOccurrences(of: "\n", with: "")), !d.isEmpty else {
                throw SSHError.failed("Роутер вернул пустой архив.")
            }
            data = d
        }
        return data
    }

    // MARK: Firmware (Z5)

    /// Staged image path on the router (RAM only — never on flash).
    static let firmwareRemotePath = "/tmp/pilot-fw.bin"

    /// Live `sysupgrade -c/-n` is off by default. Test mode (`-T`) always works.
    /// Turn on only after an explicit UI confirm; Synara workers keep this false.
    var allowLiveFirmwareFlash: Bool = UserDefaults.standard.bool(forKey: "allowLiveFirmwareFlash") {
        didSet { UserDefaults.standard.set(allowLiveFirmwareFlash, forKey: "allowLiveFirmwareFlash") }
    }

    /// Last firmware flow phase for the Прошивка UI.
    var firmwarePhase: FirmwarePhase = .idle
    /// Human-readable log lines from the last test/apply.
    var firmwareLog: String = ""

    /// Refuse catalog images that do not match the connected router's board/target.
    func assertImageMatchesRouter(_ image: FirmwareSelector.MatchedImage) throws {
        guard let s = settings else {
            throw SSHError.failed("Сначала подключитесь к роутеру.")
        }
        let board = s.boardName
        let target = s.openwrtTarget
        guard !target.isEmpty else {
            throw SSHError.failed("Роутер не сообщил OpenWrt target — отказ.")
        }
        guard image.target == target else {
            throw SSHError.failed("Образ для \(image.target), а роутер — \(target). Отказ.")
        }
        guard FirmwareSelector.accepts(image: image, boardName: board, target: target) else {
            throw SSHError.failed("Образ «\(image.profileId)» не для платы «\(board)». Отказ.")
        }
        guard image.image.isSysupgrade else {
            throw SSHError.failed("Нужен образ типа sysupgrade, не factory/initramfs.")
        }
    }

    /// Download from Firmware Selector / downloads.openwrt.org, stage under `/tmp`, run `sysupgrade -T`.
    @discardableResult
    func testFirmware(from catalog: FirmwareSelector.MatchedImage) async -> Bool {
        do {
            try assertImageMatchesRouter(catalog)
        } catch {
            firmwarePhase = .failed(error.localizedDescription)
            fail("Проверка прошивки", error)
            return false
        }
        firmwarePhase = .downloading
        firmwareLog = ""
        var data: Data?
        let okDownload = await busy("Скачивание образа \(catalog.image.name)", "Скачиваю sysupgrade с downloads.openwrt.org…") {
            data = try await FirmwareSelector.download(catalog.downloadURL, expectedSHA256: catalog.image.sha256)
        }
        guard okDownload, let data else {
            firmwarePhase = .failed(lastError ?? "Скачивание не удалось")
            return false
        }
        return await stageAndTestFirmware(data, expectedSHA256: catalog.image.sha256, label: catalog.image.name)
    }

    /// Stage a local `.bin` the user picked, then `sysupgrade -T`. Still refuses non-`/tmp` staging.
    @discardableResult
    func testFirmware(localData: Data, expectedSHA256: String? = nil, fileName: String) async -> Bool {
        await stageAndTestFirmware(localData, expectedSHA256: expectedSHA256, label: fileName)
    }

    private func stageAndTestFirmware(_ data: Data, expectedSHA256: String?, label: String) async -> Bool {
        firmwarePhase = .uploading
        let remote = Self.firmwareRemotePath
        let okUp = await busy("Загрузка образа на роутер", "Копирую \(label) в \(remote)…") {
            let cmd = "cat > \(SSHClient.quote(remote)) && echo uploaded"
            let r = try await transport.exec(cmd, stdin: data, connectTimeout: 30)
            guard r.ok, r.out.contains("uploaded") else {
                throw SSHError.failed(r.err.isEmpty ? "Не удалось загрузить образ" : r.err)
            }
            let shaOut = try await transport.helper("fw-sha", remote)
            let got = Self.value("sha256", in: shaOut)?.lowercased() ?? ""
            if let expected = expectedSHA256?.lowercased(), !expected.isEmpty, got != expected {
                _ = try? await transport.helper("fw-cleanup")
                throw SSHError.failed("SHA-256 на роутере не совпала с каталогом — образ удалён.")
            }
            let local = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if !got.isEmpty, got != local {
                _ = try? await transport.helper("fw-cleanup")
                throw SSHError.failed("SHA-256 после загрузки не совпала — отказ.")
            }
        }
        guard okUp else {
            firmwarePhase = .failed(lastError ?? "Загрузка не удалась")
            return false
        }

        firmwarePhase = .testing
        var log = ""
        let okTest = await busy("Проверка образа (sysupgrade -T)", "Тестирую совместимость — flash не трогаем…") {
            let out = try await transport.helper("fw-test", remote)
            log = out
            guard out.contains("test=ok") else {
                throw SSHError.failed("sysupgrade -T отклонил образ (несовместим или повреждён).")
            }
        }
        firmwareLog = log
        if okTest {
            firmwarePhase = .testOK(label)
            note(.info, "Прошивка: тест OK", label)
        } else {
            firmwarePhase = .failed(lastError ?? "Тест не прошёл")
            _ = try? await transport.helper("fw-cleanup")
        }
        return okTest
    }

    /// Live flash. Requires `allowLiveFirmwareFlash`, a prior successful `-T`, and keep/wipe choice.
    @discardableResult
    func applyFirmware(keep: FirmwareKeepConfig) async -> Bool {
        guard allowLiveFirmwareFlash else {
            let msg = "Запись прошивки выключена (режим проверки). Включите «Разрешить запись» после теста -T."
            firmwarePhase = .failed(msg)
            lastError = msg
            note(.fail, "Прошивка: запись запрещена", msg)
            return false
        }
        guard case .testOK = firmwarePhase else {
            let msg = "Сначала успешно выполните проверку sysupgrade -T."
            firmwarePhase = .failed(msg)
            lastError = msg
            return false
        }

        firmwarePhase = .applying
        let mode = keep.rawValue
        let ok = await busy(
            keep == .keep ? "Прошивка с сохранением настроек" : "Прошивка без сохранения настроек",
            "Записываю образ (sysupgrade)… роутер перезагрузится"
        ) {
            // Env flag is the shell-side hard guard; UserDefaults is the app-side gate.
            let cmd = "PILOT_ALLOW_LIVE_FLASH=1 " + SSHClient.helperCommand + " fw-apply " + mode + " " + SSHClient.quote(Self.firmwareRemotePath)
            let r = try await transport.exec(cmd, connectTimeout: 15, retry: false)
            if r.err.contains("live flash refused") || r.err.contains("image rejected") {
                throw SSHError.failed(r.err)
            }
            // Helper backgrounds sysupgrade and prints apply=started; drop mid-flight also OK.
            if r.out.contains("apply=started") { return }
            if SSHClient.isTransient(r.err) || SSHClient.isTransient(r.out + r.err) { return }
            guard r.ok else {
                throw SSHError.failed(r.err.isEmpty ? "sysupgrade не подтвердил запись" : r.err)
            }
        }

        if !ok {
            // Transient drop during apply still means the router is likely flashing.
            if let err = lastError, SSHClient.isTransient(err) {
                await waitForRouterAfterFirmware()
                return true
            }
            firmwarePhase = .failed(lastError ?? "Запись не удалась")
            return false
        }
        await waitForRouterAfterFirmware()
        return true
    }

    /// After sysupgrade reboot: drop SSH, wait, reconnect (longer than a plain reboot).
    func waitForRouterAfterFirmware() async {
        firmwarePhase = .waitingReconnect
        stopPolling()
        transport.dropMaster()
        status = nil
        settings = nil
        connection = .connecting
        busyText = "Роутер прошивается и перезагружается — жду возвращения…"
        isBusy = true
        defer { isBusy = false; busyText = "" }
        // First quiet window: flash + bootloader + kernel.
        try? await Task.sleep(for: .seconds(45))
        for _ in 0..<40 {
            let probe = try? await transport.exec("echo up", connectTimeout: 4, retry: false)
            if probe?.ok == true { break }
            try? await Task.sleep(for: .seconds(5))
        }
        await connect()
        if connection == .connected {
            firmwarePhase = .done
            _ = try? await transport.helper("fw-cleanup")
            note(.ok, "Прошивка: роутер снова на связи", host)
        } else {
            firmwarePhase = .failed("Роутер не ответил после прошивки. Проверьте питание и Wi‑Fi.")
        }
    }

    func cleanupStagedFirmware() async {
        _ = try? await transport.helper("fw-cleanup")
        if case .testOK = firmwarePhase { firmwarePhase = .idle }
        firmwareLog = ""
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
            let out = try await transport.helper(["diag", kind, h] + (via.isEmpty ? [] : [via]))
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
            _ = try await transport.helper("restart-wifi")
        }
    }

    func rebootRouter() async {
        let ok = await busy("Перезагрузка роутера", "Отправляю команду перезагрузки…") {
            _ = try await transport.helper("reboot")
        }
        guard ok else { return }
        stopPolling()
        transport.dropMaster()
        status = nil
        settings = nil
        connection = .connecting
        busyText = "Роутер перезагружается, жду его возвращения…"
        isBusy = true
        defer { isBusy = false; busyText = "" }
        try? await Task.sleep(for: .seconds(25))
        for _ in 0..<20 {
            let probe = try? await transport.exec("echo up", connectTimeout: 4, retry: false)
            if probe?.ok == true { break }
            try? await Task.sleep(for: .seconds(5))
        }
        await connect()
    }

    // MARK: Safe apply

    /// Runs a change that can cut the app off from the router (Wi‑Fi, DHCP…)
    /// with an automatic rollback armed on the router first. The user then has
    /// `confirmSeconds` to keep it; silence or a lost connection restores the
    /// old settings.
    @discardableResult
    private func guarded(_ configs: [String], _ title: String, _ text: String, _ work: () async throws -> Void) async -> Bool {
        let wasPending = pendingConfirm != nil
        var armed = false
        var dropped = false
        let ok = await busy(title, text) {
            _ = try await transport.helper(["safe-arm", String(Self.confirmSeconds)] + configs, stdin: Data((title + "\n").utf8))
            armed = true
            do {
                try await work()
            } catch where SSHClient.isTransient(error.localizedDescription) {
                // The change itself can drop the link (new Wi‑Fi settings).
                dropped = true
            }
        }
        if ok {
            await syncPending(attempts: dropped ? 10 : 1)
        } else if armed {
            // The router rejected the values before changing anything.
            if wasPending { await syncPending(attempts: 1) } else { _ = try? await transport.helper("safe-rollback") }
        }
        return ok
    }

    /// Reads what the router is waiting to roll back. Retries while the
    /// connection comes back after a change.
    func syncPending(attempts: Int) async {
        for i in 0..<max(attempts, 1) {
            if let out = try? await transport.helper("safe-status") {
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
        guard let p = pendingConfirm else { return }
        let ok = await busy("Изменения оставлены: \(p.titles.joined(separator: "; "))", "Подтверждаю изменения…") {
            let out = try await transport.helper("safe-confirm")
            if out.contains("nothing pending") {
                throw SSHError.failed("Не успели: роутер уже вернул прежние настройки.")
            }
        }
        setPending(nil)
        if !ok { await reloadAfterRollback() }
    }

    func revertPending() async {
        guard let p = pendingConfirm else { return }
        _ = await busy("Возвращены прежние настройки: \(p.titles.joined(separator: "; "))", "Возвращаю как было…") {
            _ = try await transport.helper("safe-rollback")
        }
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
        try? await Task.sleep(for: .seconds(3))
        await loadSettings(force: true)
        await loadLeases()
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
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return f.string(from: Date())
    }
}
