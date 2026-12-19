import Foundation
import Observation
import RouterPilotSSH

private enum RouterOperation {
    @TaskLocal static var session: UUID?
}

/// What a presented SSH host key allows before a session is restored.

private enum InterfaceFileVerdict {
    case matched(InterfaceStateRow)
    case wrong(InterfaceStateRow)
    case unknown
    case dropped
    case failed(String)
    case unconfirmed
}

public struct DnsmasqInstallPrompt: Identifiable, Equatable, Sendable {
    public let id: UUID
    public init(id: UUID = UUID()) {
        self.id = id
    }
}

public enum HostKeyGate: Equatable, Sendable {
    /// Presented key matches the approved pin for this address.
    case matchesApprovedPin
    /// This address has no pin, and the presented key is the pin already approved for this router.
    case sameProfilePin
    /// First key for this address, and it is not the approved profile pin.
    case needsConfirmation
    /// Presented key differs from the pin stored for this address.
    case changed
    /// The router has not presented a key.
    case notPresented
}

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case failed(String)

    var title: String {
        switch self {
        case .disconnected: return L("Не подключено")
        case .connecting: return L("Подключение…")
        case .connected: return L("Подключено")
        case .failed: return L("Нет связи")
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
    @MainActor public static let shared = RouterService()
    nonisolated(unsafe) public static var defaultDefaults: UserDefaults = .standard
    public var defaults: UserDefaults

    public var host: String {
        didSet {
            let isDemoTarget = DemoMode.isDemoHost(host)
            let wasDemoTarget = DemoMode.isDemoHost(oldValue)
            if !suppressHostPersistence && !isDemoTarget {
                recordKnownHost(host)
            }
            if host != oldValue {
                if !wasDemoTarget && isDemoTarget && !oldValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    realHostBeforeDemo = oldValue
                }
                if !isDemoTarget && isDemoMode {
                    isDemoMode = false
                    demoEmulator = nil
                    DemoMode.isOfflineActive = false
                    demoInterfacePasswords.removeAll()
                }
                invalidateSession()
                if !wasDemoTarget && !suppressHostPersistence {
                    SSHSessionPool.shared.drop(host: oldValue)
                }
                password = nil
                loadedKeychainPassword = nil
                hostKeyChanged = false
                hostKeyDiffers = false
                autoConnectSnapshot = nil
                clearRouterData()
            }
            if !suppressHostPersistence && !isDemoTarget {
                defaults.set(host, forKey: "routerHost")
            }
        }
    }
    public var knownHosts: [String] = [] {
        didSet {
            defaults.set(knownHosts, forKey: "knownRouterHosts")
        }
    }
    #if os(macOS)
    public var localNetworkAccessGranted: Bool {
        get { true }
        set {}
    }
    #else
    public var localNetworkAccessGranted: Bool {
        get { defaults.bool(forKey: "localNetworkAccessGranted") }
        set { defaults.set(newValue, forKey: "localNetworkAccessGranted") }
    }
    #endif
    private var probingHosts = Set<String>()
    private var probeTasks: [String: Task<Void, Never>] = [:]
    private var probeGeneration: [String: Int] = [:]
    private var hostKeyProbeFailures: [String: String] = [:]
    /// How long a host-key probe may run before it becomes a timeout, not a hang.
    @ObservationIgnored var hostKeyProbeTimeout: Duration = .seconds(8)
    public static var hostKeyProbeTimeoutMessage: String { L("Wi‑Fi Роутер не ответил вовремя. Ключ не проверен. Это не смена ключа.") }
    public static var hostKeyProbeUnavailableMessage: String { L("Wi‑Fi Роутер недоступен. Ключ не проверен. Это не смена ключа.") }

    public func recordKnownHost(_ h: String) {
        let trimmed = h.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !DemoMode.isDemoHost(trimmed) else { return }
        var list = knownHosts.filter { $0 != trimmed }
        list.insert(trimmed, at: 0)
        if list.count > 10 {
            list = Array(list.prefix(10))
        }
        knownHosts = list
    }

    public func selectRouter(_ targetHost: String) {
        let trimmed = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if DemoMode.isDemoHost(trimmed) {
            self.host = trimmed
            hostKeyProbeRevision += 1
            return
        }
        // Selecting a router to inspect/authenticate must never enable auto-connect;
        // preserve explicit-disconnect state until an actual connect() runs.
        let keepDisconnected = explicitlyDisconnected
        self.host = trimmed
        if keepDisconnected {
            defaults.set(true, forKey: "explicitlyDisconnected.\(trimmed)")
        }
        hostKeyProbeRevision += 1
    }

    /// Skips unstubbed Keychain queries when a mock `commandRunner` or Demo Mode is active so unit tests and demo sessions never touch Keychain.
    private var canReadKeychainInCurrentContext: Bool {
        guard !isDemoMode, !DemoMode.isDemoHost(host) else { return false }
        return commandRunner == nil || Keychain.secItemCopyMatchingOverride != nil
    }

    /// Current router identity tracked by SHA256 host key fingerprint (e.g. `SHA256:abcd...`).
    public var currentHostKeyFingerprint: String? {
        hostKeyFingerprint(for: host)
    }

    /// Returns the SHA256 host key fingerprint for the given host or current router.
    public func hostKeyFingerprint(for targetHost: String? = nil) -> String? {
        let resolvedHost = targetHost ?? host
        if DemoMode.isDemoHost(resolvedHost) { return nil }
        guard canReadKeychainInCurrentContext else {
            return SSHSessionPool.presentedHostKeyFingerprint(host: resolvedHost)
        }
        return SSHSessionPool.hostKeyFingerprint(host: resolvedHost)
    }

    /// True when the user has completed at least one successful authenticated root session with this router.
    public func hasAuthorizedConnection(for targetHost: String? = nil) -> Bool {
        let trimmed = (targetHost ?? host).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !DemoMode.isDemoHost(trimmed) else { return false }
        return defaults.bool(forKey: "authorizedHost.\(trimmed)")
    }

    /// Last known router name remembered for `targetHost` after a connection.
    /// True if the SSH host key has not been saved/pinned yet for this router address.
    public func isFirstConnection(for targetHost: String? = nil) -> Bool {
        let trimmed = (targetHost ?? host).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if DemoMode.isDemoHost(trimmed) { return false }
        if !hasAuthorizedConnection(for: trimmed) {
            return true
        }
        return SSHSessionPool.pinnedHostKey(host: trimmed) == nil
    }

    public static func isGenericRouterName(_ name: String, host: String? = nil) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if let host, trimmed.caseInsensitiveCompare(host.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame {
            return true
        }
        let lower = trimmed.lowercased()
        if lower == "openwrt"
            || lower == "openwrt.lan"
            || lower.hasPrefix("openwrt ")
            || lower.hasPrefix("openwrt-")
            || lower.hasPrefix("openwrt_")
            || lower == "lede"
            || lower == "immortalwrt"
            || lower == "immortalwrt.lan"
            || lower.hasPrefix("immortalwrt ")
            || lower.hasPrefix("immortalwrt-")
            || lower == "wi-fi роутер"
            || lower == "wi‑fi роутер"
            || lower == "wifi router"
            || lower == "wi-fi router"
            || lower == "роутер"
            || lower == "router" {
            return true
        }
        if trimmed.range(of: "^[0-9]{1,3}(\\.[0-9]{1,3}){3}$", options: .regularExpression) != nil {
            return true
        }
        return false
    }

    public func routerName(for targetHost: String? = nil) -> String? {
        let trimmed = (targetHost ?? host).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if DemoMode.isDemoHost(trimmed) {
            return isDemoMode ? (settings?.model ?? DemoMode.routerModel) : nil
        }
        if let stored = defaults.string(forKey: "routerName.\(trimmed)")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !stored.isEmpty {
            if Self.isGenericRouterName(stored, host: trimmed) {
                defaults.removeObject(forKey: "routerName.\(trimmed)")
            } else {
                return stored
            }
        }
        if trimmed == host {
            if let model = settings?.model.trimmingCharacters(in: .whitespacesAndNewlines),
               !model.isEmpty, !Self.isGenericRouterName(model, host: trimmed) {
                rememberRouterName(model, for: trimmed)
                return model
            }
            if let live = status?.hostname.trimmingCharacters(in: .whitespacesAndNewlines),
               !live.isEmpty, !Self.isGenericRouterName(live, host: trimmed) {
                rememberRouterName(live, for: trimmed)
                return live
            }
        }
        if !isFirstConnection(for: trimmed) {
            let diskCache = RouterCache.load(host: trimmed)
            let capsText = diskCache["caps"] ?? ""
            let settingsText = diskCache["settings"] ?? ""
            if !capsText.isEmpty || !settingsText.isEmpty {
                let parsed = RouterSettings.parse(settingsText + "\n" + capsText)
                let model = parsed.model.trimmingCharacters(in: .whitespacesAndNewlines)
                if !model.isEmpty, !Self.isGenericRouterName(model, host: trimmed) {
                    rememberRouterName(model, for: trimmed)
                    return model
                }
                let hostname = parsed.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
                if !hostname.isEmpty, !Self.isGenericRouterName(hostname, host: trimmed) {
                    rememberRouterName(hostname, for: trimmed)
                    return hostname
                }
            }
            if let statusText = diskCache["status"] {
                let parsed = RouterStatus.parse(statusText, existingInterfaces: [])
                let hostname = parsed.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
                if !hostname.isEmpty, !Self.isGenericRouterName(hostname, host: trimmed) {
                    rememberRouterName(hostname, for: trimmed)
                    return hostname
                }
            }
        }
        if let disc = discovered.first(where: { $0.host == trimmed }) {
            let label = disc.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty, !Self.isGenericRouterName(label, host: trimmed) {
                return label
            }
        }
        return nil
    }

    /// Title shown in the iOS connect sheet header: remembered router name once known on repeat connections,
    /// otherwise `Wi‑Fi роутер: <address>` for first-time connections before host key is saved.
    public func connectSheetTitle(for targetHost: String) -> String {
        let trimmed = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return L("Wi‑Fi роутер") }
        if DemoMode.isDemoHost(trimmed) {
            return L("Демо-режим")
        }
        if !isFirstConnection(for: trimmed) {
            if let name = routerName(for: trimmed), !name.isEmpty {
                let lower = name.lowercased()
                if lower.hasPrefix("wi-fi роутер:") || lower.hasPrefix("wi‑fi роутер:")
                    || lower.hasPrefix("wi-fi router:") || lower.hasPrefix("wi‑fi router:") {
                    return name
                }
                return L("Wi‑Fi роутер: \(name)")
            }
        }
        return L("Wi‑Fi роутер: \(trimmed)")
    }

    private func rememberRouterName(_ candidate: String?, for targetHost: String) {
        let trimmedHost = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !DemoMode.isDemoHost(trimmedHost) else { return }
        let trimmedName = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, !trimmedName.isEmpty, trimmedName != trimmedHost else { return }
        guard !Self.isGenericRouterName(trimmedName, host: trimmedHost) else { return }
        if defaults.string(forKey: "routerName.\(trimmedHost)") != trimmedName {
            defaults.set(trimmedName, forKey: "routerName.\(trimmedHost)")
        }
    }

    public func removeKnownHost(_ h: String) {
        let trimmed = h.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let fp = hostKeyFingerprint(for: trimmed) {
            InterfaceCache.remove(fingerprint: fp)
            defaults.removeObject(forKey: customScriptsDismissPrefix + "fp:" + fp)
        }
        knownHosts.removeAll { $0 == trimmed || $0 == h }
        discovered.removeAll { $0.host == trimmed || $0.host == h }
        defaults.removeObject(forKey: "routerName.\(trimmed)")
        defaults.removeObject(forKey: "rememberPassword.\(trimmed)")
        defaults.removeObject(forKey: "authorizedHost.\(trimmed)")
        defaults.removeObject(forKey: customScriptsDismissPrefix + "host:" + trimmed)
        SSHSessionPool.shared.drop(host: trimmed)
        SSHSessionPool.forgetHostKey(host: trimmed)
        Keychain.delete(for: trimmed)
        Keychain.deleteAllInterfacePasswords(for: trimmed)
        Keychain.deleteAllXraySubscriptions(for: trimmed)
        RouterCache.remove(host: trimmed)
        if h != trimmed {
            defaults.removeObject(forKey: "routerName.\(h)")
            defaults.removeObject(forKey: "rememberPassword.\(h)")
            defaults.removeObject(forKey: "authorizedHost.\(h)")
            defaults.removeObject(forKey: customScriptsDismissPrefix + "host:" + h)
            Keychain.deleteAllInterfacePasswords(for: h)
            Keychain.deleteAllXraySubscriptions(for: h)
            RouterCache.remove(host: h)
        }
        invalidateAutoConnectSnapshot()
        if host == trimmed || host == h {
            purgeHostCredentialsAndCache(for: trimmed)
            if let next = knownHosts.first {
                host = next
            } else {
                host = ""
            }
        }
    }

    public func isProbingHostKey(for targetHost: String? = nil) -> Bool {
        probingHosts.contains((targetHost ?? host).trimmingCharacters(in: .whitespaces))
    }
    public var isConnectingInSheet: Bool = false
    var connection: ConnectionState = .disconnected
    var isConnectionFailed: Bool {
        if case .failed = connection { return true }
        return false
    }
    /// Set when the router refused a blank login: the Connect page asks for one.
    var needsPassword = false
    /// Set when the router presents an SSH host key that is not pinned yet.
    var hostKeyChanged = false
    /// Set when that key is different from the one already pinned.
    var hostKeyDiffers = false
    public var hostKeyProbeRevision: Int = 0
    var password: String? = nil
    /// Passphrases typed this session. An error can be redacted without reading the keychain.
    @ObservationIgnored private var sessionSecrets: [String] = []
    /// Router password last copied out of the keychain for a connection.
    /// Error text on the main thread uses this copy and does not read the keychain again.
    @ObservationIgnored private var loadedKeychainPassword: String?
    @ObservationIgnored private var secretWarmupTask: Task<Void, Never>?
    public private(set) var isDemoMode: Bool = false
    @ObservationIgnored private var demoEmulator: DemoRouterEmulator?
    @ObservationIgnored private var realHostBeforeDemo: String?
    @ObservationIgnored private var demoExplicitlyDisconnected: Bool = false
    @ObservationIgnored private var suppressHostPersistence: Bool = false
    private var suppressAutoConnectAfterDemo: Bool = false
    @ObservationIgnored private var demoStatsTickCounter: Int = 0
    @ObservationIgnored private var demoInterfacePasswords: [String: String] = [:]

    /// Exposed for unit tests to verify every command in Demo Mode executes against the in-memory emulator.
    var demoExecutedCommandsCount: Int {
        get async {
            await demoEmulator?.executedCommandsCount ?? 0
        }
    }

    var rememberPassword: Bool {
        didSet {
            guard !isDemoMode && !DemoMode.isDemoHost(host) else { return }
            defaults.set(rememberPassword, forKey: "rememberPassword")
            autoConnectSnapshot = nil
            if !rememberPassword {
                loadedKeychainPassword = nil
            }
        }
    }
    var status: RouterStatus?
    var settings: RouterSettings?
    var dns: DNSSettings?
    var lastRefresh: Date?
    var devices: [LANDevice] = []
    var devicesRefreshedAt: Date?
    /// False until this session has read the device list from the router.
    var devicesConfirmed = false
    var lanPorts: [LANPort] = []
    /// True while status was restored from disk and the router has not confirmed it.
    var statusFromCache = false
    /// Set while a mode change is written and the watchdog file has not caught up.
    var modeApply: ModeApply = .none
    /// Separate from a lost SSH session: the router answered, but internet or VPN did not.
    var linkNote: String?
    /// Provider interface that has no byte counter, so the speed chart must not draw zero.
    var missingInterfaceCounter: String?
    var providerInterface = "wan"
    /// Busiest Wi‑Fi station, only when stats showed a real leader.
    var busyWiFiLine: String?
    /// Country of the current exit address. A previous address does not keep its country.
    var exitCountryName = L("страна неизвестна")
    var domains: [String] = []          // user list: bypass the vpn
    var vpnDomains: [String] = []       // user list: force through the vpn
    var builtinDomains: [String] = []   // router exceptions (direct-psn.conf)
    /// Prefix files found on the router. Shown as one file each, not expanded into rows.
    var routingZoneFiles: [RoutingZoneFile] = []
    /// Domain files for catalog lists. Shown together with the prefix file of the same name.
    var routingNameFiles: [RoutingNameFile] = []
    var ruleSources: [ImportedRuleSource] = []
    /// True once `applyDomains` has populated route lists (from live router or cache).
    var domainsLoaded = false
    /// Whether router `dnsmasq` was built with `nftset` support (`dnsmasq-full`).
    /// `nil` means unknown (older helper or not loaded yet).
    var dnsmasqSupportsNftset: Bool? = nil
    /// Prompt asking user consent to install `dnsmasq-full`, optionally retrying a pending list action.
    var dnsmasqInstallPrompt: DnsmasqInstallPrompt?
    @ObservationIgnored private var pendingDnsmasqRetryAction: (@MainActor () async -> Void)?
    @ObservationIgnored private var pendingDnsmasqInstallConfirm = false
    @ObservationIgnored private var suppressingNftsetFailureReport = false
    /// `opkg`, `apk`, `none`, or empty when the router has not answered.
    var packageManager: String = ""
    var packageReports: [RouterPackageReport] = []
    var journal: String = ""
    var discovered: [DiscoveredRouter] = []
    var isScanning = false
    var isBusy = false
    var busyText = ""
    /// 0...1 while a list is downloading. Negative means the size is unknown.
    var downloadFraction: Double?
    /// The progress sheet shows «Отменить» only while this is true.
    var canCancelCommand = false
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var progressCreep: Task<Void, Never>?
    @ObservationIgnored private var downloadPercent = -1
    @ObservationIgnored private var downloadEpoch = 0
    /// True after SSH auth succeeds while the first `refresh()` is still loading `status`.
    var isInitialStatusLoading = false
    /// The editor shows this when the state file did not match the port.
    var interfaceLiveCorrection: InterfaceLiveCorrection?
    /// Live confirmation of one port edit. «Готово» only after the live port matches.
    var interfaceApplyWatch: InterfaceApplyWatch?
    /// How long «Выполняю…» stays up for a port edit. Production is 4 seconds, inside 3–5.
    @ObservationIgnored var interfaceApplyProgressHold: TimeInterval = 4
    static var interfaceWaitError: String { L("Не удалось дождаться интерфейса") }
    private var interfaceWatchTask: Task<Void, Never>?
    private var interfaceWatchGeneration = 0
    var commandStage: CommandExecutionStage = .idle
    var lastError: String?
    var lastSuccess: String?
    var keyResult: KeyApplyResult?
    var activity: [ActivityEntry] = []
    var errorJournal: [ErrorJournalEvent] = []
    var pendingActionFailure: ActionFailure?
    var savedKeys: [SavedKey] = []
    var xraySubscriptions: [String: XraySubscription] = [:]
    var xraySelectedProfileName: [String: String] = [:]
    var xrayLastUpdated: [String: Date] = [:]
    var xrayHWIDMasked: String?
    var xrayUserAgent: String = XraySubscriptionFetch.defaultUserAgent
    let telemetry = TelemetryCoordinator()
    enum ClientUsageLoadState: Equatable, Sendable {
        case loading
        case loaded(ClientUsageResponse)
        case failed(String)
    }

    var rates: [RatePoint] = []
    var deviceRates: [String: DeviceRate] = [:]
    var deviceRateHistory: [String: [DeviceRatePoint]] = [:]
    var deviceUsage: [String: ClientUsageResponse] = [:]
    var deviceUsageState: [String: ClientUsageLoadState] = [:]
    private var clientUsageInFlight: [String: (id: UUID, force: Bool, task: Task<Void, Never>)] = [:]
    static let maxDeviceRatePoints = 60
    var usage: UsageReport?
    var usageLoadedAt: Date?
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
    /// A user change waiting for «Применить» (#9). Nothing is sent before the answer.
    var applyRequest: ApplyRequest?
    @ObservationIgnored private var applyAnswer: CheckedContinuation<Bool, Never>?
    /// Active sheet scopes hosting `.commandStatusAlerts`; root owns alerts when empty.
    private(set) var alertScopes: [UUID] = []
    /// Last time an alert closed or an alert-hosting sheet disappeared.
    @ObservationIgnored var lastAlertTransitionAt: Date?

    func pushAlertScope(_ id: UUID) {
        if !alertScopes.contains(id) {
            alertScopes.append(id)
        }
    }

    func popAlertScope(_ id: UUID) {
        guard alertScopes.contains(id) else { return }
        alertScopes.removeAll { $0 == id }
        lastAlertTransitionAt = Date()
    }

    func isAlertScopeActive(_ scopeID: UUID?) -> Bool {
        alertScopes.last == scopeID
    }

    /// How long the router waits for "keep" before restoring the old settings.
    nonisolated static let confirmSeconds = 90

    private var pollTask: Task<Void, Never>?
    private var pendingTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private var successTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var pendingResumeAttempts: Int = 0
    private var pendingResumeDropSockets: Bool = false
    private var selfModelTask: Task<Void, Never>?
    private var pollFailures = 0
    private var healthFailures = 0
    private var badInternet = 0
    private var badVPN = 0
    /// mtime of the probe file already folded into the streaks above.
    private var countedProbeMtime: Int?
    private var pendingMode: PathMode?
    private var chartSegment = 0
    public private(set) var didStart = false
    private var countryIP = ""
    private var countryTask: Task<Void, Never>?
    private var devicePollTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    #if os(iOS)
    private var sceneInBackground = false
    #endif
    private var previousStats: StatsSample?
    private var lastWidgetPublishAt: Date = .distantPast
    private var lastStatsReceivedAt: Date?
    private var lastStatsSampleGap: TimeInterval = 0
    private var pendingDeviceSegmentBreak: Set<String> = []
    private let maxRatePoints = 240   // 240 × 3 s = 12 minutes on screen

    /// Returns true while connected and stats arrival lag or silence exceeds 10 seconds.
    func isStatsDelayed(at now: Date = Date()) -> Bool {
        guard connection == .connected else { return false }
        if lastStatsSampleGap > 10 { return true }
        guard let lastStatsReceivedAt else { return false }
        return now.timeIntervalSince(lastStatsReceivedAt) > 10
    }

    private var sessionID = UUID()
    /// Set by the disconnect control. Background refresh must not open SSH again.
    var explicitlyDisconnected: Bool {
        get {
            if isDemoMode || DemoMode.isDemoHost(host) {
                return demoExplicitlyDisconnected
            }
            return defaults.bool(forKey: "explicitlyDisconnected.\(host)")
        }
        set {
            if isDemoMode || DemoMode.isDemoHost(host) {
                demoExplicitlyDisconnected = newValue
                return
            }
            defaults.set(newValue, forKey: "explicitlyDisconnected.\(host)")
        }
    }
    var isExplicitlyDisconnected: Bool {
        get { explicitlyDisconnected }
        set { explicitlyDisconnected = newValue }
    }
    @ObservationIgnored var commandRunner: ((String, String, Data?) async throws -> SSHResult)?
    @ObservationIgnored var probeHostKeyRunner: ((String) async -> String?)?
    /// Closes pooled SSH sessions before a host-key probe. Tests replace this.
    @ObservationIgnored var dropHostSessions: (String) -> Void = { SSHSessionPool.shared.drop(host: $0) }
    private var ssh: SSHClient {
        let expected = RouterOperation.session ?? sessionID
        let destination = host
        if let demo = demoEmulator {
            return SSHClient(host: destination, password: nil, validateSession: { [weak self] in
                guard self?.sessionID == expected else { throw CancellationError() }
            }, commandRunner: { command, data, _, _ in
                await demo.execute(command: command, stdin: data)
            })
        }
        if DemoMode.isDemoHost(destination) {
            return SSHClient(host: destination, password: nil, validateSession: { [weak self] in
                guard self?.sessionID == expected else { throw CancellationError() }
            }, commandRunner: { _, _, _, _ in
                SSHResult(code: 255, out: "", err: L("Демо-сессия не активна"))
            })
        }
        let runner = commandRunner
        return SSHClient(host: destination, password: password, validateSession: { [weak self] in
            guard self?.sessionID == expected else { throw CancellationError() }
        }, commandRunner: runner.map { execute in { command, data, _, _ in
            try await execute(destination, command, data)
        } })
    }
    private var backgroundedAt: Date?
    private var lastActiveAt: Date = Date()

    /// Last answers on disk, so pages show data before the router replies.
    private var cache = RouterCache()
    private var cacheHost = ""
    /// Output of `caps`: model, firmware, packages, radio abilities. Fetched
    /// again only when the router's caps_key changes or on request.
    private var capsText = ""
    /// When `caps` was last read from the router (from the cache until then).
    var capsUpdatedAt: Date?
    private var settingsLoadedAt: Date?
    private var settingsTask: Task<Void, Never>?
    private var splitTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    /// Bumped after an interface mutation so a load that started earlier is not the final state.
    private var interfaceEpoch = 0
    /// Epoch the in-flight refresh captured when it started.
    private var refreshEpoch = 0
    private var healthTask: Task<Void, Never>?
    private var interfacesTask: Task<Void, Never>?
    public private(set) var isLoadingInterfaces = false
    /// Live-port reads must not share the poll lane with a 20 s iface-list.
    static let liveInterfaceLane = "iface"
    /// True when the active Safe Apply round contains an interface create/edit.
    private var pendingIncludesInterfaceChange = false
    /// True when the active Safe Apply round contains a custom routing scripts upgrade.
    private var pendingIncludesScriptsUpgrade = false
    /// In-memory host key fingerprint captured during session admission so status/UI checks never re-query Keychain.
    @ObservationIgnored private var sessionHostKeyFingerprint: String?
    /// Cached Keychain answers for `canAutoConnect`, so a SwiftUI redraw does not query the keychain.
    @ObservationIgnored private var autoConnectSnapshot: AutoConnectSnapshot?
    @ObservationIgnored nonisolated(unsafe) private var presentedHostKeyObserver: NSObjectProtocol?

    private struct AutoConnectSnapshot {
        var host: String
        var remember: Bool
        var typedPassword: Bool
        var revision: Int
        /// Presented SSH key updated via `HostKeyPin.presentedKeyDidChangeNotification`.
        var presented: String
        var passwordRevision: Int
        var hostKeyRevision: Int
        var verdict: SSHHostKeyVerdict
        var gate: HostKeyGate
        var approved: Bool
        var savedPassword: String?
    }

    public init(defaults: UserDefaults = RouterService.defaultDefaults) {
        self.defaults = defaults
        self.knownHosts = defaults.stringArray(forKey: "knownRouterHosts") ?? []
        self.host = defaults.string(forKey: "routerHost") ?? "192.168.1.1"
        self.rememberPassword = defaults.object(forKey: "rememberPassword") as? Bool ?? true
        #if !targetEnvironment(simulator)
        Keychain.purgeLegacySimStorage()
        #endif
        presentedHostKeyObserver = NotificationCenter.default.addObserver(
            forName: HostKeyPin.presentedKeyDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hostKeyProbeRevision &+= 1
            }
        }
    }

    deinit {
        if let presentedHostKeyObserver {
            NotificationCenter.default.removeObserver(presentedHostKeyObserver)
        }
    }

    private func invalidateSession(cancelResume: Bool = true) {
        sessionID = UUID()
        stopPolling()
        settingsTask?.cancel(); settingsTask = nil
        splitTask?.cancel(); splitTask = nil
        refreshTask?.cancel(); refreshTask = nil
        healthTask?.cancel(); healthTask = nil
        interfacesTask?.cancel(); interfacesTask = nil
        isLoadingInterfaces = false
        pendingTask?.cancel(); pendingTask = nil
        successTask?.cancel(); successTask = nil
        if cancelResume {
            resumeTask?.cancel(); resumeTask = nil
        }
        selfModelTask?.cancel(); selfModelTask = nil
        stopInterfaceApplyWatch()
        pendingConfirm = nil; lastSuccess = nil; lastError = nil; commandStage = .idle
        pendingActionFailure = nil
        dnsmasqInstallPrompt = nil
        pendingDnsmasqRetryAction = nil
        pendingDnsmasqInstallConfirm = false
        pendingIncludesInterfaceChange = false
        pendingIncludesScriptsUpgrade = false
        sessionHostKeyFingerprint = nil
        answerApply(false)
        isBusy = false; busyText = ""
        endProgressCreep()
        canCancelCommand = false
        downloadFraction = nil
        downloadPercent = -1
        downloadEpoch += 1
        isInitialStatusLoading = false
        connection = .disconnected
    }

    private func clearRouterData() {
        reportedCustomScripts.removeAll()
        status = nil; settings = nil; devices = []; leases = []; dns = nil; adblock = nil; air = nil
        deviceInfo = [:]; vendorHook = false; deviceInfoAt = nil
        domains = []; vpnDomains = []; builtinDomains = []; routingZoneFiles = []; routingNameFiles = []; packageManager = ""; packageReports = []; ruleSources = []; domainsLoaded = false; dnsmasqSupportsNftset = nil; dnsmasqInstallPrompt = nil; pendingDnsmasqRetryAction = nil; pendingDnsmasqInstallConfirm = false; savedKeys = []; journal = ""
        rates = []; usage = nil; usageLoadedAt = nil; previousStats = nil
        deviceRates = [:]; deviceRateHistory = [:]
        deviceUsage = [:]; deviceUsageState = [:]
        limits = DeviceLimitsState(); keyResult = nil; lastRefresh = nil; devicesRefreshedAt = nil
        devicesConfirmed = false; lanPorts = []; statusFromCache = false; modeApply = .none
        linkNote = nil; missingInterfaceCounter = nil; providerInterface = "wan"; busyWiFiLine = nil
        exitCountryName = L("страна неизвестна"); pendingMode = nil; countryIP = ""
        healthFailures = 0; badInternet = 0; badVPN = 0; countedProbeMtime = nil; chartSegment = 0
        lastStatsReceivedAt = nil; lastStatsSampleGap = 0; pendingDeviceSegmentBreak.removeAll(); lastWidgetPublishAt = .distantPast
        cacheHost = ""; capsText = ""; capsUpdatedAt = nil; settingsLoadedAt = nil
        sessionSecrets.removeAll()
        loadedKeychainPassword = nil
        autoConnectSnapshot = nil
        if !isDemoMode && !DemoMode.isDemoHost(host) && !suppressHostPersistence {
            Keychain.resetSessionCache()
            WidgetSnapshotStore.clear()
        }
    }

    public var canAutoConnect: Bool {
        if isDemoMode || DemoMode.isDemoHost(host) || suppressAutoConnectAfterDemo { return false }
        if explicitlyDisconnected || hostKeyChanged || hostKeyDiffers { return false }
        guard hasAuthorizedConnection(for: host) else { return false }
        let snap = loadAutoConnectSnapshot()
        // A presented key that is not the pin must not reopen a saved session.
        if snap.verdict == .differs { return false }
        switch snap.gate {
        case .changed, .needsConfirmation:
            return false
        case .matchesApprovedPin:
            break
        case .notPresented, .sameProfilePin:
            if commandRunner == nil, !snap.approved {
                return false
            }
        }
        let pw: String? = password ?? (rememberPassword ? snap.savedPassword : nil)
        guard let pw, !pw.isEmpty else { return false }
        return true
    }

    /// One Keychain read per host / approval generation, reused across view redraws.
    /// The presented key and the password/pin revisions are cheap UserDefaults
    /// markers, so a handshake or a keychain write cannot leave this cache stale.
    private func loadAutoConnectSnapshot() -> AutoConnectSnapshot {
        let typed = password != nil
        let presented = SSHSessionPool.presentedHostKey(host: host) ?? ""
        let passwordRevision = Keychain.passwordRevision(for: host)
        let hostKeyRevision = Keychain.hostKeyMaterialRevision(for: host)
        if let snap = autoConnectSnapshot,
           snap.host == host,
           snap.remember == rememberPassword,
           snap.typedPassword == typed,
           snap.revision == hostKeyProbeRevision,
           snap.presented == presented,
           snap.passwordRevision == passwordRevision,
           snap.hostKeyRevision == hostKeyRevision {
            return snap
        }
        let snap = AutoConnectSnapshot(
            host: host,
            remember: rememberPassword,
            typedPassword: typed,
            revision: hostKeyProbeRevision,
            presented: presented,
            passwordRevision: passwordRevision,
            hostKeyRevision: hostKeyRevision,
            verdict: SSHSessionPool.hostKeyVerdict(host: host),
            gate: Self.hostKeyGate(for: host),
            approved: SSHSessionPool.isHostKeyApproved(host: host),
            savedPassword: (rememberPassword && password == nil) ? Keychain.password(for: host) : nil
        )
        autoConnectSnapshot = snap
        return snap
    }

    private func invalidateAutoConnectSnapshot() {
        autoConnectSnapshot = nil
    }

    public func start() async {
        guard !didStart else { return }
        didStart = true
        lastActiveAt = Date()
        OUI.warmUp()
        LocalAlerts.shared.requestOnce()
        if connection == .connected {
            return
        }
        guard canAutoConnect else {
            return
        }
        if password == nil, rememberPassword { password = Keychain.password(for: host) }
        noteLoadedPassword(password)
        restoreCache()
        _ = warmKnownSecretsIfAllowed()
        if SSHSessionPool.presentedHostKey(host: host) != nil,
           SSHSessionPool.hostKeyVerdict(host: host) != .matches {
            showUntrustedHostKey()
            return
        }
        guard let pw = password, !pw.isEmpty else {
            needsPassword = true
            connection = .failed(L("Wi‑Fi Роутер требует пароль."))
            return
        }
        await connect()
    }

    /// Fills the pages from the last session with this router.
    func restoreCache() {
        guard !isDemoMode, !DemoMode.isDemoHost(host) else { return }
        guard cacheHost != host else { return }
        cacheHost = host
        cache = RouterCache.load(host: host)
        capsText = cache["caps"] ?? ""
        capsUpdatedAt = cache.times["caps"]
        settingsLoadedAt = nil
        if let t = cache["settings"] {
            settings = RouterSettings.parse(t + "\n" + capsText)
            if let inst = settings?.zapretInstalled {
                status?.zapretInstalled = inst
            }
        }
        var cachedInterfaces: [NetworkInterfaceInfo] = []
        if let fp = currentHostKeyFingerprint ?? hostKeyFingerprint(for: host),
           let list = InterfaceCache.load(fingerprint: fp), !list.isEmpty {
            cachedInterfaces = list.map { var c = $0; c.isStale = true; return c }
        }
        if let caps = cache["caps"], !caps.isEmpty {
            let parsedSettings = RouterSettings.parse((cache["settings"] ?? "") + "\n" + caps)
            let model = parsedSettings.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if !model.isEmpty, !Self.isGenericRouterName(model, host: host) {
                rememberRouterName(model, for: host)
            }
        }
        if let t = cache["status"] {
            status = RouterStatus.parse(t, existingInterfaces: cachedInterfaces)
            lastRefresh = cache.times["status"]
            statusFromCache = true
            if let h = status?.hostname, !Self.isGenericRouterName(h, host: host) {
                rememberRouterName(h, for: host)
            }
        } else if !cachedInterfaces.isEmpty {
            if status == nil {
                var s = RouterStatus()
                s.interfaces = cachedInterfaces
                status = s
            } else {
                status?.interfaces = cachedInterfaces
            }
        }
        if let t = cache["iface-list"], let data = t.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([NetworkInterfaceInfo].self, from: data) {
            let staleDecoded = decoded.map { var c = $0; c.isStale = true; return c }
            // Read `status` before the assignment. `status` is a computed
            // @Observable property, so `status?.interfaces = f(status...)`
            // holds a modify access open while the right-hand side reads it
            // and traps with an exclusivity conflict.
            let existingInterfaces = status?.interfaces ?? []
            let merged = RouterStatus.mergeInterfaces(
                existing: existingInterfaces,
                incoming: staleDecoded,
                isFullList: false
            ).map { var c = $0; c.isStale = true; return c }
            status?.interfaces = merged
        }
        if let t = cache["devices"] {
            let at = cache.times["devices"] ?? Date()
            devices = LANDevice.parse(t, at: at)
            devicesRefreshedAt = at
        }
        if let t = cache["domains"] { applyDomains(t) }
        if let t = cache["leases"] { leases = StaticLease.parse(t) }
        if let t = cache["dns"] { dns = DNSSettings.parse(t) }
        if let t = cache["adblock"] { adblock = AdblockStatus.parse(t) }
        if let t = cache["wifi-air"] { air = WiFiAir.parse(t, at: cache.times["wifi-air"] ?? Date()) }
        deviceInfoAt = nil
        if let t = cache["device-info"] { applyDeviceInfo(t) }
        if let t = cache["clients-json"] { applyClientsJSON(t) }
        // Cached status is better than an empty widget until SSH answers.
        if status != nil { publishWidgetSnapshot() }
    }

    private func remember(_ command: String, _ text: String) {
        guard !isDemoMode, !DemoMode.isDemoHost(host) else { return }
        cache.store(command, text)
        cache.saveAsync(host: cacheHost)
    }

    /// Breaks the in-progress live chart segment so the next stats point re-anchors
    /// to wall clock instead of uptime deltas across a sampling pause (iOS background).
    func breakLiveChartSegmentAfterPause() {
        chartSegment += 1
    }

    #if os(iOS)
    /// iOS suspends the process in the background and often reclaims TCP sockets while frozen.
    /// Stop background polling loops so wake-up restarts cleanly on fresh sockets; the widget reads
    /// App Group snapshots and does not share SSH connections.
    public func didEnterBackground() {
        backgroundedAt = Date()
        sceneInBackground = true
        breakLiveChartSegmentAfterPause()
        stopPolling()
        if !isDemoMode {
            LocalAlerts.schedule()
        }
    }

    public func didBecomeActive() async {
        sceneInBackground = false
        let idleDuration: TimeInterval
        if let since = backgroundedAt {
            idleDuration = Date().timeIntervalSince(since)
            backgroundedAt = nil
        } else {
            idleDuration = Date().timeIntervalSince(lastActiveAt)
        }
        lastActiveAt = Date()
        guard didStart else { return }
        if idleDuration > 5 {
            await runCoalescedResume(attempts: 2, dropStaleSockets: true)
            return
        }
        if connection == .connected {
            if pollTask == nil { startPolling(skipInitialHealth: idleDuration <= 2) }
            if statsTask == nil { startStats() }
            if idleDuration > 2 {
                await syncPending(attempts: 1)
            }
        } else if connection != .connecting && canAutoConnect && !needsPassword && !hostKeyChanged {
            await runCoalescedResume(attempts: 2, dropStaleSockets: true)
        }
    }
    #endif

    #if os(macOS)
    /// After sleep, drop potentially half-open sockets and refresh immediately without duplicating work.
    public func didWake() async {
        lastActiveAt = Date()
        breakLiveChartSegmentAfterPause()
        await runCoalescedResume(attempts: 4, dropStaleSockets: true)
    }

    /// The rollback timer keeps running on the router while the app is in
    /// the background, and another device may have kept or undone the change.
    public func didBecomeActive() async {
        let idleDuration = Date().timeIntervalSince(lastActiveAt)
        lastActiveAt = Date()
        guard didStart, idleDuration > 15 else {
            if connection == .connected {
                await syncPending(attempts: 1)
            } else if connection != .connecting && canAutoConnect && !needsPassword && !hostKeyChanged {
                await runCoalescedResume(attempts: 2, dropStaleSockets: false)
            }
            return
        }
        await runCoalescedResume(attempts: 2, dropStaleSockets: true)
    }
    #endif

    private func runCoalescedResume(attempts: Int, dropStaleSockets: Bool) async {
        if let existing = resumeTask {
            await existing.value
            return
        }
        let queuedAttempts = pendingResumeAttempts
        pendingResumeAttempts = max(queuedAttempts, attempts)
        pendingResumeDropSockets = pendingResumeDropSockets || dropStaleSockets
        if let existing = resumeTask {
            // A concurrent wake already owns resume work; don't re-queue another pass.
            pendingResumeAttempts = queuedAttempts
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            while self.pendingResumeAttempts > 0 {
                let currentAttempts = self.pendingResumeAttempts
                let currentDrop = self.pendingResumeDropSockets
                self.pendingResumeAttempts = 0
                self.pendingResumeDropSockets = false
                await self.resumeAfterPause(attempts: currentAttempts, dropStaleSockets: currentDrop)
            }
        }
        resumeTask = task
        await task.value
        if resumeTask == task {
            resumeTask = nil
        }
    }

    private func resumeAfterPause(attempts: Int, dropStaleSockets: Bool) async {
        let generation = sessionID
        switch connection {
        case .connected:
            if dropStaleSockets && commandRunner == nil && !isDemoMode {
                // Proactively close half-open sockets reclaimed during iOS suspension or macOS sleep
                // so foreground recovery never waits for TCP retransmit timeouts.
                await SSHSessionPool.shared.dropAndWait(host: host)
                guard generation == sessionID else { return }
            }
            // Run Safe Apply check and live status refresh concurrently; restart stats right away.
            startStats()
            async let pendingSync: Bool = syncPending(attempts: attempts)
            async let statusRefresh: Void = refresh()
            _ = await (pendingSync, statusRefresh)
            guard generation == sessionID, connection == .connected else { return }
            startPolling(skipInitialHealth: true)
        case .connecting:
            // Do not invalidate an in-flight connection attempt on wake/foreground.
            break
        case .failed where !needsPassword && !hostKeyChanged && canAutoConnect:
            if dropStaleSockets && commandRunner == nil {
                await SSHSessionPool.shared.dropAndWait(host: host)
                guard generation == sessionID else { return }
            }
            await connect()
        case .disconnected where !needsPassword && !hostKeyChanged && canAutoConnect:
            if dropStaleSockets && commandRunner == nil {
                await SSHSessionPool.shared.dropAndWait(host: host)
                guard generation == sessionID else { return }
            }
            await connect()
        default: break
        }
    }

    /// Puts the untrusted key on the connection screen and drops any SSH session.
    private func showUntrustedHostKey() {
        if commandRunner == nil { ssh.dropMaster() }
        let verdict = SSHSessionPool.hostKeyVerdict(host: host)
        password = nil
        needsPassword = false
        hostKeyChanged = true
        hostKeyDiffers = verdict == .differs
        connection = .failed(hostKeyDiffers
            ? L("Ключ другой. Это может быть не ваш Wi‑Fi роутер.")
            : L("Ключ не подтверждён."))
        note(.info, L("Ключ Wi‑Fi роутера \(host) не подтверждён"), hostKeyDiffers ? L("ключ другой") : "")
        stopPolling()
    }

    /// Switches a live session into untrusted-host-key state instead of reporting offline
    /// when a reconnect handshake rejects a changed/unapproved host key.
    private func handleUntrustedHostKeyIfNeeded(_ error: Error) -> Bool {
        let isHostKeyError = error.localizedDescription.contains("Host key verification failed")
            || (error as? SSHTransportError)?.kind == .hostKey
        let differs = SSHSessionPool.hostKeyVerdict(host: host) == .differs
        guard isHostKeyError || differs else { return false }
        showUntrustedHostKey()
        return true
    }

    /// The user compared the fingerprint and trusts this exact key.
    /// When `expectedKey` is provided, rejects pinning if the presented key changed in the meantime.
    /// The saved administrator password is dropped; they type it again.
    @discardableResult
    public func trustPresentedHostKey(expectedKey: String? = nil, for targetHost: String? = nil) -> Bool {
        let h = (targetHost ?? host).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return false }
        if DemoMode.isDemoHost(h) { return true }
        let currentPresented = SSHSessionPool.presentedHostKey(host: h)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let expected = expectedKey?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !expected.isEmpty, currentPresented == expected else {
                hostKeyProbeRevision &+= 1
                lastError = L("Ключ Wi‑Fi роутера изменился. Проверьте новый отпечаток.")
                note(.info, L("Ключ Wi‑Fi роутера \(h) изменился"), L("новый ключ не подтверждён"))
                if h == host {
                    showUntrustedHostKey()
                }
                return false
            }
        }
        guard let keyToPin = currentPresented, !keyToPin.isEmpty else {
            lastError = L("Не удалось сохранить ключ Wi‑Fi роутера. Связка ключей недоступна.")
            note(.fail, L("Ключ Wi‑Fi роутера \(h)"), lastError ?? "")
            return false
        }
        dropHostSessions(h)
        guard SSHSessionPool.pinHostKey(keyToPin, host: h) else {
            lastError = L("Не удалось сохранить ключ Wi‑Fi роутера. Связка ключей недоступна.")
            note(.fail, L("Ключ Wi‑Fi роутера \(h)"), lastError ?? "")
            return false
        }
        if let fp = hostKeyFingerprint(for: h),
           let cached = InterfaceCache.load(fingerprint: fp), !cached.isEmpty {
            let staleCached = cached.map { var c = $0; c.isStale = true; return c }
            let existingInterfaces = status?.interfaces ?? []
            let merged = RouterStatus.mergeInterfaces(
                existing: existingInterfaces,
                incoming: staleCached,
                isFullList: false
            ).map { var c = $0; c.isStale = true; return c }
            status?.interfaces = merged
        }
        purgeHostCredentialsAndCache(for: h)
        password = nil
        loadedKeychainPassword = nil
        needsPassword = true
        hostKeyChanged = false
        hostKeyDiffers = false
        invalidateAutoConnectSnapshot()
        connection = .disconnected
        hostKeyProbeRevision &+= 1
        note(.info, L("Ключ Wi‑Fi роутера \(h) подтверждён"), L("введите пароль администратора"))
        return true
    }

    /// Forgets any pinned or presented host key and cached credentials for the router.
    public func forgetHostKey(for targetHost: String? = nil) {
        let h = (targetHost ?? host).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, !DemoMode.isDemoHost(h) else { return }
        dropHostSessions(h)
        SSHSessionPool.forgetHostKey(host: h)
        purgeHostCredentialsAndCache(for: h)
        password = nil
        loadedKeychainPassword = nil
        needsPassword = true
        hostKeyChanged = false
        hostKeyDiffers = false
        invalidateAutoConnectSnapshot()
        hostKeyProbeRevision += 1
    }

    /// Erases pinned SSH host key and credentials ONLY if the router was never successfully authorized.
    /// If the router was previously authorized (user completed successful root login in the past),
    /// the pinned host key is preserved across later failed password attempts or sheet dismissals.
    public func forgetUntrustedHostKey(for targetHost: String? = nil) {
        let h = (targetHost ?? host).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return }
        guard !hasAuthorizedConnection(for: h) else { return }
        forgetHostKey(for: h)
    }

    private func purgeHostCredentialsAndCache(for trimmedHost: String) {
        Keychain.delete(for: trimmedHost)
        Keychain.deleteAllInterfacePasswords(for: trimmedHost)
        Keychain.deleteAllXraySubscriptions(for: trimmedHost)
        RouterCache.remove(host: trimmedHost)
        if trimmedHost == host.trimmingCharacters(in: .whitespacesAndNewlines) {
            secretWarmupTask?.cancel()
            secretWarmupTask = nil
            cache = RouterCache()
            cacheHost = ""
            sessionSecrets.removeAll()
            loadedKeychainPassword = nil
        }
    }

    /// Whether the presented key may reopen a saved session.
    /// A first-seen key at a new address stays unconfirmed unless it is the pin already approved for this router.
    public static func hostKeyGate(for host: String) -> HostKeyGate {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .notPresented }
        switch SSHSessionPool.hostKeyVerdict(host: trimmed) {
        case .matches:
            return .matchesApprovedPin
        case .differs:
            return .changed
        case .unknown:
            guard let presented = SSHSessionPool.presentedHostKey(host: trimmed), !presented.isEmpty else {
                return .notPresented
            }
            if Self.profilePinMatches(presented, exceptHost: trimmed) {
                return .sameProfilePin
            }
            return .needsConfirmation
        }
    }

    /// True when `presented` is the approved pin of this router, stored under another address.
    private static func profilePinMatches(_ presented: String, exceptHost: String) -> Bool {
        guard let fingerprint = SSHSessionPool.dropbearFingerprint(openSSHPublicKey: presented),
              let profileHost = SSHSessionPool.lastKnownHost(forFingerprint: fingerprint),
              profileHost != exceptHost,
              SSHSessionPool.isHostKeyApproved(host: profileHost),
              SSHSessionPool.pinnedHostKey(host: profileHost) == presented else {
            return false
        }
        return true
    }

    /// Copies an already-approved profile pin onto a new address. Never replaces a different pin.
    @discardableResult
    public func adoptSameProfilePin(for targetHost: String) -> Bool {
        let h = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.hostKeyGate(for: h) == .sameProfilePin else { return false }
        guard SSHSessionPool.pinnedHostKey(host: h) == nil else { return false }
        guard let presented = SSHSessionPool.presentedHostKey(host: h), !presented.isEmpty else { return false }
        guard Keychain.savePinnedHostKey(presented, for: h) else { return false }
        guard Keychain.setHostKeyApproved(true, for: h) else {
            Keychain.deletePinnedHostKey(for: h)
            return false
        }
        if let fingerprint = SSHSessionPool.dropbearFingerprint(openSSHPublicKey: presented) {
            SSHSessionPool.setLastKnownHost(h, forFingerprint: fingerprint)
        }
        hostKeyProbeRevision += 1
        return true
    }

    /// Checks the key before a saved session is restored. A changed or first-seen key is not a saved connection.
    private func admitHostKeyBeforeSession() async -> Bool {
        if commandRunner != nil {
            switch Self.hostKeyGate(for: host) {
            case .changed, .needsConfirmation:
                showUntrustedHostKey()
                return false
            case .sameProfilePin:
                guard adoptSameProfilePin(for: host) else {
                    showUntrustedHostKey()
                    return false
                }
                return true
            case .matchesApprovedPin, .notPresented:
                return true
            }
        }
        if probeHostKeyRunner == nil {
            // Fast path: when this host already has a user-approved pin, let the main SSH
            // handshake verify it via HostKeyPinning (which rejects mismatches before auth)
            // instead of burning a separate Dropbear handshake + dropAndWait on every connect.
            if SSHSessionPool.isHostKeyApproved(host: host), SSHSessionPool.pinnedHostKey(host: host) != nil {
                return true
            }
            switch Self.hostKeyGate(for: host) {
            case .matchesApprovedPin:
                return true
            case .notPresented where SSHSessionPool.isHostKeyApproved(host: host) && SSHSessionPool.pinnedHostKey(host: host) != nil:
                return true
            case .sameProfilePin:
                return adoptSameProfilePin(for: host)
            case .changed, .needsConfirmation:
                showUntrustedHostKey()
                return false
            case .notPresented:
                break
            }
        }
        await probeHostKey(for: host, force: true)
        switch Self.hostKeyGate(for: host) {
        case .matchesApprovedPin:
            return true
        case .sameProfilePin:
            return adoptSameProfilePin(for: host)
        case .changed, .needsConfirmation:
            showUntrustedHostKey()
            return false
        case .notPresented:
            hostKeyChanged = false
            hostKeyDiffers = false
            password = nil
            needsPassword = false
            connection = .failed(L("Ключ Wi‑Fi роутера не проверен: Wi‑Fi роутер не ответил. Это не смена ключа."))
            note(.info, L("Ключ Wi‑Fi роутера \(host) не проверен"), L("Wi‑Fi роутер не ответил"))
            stopPolling()
            return false
        }
    }

    /// Stops an in-flight check so the next one is not a no-op and the UI leaves the spinner.
    public func cancelHostKeyProbe(for targetHost: String) {
        let h = targetHost.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        if DemoMode.isDemoHost(h) {
            probingHosts.remove(h)
            probeTasks[h]?.cancel()
            probeTasks[h] = nil
            hostKeyProbeRevision += 1
            return
        }
        probeGeneration[h, default: 0] += 1
        probeTasks[h]?.cancel()
        probeTasks[h] = nil
        probingHosts.remove(h)
        dropHostSessions(h)
        hostKeyProbeRevision += 1
    }

    /// Queries the router's SSH port to learn its host key before the user enters a password.
    /// A stuck check is cancelled. Every call ends in a key result or a timeout / unavailability error.
    public func probeHostKey(for targetHost: String, force: Bool = true) async {
        guard !Task.isCancelled else { return }
        let h = targetHost.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        if DemoMode.isDemoHost(h) {
            probingHosts.remove(h)
            hostKeyProbeFailures[h] = nil
            self.host = h
            hostKeyProbeRevision += 1
            return
        }
        probeGeneration[h, default: 0] += 1
        let generation = probeGeneration[h] ?? 1
        probeTasks[h]?.cancel()
        probingHosts.insert(h)
        hostKeyProbeFailures[h] = nil
        hostKeyProbeRevision += 1

        let task = Task { @MainActor in
            await self.finishHostKeyProbe(h, force: force, generation: generation)
        }
        probeTasks[h] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor in
                if self.probeGeneration[h] == generation {
                    self.cancelHostKeyProbe(for: h)
                }
            }
        }
        if probeGeneration[h] == generation {
            probingHosts.remove(h)
            probeTasks[h] = nil
            hostKeyProbeRevision += 1
        }
    }

    private func finishHostKeyProbe(_ h: String, force: Bool, generation: Int) async {
        guard probeGeneration[h] == generation, !Task.isCancelled else { return }
        if force {
            SSHSessionPool.clearPresentedHostKey(host: h)
        }
        if explicitlyDisconnected, self.host != h {
            defaults.set(true, forKey: "explicitlyDisconnected.\(h)")
        }
        self.host = h
        // An open session never presents its key again. Wait for pool eviction before
        // opening a fresh handshake so the probe does not ride an old socket.
        dropHostSessions(h)
        if probeHostKeyRunner == nil {
            await SSHSessionPool.shared.dropAndWait(host: h)
        }
        guard probeGeneration[h] == generation, !Task.isCancelled else { return }
        let outcome = await awaitHostKeyProbe(h, generation: generation)
        guard probeGeneration[h] == generation, !Task.isCancelled else { return }
        switch outcome {
        case .presented(let key):
            recordPresentedHostKey(key, for: h)
            localNetworkAccessGranted = true
            hostKeyProbeFailures[h] = nil
            _ = adoptSameProfilePin(for: h)
        case .alreadyPresented:
            localNetworkAccessGranted = true
            hostKeyProbeFailures[h] = nil
            _ = adoptSameProfilePin(for: h)
        case .unavailable:
            hostKeyProbeFailures[h] = Self.hostKeyProbeUnavailableMessage
        case .timedOut:
            dropHostSessions(h)
            hostKeyProbeFailures[h] = Self.hostKeyProbeTimeoutMessage
        }
    }

    fileprivate enum HostKeyProbeOutcome: Sendable {
        case presented(String)
        case alreadyPresented
        case unavailable
        case timedOut
    }

    private func awaitHostKeyProbe(_ h: String, generation: Int) async -> HostKeyProbeOutcome {
        let timeout = hostKeyProbeTimeout
        let (stream, continuation) = AsyncStream.makeStream(of: HostKeyProbeOutcome.self)
        let work = Task { @MainActor [weak self] in
            guard let self else {
                continuation.yield(.timedOut)
                continuation.finish()
                return
            }
            let read = await self.readPresentedHostKey(h)
            guard !Task.isCancelled, self.probeGeneration[h] == generation else {
                continuation.yield(.timedOut)
                continuation.finish()
                return
            }
            continuation.yield(read)
            continuation.finish()
        }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if let self, self.probeGeneration[h] == generation {
                    self.dropHostSessions(h)
                }
            }
            continuation.yield(.timedOut)
            continuation.finish()
        }
        var outcome: HostKeyProbeOutcome = .timedOut
        for await first in stream {
            outcome = first
            break
        }
        work.cancel()
        timer.cancel()
        continuation.finish()
        return outcome
    }

    private func readPresentedHostKey(_ h: String) async -> HostKeyProbeOutcome {
        if let probeHostKeyRunner {
            if let presentedKey = await probeHostKeyRunner(h), !presentedKey.isEmpty {
                return .presented(presentedKey)
            }
            return .unavailable
        }
        _ = try? await ssh.run("exit 0", connectTimeout: 3, retry: false, timeout: 5)
        if let presented = SSHSessionPool.presentedHostKey(host: h), !presented.isEmpty {
            return .alreadyPresented
        }
        return .unavailable
    }

    /// Records a presented host key (e.g. from probe or test seam) and triggers state update.
    @discardableResult
    public func recordPresentedHostKey(_ presented: String, for targetHost: String? = nil) -> SSHHostKeyVerdict {
        let h = (targetHost ?? host).trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return .unknown }
        let verdict = SSHSessionPool.recordPresentedHostKey(presented, host: h)
        hostKeyProbeRevision += 1
        return verdict
    }

    @discardableResult
    public func recordPresentedHostKeyForTesting(_ presented: String, host targetHost: String? = nil) -> SSHHostKeyVerdict {
        recordPresentedHostKey(presented, for: targetHost)
    }

    var presentedHostKeyFingerprint: String? {
        _ = hostKeyProbeRevision
        return SSHSessionPool.presentedHostKeyFingerprint(host: host)
    }

    var pinnedHostKey: String? {
        _ = hostKeyProbeRevision
        return SSHSessionPool.pinnedHostKey(host: host)
    }

    var pinnedHostKeyFingerprint: String? {
        _ = hostKeyProbeRevision
        guard let pinned = pinnedHostKey else { return nil }
        return SSHSessionPool.dropbearFingerprint(openSSHPublicKey: pinned)
    }

    var presentedHostKey: String? {
        _ = hostKeyProbeRevision
        return SSHSessionPool.presentedHostKey(host: host)
    }

    var hostKeyVerdict: SSHHostKeyVerdict {
        _ = hostKeyProbeRevision
        return SSHSessionPool.hostKeyVerdict(host: host)
    }

    func pinnedHostKey(for h: String) -> String? {
        _ = hostKeyProbeRevision
        if DemoMode.isDemoHost(h) { return nil }
        return SSHSessionPool.pinnedHostKey(host: h)
    }

    func pinnedHostKeyFingerprint(for h: String) -> String? {
        _ = hostKeyProbeRevision
        if DemoMode.isDemoHost(h) { return nil }
        guard let pinned = SSHSessionPool.pinnedHostKey(host: h) else { return nil }
        return SSHSessionPool.dropbearFingerprint(openSSHPublicKey: pinned)
    }

    func presentedHostKey(for h: String) -> String? {
        _ = hostKeyProbeRevision
        if DemoMode.isDemoHost(h) { return nil }
        return SSHSessionPool.presentedHostKey(host: h)
    }

    func presentedHostKeyFingerprint(for h: String) -> String? {
        _ = hostKeyProbeRevision
        if DemoMode.isDemoHost(h) { return nil }
        return SSHSessionPool.presentedHostKeyFingerprint(host: h)
    }

    func hostKeyVerdict(for h: String) -> SSHHostKeyVerdict {
        _ = hostKeyProbeRevision
        if DemoMode.isDemoHost(h) { return .matches }
        return SSHSessionPool.hostKeyVerdict(host: h)
    }

    public func hostStatus(for targetHost: String? = nil) -> HostKeyState {
        _ = hostKeyProbeRevision
        let h = (targetHost ?? host).trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return .awaitingResponse }
        if DemoMode.isDemoHost(h) { return .verified }
        if isProbingHostKey(for: h) { return .awaitingResponse }
        if connection == .connected && h == host {
            switch Self.hostKeyGate(for: h) {
            case .changed:
                return .differs
            case .needsConfirmation:
                return .needsRegistration
            case .matchesApprovedPin, .sameProfilePin, .notPresented:
                return .verified
            }
        }

        guard let pr = presentedHostKey(for: h) else {
            if let message = hostKeyProbeFailures[h] {
                return .unavailable(message)
            }
            return .awaitingResponse
        }

        guard let pin = pinnedHostKey(for: h) else {
            return .needsRegistration
        }

        if pin != pr {
            return .differs
        }

        if SSHSessionPool.isHostKeyApproved(host: h) {
            return .verified
        } else {
            return .needsApproval
        }
    }

    public func hostKeyState(for targetHost: String? = nil) -> HostKeyState {
        hostStatus(for: targetHost)
    }

    public func canConnect(password: String? = nil, for targetHost: String? = nil) -> Bool {
        let status = hostStatus(for: targetHost)
        guard status == .verified else { return false }
        let pw = password ?? self.password ?? (rememberPassword ? savedPassword(for: targetHost ?? host) : nil)
        guard let p = pw, !p.isEmpty else { return false }
        guard connection != .connecting else { return false }
        return true
    }

    // MARK: Connection

    /// Connects with the stored or typed password. If we have no password,
    /// stops with `needsPassword` without touching the network.
    public func connect(with typed: String? = nil) async {
        explicitlyDisconnected = false
        invalidateSession(cancelResume: false)
        let generation = sessionID
        await RouterOperation.$session.withValue(generation) {
            await connectSession(with: typed, generation: generation)
        }
    }

    private func connectSession(with typed: String?, generation: UUID) async {
        suppressAutoConnectAfterDemo = false
        if DemoMode.isDemoHost(host) {
            await connectDemoSession(with: typed, generation: generation)
            return
        }
        if cacheHost != host {
            status = nil; settings = nil; devices = []; leases = []; dns = nil; adblock = nil; air = nil
            deviceInfo = [:]; vendorHook = false; deviceRates = [:]; deviceRateHistory = [:]
            deviceUsage = [:]; deviceUsageState = [:]
            domains = []; vpnDomains = []; builtinDomains = []; routingZoneFiles = []; routingNameFiles = []; packageManager = ""; packageReports = []; ruleSources = []; domainsLoaded = false; dnsmasqSupportsNftset = nil; dnsmasqInstallPrompt = nil; pendingDnsmasqRetryAction = nil; pendingDnsmasqInstallConfirm = false
            restoreCache()
        }
        connection = .connecting
        lastError = nil
        needsPassword = false
        pollFailures = 0
        guard await admitHostKeyBeforeSession() else {
            status = nil
            settings = nil
            password = nil
            if case .connecting = connection {
                connection = .failed(L("Не удалось проверить ключ Wi‑Fi роутера"))
            }
            return
        }
        let keyTrusted = SSHSessionPool.hostKeyVerdict(host: host) == .matches
        if keyTrusted {
            hostKeyChanged = false
            hostKeyDiffers = false
        }
        if let typed { password = typed.isEmpty ? nil : typed }
        // Do not pull the saved password back once a different key is on screen.
        let mayUseSaved = keyTrusted || SSHSessionPool.presentedHostKey(host: host) == nil
        if !mayUseSaved {
            showUntrustedHostKey()
            return
        }
        if password == nil, rememberPassword { password = Keychain.password(for: host) }
        noteLoadedPassword(password)
        await warmKnownSecretsIfAllowed()?.value
        guard generation == sessionID else { return }
        guard let pw = password, !pw.isEmpty else {
            needsPassword = true
            password = nil
            connection = .failed(L("Wi‑Fi Роутер требует пароль."))
            note(.info, L("Wi‑Fi Роутер \(host) требует пароль"), L("введите его на странице «Подключение»"))
            stopPolling()
            return
        }
        // No user-approved pin yet: learn the key, but do not hand the password to SSH.
        // A pin saved by an older build is not approval.
        if commandRunner == nil, !SSHSessionPool.isHostKeyApproved(host: host) {
            password = nil
        }
        do {
            func stopForCredentialOrKey(_ r: SSHResult) -> Bool {
                let sawUntrustedKey = SSHSessionPool.presentedHostKey(host: host) != nil
                    && SSHSessionPool.hostKeyVerdict(host: host) != .matches
                if r.hostKeyChanged || sawUntrustedKey {
                    showUntrustedHostKey()
                    return true
                }
                if r.authFailed {
                    needsPassword = true
                    Keychain.delete(for: host)
                    defaults.removeObject(forKey: "rememberPassword.\(host)")
                    invalidateAutoConnectSnapshot()
                    password = nil
                    loadedKeychainPassword = nil
                    status = nil
                    settings = nil
                    connection = .failed(L("Неверный пароль"))
                    lastError = L("Неверный пароль")
                    note(.fail, L("Подключение к \(host)"), L("Неверный пароль"))
                    stopPolling()
                    Task { await SSHSessionPool.shared.dropAndWait(host: host) }
                    return true
                }
                return false
            }
            let versionPath = RouterHelperScript.path + ".ver"
            let expectedVer = String(RouterHelperScript.version)
            let expectedMD5 = RouterHelperScript.md5
            let checkCmd = "if [ -x \(RouterHelperScript.path) ] && [ \"$(cat \(versionPath) 2>/dev/null)\" = \"\(expectedVer)\" ] && [ \"$(md5sum \(RouterHelperScript.path) 2>/dev/null | awk '{print $1}')\" = \"\(expectedMD5)\" ]; then echo helper-current; fi"
            var r = try await ssh.run(checkCmd)
            if stopForCredentialOrKey(r) { return }
            let usedCachedHelper = r.ok && r.out.contains("helper-current")
            if usedCachedHelper {
                r = SSHResult(code: 0, out: "installed\n", err: "")
            } else if r.ok {
                let tmpPath = RouterHelperScript.path + ".tmp.$$"
                let install = "mkdir -p /etc/vpnsplit && cat > \(tmpPath) && chmod 755 \(tmpPath) && mv -f \(tmpPath) \(RouterHelperScript.path) && printf '%s\\n' \(expectedVer) > \(versionPath) && echo installed"
                r = try await ssh.run(install, stdin: Data(RouterHelperScript.text.utf8))
                if stopForCredentialOrKey(r) { return }
            }
            guard r.ok, r.out.contains("installed") else {
                throw SSHError.failed(friendly(r.err))
            }
            if rememberPassword {
                defaults.set(true, forKey: "rememberPassword.\(host)")
                if !canReadKeychainInCurrentContext || Keychain.password(for: host) != pw {
                    let saved = Keychain.savePassword(pw, for: host)
                    invalidateAutoConnectSnapshot()
                    if !saved {
                        lastError = L("Пароль не сохранён, связка ключей недоступна")
                        note(.fail, L("Связка ключей"), L("Пароль не сохранён, связка ключей недоступна"))
                    }
                }
            } else {
                defaults.set(false, forKey: "rememberPassword.\(host)")
                Keychain.delete(for: host)
                invalidateAutoConnectSnapshot()
                loadedKeychainPassword = nil
            }
            defaults.set(true, forKey: "authorizedHost.\(host)")
            if canReadKeychainInCurrentContext {
                sessionHostKeyFingerprint = hostKeyFingerprint(for: host)
            } else {
                sessionHostKeyFingerprint = SSHSessionPool.presentedHostKeyFingerprint(host: host)
            }
            hostKeyChanged = false
            hostKeyDiffers = false
            isInitialStatusLoading = true
            connection = .connected
            localNetworkAccessGranted = true
            lastActiveAt = Date()
            note(.info, L("Подключено к \(host)"), usedCachedHelper ? L("вход по паролю, помощник pilot.sh актуален") : L("вход по паролю, помощник pilot.sh обновлён"))
            // iPhone/iPad never put their product id into mDNS; report asynchronously so it
            // never delays first live status or speed telemetry.
            selfModelTask?.cancel()
            selfModelTask = Task { @MainActor [weak self] in
                guard let self, generation == self.sessionID else { return }
                await self.reportSelfModel()
            }
            // Warm up live stats immediately in parallel with Safe Apply check and initial status.
            startStats()
            let settleClock = ContinuousClock()
            let settleStarted = settleClock.now
            async let pendingSync: Bool = syncPending(attempts: 1)
            async let statusRefresh: Void = refresh()
            async let settingsRefresh: Void = loadSettings(force: true)
            _ = await (pendingSync, statusRefresh, settingsRefresh)
            guard generation == sessionID else { return }
            let settleElapsed = settleClock.now - settleStarted
            let settleTarget = RouterConnectFlow.isRunningTests ? .zero : RouterConnectFlow.minimumConnectSettleDuration
            if settleElapsed < settleTarget {
                try? await Task.sleep(for: settleTarget - settleElapsed)
            }
            guard generation == sessionID else { return }
            isInitialStatusLoading = false
            startPolling(skipInitialHealth: true)
        } catch {
            if generation == sessionID { isInitialStatusLoading = false }
            guard !(error is CancellationError) else { return }
            let rawMsg = redactSecrets(error.localizedDescription)
            let lower = rawMsg.lowercased()
            let isAuth = lower.contains("permission denied")
                || lower.contains("authentication failed")
                || lower.contains("auth failed")
                || lower.contains("неверный пароль")
                || lower.contains("incorrect password")
                || lower.contains("wrong password")
            if isAuth {
                needsPassword = true
                Keychain.delete(for: host)
                defaults.removeObject(forKey: "rememberPassword.\(host)")
                invalidateAutoConnectSnapshot()
                password = nil
                status = nil
                settings = nil
                connection = .failed(L("Неверный пароль"))
                lastError = L("Неверный пароль")
                note(.fail, L("Подключение к \(host)"), L("Неверный пароль"))
            } else {
                connection = .failed(rawMsg)
                lastError = rawMsg
                note(.fail, L("Подключение к \(host)"), rawMsg)
            }
            _ = recordError(
                category: .ssh,
                functionName: "connect",
                operationStage: "ssh_connect",
                outcome: rawMsg.contains("timed out") ? .timeout : .confirmedFailure,
                errorMessage: rawMsg,
                diagnosticContext: ["router": host]
            )
            stopPolling()
        }
    }

    /// Connects to the in-memory GL.iNet Flint 2 (GL-MT6000) Demo Router without touching network, Keychain, or UserDefaults.
    private func connectDemoSession(with typed: String?, generation: UUID) async {
        connection = .connecting
        lastError = nil
        needsPassword = false
        pollFailures = 0

        let entered = (typed ?? password ?? "").trimmingCharacters(in: .newlines)
        guard !entered.isEmpty else {
            needsPassword = true
            password = nil
            connection = .failed(L("Wi‑Fi Роутер требует пароль."))
            note(.info, L("Wi‑Fi Роутер \(host) требует пароль"), L("введите его на странице «Подключение»"))
            stopPolling()
            return
        }
        guard DemoMode.matchesCredentials(host: host, password: entered) else {
            needsPassword = true
            password = nil
            status = nil
            settings = nil
            isDemoMode = false
            demoEmulator = nil
            DemoMode.isOfflineActive = false
            connection = .failed(L("Неверный пароль"))
            lastError = L("Неверный пароль")
            note(.fail, L("Подключение к \(host)"), L("Неверный пароль"))
            stopPolling()
            return
        }

        // Start every demo session with a completely clean in-memory router instance.
        clearRouterData()
        demoInterfacePasswords.removeAll()
        let emulator = DemoRouterEmulator()
        demoEmulator = emulator
        isDemoMode = true
        DemoMode.isOfflineActive = true
        password = nil
        loadedKeychainPassword = nil
        hostKeyChanged = false
        hostKeyDiffers = false
        isInitialStatusLoading = true
        connection = .connected
        lastActiveAt = Date()
        demoStatsTickCounter = 0

        note(.info, L("Запущен демо-режим"), DemoMode.routerModel)

        // Seed live 60 s speed/load curves and per-device sparklines right away.
        let seed = await emulator.initialLiveChartSeed()
        guard generation == sessionID else { return }
        rates = seed.rates
        deviceRates = seed.deviceRates
        deviceRateHistory = seed.deviceHistory
        lastStatsReceivedAt = Date()

        // Prime initial router state concurrently against the in-memory emulator.
        async let pendingSync: Bool = syncPending(attempts: 1)
        async let statusRefresh: Void = refresh()
        async let settingsRefresh: Void = loadSettings(force: true)
        async let usageRefresh: Void = loadUsage()
        async let splitRefresh: Void = loadSplit(force: true)
        async let dnsRefresh: Void = loadDNS(reportError: false)
        async let adblockRefresh: Void = loadAdblock()
        async let keysRefresh: Void = loadKeys()
        async let leasesRefresh: Void = loadLeases()
        async let limitsRefresh: Void = loadLimits()
        async let airRefresh: Void = loadAir(seconds: 1)
        async let packagesRefresh: Void = loadPackages()
        async let journalRefresh: Void = loadJournal()
        _ = await (pendingSync, statusRefresh, settingsRefresh, usageRefresh, splitRefresh)
        _ = await (dnsRefresh, adblockRefresh, keysRefresh, leasesRefresh, limitsRefresh, airRefresh, packagesRefresh, journalRefresh)
        guard generation == sessionID else { return }

        // Establish stats baseline so the very first 3 s tick smoothly appends live points.
        await sampleStats()
        guard generation == sessionID else { return }

        isInitialStatusLoading = false
        startStats()
        startPolling(skipInitialHealth: true)
    }

    /// Exits Demo Mode cleanly, resets all in-memory state, and returns to router selection without altering real profiles.
    public func exitDemoMode() {
        let restoreHost = realHostBeforeDemo ?? defaults.string(forKey: "routerHost") ?? ""
        invalidateSession()
        isDemoMode = false
        demoEmulator = nil
        DemoMode.isOfflineActive = false
        demoExplicitlyDisconnected = true
        suppressAutoConnectAfterDemo = true
        demoInterfacePasswords.removeAll()
        clearRouterData()
        password = nil
        loadedKeychainPassword = nil
        suppressHostPersistence = true
        host = restoreHost
        suppressHostPersistence = false
        realHostBeforeDemo = nil
        connection = .disconnected
        note(.info, L("Демо-режим завершён"), "")
    }

    /// Restores the previously selected real host if the user cancels out of a `10.1.1.300` login sheet without connecting.
    public func cancelDemoHostSelectionIfNeeded() {
        guard !isDemoMode, DemoMode.isDemoHost(host) else { return }
        let restoreHost = realHostBeforeDemo ?? defaults.string(forKey: "routerHost") ?? ""
        suppressHostPersistence = true
        host = restoreHost
        suppressHostPersistence = false
        realHostBeforeDemo = nil
        connection = .disconnected
        lastError = nil
    }

    /// Sets the router's root password. If a password is already set, `old`
    /// must match it. After changing the password, the current session is
    /// terminated so the user must sign in again with the new password.
    @discardableResult
    func setRouterPassword(_ new: String, old: String = "") async -> Bool {
        guard new.count >= 6, !new.contains(where: \.isWhitespace) else {
            lastError = L("Пароль короче 6 символов.")
            note(.fail, L("Пароль Wi‑Fi роутера"), lastError ?? "")
            return false
        }
        if settings?.passwordSet == true, old.isEmpty {
            lastError = L("Введите текущий пароль.")
            note(.fail, L("Пароль Wi‑Fi роутера"), lastError ?? "")
            return false
        }
        let title = settings?.passwordSet == true ? L("Пароль Wi‑Fi роутера изменён") : L("Пароль Wi‑Fi роутера установлен")
        rememberSecret(new)
        if !old.isEmpty { rememberSecret(old) }
        let ok = await busy(title, L("Ставлю пароль…")) {
            let payload = old + "\n" + new + "\n"
            _ = try await ssh.helper("set-password", stdin: Data(payload.utf8))
        }
        guard ok else { return false }
        if isDemoMode {
            note(.info, title, L("изменено в демо-режиме"))
            return true
        }
        if commandRunner == nil {
            ssh.dropMaster()
            SSHClient.dropAllConnections()
        }
        Keychain.delete(for: host)
        invalidateAutoConnectSnapshot()
        password = nil
        invalidateSession()
        clearRouterData()
        needsPassword = true
        connection = .failed(L("Пароль изменён. Войдите с новым паролем."))
        note(.info, title, L("сессия завершена, войдите с новым паролем"))
        return true
    }

    public func disconnect() {
        if isDemoMode || DemoMode.isDemoHost(host) {
            exitDemoMode()
            return
        }
        explicitlyDisconnected = true
        invalidateSession()
        if commandRunner == nil {
            ssh.dropMaster()
            SSHClient.dropAllConnections()
        }
        connection = .disconnected
        clearRouterData()
        password = nil
        note(.info, L("Отключено"), "")
    }

    /// The widget's time is the last live status or health reading, not the moment the file was written.
    private func publishWidgetSnapshot() {
        guard !isDemoMode, !DemoMode.isDemoHost(host) else { return }
        lastWidgetPublishAt = Date()
        let firmware = settings?.firmware.split(separator: " ").prefix(2).joined(separator: " ") ?? ""
        WidgetSnapshotStore.publish(
            status: status,
            updatedAt: lastRefresh ?? .distantPast,
            model: settings?.model ?? "",
            firmware: firmware,
            country: exitCountryName,
            onlineText: onlineCountText,
            busyWiFi: busyWiFiLine,
            fromCache: statusFromCache,
            todayTraffic: todayTrafficText
        )
    }

    /// Today's provider-interface total. The vpn is already inside that counter,
    /// so it is not added again. A missing reading stays unknown.
    var todayTrafficText: String? {
        guard let usage else { return nil }
        let name = providerInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let periods = usage.daily[name] else { return nil }
        let cal = Calendar.current
        guard let today = periods.first(where: { cal.isDateInToday($0.date) }) else { return nil }
        let total = today.rx + today.tx
        return Format.bytes(total)
    }

    /// Drops a failure that the login sheet already showed, so closing it
    /// does not open a second «password wrong / retry» screen.
    public func clearPresentedLoginFailure() {
        guard case .failed = connection else { return }
        connection = .disconnected
        lastError = nil
    }

    private func publishWidgetSnapshotIfStale(interval: TimeInterval = 30) {
        guard Date().timeIntervalSince(lastWidgetPublishAt) >= interval else { return }
        publishWidgetSnapshot()
    }

    var onlineCountText: String {
        guard devicesConfirmed else { return "—" }
        return "\(devices.filter(\.online).count)"
    }

    // MARK: Live stats (every 3 s, cheap)

    private func startStats() {
        statsTask?.cancel()
        previousStats = nil
        lastStatsReceivedAt = nil
        lastStatsSampleGap = 0
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let cycleStart = ContinuousClock.now
                #if os(iOS)
                let active = self.connection == .connected && !self.sceneInBackground
                #else
                let active = self.connection == .connected
                #endif
                if active {
                    await self.sampleStats()
                }
                let elapsed = ContinuousClock.now - cycleStart
                let remaining = Duration.seconds(3) - elapsed
                if remaining > .zero {
                    try? await Task.sleep(for: remaining)
                } else {
                    await Task.yield()
                }
            }
        }
    }

    /// Provider bytes that are not the vpn. Encapsulation of about 5% of the
    /// inner vpn rate is not drawn; anything above that is real bypass and
    /// stays visible in split mode and in full-vpn mode.
    static func visibleDirectMbps(residual: Double, vpn: Double) -> Double {
        TelemetryCoordinator.visibleDirectMbps(residual: residual, vpn: vpn)
    }

    func sampleStats(at now: Date? = nil) async {
        let generation = sessionID
        let out: String
        do {
            out = try await ssh.helper("stats", timeout: 4, lane: "stats")
        } catch {
            if error is CancellationError { return }
            guard generation == sessionID else { return }
            chartSegment += 1
            return
        }
        guard generation == sessionID else { return }
        guard let s = StatsSample.parse(out) else {
            if generation == sessionID { chartSegment += 1 }
            return
        }
        let receivedAt = now ?? Date()
        lastActiveAt = receivedAt
        lastStatsReceivedAt = receivedAt
        if status?.activePath != s.state {
            status?.activePath = s.state
        }
        // A vpn as the default route is not the ISP. vnstat accounts the
        // provider under "wan" (or another physical name from table main).
        var vpnIDs = Set(status?.vpns.map(\.id) ?? [])
        for dev in status?.vpns.compactMap(\.device) ?? [] {
            vpnIDs.insert(dev)
        }
        for key in Set(s.rx.keys).union(s.tx.keys)
            where key.hasPrefix("awg") || key.hasPrefix("wg") || key.hasPrefix("tun") || key.hasPrefix("tap") || key.hasPrefix("pptp-") || key.hasPrefix("l2tp-") {
            vpnIDs.insert(key)
        }
        if !s.wanDevice.isEmpty, !vpnIDs.contains(s.wanDevice), providerInterface != s.wanDevice {
            providerInterface = s.wanDevice
        }
        let wan = (s.wanDevice.isEmpty || vpnIDs.contains(s.wanDevice)) ? "wan" : s.wanDevice
        let nextMissing: String? = s.rx[wan] == nil ? wan : nil
        if missingInterfaceCounter != nextMissing {
            missingInterfaceCounter = nextMissing
        }
        noteBusyWiFi(s)
        defer { publishWidgetSnapshotIfStale() }
        guard let p = previousStats else {
            lastStatsSampleGap = 0
            previousStats = s
            return
        }
        let dt: TimeInterval
        if let curUp = s.uptimeSeconds, let prevUp = p.uptimeSeconds {
            // Router rebooted (monotonic kernel clock restarted): reset baseline and break segment.
            guard curUp > prevUp else {
                lastStatsSampleGap = 0
                chartSegment += 1
                previousStats = s
                return
            }
            dt = curUp - prevUp
        } else {
            dt = s.time.timeIntervalSince(p.time)
        }
        // Shorter than half a second or longer than a couple of minutes is not a point.
        guard dt >= 0.5, dt <= 120 else {
            lastStatsSampleGap = dt
            chartSegment += 1
            previousStats = s
            return
        }
        lastStatsSampleGap = dt
        if dt > 15 {
            chartSegment += 1
        }
        let busy = s.cpuBusy - p.cpuBusy
        let idle = s.cpuIdle - p.cpuIdle
        guard busy >= 0, idle >= 0 else {
            chartSegment += 1
            previousStats = s
            return
        }
        // Anchor each continuous segment to the device's local clock (`receivedAt`), then advance
        // within the segment by monotonic `uptime_s` deltas so router clock skew or NTP jumps
        // never shift or distort live charts.
        let sampleTime: Date
        if let lastPoint = rates.last, lastPoint.segment == chartSegment {
            if s.uptimeSeconds != nil && p.uptimeSeconds != nil {
                let candidate = lastPoint.time.addingTimeInterval(dt)
                if abs(receivedAt.timeIntervalSince(candidate)) > 5 {
                    chartSegment += 1
                    sampleTime = max(receivedAt, lastPoint.time.addingTimeInterval(0.5))
                } else {
                    sampleTime = candidate
                }
            } else {
                sampleTime = receivedAt > lastPoint.time ? receivedAt : lastPoint.time.addingTimeInterval(dt)
            }
        } else if let lastPoint = rates.last {
            sampleTime = max(receivedAt, lastPoint.time.addingTimeInterval(0.5))
        } else {
            sampleTime = receivedAt
        }
        // A 32-bit rollover is a small step across 2^32. A counter that restarts
        // near 4 GiB must not be reconstructed into a multi-hundred-megabyte spike.
        func counterDelta(_ now: Int?, _ then: Int?) -> Int? {
            TelemetryCoordinator.counterDelta(now, then)
        }
        func mbps(delta: Int) -> Double {
            Double(delta) * 8 / dt / 1_000_000
        }
        let wanRxDelta = counterDelta(s.rx[wan], p.rx[wan])
        let wanTxDelta = counterDelta(s.tx[wan], p.tx[wan])
        let speedKnown = wanRxDelta != nil && wanTxDelta != nil
        func ifaceMbps(_ now: Int?, _ then: Int?) -> Double {
            guard let d = counterDelta(now, then) else { return 0 }
            return mbps(delta: d)
        }
        let directMode = s.state == "wan" || s.state == "direct"
        var rawVpnDown = 0.0
        var rawVpnUp = 0.0
        if !directMode {
            // Count live vpn byte deltas directly instead of gating on up-to-10s-old health handshakeAge.
            for id in vpnIDs {
                rawVpnDown += ifaceMbps(s.rx[id], p.rx[id])
                rawVpnUp += ifaceMbps(s.tx[id], p.tx[id])
            }
        }
        let wanDown = wanRxDelta.map(mbps(delta:)) ?? 0
        let wanUp = wanTxDelta.map(mbps(delta:)) ?? 0
        let vpnDown = wanDown > 0 ? min(rawVpnDown, wanDown) : max(0, rawVpnDown)
        let vpnUp = wanUp > 0 ? min(rawVpnUp, wanUp) : max(0, rawVpnUp)
        let residualDown = max(0, wanDown - vpnDown)
        let residualUp = max(0, wanUp - vpnUp)
        let directDown = Self.visibleDirectMbps(residual: residualDown, vpn: vpnDown)
        let directUp = Self.visibleDirectMbps(residual: residualUp, vpn: vpnUp)
        let cpu = Double(busy + idle) > 0 ? Double(busy) / Double(busy + idle) * 100 : 0
        let mem = s.memTotalKB > 0 ? Double(s.memTotalKB - s.memAvailKB) / Double(s.memTotalKB) * 100 : 0
        rates.append(RatePoint(
            time: sampleTime, segment: chartSegment, speedKnown: speedKnown,
            vpnDown: max(0, vpnDown), vpnUp: max(0, vpnUp),
            directDown: directDown, directUp: directUp,
            cpuPercent: cpu, memUsedPercent: mem, load1: s.load1, tempC: s.tempC, conns: s.conns,
            measuredWanDown: speedKnown ? wanDown : nil,
            measuredWanUp: speedKnown ? wanUp : nil
        ))
        if !speedKnown {
            chartSegment += 1
        }
        updateDeviceRates(sample: s, previous: p, dt: dt, timestamp: sampleTime)
        previousStats = s
        if rates.count > maxRatePoints { rates.removeFirst(rates.count - maxRatePoints) }
        if isDemoMode, generation == sessionID {
            demoStatsTickCounter += 1
            // Keep today's consumption counters and loaded per-device usage bars visibly growing in real time.
            await refreshDemoUsageQuietly(generation: generation)
        }
    }

    private func refreshDemoUsageQuietly(generation: UUID) async {
        guard isDemoMode, generation == sessionID, connection == .connected else { return }
        if let out = try? await ssh.helper("usage") {
            let parts = out.components(separatedBy: "\n---\n")
            if parts.count == 2 {
                let d1 = Data(parts[0].utf8)
                let d2 = Data(parts[1].utf8)
                let parsed = UsageReport.parse(daily: d1, monthly: d2)
                guard generation == sessionID else { return }
                usage = parsed
                usageLoadedAt = Date()
            }
        }
        // Also refresh any per-device usage currently loaded in memory so open device screens grow live.
        let loadedMACs: [(id: String, mac: String)] = devices.compactMap { dev in
            let mac = dev.mac.lowercased()
            guard !mac.isEmpty, deviceUsage[dev.id] != nil || deviceUsage["mac:\(mac)"] != nil else { return nil }
            return (dev.id, mac)
        }
        for item in loadedMACs {
            guard generation == sessionID else { return }
            if let out = try? await ssh.helper("client-usage", item.mac, timeout: 4, lane: "poll"),
               let parsed = ClientUsageResponse.parse(out) {
                deviceUsage[item.id] = parsed
                deviceUsage["mac:\(item.mac)"] = parsed
                setClientUsageState(.loaded(parsed), deviceID: item.id, mac: item.mac)
            }
        }
    }

    private func appendDeviceRateHistory(id: String, rxRate: Double, txRate: Double, at timestamp: Date, forceNewSegment: Bool = false) {
        telemetry.deviceRateHistory = deviceRateHistory
        telemetry.pendingDeviceSegmentBreak = pendingDeviceSegmentBreak
        telemetry.appendDeviceRateHistory(id: id, rxRate: rxRate, txRate: txRate, at: timestamp, forceNewSegment: forceNewSegment)
        deviceRateHistory = telemetry.deviceRateHistory
        pendingDeviceSegmentBreak = telemetry.pendingDeviceSegmentBreak
    }

    func updateDeviceRates(sample s: StatsSample, previous p: StatsSample, dt: TimeInterval, timestamp: Date? = nil) {
        telemetry.deviceRates = deviceRates
        telemetry.deviceRateHistory = deviceRateHistory
        telemetry.pendingDeviceSegmentBreak = pendingDeviceSegmentBreak
        telemetry.updateDeviceRates(sample: s, previous: p, dt: dt, devices: devices, timestamp: timestamp)
        deviceRates = telemetry.deviceRates
        deviceRateHistory = telemetry.deviceRateHistory
        pendingDeviceSegmentBreak = telemetry.pendingDeviceSegmentBreak
    }

    func rate(for device: LANDevice) -> DeviceRate? {
        deviceRates[device.id] ?? (!device.mac.isEmpty ? deviceRates["mac:\(device.mac.lowercased())"] : nil)
    }

    func rateHistory(for device: LANDevice) -> [DeviceRatePoint] {
        deviceRateHistory[device.id] ?? (!device.mac.isEmpty ? (deviceRateHistory["mac:\(device.mac.lowercased())"] ?? []) : [])
    }

    func loadClientUsage(for device: LANDevice, forceRefresh: Bool = false) async {
        await loadClientUsage(deviceID: device.id, mac: device.mac, forceRefresh: forceRefresh)
    }

    func loadClientUsage(deviceID: String, mac rawMAC: String, forceRefresh: Bool = false) async {
        let mac = rawMAC.lowercased()
        guard !mac.isEmpty else {
            deviceUsageState[deviceID] = .failed(L("Устройство не передало MAC-адрес."))
            return
        }
        if let existing = clientUsageInFlight[mac], existing.force || !forceRefresh {
            await existing.task.value
            return
        }
        let expectedSession = sessionID
        let expectedHost = host
        let requestID = UUID()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            if self.clientUsage(deviceID: deviceID, mac: mac) == nil {
                self.setClientUsageState(.loading, deviceID: deviceID, mac: mac)
            }
            do {
                let lane = forceRefresh ? "main" : "poll"
                let timeout = forceRefresh ? 15 : 10
                let out = forceRefresh
                    ? try await self.ssh.helper("client-usage", mac, "force", timeout: timeout, lane: lane)
                    : try await self.ssh.helper("client-usage", mac, timeout: timeout, lane: lane)
                guard !Task.isCancelled, self.sessionID == expectedSession, self.host == expectedHost else { return }
                guard let parsed = ClientUsageResponse.parse(out) else {
                    self.setClientUsageState(.failed(L("Не удалось прочитать данные расхода.")), deviceID: deviceID, mac: mac)
                    return
                }
                self.deviceUsage[deviceID] = parsed
                self.deviceUsage["mac:\(mac)"] = parsed
                self.setClientUsageState(.loaded(parsed), deviceID: deviceID, mac: mac)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.sessionID == expectedSession, self.host == expectedHost else { return }
                let msg = self.redactSecrets(self.friendly(error.localizedDescription))
                self.setClientUsageState(.failed(msg), deviceID: deviceID, mac: mac)
            }
        }
        clientUsageInFlight[mac] = (requestID, forceRefresh, task)
        await task.value
        if clientUsageInFlight[mac]?.id == requestID {
            clientUsageInFlight.removeValue(forKey: mac)
        }
    }

    private func setClientUsageState(_ state: ClientUsageLoadState, deviceID: String, mac rawMAC: String) {
        deviceUsageState[deviceID] = state
        let mac = rawMAC.lowercased()
        if !mac.isEmpty {
            deviceUsageState["mac:\(mac)"] = state
        }
    }

    func clientUsage(for device: LANDevice) -> ClientUsageResponse? {
        clientUsage(deviceID: device.id, mac: device.mac)
    }

    func clientUsage(deviceID: String, mac rawMAC: String) -> ClientUsageResponse? {
        let mac = rawMAC.lowercased()
        return deviceUsage[deviceID] ?? (!mac.isEmpty ? deviceUsage["mac:\(mac)"] : nil)
    }

    func clientUsageState(for device: LANDevice) -> ClientUsageLoadState? {
        clientUsageState(deviceID: device.id, mac: device.mac)
    }

    func clientUsageState(deviceID: String, mac rawMAC: String) -> ClientUsageLoadState? {
        let mac = rawMAC.lowercased()
        if let state = deviceUsageState[deviceID] ?? (!mac.isEmpty ? deviceUsageState["mac:\(mac)"] : nil) {
            return state
        }
        if let cached = clientUsage(deviceID: deviceID, mac: mac) {
            return .loaded(cached)
        }
        return nil
    }

    public func loadClientRates() async {
        do {
            let out = try await ssh.helper("client-rates", timeout: 4, lane: "stats")
            guard let resp = ClientRatesResponse.parse(out) else { return }
            let now = Date(timeIntervalSince1970: resp.timestamp)
            for entry in resp.rates {
                let mac = entry.mac.lowercased()
                let fallbackKey = entry.ip.isEmpty ? "mac:\(mac)" : entry.ip
                let matchedDevice = devices.first(where: { $0.id == fallbackKey || (!mac.isEmpty && $0.mac.lowercased() == mac) })
                let key = matchedDevice?.id ?? fallbackKey
                let isOnline = matchedDevice?.online ?? true
                let rate = DeviceRate(
                    mac: entry.mac,
                    ip: entry.ip,
                    rxRate: entry.rx_rate,
                    txRate: entry.tx_rate,
                    timestamp: now,
                    isStale: !isOnline,
                    source: entry.source,
                    scope: entry.scope,
                    isPartial: entry.partial ?? false,
                    accuracyReason: entry.accuracy_reason
                )
                deviceRates[key] = rate
                if let rx = entry.rx_rate, let tx = entry.tx_rate {
                    appendDeviceRateHistory(id: key, rxRate: rx, txRate: tx, at: now)
                } else {
                    pendingDeviceSegmentBreak.insert(key)
                }
            }
        } catch {
            // Stats lane transient error handled silently
        }
    }

    private func noteBusyWiFi(_ s: StatsSample) {
        let nextLine: String?
        if !s.wifiBusyMAC.isEmpty, s.wifiBusyRX + s.wifiBusyTX > 0 {
            let name = devices.first { $0.mac.lowercased() == s.wifiBusyMAC }?.displayName ?? s.wifiBusyMAC
            let rxStr = Format.bytes(s.wifiBusyRX)
            let txStr = Format.bytes(s.wifiBusyTX)
            nextLine = L("\(name) · приём \(rxStr) / отдача \(txStr)")
        } else {
            nextLine = nil
        }
        if busyWiFiLine != nextLine {
            busyWiFiLine = nextLine
        }
    }

    func loadUsage() async {
        do {
            let out = try await ssh.helper("usage")
            let parts = out.components(separatedBy: "\n---\n")
            guard parts.count == 2 else { throw SSHError.failed(L("vnstat вернул неожиданный ответ")) }
            let d1 = Data(parts[0].utf8)
            let d2 = Data(parts[1].utf8)
            let parsed = await Task.detached(priority: .userInitiated) {
                UsageReport.parse(daily: d1, monthly: d2)
            }.value
            usage = parsed
            usageLoadedAt = Date()
        } catch {
            fail(L("Статистика потребления"), error)
        }
    }

    private func startPolling(skipInitialHealth: Bool = false) {
        pollTask?.cancel(); pollTask = nil
        statusTask?.cancel(); statusTask = nil
        devicePollTask?.cancel(); devicePollTask = nil
        if !isDemoMode {
            LocalAlerts.shared.requestOnce()
        }
        pollTask = Task { [weak self] in
            var firstTick = skipInitialHealth
            while !Task.isCancelled {
                if firstTick {
                    firstTick = false
                    try? await Task.sleep(for: .seconds(10))
                    guard !Task.isCancelled else { return }
                }
                guard let self else { return }
                let canProbe = self.connection == .connected || (self.isConnectionFailed && !self.explicitlyDisconnected && !self.needsPassword && !self.hostKeyChanged)
                #if os(iOS)
                let active = canProbe && !self.sceneInBackground
                #else
                let active = canProbe
                #endif
                if active {
                    await self.pollHealth()
                }
                try? await Task.sleep(for: .seconds(10))
            }
        }
        // Full status, with its pings and exit address, stays off the hot loop.
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                guard let self else { return }
                guard !self.isBusy else { continue }
                #if os(iOS)
                guard !self.sceneInBackground else { continue }
                #endif
                await self.refresh()
            }
        }
        devicePollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                #if os(iOS)
                let active = self.connection == .connected && !self.sceneInBackground
                #else
                let active = self.connection == .connected
                #endif
                if active {
                    await self.loadSplit()
                }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        statsTask?.cancel()
        statsTask = nil
        statusTask?.cancel()
        statusTask = nil
        devicePollTask?.cancel()
        devicePollTask = nil
        splitTask?.cancel()
        splitTask = nil
        settingsTask?.cancel()
        settingsTask = nil
        countryTask?.cancel()
        countryTask = nil
        selfModelTask?.cancel()
        selfModelTask = nil
        interfacesTask?.cancel()
        interfacesTask = nil
        // The poll loop awaits these as unstructured tasks. Cancelling the loop
        // alone left the SSH read running and able to revive a paused session.
        healthTask?.cancel()
        healthTask = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    // MARK: Discovery

    public func scan() async {
        guard !isScanning, !isDemoMode else { return }
        isScanning = true
        defer { isScanning = false }
        discovered = await RouterDiscovery.scan(extra: [host] + knownHosts)
        if discovered.contains(where: { $0.sshOpen }) {
            localNetworkAccessGranted = true
        }
        note(.info, L("Поиск Wi‑Fi роутера"), discovered.isEmpty ? L("ничего не найдено") : discovered.map(\.host).joined(separator: ", "))
    }

    // MARK: Status

    /// Default upper bound for pull-to-refresh so the spinner always stops.
    public var manualRefreshTimeout: Duration = .seconds(20)

    /// Runs a user pull-to-refresh in its own `Task` bounded by `timeout` so SwiftUI
    /// cancellation cannot abort in-flight SSH and the spinner always completes.
    @MainActor
    public func manualRefresh(
        timeout: Duration? = nil,
        _ work: @escaping @MainActor () async -> Void
    ) async {
        let limit = timeout ?? manualRefreshTimeout
        let worker = Task { @MainActor in
            await work()
        }
        let gate = RefreshWaitGate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.start(continuation: continuation, worker: worker, timeout: limit)
            }
        } onCancel: {
            Task { @MainActor in
                gate.callerCancelled()
            }
        }
    }

    @MainActor
    private final class RefreshWaitGate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var timer: Task<Void, Never>?

        func start(
            continuation: CheckedContinuation<Void, Never>,
            worker: Task<Void, Never>,
            timeout: Duration
        ) {
            self.continuation = continuation
            Task { @MainActor in
                _ = await worker.result
                finish()
            }
            timer = Task { @MainActor in
                do {
                    try await Task.sleep(for: timeout)
                    worker.cancel()
                    finish()
                } catch {
                    finish()
                }
            }
        }

        func callerCancelled() {
            // Stop waiting on behalf of the caller, without cancelling `worker`,
            // so SwiftUI's cancellation does not abort in-flight SSH.
            timer?.cancel()
            finish()
        }

        private func finish() {
            guard let c = continuation else { return }
            continuation = nil
            timer?.cancel()
            timer = nil
            c.resume()
        }
    }

    /// One failed poll is not a lost router: the Mac has two interfaces in the
    /// same subnet and occasionally picks the wrong one. Three in a row is.
    /// A later success always brings the state back without user action.
    func refresh() async {
        guard connection != .disconnected else { return }
        let generation = sessionID
        let needed = interfaceEpoch
        if let running = refreshTask, refreshEpoch >= needed {
            await running.value
            return
        }
        if let running = refreshTask {
            await running.value
            guard generation == sessionID, connection != .disconnected else { return }
            if refreshEpoch >= interfaceEpoch {
                if let newer = refreshTask {
                    await newer.value
                }
                return
            }
            if let newer = refreshTask {
                await newer.value
                if refreshEpoch >= interfaceEpoch { return }
            }
        }
        guard generation == sessionID, connection == .connected else { return }
        let epoch = interfaceEpoch
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performRefresh(generation: generation)
        }
        refreshTask = task
        refreshEpoch = epoch
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if generation == sessionID, refreshTask == task {
            refreshTask = nil
        }
    }

    /// The next refresh must observe state after an up/down/delete, not a load that started before it.
    private func refreshAfterInterfaceChange() async {
        interfaceEpoch += 1
        await refresh()
    }

    private func performRefresh(generation: UUID) async {
        guard connection == .connected else { return }
        let ssh = self.ssh
        do {
            // Run full status and interface list concurrently over the multiplexed poll lane
            // so refresh latency is max(status, iface-list) instead of their sum.
            async let statusTask = ssh.helper("status", timeout: 25, lane: "status")
            async let ifaceResult: (String, [NetworkInterfaceInfo])? = fetchInterfacesSnapshot(ssh: ssh)
            let out = try await statusTask
            guard generation == sessionID, connection == .connected else { return }
            let currentIfaces = status?.interfaces ?? []
            let fallbackCached = currentIfaces.isEmpty ? (currentHostKeyFingerprint.flatMap { InterfaceCache.load(fingerprint: $0) } ?? []) : []
            let existingIfaces = !currentIfaces.isEmpty ? currentIfaces : fallbackCached
            var parsed = RouterStatus.parse(out, existingInterfaces: existingIfaces)
            status = parsed
            if parsed.customRoutingScripts.isEmpty {
                clearDismissedCustomRoutingScripts()
            } else {
                reportCustomScriptsIfNeeded(parsed.customRoutingScripts)
            }
            if parsed.domainRulesDisabled { dnsmasqSupportsNftset = false }
            lastActiveAt = Date()
            lastRefresh = Date()
            statusFromCache = false
            remember("status", out)
            rememberRouterName(parsed.hostname, for: host)
            if let mode = pendingMode {
                modeApply = parsed.modeApply(for: mode)
                if modeApply == .none || modeApply == .recordedVPNIdle || modeApply == .noVPNs { pendingMode = nil }
            }
            refreshCountry(parsed.exitIP)
            if connection != .connected {
                note(.info, L("Связь с Wi‑Fi роутером есть"), "")
            }
            connection = .connected
            if let (ifaceOut, decoded) = await ifaceResult {
                guard generation == sessionID, connection != .disconnected else { return }
                let merged = RouterStatus.mergeInterfaces(
                    existing: status?.interfaces ?? existingIfaces,
                    incoming: decoded,
                    isFullList: true
                )
                parsed = status ?? parsed
                parsed.interfaces = merged
                status = parsed
                remember("iface-list", ifaceOut)
                if !isDemoMode, let fp = currentHostKeyFingerprint ?? hostKeyFingerprint(for: host) {
                    InterfaceCache.saveAsync(merged, forFingerprint: fp)
                }
            } else if generation == sessionID, !Task.isCancelled {
                let shown = status?.interfaces ?? []
                if shown.contains(where: { !$0.isStale }) {
                    status?.interfaces = shown.map { var c = $0; c.isStale = true; return c }
                }
            }
            pollFailures = 0
            healthFailures = 0
            if linkNote == Self.unreachableNote { linkNote = nil }
            noteProbeStreaks()
            updateLinkNote()
            publishWidgetSnapshot()
            deliverAlerts()
        } catch {
            // Backgrounding and pull-to-refresh cancellation both stop this task.
            // A closed socket raised from that cancel is not a lost router.
            guard !(error is CancellationError), !Task.isCancelled else { return }
            if handleUntrustedHostKeyIfNeeded(error) { return }
            pollFailures += 1
            if pollFailures >= 3 || status == nil {
                let msg = redactSecrets(friendly(error.localizedDescription))
                if connection == .connected {
                    note(.fail, L("Потеряна связь с Wi‑Fi роутером"), msg)
                }
                connection = .failed(msg)
                publishWidgetSnapshot()
            }
        }
    }

    /// Short reading: watchdog file, default route, handshake age, probe file.
    func pollHealth() async {
        guard connection != .disconnected else { return }
        let generation = sessionID
        if let running = healthTask {
            await running.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performPollHealth(generation: generation)
        }
        healthTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if generation == sessionID, healthTask == task {
            healthTask = nil
        }
    }

    private func performPollHealth(generation: UUID) async {
        guard connection != .disconnected else { return }
        do {
            let out = try await ssh.helper("health", timeout: 15, lane: "health")
            guard generation == sessionID else { return }
            mergeHealth(out)
            lastActiveAt = Date()
            lastRefresh = Date()
            statusFromCache = false
            healthFailures = 0
            let reconnected = connection != .connected
            if reconnected {
                note(.info, L("Связь с Wi‑Fi роутером есть"), "")
            }
            connection = .connected
            noteProbeStreaks()
            updateLinkNote()
            if reconnected {
                publishWidgetSnapshot()
            } else {
                publishWidgetSnapshotIfStale(interval: 30)
            }
            deliverAlerts()
        } catch {
            guard !(error is CancellationError), !Task.isCancelled, generation == sessionID else { return }
            if handleUntrustedHostKeyIfNeeded(error) { return }
            healthFailures += 1
            if healthFailures >= 2 || status == nil {
                let msg = redactSecrets(friendly(error.localizedDescription))
                if connection == .connected {
                    note(.fail, L("Не достучались до Wi‑Fi роутера"), msg)
                }
                connection = .failed(msg)
                linkNote = Self.unreachableNote
                publishWidgetSnapshot()
                deliverAlerts()
            }
        }
    }

    /// One health for a background refresh. A failed SSH stays silent: the caller checks the result.
    public func runBackgroundHealth() async -> Bool {
        if explicitlyDisconnected { return false }
        if connection == .disconnected || isConnectionFailed {
            guard canAutoConnect else { return false }
            await connect()
        }
        guard connection == .connected else { return false }
        let before = healthFailures
        await pollHealth()
        return connection == .connected && healthFailures <= before
    }

    func mergeHealth(_ text: String) {
        let currentIfaces = status?.interfaces ?? []
        let fallbackCached = currentIfaces.isEmpty ? (currentHostKeyFingerprint.flatMap { InterfaceCache.load(fingerprint: $0) } ?? []) : []
        let existingIfaces = !currentIfaces.isEmpty ? currentIfaces : fallbackCached
        let h = RouterStatus.parse(text, existingInterfaces: existingIfaces)
        if var updated = status {
            // Mutate a local copy and assign once to trigger a single @Observable notification.
            updated.activePath = h.activePath
            updated.forcedMode = h.forcedMode
            updated.migratedFrom = h.migratedFrom
            updated.fullVPN = h.fullVPN
            updated.defaultDevice = h.defaultDevice
            updated.zapretRunning = h.zapretRunning
            if let inst = h.zapretInstalled {
                updated.zapretInstalled = inst
            }
            updated.cronRunning = h.cronRunning
            updated.ruReachable = h.ruReachable
            updated.internetState = h.internetState
            updated.wanDevice = h.wanDevice
            updated.wanGateway = h.wanGateway
            updated.probeGWOK = h.probeGWOK
            updated.probeAge = h.probeAge
            updated.probeMtime = h.probeMtime
            updated.probeRUOK = h.probeRUOK
            if !h.probeRUAddress.isEmpty { updated.probeRUAddress = h.probeRUAddress }
            updated.probeVPN = h.probeVPN
            updated.probeVPNOK = h.probeVPNOK
            updated.customRoutingScripts = h.customRoutingScripts
            updated.customRoutingScriptsSignature = h.customRoutingScriptsSignature
            if h.customRoutingScripts.isEmpty {
                clearDismissedCustomRoutingScripts()
            } else {
                reportCustomScriptsIfNeeded(h.customRoutingScripts)
            }
            updated.domainRulesDisabled = h.domainRulesDisabled
            if h.domainRulesDisabled { dnsmasqSupportsNftset = false }
            if !h.hostname.isEmpty { updated.hostname = h.hostname }
            var vpns = updated.vpns
            for t in h.vpns {
                if let i = vpns.firstIndex(where: { $0.id == t.id }) {
                    let old = vpns[i]
                    // A stale probe file (or one older than the current handshake)
                    // must not keep the previous answer.
                    let staleProbe = h.probeAge.map { age in
                        age < 0 || age > RouterStatus.maxProbeAge || (t.handshakeAge != nil && age > t.handshakeAge! + 5)
                    } ?? false
                    vpns[i] = VPNStatus(
                        id: t.id, role: old.role, present: t.present,
                        endpoint: old.endpoint, address: t.address.isEmpty ? old.address : t.address,
                        peerPublicKey: old.peerPublicKey,
                        handshakeAge: t.handshakeAge,
                        probeOK: staleProbe ? false : (t.probeAnswered ? t.probeOK : old.probeOK),
                        probeAnswered: staleProbe ? false : (t.probeAnswered || old.probeAnswered),
                        pingMs: old.pingMs, rx: old.rx, tx: old.tx,
                        type: t.type,
                        serviceState: t.serviceState ?? old.serviceState,
                        uciInterface: t.uciInterface ?? old.uciInterface,
                        device: t.device ?? old.device
                    )
                } else {
                    vpns.append(t)
                }
            }
            updated.vpns = vpns
            var ifaces = updated.interfaces
            for t in vpns {
                if let idx = ifaces.firstIndex(where: { $0.name == t.id || $0.name == t.uciInterface || (t.device != nil && $0.device == t.device) }) {
                    let current = ifaces[idx]
                    let ifaceUp = t.type == .xray
                        ? (t.present && t.serviceState != .stopped && t.serviceState != .missing)
                        : t.present
                    let resolvedType = current.vpnType ?? (t.type == .other ? nil : t.type.rawValue)
                    ifaces[idx] = NetworkInterfaceInfo(
                        name: current.name,
                        device: t.device ?? current.device,
                        isUp: ifaceUp,
                        proto: current.proto,
                        vpnType: resolvedType,
                        ipAddress: t.address.isEmpty ? current.ipAddress : t.address,
                        uciIpAddress: current.uciIpAddress,
                        netmask: current.netmask,
                        gateway: current.gateway,
                        broadcast: current.broadcast,
                        dnsServers: current.dnsServers,
                        zone: current.zone,
                        isVPN: current.isVPN,
                        rxBytes: current.rxBytes,
                        txBytes: current.txBytes,
                        uptime: current.uptime,
                        protection: current.protection,
                        reqprefix: current.reqprefix,
                        ip6Address: current.ip6Address,
                        ip6Gateway: current.ip6Gateway,
                        ip6Prefix: current.ip6Prefix,
                        error: current.error,
                        server: current.server,
                        username: current.username,
                        uplink: current.uplink,
                        pppdOptions: current.pppdOptions,
                        autoGre: current.autoGre,
                        isStale: current.isStale,
                        lastConfirmedAt: current.lastConfirmedAt
                    )
                }
            }
            updated.interfaces = ifaces
            if status != updated {
                status = updated
            }
        } else {
            status = h
        }
        if let mode = pendingMode, let status {
            modeApply = status.modeApply(for: mode)
            if modeApply == .none || modeApply == .recordedVPNIdle || modeApply == .noVPNs { pendingMode = nil }
        }
        noteProbeStreaks()
    }

    private func noteProbeStreaks() {
        guard let s = status else { return }
        if s.internetState == .unknown || !s.isProbeFresh {
            return
        }
        if s.internetState == .ok {
            badInternet = 0
        }
        switch s.reading.shown {
        case .vpn(let id):
            if s.vpnAlive(id) { badVPN = 0 }
        case .direct:
            badVPN = 0
        case .unknown:
            break
        }
        // Health runs about every 10 s. Cron rewrites the probe about every 20 s.
        // The same file must move the streak only once. No stamp (old helper) still counts.
        if let stamp = s.probeMtime, stamp > 0 {
            guard stamp != countedProbeMtime else { return }
            countedProbeMtime = stamp
        }
        if s.internetState.isDown { badInternet += 1 }
        switch s.reading.shown {
        case .vpn(let id):
            if let t = s.vpns.first(where: { $0.id == id }) {
                if t.probeAnswered && !t.probeOK {
                    badVPN += 1
                }
            }
        case .direct, .unknown:
            break
        }
    }

    private func updateLinkNote() {
        if badInternet >= 2, let s = status, s.internetState != .unknown, s.isProbeFresh {
            let detail = s.probeRUAddress.isEmpty ? "" : " (\(L("молчит \(s.probeRUAddress)")))"
            linkNote = L("Wi‑Fi Роутер на связи, \(s.internetState.title)\(detail)")
        } else if badVPN >= 2 {
            linkNote = L("Wi‑Fi Роутер на связи, VPN не отвечает")
        } else {
            linkNote = nil
        }
    }

    private func deliverAlerts() {
        if isDemoMode { return }
        if healthFailures < 2 {
            guard status != nil else { return }
        }
        // A stale probe makes internetState unknown while the watchdog path
        // is still a known vpn. That is not a recovery and not a new outage.
        let unknown = status?.reading.shown == HousePath.unknown || status?.internetState == .unknown || (status?.isProbeFresh == false)
        LocalAlerts.shared.consider(
            host: host,
            hostKey: canReadKeychainInCurrentContext ? SSHSessionPool.pinnedHostKey(host: host) : nil,
            internetDown: badInternet >= 2,
            vpnDown: badVPN >= 2,
            unreachable: healthFailures >= 2,
            fromCache: statusFromCache,
            pathUnknown: unknown && healthFailures < 2
        )
    }

    private func refreshCountry(_ ip: String) {
        guard ip != countryIP else { return }
        countryIP = ip
        exitCountryName = L("страна неизвестна")
        guard !ip.isEmpty else { publishWidgetSnapshot(); return }
        if isDemoMode {
            if let demo = DemoMode.offlineCountryInfo(for: ip) {
                exitCountryName = demo.name
            }
            return
        }
        if let cached = ExitCountry.cached(ip) {
            exitCountryName = cached.name
            return
        }
        countryTask?.cancel()
        countryTask = Task { [weak self] in
            guard let info = await ExitCountry.lookup(ip) else { return }
            guard let self, self.countryIP == ip else { return }
            self.exitCountryName = info.name
            self.publishWidgetSnapshot()
        }
    }

    private static var unreachableNote: String {
        #if os(iOS)
        L("iPhone не достучался до Wi‑Fi роутера")
        #else
        L("Мак не достучался до Wi‑Fi роутера")
        #endif
    }

    // MARK: Split vpn

    /// Several pages ask for the device list as they appear together; they
    /// share one request instead of queueing their own.
    /// `force` after a change: a request already under way may predate it.
    func loadSplit(force: Bool = false) async {
        guard RouterOperation.session == nil || RouterOperation.session == sessionID else { return }
        let generation = sessionID
        if let running = splitTask {
            if force {
                running.cancel()
                splitTask = nil
            } else {
                await running.value
                guard generation == sessionID else { return }
                return
            }
        }
        let task = Task { await fetchSplit() }
        splitTask = task
        await task.value
        if generation == sessionID, splitTask == task { splitTask = nil }
    }

    private func fetchSplit() async {
        let generation = sessionID
        let ssh = self.ssh
        do {
            async let d = ssh.helper("devices")
            async let dom = ssh.helper("domains")
            async let info: Void = refreshDeviceInfo()
            let devText = try await d, domText = try await dom
            guard generation == sessionID else { return }
            // Publish devices & domains immediately without blocking UI on slower mDNS/UPnP discovery.
            devices = LANDevice.parse(devText)
            lanPorts = LANPort.parse(devText)
            devicesRefreshedAt = Date()
            devicesConfirmed = true
            if !isDemoMode {
                LocalAlerts.shared.considerDevices(
                    host: host,
                    hostKey: canReadKeychainInCurrentContext ? SSHSessionPool.pinnedHostKey(host: host) : nil,
                    devices: devices,
                    fromCache: statusFromCache,
                    confirmed: devicesConfirmed
                )
            }
            applyDomains(domText)
            remember("devices", devText)
            remember("domains", domText)
            if status != nil { publishWidgetSnapshot() }
            note(.info, L("Список устройств обновлён"), "\(L("\(devices.count) устройств")), \(L("\(devices.filter(\.online).count) в сети"))")
            await info
        } catch {
            fail(L("Список устройств и доменов"), error)
        }
    }

    // MARK: Device model and picture

    /// Maker, model, kind and SF Symbol of a device (see DeviceIdentity).
    func info(for device: LANDevice) -> DeviceInfo? {
        deviceInfo[device.mac.lowercased()]
            ?? deviceInfo["ip:" + device.ip.lowercased()]
            ?? deviceInfo[device.ip.lowercased()]
    }

    func identity(for device: LANDevice) -> DeviceIdentity {
        DeviceIdentity.resolve(device, info: info(for: device))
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
        async let jsonTask = ssh.helper("clients-json")
        async let infoTask = ssh.helper("device-info")
        let jsonOut = try? await jsonTask
        let infoOut = try? await infoTask
        guard generation == sessionID else { return }
        if infoOut == nil && jsonOut == nil {
            deviceInfoAt = nil
            return
        }
        if let infoOut {
            applyDeviceInfo(infoOut)
            remember("device-info", infoOut)
        }
        if let jsonOut {
            let parsed = await Task.detached(priority: .utility) {
                ClientsJSON.parse(jsonOut)
            }.value
            guard generation == sessionID else { return }
            if let parsed {
                applyParsedClientsJSON(parsed)
                remember("clients-json", jsonOut)
            }
        }
    }

    private func applyDeviceInfo(_ text: String) {
        let parsed = DeviceInfo.parse(text)
        deviceInfo = parsed.devices
        vendorHook = parsed.vendorHook
    }

    /// Overlay `clients-json` onto the device-info map. A URL that is not http
    /// on that row's own address is dropped; the SF Symbol stays.
    private func applyClientsJSON(_ text: String) {
        guard let parsed = ClientsJSON.parse(text) else { return }
        applyParsedClientsJSON(parsed)
    }

    private func applyParsedClientsJSON(_ parsed: ClientsJSON) {
        for fp in parsed.clients {
            let mac = fp.mac.lowercased()
            var info = deviceInfo[mac] ?? DeviceInfo(mac: mac)
            if info.model.isEmpty, !fp.mdnsModel.isEmpty { info.model = fp.mdnsModel }
            if info.upnpModel.isEmpty { info.upnpModel = fp.upnpModel }
            if info.dhcpVendor.isEmpty { info.dhcpVendor = fp.dhcpVendorClass }
            info.dhcpOptionsFingerprint = fp.dhcpOptionsFingerprint
            info.upnpIconURL = IconURLPolicy.canonical(fp.upnpIconURL, deviceIP: fp.ip) ?? ""
            deviceInfo[mac] = info
            if !info.upnpIconURL.isEmpty {
                DeviceIconCache.prefetch(info.upnpIconURL, deviceIP: fp.ip)
            }
        }
    }

    /// Turns the DHCP vendor class hook on or off (a hotplug script in
    /// /etc/hotplug.d/dhcp; dnsmasq and its config stay untouched).
    func setVendorHook(_ on: Bool) async {
        _ = await busy(on ? L("Класс DHCP устройств: запоминать") : L("Класс DHCP устройств: не запоминать"),
                       on ? L("Ставлю обработчик DHCP…") : L("Убираю обработчик DHCP…")) {
            _ = try await ssh.helper("set-vendor-hook", on ? "on" : "off")
            await refreshDeviceInfo(force: true)
        }
    }

    // MARK: Device limits

    func loadLimits() async {
        do {
            limits = DeviceLimitsState.parse(try await ssh.helper("ctl-list"))
        } catch {
            fail(L("Ограничения устройств"), error)
        }
    }

    /// Saves one device's limits; an empty `DeviceLimits` removes them.
    func setLimits(_ l: DeviceLimits, name: String) async {
        let body = l.isEmpty ? "clear=1\n" : l.body
        _ = await busy(l.isEmpty ? L("\(name): ограничения сняты") : L("\(name): ограничения сохранены"), L("Сохраняю ограничения…")) {
            _ = try await ssh.helper("ctl-set", l.mac.lowercased(), stdin: Data(body.utf8))
            await loadLimits()
        }
    }

    func applyDomains(_ text: String) {
        var direct: [String] = [], vpn: [String] = [], builtin: [String] = []
        var zones: [RoutingZoneFile] = []
        var nameFiles: [RoutingNameFile] = []
        var sourceOrder: [String] = []
        var sourceMap: [String: ImportedRuleSource] = [:]
        var nftsetSupport: Bool? = nil
        var rulesDisabledFlag: Bool? = nil

        for line in text.split(whereSeparator: \.isNewline) {
            if let eq = line.firstIndex(of: "=") {
                let key = line[..<eq]
                let val = line[line.index(after: eq)...]
                if key == "dnsmasq_nftset" {
                    if val == "1" { nftsetSupport = true }
                    else if val == "0" { nftsetSupport = false }
                    continue
                }
                if key == "domain_rules_disabled" {
                    if val == "1" { rulesDisabledFlag = true }
                    else if val == "0" { rulesDisabledFlag = false }
                    continue
                }
            }
            guard let c = line.firstIndex(of: ":") else { continue }
            let kind = line[..<c], value = String(line[line.index(after: c)...])
            switch kind {
            case "direct":
                direct.append(value)
            case "vpn":
                vpn.append(value)
            case "builtin":
                builtin.append(value)
            case "zone_file":
                if let file = RoutingZoneFile.parse(value),
                   !zones.contains(where: { $0.name == file.name }) {
                    zones.append(file)
                }
            case "name_file":
                if let file = RoutingNameFile.parse(value),
                   !nameFiles.contains(where: { $0.name == file.name }) {
                    nameFiles.append(file)
                }
            case "source_meta":
                // id|target|kind|name|ts
                let parts = value.split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count >= 5 else { continue }
                let sid = String(parts[0])
                let target = String(parts[1])
                let srcKind = String(parts[2])
                let tsVal = TimeInterval(String(parts[parts.count - 1])) ?? 0
                let srcName = parts[3..<(parts.count - 1)].map(String.init).joined(separator: " ")
                guard !sid.isEmpty, target == "direct" || target == "vpn" else { continue }
                if sourceMap[sid] == nil { sourceOrder.append(sid) }
                sourceMap[sid] = ImportedRuleSource(
                    id: sid,
                    target: target,
                    kind: srcKind,
                    name: srcName.isEmpty ? sid : srcName,
                    importedAt: tsVal > 0 ? Date(timeIntervalSince1970: tsVal) : Date(),
                    entries: []
                )
            case "source_entry":
                // id|entry
                guard let bar = value.firstIndex(of: "|") else { continue }
                let sid = String(value[..<bar])
                let entry = String(value[value.index(after: bar)...])
                guard !sid.isEmpty, !entry.isEmpty else { continue }
                sourceMap[sid]?.entries.append(entry)
            default:
                break
            }
        }
        domains = direct
        vpnDomains = vpn
        builtinDomains = builtin
        routingZoneFiles = zones
        routingNameFiles = nameFiles
        ruleSources = sourceOrder.compactMap { sourceMap[$0] }
        if let nftsetSupport {
            dnsmasqSupportsNftset = nftsetSupport
        }
        if let rulesDisabledFlag {
            status?.domainRulesDisabled = rulesDisabledFlag
            if rulesDisabledFlag { dnsmasqSupportsNftset = false }
        }
        domainsLoaded = true
    }

    var hasAnyRouteList: Bool {
        !domains.isEmpty
            || !vpnDomains.isEmpty
            || !builtinDomains.isEmpty
            || !routingZoneFiles.isEmpty
            || !routingNameFiles.isEmpty
            || !ruleSources.isEmpty
    }

    /// Returns the active VPN name when split (`auto`) mode is active with a live VPN
    /// and no route lists are configured anywhere (so all traffic goes through that VPN).
    var unconfiguredSplitRoutesVPNName: String? {
        Self.unconfiguredSplitRoutesVPNName(
            status: status,
            mode: settings?.mode,
            hasAnyRouteList: hasAnyRouteList,
            domainsLoaded: domainsLoaded
        )
    }

    static func unconfiguredSplitRoutesVPNName(
        status: RouterStatus?,
        mode: PathMode?,
        hasAnyRouteList: Bool,
        domainsLoaded: Bool = true
    ) -> String? {
        guard domainsLoaded, !hasAnyRouteList, let status else { return nil }
        guard status.vpnCardMode == .visible,
              let activeVPN = status.shownVPN,
              activeVPN.present else {
            return nil
        }
        guard !status.fullVPN,
              status.forcedMode.isEmpty || status.forcedMode == "auto" else {
            return nil
        }
        if let mode, mode != .auto {
            return nil
        }
        return activeVPN.id
    }

    /// Stores one prefix file and loads it into its own firewall set.
    @discardableResult
    func saveZoneFile(name: String, target: String, lines: [String]) async -> Bool {
        let fileName = Self.zoneFileName(name)
        guard !fileName.isEmpty, target == "direct" || target == "vpn" else {
            fail(L("Файл подсетей"), SSHError.failed(L("Имя файла подсетей не подходит.")))
            return false
        }
        var seen = Set<String>()
        let prefixes = lines.compactMap { RoutingRuleEntry.normalize($0) }.filter {
            RoutingRuleEntry.isPrefix($0) && seen.insert($0).inserted
        }
        guard !prefixes.isEmpty else {
            fail(L("Файл подсетей"), SSHError.failed(L("В файле нет подсетей IPv4.")))
            return false
        }
        let ok = await guarded(["rules"], L("Файл подсетей \(fileName)"), L("Сохраняю файл подсетей…")) {
            let out = try await ssh.helper("zone-put", fileName, target, stdin: Self.framedListStdin(prefixes), timeout: 180)
            if !out.contains("ok ") {
                throw SSHError.failed(L("Роутер не подтвердил сохранение файла подсетей."))
            }
            await loadSplit(force: true)
        }
        return ok
    }

    /// Removes one prefix file and the firewall set that marks it.
    @discardableResult
    func deleteZoneFile(name: String) async -> Bool {
        let fileName = Self.zoneFileName(name)
        guard !fileName.isEmpty else { return false }
        let ok = await guarded(["rules"], L("Удаляю файл подсетей \(fileName)"), L("Удаляю файл подсетей…")) {
            let out = try await ssh.helper("zone-del", fileName)
            if !out.contains("ok ") {
                throw SSHError.failed(L("Роутер не подтвердил удаление файла подсетей."))
            }
            await loadSplit(force: true)
        }
        return ok
    }

    /// Prefix lines of one file, for editing.
    func loadZoneLines(name: String) async -> [String] {
        let fileName = Self.zoneFileName(name)
        guard !fileName.isEmpty else { return [] }
        do {
            let out = try await ssh.helper("zone-lines", fileName, timeout: 180)
            return out.split(whereSeparator: \.isNewline).map(String.init).filter { RoutingRuleEntry.isPrefix($0) }
        } catch {
            fail(L("Файл подсетей"), error)
            return []
        }
    }

    /// Stores names and prefixes of one list as files on the chosen side.
    /// A list keeps a single side: saving it replaces the previous file of that name.
    @discardableResult
    func saveRouteList(name: String, target: String, lines: [String]) async -> Bool {
        let fileName = Self.zoneFileName(name)
        guard !fileName.isEmpty, target == "direct" || target == "vpn" else {
            fail(L("Файл списка"), SSHError.failed(L("Имя файла списка не подходит.")))
            return false
        }
        let split = RouteCatalog.split(lines.joined(separator: "\n"))
        guard !split.names.isEmpty || !split.prefixes.isEmpty else {
            fail(L("Файл списка"), SSHError.failed(L("В этом списке нет обычных имён и подсетей IPv4.")))
            return false
        }
        let hadPrefixes = routingZoneFiles.contains { $0.name == fileName }
        let hadNames = routingNameFiles.contains { $0.name == fileName }
        canCancelCommand = true
        downloadFraction = 0.08
        beginProgressCreep(upTo: 0.92)
        defer {
            endProgressCreep()
            canCancelCommand = false
            downloadFraction = nil
        }
        let ok = await guarded(["rules"], L("Файл списка \(fileName)"), L("Сохраняю файл списка…")) {
            if split.prefixes.isEmpty {
                if hadPrefixes {
                    let out = try await ssh.helper("zone-del", fileName)
                    if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил удаление файла подсетей.")) }
                }
            } else {
                let out = try await ssh.helper("zone-put", fileName, target, stdin: Self.framedListStdin(split.prefixes), timeout: 180)
                if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил сохранение файла подсетей.")) }
            }
            noteListProgress(0.62)
            if split.names.isEmpty {
                if hadNames {
                    let out = try await ssh.helper("name-del", fileName)
                    if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил удаление файла имён.")) }
                }
            } else {
                let out = try await ssh.helper("name-put", fileName, target, stdin: Self.framedListStdin(split.names), timeout: 180)
                if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил сохранение файла имён.")) }
            }
            noteListProgress(0.94)
            await loadSplit(force: true)
        }
        if !ok && suppressingNftsetFailureReport {
            suppressingNftsetFailureReport = false
            requestDnsmasqFullInstall { [weak self] in
                guard let self else { return }
                _ = await self.saveRouteList(name: name, target: target, lines: lines)
            }
        }
        return ok
    }

    /// Removes the prefix file and the name file of one list, whichever exist.
    @discardableResult
    func deleteRouteList(name: String) async -> Bool {
        let fileName = Self.zoneFileName(name)
        guard !fileName.isEmpty else { return false }
        let hadPrefixes = routingZoneFiles.contains { $0.name == fileName }
        let hadNames = routingNameFiles.contains { $0.name == fileName }
        guard hadPrefixes || hadNames else { return false }
        return await guarded(["rules"], L("Удаляю файл списка \(fileName)"), L("Удаляю файл списка…")) {
            if hadPrefixes {
                let out = try await ssh.helper("zone-del", fileName)
                if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил удаление файла подсетей.")) }
            }
            if hadNames {
                let out = try await ssh.helper("name-del", fileName)
                if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил удаление файла имён.")) }
            }
            await loadSplit(force: true)
        }
    }

    /// Writes an existing list again through Safe Apply. Used when a firewall reload
    /// dropped subnet rules while the files themselves are still on the router.
    /// Reads both existing halves strictly (never falling back to partial data) under
    /// `isBusy` and `sessionID` guards so a transient SSH error cannot delete the other half.
    @discardableResult
    func reapplyRouteList(name: String, target: String) async -> Bool {
        let fileName = Self.zoneFileName(name)
        guard !fileName.isEmpty, target == "direct" || target == "vpn" else {
            fail(L("Файл списка"), SSHError.failed(L("Имя файла списка не подходит.")))
            return false
        }
        let generation = sessionID
        let title = L("Файл списка \(fileName)")
        guard !isBusy else {
            let msg = L("уже выполняется другая команда")
            lastError = msg
            commandStage = .error(description: msg)
            note(.fail, title, msg)
            return false
        }
        canCancelCommand = true
        downloadFraction = 0.06
        beginProgressCreep(upTo: 0.42)
        isBusy = true
        busyText = L("Читаю файл списка…")
        commandStage = .executing(description: L("Читаю файл списка…"))
        lastError = nil
        var handedOffToSave = false
        defer {
            if !handedOffToSave, generation == sessionID {
                endProgressCreep()
                canCancelCommand = false
                downloadFraction = nil
                isBusy = false
                busyText = ""
                if case .executing = commandStage {
                    commandStage = .idle
                }
            }
        }
        let lines: [String]
        do {
            lines = try await RouterOperation.$session.withValue(generation) {
                try await fetchRouteLinesStrict(fileName: fileName)
            }
            guard generation == sessionID else { return false }
            endProgressCreep()
            isBusy = false
            busyText = ""
            if case .executing = commandStage {
                commandStage = .idle
            }
        } catch is CancellationError {
            guard generation == sessionID else { return false }
            return false
        } catch {
            guard generation == sessionID else { return false }
            endProgressCreep()
            isBusy = false
            busyText = ""
            fail(title, error)
            return false
        }
        handedOffToSave = true
        return await saveRouteList(name: fileName, target: target, lines: lines)
    }

    /// Reads both subnet and domain halves of a router list strictly, failing on any
    /// SSH error or missing expected half so callers never overwrite with partial data.
    private func fetchRouteLinesStrict(fileName: String) async throws -> [String] {
        let hadPrefixes = routingZoneFiles.contains { $0.name == fileName }
        let hadNames = routingNameFiles.contains { $0.name == fileName }
        guard hadPrefixes || hadNames else {
            throw SSHError.failed(L("Файл списка не найден на роутере."))
        }
        var lines: [String] = []
        if hadPrefixes {
            let out = try await ssh.helper("zone-lines", fileName, timeout: 180)
            lines.append(contentsOf: out.split(whereSeparator: \.isNewline).map(String.init))
        }
        if hadNames {
            let out = try await ssh.helper("name-lines", fileName, timeout: 180)
            lines.append(contentsOf: out.split(whereSeparator: \.isNewline).map(String.init))
        }
        let split = RouteCatalog.split(lines.joined(separator: "\n"))
        if hadPrefixes && split.prefixes.isEmpty {
            throw SSHError.failed(L("Не удалось прочитать подсети списка с роутера."))
        }
        if hadNames && split.names.isEmpty {
            throw SSHError.failed(L("Не удалось прочитать имена сайтов списка с роутера."))
        }
        guard !split.names.isEmpty || !split.prefixes.isEmpty else {
            throw SSHError.failed(L("В этом списке нет обычных имён и подсетей IPv4."))
        }
        return split.prefixes + split.names
    }

    /// Lines of one list file, names and prefixes together, for editing.
    func loadRouteLines(name: String) async -> [String] {
        let fileName = Self.zoneFileName(name)
        guard !fileName.isEmpty else { return [] }
        var lines: [String] = []
        if routingZoneFiles.contains(where: { $0.name == fileName }) {
            if let out = try? await ssh.helper("zone-lines", fileName, timeout: 180) {
                lines.append(contentsOf: out.split(whereSeparator: \.isNewline).map(String.init))
            }
        }
        if routingNameFiles.contains(where: { $0.name == fileName }) {
            if let out = try? await ssh.helper("name-lines", fileName, timeout: 180) {
                lines.append(contentsOf: out.split(whereSeparator: \.isNewline).map(String.init))
            }
        }
        let split = RouteCatalog.split(lines.joined(separator: "\n"))
        if split.names.isEmpty && split.prefixes.isEmpty {
            fail(L("Файл списка"), SSHError.failed(L("В этом списке нет обычных имён и подсетей IPv4.")))
            return []
        }
        return split.prefixes + split.names
    }

    /// Runs `work` as the task «Отменить» on the progress sheet can stop.
    func runCancellable(_ work: @escaping @MainActor () async -> Void) {
        commandTask = Task { @MainActor in
            await work()
            self.commandTask = nil
        }
    }

    func cancelCommand() {
        commandTask?.cancel()
    }

    /// Moves the list bar forward. A smaller update does not pull it back.
    func noteListProgress(_ fraction: Double) {
        let next = min(max(fraction, 0), 1)
        if (downloadFraction ?? 0) < next {
            downloadFraction = next
        }
    }

    /// Keeps the bar moving while a router write has no byte count of its own.
    func beginProgressCreep(upTo cap: Double) {
        progressCreep?.cancel()
        progressCreep = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                let current = self.downloadFraction ?? 0
                if current >= cap { return }
                self.downloadFraction = min(cap, current + 0.035)
            }
        }
    }

    func endProgressCreep() {
        progressCreep?.cancel()
        progressCreep = nil
    }

    /// Downloads one catalog list on this device and stores it as files on `target`.
    /// An empty parse is rejected before Safe Apply is armed.
    @discardableResult
    func installCatalogList(_ item: RouteCatalog.Item, target: String) async -> Bool {
        guard target == "direct" || target == "vpn" else { return false }
        let generation = sessionID
        let title = L("Список \(item.displayTitle)")
        guard !isBusy else {
            let msg = L("уже выполняется другая команда")
            lastError = msg
            commandStage = .error(description: msg)
            note(.fail, title, msg)
            return false
        }
        canCancelCommand = true
        downloadFraction = 0.04
        downloadPercent = -1
        let startedEpoch = downloadEpoch
        defer {
            if generation == sessionID {
                endProgressCreep()
                canCancelCommand = false
                downloadFraction = nil
                downloadPercent = -1
                if downloadEpoch == startedEpoch { downloadEpoch += 1 }
            }
        }
        isBusy = true
        busyText = L("Скачиваю список…")
        commandStage = .executing(description: L("Скачиваю список…"))
        lastError = nil
        let split: RouteCatalog.Split
        do {
            split = try await RouteCatalog.split(item: item) { fraction in
                let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
                let epoch = startedEpoch
                Task { @MainActor in
                    guard generation == self.sessionID else { return }
                    guard epoch == self.downloadEpoch, self.canCancelCommand else { return }
                    self.noteListProgress(0.08 + 0.62 * fraction)
                    guard percent != self.downloadPercent else { return }
                    self.downloadPercent = percent
                    guard epoch == self.downloadEpoch else { return }
                    self.setCommandStage(.executing(description: String(format: L("Скачано %lld%%"), percent)))
                }
            }
            guard generation == sessionID else { return false }
            isBusy = false
            busyText = ""
            if case .executing = commandStage {
                commandStage = .idle
            }
        } catch is CancellationError {
            guard generation == sessionID else { return false }
            isBusy = false
            busyText = ""
            downloadFraction = nil
            if case .executing = commandStage {
                commandStage = .idle
            }
            return false
        } catch {
            guard generation == sessionID else { return false }
            isBusy = false
            busyText = ""
            fail(title, SSHError.failed(catalogFetchMessage(error)))
            return false
        }
        guard generation == sessionID else { return false }
        guard !split.names.isEmpty || !split.prefixes.isEmpty else {
            fail(title, SSHError.failed(L("В этом списке нет обычных имён и подсетей IPv4.")))
            return false
        }
        let ok = await guarded(["rules"], title, L("Сохраняю список…")) {
            noteListProgress(0.72)
            beginProgressCreep(upTo: 0.93)
            setCommandStage(.executing(description: L("Сохраняю список…")))
            let hadPrefixes = routingZoneFiles.contains { $0.name == item.fileName }
            let hadNames = routingNameFiles.contains { $0.name == item.fileName }
            if split.prefixes.isEmpty {
                if hadPrefixes {
                    let out = try await ssh.helper("zone-del", item.fileName)
                    if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил удаление файла подсетей.")) }
                }
            } else {
                let out = try await ssh.helper("zone-put", item.fileName, target, stdin: Self.framedListStdin(split.prefixes), timeout: 180)
                if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил сохранение файла подсетей.")) }
            }
            noteListProgress(0.84)
            if split.names.isEmpty {
                if hadNames {
                    let out = try await ssh.helper("name-del", item.fileName)
                    if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил удаление файла имён.")) }
                }
            } else {
                let out = try await ssh.helper("name-put", item.fileName, target, stdin: Self.framedListStdin(split.names), timeout: 180)
                if !out.contains("ok ") { throw SSHError.failed(L("Роутер не подтвердил сохранение файла имён.")) }
            }
            noteListProgress(0.96)
            await loadSplit(force: true)
        }
        guard generation == sessionID else { return false }
        if !ok && suppressingNftsetFailureReport {
            suppressingNftsetFailureReport = false
            requestDnsmasqFullInstall { [weak self] in
                guard let self else { return }
                _ = await self.installCatalogList(item, target: target)
            }
        }
        return ok
    }

    /// User-facing download failure. A list that the index still names but the host no longer has
    /// is distinct from a transport failure.
    private func catalogFetchMessage(_ error: Error) -> String {
        guard let catalog = error as? RouteCatalog.CatalogError else {
            return L("Не удалось скачать список.")
        }
        switch catalog {
        case .badResponse:
            return L("Этого списка больше нет в каталоге.")
        case .tooLarge:
            return L("Список слишком большой.")
        case .empty:
            return L("В этом списке нет обычных имён и подсетей IPv4.")
        case .includeFailed(let name):
            return L("Не удалось скачать вложенный список «\(name)».")
        }
    }

    /// Presents the explicit confirmation dialog asking whether to install `dnsmasq-full`.
    /// Never installs automatically without user tap on «Установить».
    func requestDnsmasqFullInstall(retryAction: (@MainActor () async -> Void)? = nil) {
        if let retryAction {
            pendingDnsmasqRetryAction = retryAction
        }
        dnsmasqInstallPrompt = DnsmasqInstallPrompt()
    }

    /// Handles «Установить» (`install == true`) or «Отмена» (`install == false`) in `dnsmasqInstallPrompt`.
    func answerDnsmasqFullInstall(_ install: Bool, id: UUID? = nil) {
        if let id, dnsmasqInstallPrompt?.id != id { return }
        dnsmasqInstallPrompt = nil
        guard install else {
            pendingDnsmasqRetryAction = nil
            return
        }
        runCancellable { [weak self] in
            guard let self else { return }
            _ = await self.installDnsmasqFull()
        }
    }

    /// Safely replaces `dnsmasq` with `dnsmasq-full` via 4 verified helper steps inside Safe Apply.
    @discardableResult
    func installDnsmasqFull() async -> Bool {
        pendingDnsmasqInstallConfirm = true
        canCancelCommand = false
        downloadFraction = 0.08
        defer {
            downloadFraction = nil
        }
        var verified = false
        let ok = await guarded(["dhcp"], L("Пакет dnsmasq-full"), L("Проверяю место и репозиторий…"), celebrate: false, showVerify: false, allowTransientDrop: false) {
            func runStep(_ step: String, timeout: Int) async throws -> String {
                do {
                    return try await ssh.helper("dnsmasq-install", step, timeout: timeout)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let msg = error.localizedDescription
                    if msg.contains("step=") {
                        throw error
                    }
                    throw SSHError.failed("step=\(step): \(msg)")
                }
            }

            setCommandStage(.executing(description: L("Проверяю свободное место и репозиторий…")))
            canCancelCommand = true
            downloadFraction = 0.15
            let checkOut = try await runStep("check", timeout: 90)
            if checkOut.contains("already_supported=1"),
               checkOut.contains("running=1"),
               checkOut.contains("enabled=1") {
                dnsmasqSupportsNftset = true
                verified = true
                canCancelCommand = false
                downloadFraction = 0.96
                return
            }

            setCommandStage(.executing(description: L("Скачиваю dnsmasq-full…")))
            downloadFraction = 0.45
            _ = try await runStep("download", timeout: 120)

            canCancelCommand = false
            setCommandStage(.executing(description: L("Заменяю dnsmasq на dnsmasq-full…")))
            downloadFraction = 0.75
            _ = try await runStep("swap", timeout: 120)

            setCommandStage(.verifying(description: L("Проверяю автозапуск, запуск и nftset…")))
            downloadFraction = 0.92
            let verifyOut = try await runStep("verify", timeout: 60)
            guard verifyOut.contains("nftset=1"),
                  verifyOut.contains("running=1"),
                  verifyOut.contains("enabled=1") else {
                throw SSHError.failed("step=verify: installed dnsmasq does not support nftset")
            }
            verified = true
            dnsmasqSupportsNftset = true
            status?.domainRulesDisabled = false
        }
        if !ok || !verified {
            dnsmasqSupportsNftset = false
            pendingDnsmasqInstallConfirm = false
            pendingDnsmasqRetryAction = nil
            return false
        }
        return true
    }

    /// Reads which allowlisted packages the router already has. A failed read stays unknown.
    func loadPackages() async {
        guard connection == .connected else { return }
        do {
            let out = try await ssh.helper("pkg-status", timeout: 30)
            let parsed = RouterPackageReport.parse(out)
            guard !parsed.manager.isEmpty else { return }
            packageManager = parsed.manager
            packageReports = parsed.packages
        } catch {
            return
        }
    }

    /// Installs allowlisted packages with the router's own package manager.
    @discardableResult
    func installPackages(_ names: [String]) async -> Bool {
        let allowed = Set(RouterAppOffer.all.flatMap(\.packages))
            .union(PPTPEncryptionMode.requiredPackages)
            .union(["xl2tpd"])
        let packages = names.filter { allowed.contains($0) }
        guard !packages.isEmpty else { return false }
        return await guarded(["packages"], L("Установка пакетов"), L("Устанавливаю пакеты…")) {
            let out = try await ssh.helper(["pkg-add"] + packages, timeout: 180)
            if !out.contains("ok ") {
                throw SSHError.failed(L("Wi‑Fi Роутер не подтвердил установку."))
            }
            let status = try await ssh.helper("pkg-status", timeout: 30)
            let parsed = RouterPackageReport.parse(status)
            if !parsed.manager.isEmpty {
                packageManager = parsed.manager
                packageReports = parsed.packages
            }
        }
    }

    /// List body plus the end line `zone-put` and `name-put` require.
    /// Without that line a closed stream is refused, so a cancelled upload is not stored.
    nonisolated static func framedListStdin(_ lines: [String]) -> Data {
        let body = lines.joined(separator: "\n") + "\n#pilot-end \(lines.count)\n"
        return Data(body.utf8)
    }

    nonisolated static func zoneFileName(_ raw: String) -> String {
        var name = (raw as NSString).lastPathComponent
        if name.lowercased().hasSuffix(".txt") {
            name = String(name.dropLast(4))
        }
        let cleaned = String(name.map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "." || ch == "-" { return ch }
            return "_"
        })
        var text = cleaned
        while text.hasPrefix("-") || text.hasPrefix(".") { text.removeFirst() }
        if text.count > 64 { text = String(text.prefix(64)) }
        let blocked: Set<String> = ["user-direct-ips", "user-vpn-ips", "builtin-direct-ips"]
        guard !text.isEmpty, !blocked.contains(text),
              text.range(of: "^[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil else {
            return ""
        }
        return text
    }

    @discardableResult
    func saveDomainLists(
        direct: [String],
        vpn: [String],
        builtin: [String]? = nil,
        sources: [ImportedRuleSource]? = nil
    ) async -> Bool {
        func clean(_ l: [String]) -> [String] {
            var seen = Set<String>()
            return l.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        let d = clean(direct), v = clean(vpn).filter { !d.contains($0) }
        let b = builtin.map(clean)
        var body = ""
        for x in d { body += "direct=\(x)\n" }
        for x in v { body += "vpn=\(x)\n" }
        if let b {
            body += "builtin_managed=1\n"
            for x in b { body += "builtin=\(x)\n" }
        }
        let cleanedSources: [ImportedRuleSource]? = sources.map { list in
            list.map { src in
                var copy = src
                let validSet = src.target == "direct" ? Set(d) : Set(v)
                copy.entries = clean(src.entries).filter { validSet.contains($0) }
                copy.name = src.name
                    .replacingOccurrences(of: "|", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return copy
            }
            .filter { !$0.entries.isEmpty }
        }
        let managesSources = cleanedSources != nil && (!cleanedSources!.isEmpty || !ruleSources.isEmpty)
        if let cleanedSources {
            body += "sources_managed=1\n"
            for src in cleanedSources {
                let ts = Int(src.importedAt.timeIntervalSince1970)
                body += "source_meta=\(src.id)|\(src.target)|\(src.kind)|\(src.name)|\(ts)\n"
                for entry in src.entries {
                    body += "source_entry=\(src.id)|\(entry)\n"
                }
            }
        }
        let desc = Self.safeApplyRulesSummary(
            directManualCount: d.count,
            vpnManualCount: v.count,
            builtinCount: b?.count,
            zoneFiles: routingZoneFiles,
            nameFiles: routingNameFiles
        )
        let ok = await guarded(["rules"], desc, L("Сохраняю правила маршрутизации…")) {
            if managesSources, settings?.ruleSourcesSupported == false {
                throw SSHError.failed(L("Скрипт на Wi‑Fi роутере не поддерживает управление импортированными файлами правил. Переподключитесь к роутеру, чтобы обновить скрипт."))
            }
            let out = try await ssh.helper("set-domains", stdin: Data(body.utf8))
            if managesSources, !out.contains("sources_saved=1") {
                throw SSHError.failed(L("Скрипт на Wi‑Fi роутере не подтвердил сохранение импортированных файлов правил. Переподключитесь к роутеру и повторите попытку."))
            }
            domains = d
            vpnDomains = v
            if let b {
                builtinDomains = b
            }
            if let cleanedSources {
                ruleSources = cleanedSources
            }
        }
        if !ok && suppressingNftsetFailureReport {
            suppressingNftsetFailureReport = false
            requestDnsmasqFullInstall { [weak self] in
                guard let self else { return }
                _ = await self.saveDomainLists(direct: direct, vpn: vpn, builtin: builtin, sources: sources)
            }
        }
        return ok
    }

    static func safeApplyRulesSummary(
        directManualCount: Int,
        vpnManualCount: Int,
        builtinCount: Int?,
        zoneFiles: [RoutingZoneFile],
        nameFiles: [RoutingNameFile]
    ) -> String {
        let directCount = RouteListFile.merge(zones: zoneFiles, names: nameFiles, target: "direct").count + directManualCount
        let vpnCount = RouteListFile.merge(zones: zoneFiles, names: nameFiles, target: "vpn").count + vpnManualCount
        if let builtinCount {
            return L("Правила: напрямую \(directCount), через VPN \(vpnCount), исключения \(builtinCount)")
        }
        return L("Домены: напрямую \(directCount), через VPN \(vpnCount)")
    }

    // MARK: DNS

    func loadDNS(reportError: Bool = true) async {
        _ = await reloadDNS(reportError: reportError)
    }

    private func reloadDNS(reportError: Bool = true) async -> Bool {
        do {
            let out = try await ssh.helper("dns")
            dns = DNSSettings.parse(out)
            remember("dns", out)
            return true
        } catch {
            if reportError { fail(L("Настройки DNS"), error) }
            return false
        }
    }

    func saveDNS(ru: [String], global: [String], redirect53: Bool? = nil) async {
        var body = "ru=\(ru.joined(separator: " "))\nglobal=\(global.joined(separator: " "))\n"
        if let redirect53 {
            body += "redirect53=\(redirect53 ? "1" : "0")\n"
        }
        _ = await busy(L("DNS: через провайдера \(ru.count), через VPN \(global.count)"), L("Применяю DNS… dnsmasq перезапустится")) {
            do {
                _ = try await ssh.helper("set-dns", stdin: Data(body.utf8))
            } catch {
                // On real routers, fw4/dnsmasq reload can stall or drop the SSH channel
                // right after applying the change. Re-read `dns` only on transient
                // transport errors; explicit helper failures must surface directly.
                guard SSHClient.isTransient(error) else {
                    throw error
                }
                let reloaded = await reloadDNS(reportError: false)
                let applied = reloaded && (dns.map { current in
                    current.ru == ru
                        && current.global == global
                        && (redirect53 == nil || current.redirect53 == redirect53)
                } ?? false)
                guard applied else {
                    throw error
                }
                await refresh()
                return
            }
            await loadDNS()
            await refresh()
        }
    }

    func setBypass(_ device: LANDevice, on: Bool) async {
        let generation = sessionID
        // Flip the switch right away; put it back if the router says no.
        let idx = index(of: device)
        if let idx { devices[idx].bypass = on }
        let title = on ? L("\(device.displayName) (\(device.ip)) → напрямую") : L("\(device.displayName) (\(device.ip)) → через VPN")
        let ok = await busy(title, on ? L("Пускаю \(device.ip) напрямую…") : L("Возвращаю \(device.ip) в VPN…")) {
            let out = try await ssh.helper("set-bypass", device.ip, on ? "on" : "off")
            if let n = out.split(separator: "=").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), n > 0 {
                note(.info, L("Сброшено соединений устройства: \(n)"), L("они переоткроются уже по новому пути"))
            }
            await loadSplit(force: true)
            guard let current = index(of: device), devices[current].bypass == on else {
                throw SSHError.failed(L("Wi‑Fi Роутер не подтвердил исключение для \(device.ip)."))
            }
        }
        guard generation == sessionID else { return }
        if let current = index(of: device) { devices[current].bypass = ok ? on : device.bypass }
    }

    // MARK: Keys

    @discardableResult
    func applyKey(_ config: AWGConfig, to iface: String, originalName: String, isNewInterface: Bool = false) async -> Bool {
        guard config.isComplete else { lastError = config.problems.joined(separator: ", "); return false }
        keyResult = nil
        let generation = sessionID
        let stamp = Self.stamp()
        let base = originalName
            .replacingOccurrences(of: ".conf", with: "")
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let remote = "/etc/vpnsplit/secrets/\(iface)-\(base)-\(stamp).conf"
        var handshake = false
        var applied: KeyApplyResult?
        let ok = await busy(L("Новая конфигурация для \(iface) из \(originalName)"), L("Ставлю конфигурацию на \(iface)… VPN перезапустится"), celebrate: false) {
            let stillActive = await backupActiveKeyIfNeeded(
                for: iface,
                stamp: stamp,
                isNewInterface: isNewInterface,
                expectedSession: generation
            )
            guard stillActive else { throw CancellationError() }
            let q = SSHClient.quote
            let upload = "umask 077; mkdir -p /etc/vpnsplit/secrets && set -C && cat > \(q(remote)) && \(SSHClient.helperCommand) apply-key \(q(iface)) \(q(remote))"
            let r = try await ssh.run(upload, stdin: Data(config.raw.utf8), connectTimeout: 8)
            guard r.ok else { throw SSHError.failed(friendly(r.err)) }
            applied = Self.parseApply(r.out, iface: iface, fallbackEndpoint: config.endpoint, fallbackAddress: config.address)
            keyResult = applied
            handshake = r.out.contains("handshake=1") || applied?.ok == true
            await loadKeys()
            if connection != .disconnected { await pollHealth() }
        }
        if ok { noteVPNResult(iface, handshake: handshake, title: L("Новая конфигурация для \(iface) из \(originalName)"), result: applied) }
        return ok
    }

    // MARK: Xray Subscriptions

    static func parseXrayFetchOutput(_ raw: String) throws -> XraySubscription {
        let marker = "---BODY---\n"
        guard let range = raw.range(of: marker) else {
            throw XraySubscriptionError.unsupportedFormat
        }
        let headerPart = String(raw[..<range.lowerBound])
        let bodyPart = String(raw[range.upperBound...])
        var headers: [String: String] = [:]
        var httpStatus: Int? = nil
        for line in headerPart.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = String(line[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let v = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if k == "http_status", let code = Int(v) {
                httpStatus = code
            } else if k == "header_profile_title", !v.isEmpty {
                headers["profile-title"] = v
            } else if k == "header_profile_update_interval", !v.isEmpty {
                headers["profile-update-interval"] = v
            }
        }
        return try XraySubscription.parse(data: Data(bodyPart.utf8), headers: headers, httpStatus: httpStatus)
    }

    func loadXrayHWID() async {
        do {
            let out = try await ssh.helper("xray-hwid")
            for line in out.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("hwid_masked=") {
                    xrayHWIDMasked = String(line.dropFirst("hwid_masked=".count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        } catch {
            // Non-fatal: HWID will be created on first xray-fetch.
        }
    }

    func hasXraySubscription(for interface: String) -> Bool {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return false }
        if xraySubscriptions[interface] != nil { return true }
        guard canReadKeychainInCurrentContext else { return false }
        if !Keychain.hasCachedXraySubscriptionURL(host: h, interface: interface),
           !Keychain.xraySubscriptionAccounts(for: h).contains(interface) {
            return false
        }
        return !(Keychain.xraySubscriptionURL(host: h, interface: interface) ?? "").isEmpty
    }

    func activeXrayProfileName(for interface: String) -> String? {
        if let name = xraySelectedProfileName[interface], !name.isEmpty { return name }
        guard !isDemoMode, !DemoMode.isDemoHost(host) else { return nil }
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return nil }
        return defaults.string(forKey: "xrayActiveProfile.\(h).\(interface)")
    }

    func clearXrayActiveProfile(for interface: String) {
        xraySelectedProfileName.removeValue(forKey: interface)
        guard !isDemoMode, !DemoMode.isDemoHost(host) else { return }
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !h.isEmpty {
            defaults.removeObject(forKey: "xrayActiveProfile.\(h).\(interface)")
        }
    }

    func lastXrayUpdateDate(for interface: String) -> Date? {
        if let d = xrayLastUpdated[interface] { return d }
        guard !isDemoMode, !DemoMode.isDemoHost(host) else { return nil }
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return nil }
        let ts = defaults.double(forKey: "xrayUpdatedAt.\(h).\(interface)")
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    func loadXrayUserAgent() async {
        do {
            let out = try await ssh.helper("xray-ua-get")
            for line in out.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("ua=") {
                    let raw = String(line.dropFirst("ua=".count))
                    if let valid = XraySubscriptionFetch.validateUserAgent(raw) {
                        xrayUserAgent = valid
                        return
                    }
                }
            }
            xrayUserAgent = XraySubscriptionFetch.defaultUserAgent
        } catch {
            // Keep current value if router query fails.
        }
    }

    @discardableResult
    func saveXrayUserAgent(_ raw: String) async throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let target: String
        let isDefault: Bool
        if trimmed.isEmpty || trimmed == XraySubscriptionFetch.defaultUserAgent {
            target = XraySubscriptionFetch.defaultUserAgent
            isDefault = true
        } else {
            guard let valid = XraySubscriptionFetch.validateUserAgent(trimmed) else {
                throw SSHError.failed(L("User-Agent должен содержать только печатные ASCII-символы (до 160), без кавычек и переносов строк."))
            }
            target = valid
            isDefault = false
        }
        let payload = isDefault ? "\n" : "\(target)\n"
        _ = try await ssh.helper(["xray-ua-set"], stdin: Data(payload.utf8), timeout: 15)
        xrayUserAgent = target
        return target
    }

    @discardableResult
    func fetchXraySubscription(
        url rawURL: String,
        for interface: String,
        userAgent: String? = nil
    ) async throws -> XraySubscription {
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.lowercased().hasPrefix("http://") || url.lowercased().hasPrefix("https://"),
              !url.contains(where: \.isWhitespace) else {
            throw SSHError.failed(L("Введите корректную ссылку подписки (http:// или https://)."))
        }
        let resolvedUA: String
        if let userAgent {
            let trimmed = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == XraySubscriptionFetch.defaultUserAgent {
                resolvedUA = XraySubscriptionFetch.defaultUserAgent
                if xrayUserAgent != resolvedUA {
                    _ = try? await saveXrayUserAgent("")
                }
            } else {
                guard let valid = XraySubscriptionFetch.validateUserAgent(trimmed) else {
                    throw SSHError.failed(L("User-Agent должен содержать только печатные ASCII-символы (до 160), без кавычек и переносов строк."))
                }
                resolvedUA = try await saveXrayUserAgent(valid)
            }
        } else {
            resolvedUA = XraySubscriptionFetch.validateUserAgent(xrayUserAgent) ?? XraySubscriptionFetch.defaultUserAgent
        }
        rememberSecret(url)
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let out = try await ssh.helper(XraySubscriptionFetch.helperArguments(userAgent: resolvedUA), stdin: Data((url + "\n").utf8), timeout: 35)
        let sub = try Self.parseXrayFetchOutput(out)
        if !h.isEmpty {
            _ = Keychain.saveXraySubscriptionURL(url, host: h, interface: interface)
            let now = Date()
            xrayLastUpdated[interface] = now
            defaults.set(now.timeIntervalSince1970, forKey: "xrayUpdatedAt.\(h).\(interface)")
        }
        xraySubscriptions[interface] = sub
        return sub
    }

    @discardableResult
    func refreshXraySubscription(for interface: String, userAgent: String? = nil) async throws -> XraySubscription? {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty,
              let url = Keychain.xraySubscriptionURL(host: h, interface: interface),
              !url.isEmpty else {
            return nil
        }
        return try await fetchXraySubscription(url: url, for: interface, userAgent: userAgent)
    }

    @discardableResult
    func createXrayInterface(
        name: String,
        zone: String? = nil,
        profile: XrayProfile?,
        ipAddress: String = XrayCorrectParameters.defaultIP
    ) async -> Bool {
        if let profile {
            return await applyXrayProfile(profile, to: name, repair: false, ipAddress: ipAddress)
        }
        clearXrayActiveProfile(for: name)
        let title = L("Интерфейс Xray «\(name)» создан (без подписки)")
        return await guarded(["network", "firewall"], title, L("Создаю интерфейс Xray и применяю настройки…"), celebrate: true) {
            _ = try await ssh.helper(["xray-setup", name, XrayCorrectParameters.defaultDevice, "none"], timeout: 30)
            await loadInterfaces()
            if connection != .disconnected { await pollHealth() }
        }
    }

    @discardableResult
    func repairXrayInterface(
        name: String,
        device: String = XrayCorrectParameters.defaultDevice,
        ipAddress: String = XrayCorrectParameters.defaultIP
    ) async -> Bool {
        let title = L("Исправление параметров Xray «\(name)»")
        return await guarded(["network", "firewall"], title, L("Применяю корректные параметры Xray…"), celebrate: true) {
            _ = try await ssh.helper(["xray-setup", name, device, ipAddress], timeout: 30)
            await loadInterfaces()
            if connection != .disconnected { await pollHealth() }
        }
    }

    func auditXrayForApply(
        interface: String,
        expectedDevice: String = XrayCorrectParameters.defaultDevice
    ) async -> XrayParameterAudit {
        var driftReasons: [String] = []
        var routerOverlap: String?
        if let out = try? await ssh.helper(["xray-check", interface, expectedDevice], timeout: 10) {
            for line in out.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("drift=") {
                    let raw = String(line.dropFirst("drift=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !raw.isEmpty {
                        driftReasons = raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                } else if line.hasPrefix("overlap=") {
                    let raw = String(line.dropFirst("overlap=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !raw.isEmpty { routerOverlap = raw }
                }
            }
        }
        let existingInterfaces = status?.interfaces ?? []
        let existing = existingInterfaces.first { $0.name == interface }
        return XrayParameterGuard.evaluate(
            interfaceName: interface,
            proto: existing?.proto ?? "static",
            device: existing?.device ?? expectedDevice,
            ipAddress: existing?.ipAddress ?? XrayCorrectParameters.defaultIP,
            netmask: existing?.netmask ?? XrayCorrectParameters.defaultNetmask,
            gateway: existing?.gateway,
            zone: existing?.zone ?? XrayCorrectParameters.defaultZone,
            existingInterfaces: existingInterfaces,
            routerDriftReasons: driftReasons,
            routerOverlap: routerOverlap
        )
    }

    @discardableResult
    func applyXrayProfile(
        _ profile: XrayProfile,
        to interface: String,
        repair: Bool = false,
        ipAddress: String = XrayCorrectParameters.defaultIP
    ) async -> Bool {
        let configData: Data
        do {
            configData = try XrayRouterConfig.build(profile: profile)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        let title: String
        if let sub = xraySubscriptions[interface] {
            title = L("Интерфейс Xray «\(interface)»: профиль «\(profile.displayName)» (серверов: \(sub.profiles.count))")
        } else {
            title = L("Интерфейс Xray «\(interface)»: профиль «\(profile.displayName)»")
        }
        let args: [String]
        if repair {
            args = ["xray-apply", interface, "repair", ipAddress]
        } else if ipAddress != XrayCorrectParameters.defaultIP {
            args = ["xray-apply", interface, "create", ipAddress]
        } else {
            args = ["xray-apply", interface]
        }
        let ok = await guarded(["network", "firewall", "xray"], title, L("Применяю профиль Xray и перезапускаю сервис…"), celebrate: true) {
            _ = try await ssh.helper(args, stdin: configData, timeout: 30)
            let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
            if !h.isEmpty {
                defaults.set(profile.displayName, forKey: "xrayActiveProfile.\(h).\(interface)")
            }
            xraySelectedProfileName[interface] = profile.displayName
            await loadInterfaces()
            if connection != .disconnected { await pollHealth() }
        }
        return ok
    }

    /// Stores a config on the router without applying it to any vpn.
    func saveKeyOnly(_ config: AWGConfig, originalName: String) async {
        guard config.isComplete else { lastError = config.problems.joined(separator: ", "); return }
        let base = originalName
            .replacingOccurrences(of: ".conf", with: "")
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let remote = "/etc/vpnsplit/secrets/\(base)-\(Self.stamp()).conf"
        let savedTitle = L("Сохранена конфигурация «\(base)»")
        let savedNextSteps = L(
            "Дальше: в «Сохранённые конфигурации» нажмите → у нужного VPN, чтобы назначить файл и поднять интерфейс. Зону файрвола — в редакторе интерфейса, маршрутизацию — в «Режим интернета» и «Правила»."
        )
        _ = await busy("\(savedTitle)\n\n\(savedNextSteps)", L("Сохраняю конфигурацию на Wi‑Fi роутер…")) {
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
            fail(L("Список сохранённых конфигураций"), error)
        }
    }

    /// Switches a vpn to a config already stored on the router.
    @discardableResult
    func useKey(_ key: SavedKey, on iface: String, isNewInterface: Bool = false) async -> Bool {
        keyResult = nil
        let generation = sessionID
        var handshake = false
        var applied: KeyApplyResult?
        let stamp = Self.stamp()
        let ok = await busy("\(iface) ← «\(key.title)»", L("Переключаю \(iface) на «\(key.title)»… VPN перезапустится"), celebrate: false) {
            guard !key.file.contains("/") && !key.file.contains("\\") && !key.file.contains("..") else {
                throw SSHError.failed(L("Недопустимое имя файла конфигурации"))
            }
            let stillActive = await backupActiveKeyIfNeeded(
                for: iface,
                stamp: stamp,
                isNewInterface: isNewInterface,
                expectedSession: generation
            )
            guard stillActive else { throw CancellationError() }
            let out = try await ssh.helper("apply-key", iface, "/etc/vpnsplit/secrets/\(key.file)")
            applied = Self.parseApply(out, iface: iface, fallbackEndpoint: key.endpoint, fallbackAddress: key.address)
            keyResult = applied
            handshake = out.contains("handshake=1") || applied?.ok == true
            await loadKeys()
            if connection != .disconnected { await pollHealth() }
        }
        if ok { noteVPNResult(iface, handshake: handshake, title: "\(iface) ← «\(key.title)»", result: applied) }
        return ok
    }

    func deleteKey(_ key: SavedKey, replacement: SavedKey? = nil) async {
        _ = await busy(L("Удалить «\(key.title)»"), L("Удаляю конфигурацию…")) {
            guard !key.file.contains("/") && !key.file.contains("\\") && !key.file.contains("..") else {
                throw SSHError.failed(L("Недопустимое имя файла конфигурации"))
            }
            if let replacement {
                guard replacement.file != key.file,
                      !replacement.file.contains("/") && !replacement.file.contains("\\") && !replacement.file.contains("..") else {
                    throw SSHError.failed(L("Недопустимое имя файла конфигурации"))
                }
                for iface in key.activeOn {
                    _ = try await ssh.helper("apply-key", iface, "/etc/vpnsplit/secrets/\(replacement.file)")
                }
            }
            _ = try await ssh.helper("delete-key", key.file)
            await loadKeys()
            await loadInterfaces()
            await loadSettings(force: true)
            if connection != .disconnected { await pollHealth() }
        }
    }

    /// Backs up the active vpn config before replacing it, skipping new/keyless targets
    /// and never failing the main apply operation if backup is unavailable.
    private func backupActiveKeyIfNeeded(
        for iface: String,
        stamp: String,
        isNewInterface: Bool = false,
        expectedSession: UUID
    ) async -> Bool {
        guard !isNewInterface else { return expectedSession == sessionID && !Task.isCancelled }
        guard !savedKeys.contains(where: { $0.activeOn.contains(iface) }) else {
            return expectedSession == sessionID && !Task.isCancelled
        }
        if let status {
            if let tun = status.vpns.first(where: { $0.id == iface }) {
                guard tun.present else { return expectedSession == sessionID && !Task.isCancelled }
            } else if !status.interfaces.contains(where: { $0.name == iface }) {
                return expectedSession == sessionID && !Task.isCancelled
            }
        }
        do {
            _ = try await ssh.helper("export-key", iface, "\(iface)-before-\(stamp)")
        } catch is CancellationError {
            return false
        } catch {
            // Backup is best-effort (e.g. target has no private_key or no section yet).
        }
        return expectedSession == sessionID && !Task.isCancelled
    }

    func restartVPN(_ iface: String) async {
        var handshake = false
        let ok = await busy(L("Перезапуск \(iface)"), L("Перезапускаю VPN \(iface)…"), celebrate: false) {
            let out = try await ssh.helper("restart-vpn", iface)
            handshake = out.contains("handshake=1")
            if connection != .disconnected { await pollHealth() }
        }
        if ok { noteVPNResult(iface, handshake: handshake, title: L("Перезапуск \(iface)")) }
    }

    private func noteVPNResult(_ iface: String, handshake: Bool, title: String, result: KeyApplyResult? = nil) {
        if handshake {
            let logTitle = result.map { L("VPN \($0.iface) поднялся") } ?? title
            let logDetail = result.map { L("Сервер \($0.endpoint), адрес \($0.address) · \(title)") } ?? L("рукопожатие есть")
            note(.ok, logTitle, logDetail)
            let alertMessage = result.map {
                L("VPN \($0.iface) поднялся.\nСервер \($0.endpoint), адрес \($0.address).")
            } ?? title
            flashSuccess(alertMessage)
        } else {
            let logTitle = result.map { L("VPN \($0.iface) не получил рукопожатие") } ?? L("VPN поднят, рукопожатия ещё нет")
            let logDetail = result.map {
                L("Сервер \($0.endpoint), адрес \($0.address). Конфигурация записана, но сервер не отвечает · \(title)")
            } ?? iface
            note(.info, logTitle, logDetail)
            let alertMessage = result.map {
                L("VPN \($0.iface) не получил рукопожатие.\nСервер \($0.endpoint), адрес \($0.address).\nКонфигурация записана, но сервер не отвечает. VPN не будет использоваться для маршрутизации, пока нет рукопожатия.")
            } ?? L("VPN \(iface) поднят, но рукопожатия ещё нет.")
            flashSuccess(alertMessage)
            let generation = sessionID
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self, self.sessionID == generation else { return }
                await self.pollHealth()
            }
        }
    }

    func setBlocked(_ device: LANDevice, on: Bool) async {
        let generation = sessionID
        let idx = index(of: device)
        if let idx { devices[idx].blocked = on }
        let title = on ? L("\(device.displayName) (\(device.ip)): интернет выключен") : L("\(device.displayName) (\(device.ip)): интернет включён")
        let ok = await busy(title, on ? L("Выключаю интернет для \(device.ip)…") : L("Включаю интернет для \(device.ip)…")) {
            let out = try await ssh.helper("set-block", device.ip, device.mac.isEmpty ? "-" : device.mac, on ? "on" : "off")
            if let n = out.split(separator: "=").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), n > 0 {
                note(.info, L("Сброшено соединений устройства: \(n)"), "")
            }
            await loadSplit(force: true)
            guard let current = index(of: device), devices[current].blocked == on else {
                throw SSHError.failed(L("Wi‑Fi Роутер не подтвердил блокировку для \(device.ip)."))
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
        let title = L("\(device.displayName) (\(device.ip)) забыто")
        let work: () async throws -> Void = { [self] in
            let out = try await ssh.helper("forget-device", device.mac.isEmpty ? "-" : device.mac, device.ip)
            if out.contains("direct-kept") {
                note(.info, L("Адрес \(device.ip) оставлен в списке «напрямую»"), L("его уже занимает другое устройство"))
            }
            devices.removeAll { $0.ip == device.ip }
        }
        if device.staticName.isEmpty {
            _ = await busy(title, L("Удаляю записи об устройстве…"), work)
        } else {
            _ = await guarded(["dhcp"], title, L("Удаляю записи об устройстве и закрепление адреса…"), work)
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
        _ = await busy(L("Блокировки переведены на MAC-адреса"), L("Перевожу блокировки на MAC-адреса…")) {
            let out = try await ssh.helper("migrate-block")
            if out.contains("kept="), !out.contains("kept=0") {
                note(.info, L("Часть блокировок осталась по IP"), L("для этих адресов Wi‑Fi роутер не знает MAC"))
            }
            await loadSplit(force: true)
        }
    }

    /// The app's own name for a device, stored on the router by MAC. Empty
    /// clears it and the automatic name shows again.
    func renameDevice(_ device: LANDevice, to name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = n.isEmpty ? L("\(device.ip): своё имя убрано") : "\(device.ip) → «\(n)»"
        _ = await busy(title, L("Сохраняю имя устройства…")) {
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
            journal = try await ssh.helper("cmdlog")
        } catch {
            fail(L("Журнал команд"), error)
        }
    }

    func clearJournal() async {
        do {
            _ = try await ssh.helper("cmdlog-clear")
            journal = ""
        } catch {
            fail(L("Очистка журнала команд"), error)
        }
    }

    // MARK: Settings

    /// Pages opening together share one request, and an answer younger than
    /// a few seconds is reused. `force` after a change made by the app.
    func loadSettings(force: Bool = false) async {
        guard RouterOperation.session == nil || RouterOperation.session == sessionID else { return }
        let generation = sessionID
        if let running = settingsTask {
            if force {
                running.cancel()
                settingsTask = nil
            } else {
                // Another caller may cancel this shared read (an Apply that is
                // itself cancelled). A refresh still waiting must load again.
                // A real error was already reported by that read; starting it
                // again would be a second SSH request for the same failure.
                let publishedAt = settingsLoadedAt
                await running.value
                guard generation == sessionID, !Task.isCancelled else { return }
                if running.isCancelled, settingsLoadedAt == publishedAt {
                    await loadSettings(force: true)
                }
                return
            }
        }
        if !force, let at = settingsLoadedAt, Date().timeIntervalSince(at) < 3 { return }
        let task = Task { await fetchSettings(refreshCaps: false) }
        settingsTask = task
        // The fetch is unstructured, so cancelling Apply did not cancel it.
        // It finished, published the new settings, and the screen showed them
        // until safe-rollback caught up.
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if generation == sessionID, settingsTask == task { settingsTask = nil }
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
            let text: String
            if refreshCaps || capsText.isEmpty {
                async let settingsReq = ssh.helper("settings")
                async let capsReq = ssh.helper("caps")
                text = try await settingsReq
                capsText = try await capsReq
                capsUpdatedAt = Date()
                remember("caps", capsText)
            } else {
                text = try await ssh.helper("settings")
                if Self.value("caps_key", in: text) != Self.value("caps_key", in: capsText) {
                    capsText = try await ssh.helper("caps")
                    capsUpdatedAt = Date()
                    remember("caps", capsText)
                }
            }
            guard !Task.isCancelled else { return }
            settings = RouterSettings.parse(text + "\n" + capsText)
            let candidateModel = settings?.model.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let candidateHost = settings?.hostname.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !candidateModel.isEmpty, !Self.isGenericRouterName(candidateModel, host: host) {
                rememberRouterName(candidateModel, for: host)
            } else if !candidateHost.isEmpty, !Self.isGenericRouterName(candidateHost, host: host) {
                rememberRouterName(candidateHost, for: host)
            }
            if let inst = settings?.zapretInstalled {
                status?.zapretInstalled = inst
            }
            if let mf = settings?.migratedFrom, status?.migratedFrom == nil {
                status?.migratedFrom = mf
            }
            settingsLoadedAt = Date()
            remember("settings", text)
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            fail(L("Настройки Wi‑Fi роутера"), error)
        }
    }

    /// `awg0` / `awg1` in the UI mean the first and second discovered vpns.
    static func modeArgument(_ mode: PathMode, vpns: [String]) -> String {
        switch mode {
        case .awg0: return vpns.first ?? mode.rawValue
        case .awg1: return vpns.count > 1 ? vpns[1] : mode.rawValue
        default: return mode.rawValue
        }
    }

    private static func value(_ key: String, in text: String) -> String? {
        let prefix = key + "="
        return text.split(whereSeparator: \.isNewline).first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    func setMode(_ mode: PathMode) async {
        var settled = false
        let previousMode = settings?.mode
        let ok = await busy(L("Режим: \(mode.title)"), L("Переключаю маршрутизацию…"), celebrate: false) {
            let argument = Self.modeArgument(mode, vpns: status?.vpns.map(\.id) ?? [])
            let reply = try await ssh.helper("set-mode", argument)
            guard Self.value("mode", in: reply) == argument else {
                throw SSHError.failed(L("Wi‑Fi Роутер не подтвердил применение режима. Обновите подключение и повторите попытку."))
            }
            settings?.mode = mode
            if status == nil { status = RouterStatus.parse(reply) }
            if let state = Self.value("state", in: reply) { status?.activePath = state }
            if let zapretVal = Self.value("zapret", in: reply) { status?.zapretRunning = (Int(zapretVal) ?? 0) > 0 }
            if let instVal = Self.value("zapret_installed", in: reply), !instVal.isEmpty {
                status?.zapretInstalled = instVal == "1"
            }
            if let fullVal = Self.value("full", in: reply) { status?.fullVPN = fullVal == "1" }
            pendingMode = mode
            if connection != .disconnected { await pollHealth() }
            if let status {
                modeApply = status.modeApply(for: mode)
                if modeApply == .noVPNs {
                    if let previousMode { settings?.mode = previousMode }
                    pendingMode = nil
                    throw SSHError.failed(L("Режим «\(mode.title)» не применён: VPN нет."))
                }
                settled = modeApply == .none
                if modeApply == .none || modeApply == .recordedVPNIdle { pendingMode = nil }
            }
        }
        guard ok else { return }
        if settled {
            note(.ok, L("Режим: \(mode.title)"), "")
            flashSuccess(L("Режим: \(mode.title)"))
        } else if modeApply == .recordedVPNIdle {
            note(.info, L("режим записан, VPN не активен"), mode.title)
        } else {
            note(.info, L("применяю режим"), mode.title)
        }
    }

    func saveWiFi(_ radio: WiFiRadio) async {
        rememberSecret(radio.key)
        let body = radio.setWiFiBody()
        let stateLabel = radio.on ? L("включена") : L("выключена")
        _ = await guarded(["wireless"], L("Wi‑Fi \(radio.bandTitle): «\(radio.ssid)», \(stateLabel)"), L("Применяю настройки Wi‑Fi…")) {
            _ = try await ssh.helper("set-wifi", String(radio.id), stdin: Data(body.utf8))
            let pause: Duration = isDemoMode ? (RouterConnectFlow.isRunningTests ? .zero : .milliseconds(350)) : .seconds(3)
            if pause > .zero {
                try? await Task.sleep(for: pause)
            }
            // The pause and the settings reload swallow cancellation. The
            // change is already armed, so a cancel here must still fail the
            // command and roll it back.
            try Task.checkCancellation()
            await loadSettings(force: true)
            try Task.checkCancellation()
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
            fail(L("Загрузка каналов Wi‑Fi"), error)
        }
    }

    /// Full scan of every channel on one radio, then `loadAir`. The radio
    /// leaves its channel for a few dozen ms per channel, so video calls
    /// and games on that band may stutter for a few seconds: ask the user
    /// first.
    func scanAir(radio: Int) async {
        let band = air?.radios.first { $0.id == radio }?.bandTitle ?? "Wi‑Fi"
        _ = await busy(L("Сканирование эфира \(band)"), L("Сканирую каналы \(band)… связь может на миг прерваться")) {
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
        var title = L("Wi‑Fi \(r.bandTitle): канал \(channel)")
        if let width, let mode = Self.htmode(r, width: width), mode != r.htmode {
            body += "htmode=\(mode)\n"
            title += ", " + L("\(width) МГц")
        }
        _ = await guarded(["wireless"], title, L("Переключаю канал… устройства на миг отключатся от Wi‑Fi")) {
            _ = try await ssh.helper("set-wifi", String(radio), stdin: Data(body.utf8))
            let pause: Duration = isDemoMode ? (RouterConnectFlow.isRunningTests ? .zero : .milliseconds(350)) : .seconds(3)
            if pause > .zero {
                try? await Task.sleep(for: pause)
            }
            try Task.checkCancellation()
            await loadSettings(force: true)
            try Task.checkCancellation()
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
            lastError = L("Имя Wi‑Fi роутера: только латинские буквы, цифры и дефис, без пробелов.")
            return
        }
        _ = await guarded(["system"], L("Имя Wi‑Fi роутера: \(name)"), L("Меняю имя Wi‑Fi роутера…")) {
            _ = try await ssh.helper("set-hostname", name)
            rememberRouterName(name, for: host)
            await loadSettings(force: true)
            await refresh()
        }
    }

    func setTimeZone(_ tz: TimeZoneChoice) async {
        _ = await busy(L("Часовой пояс: \(tz.title)"), L("Меняю часовой пояс…")) {
            _ = try await ssh.helper("set-timezone", tz.zonename, tz.tz)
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
            fail(L("Закреплённые адреса"), error)
        }
    }

    func addLease(name: String, mac: String, ip: String) async {
        _ = await busy(L("\(name): закреплён адрес \(ip)"), L("Закрепляю адрес…")) {
            _ = try await ssh.helper("set-name", ip, mac, name)
            await loadLeases()
        }
    }

    func deleteLease(_ lease: StaticLease) async {
        _ = await guarded(["dhcp"], L("\(lease.name): адрес \(lease.ip) больше не закреплён"), L("Снимаю закрепление…")) {
            _ = try await ssh.helper("delete-lease", lease.mac)
            await loadLeases()
        }
    }

    @discardableResult
    func setDHCP(start: Int, limit: Int, lease: String) async -> Bool {
        await guarded(["dhcp"], L("Раздача адресов: с .\(start), \(limit) шт., аренда \(lease)"), L("Меняю настройки DHCP…")) {
            _ = try await ssh.helper("set-dhcp", String(start), String(limit), lease)
            await loadSettings(force: true)
        }
    }

    func setUPnP(_ on: Bool) async {
        _ = await guarded(["upnpd"], on ? L("UPnP включён") : L("UPnP выключен"), on ? L("Включаю UPnP…") : L("Выключаю UPnP…")) {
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
            fail(L("Блокировка рекламы"), error)
        }
    }

    func saveAdblock(enabled: Bool, lists: Set<Int>) async {
        let body = lists.sorted().map(String.init).joined(separator: "\n") + "\n"
        let title = enabled ? L("Блокировка рекламы: включена, списков \(lists.count)") : L("Блокировка рекламы выключена")
        _ = await busy(title, enabled ? L("Скачиваю списки и перезапускаю DNS… это может занять минуту") : L("Выключаю блокировку рекламы…")) {
            _ = try await ssh.helper("set-adblock", enabled ? "on" : "off", stdin: Data(body.utf8))
            await loadAdblock()
        }
    }

    // MARK: System

    func setLEDs(_ on: Bool) async {
        _ = await busy(on ? L("Индикаторы включены") : L("Индикаторы погашены"), on ? L("Включаю индикаторы…") : L("Гашу индикаторы…")) {
            _ = try await ssh.helper("set-leds", on ? "on" : "off")
            await loadSettings(force: true)
        }
    }

    func setRebootSchedule(_ s: RebootSchedule) async {
        let args = s.enabled ? [String(s.minute), String(s.hour), s.weekday.map(String.init) ?? "*"] : ["off"]
        let when = s.weekday.map { L("каждое \(RebootSchedule.weekdays[$0])") } ?? L("каждый день")
        let timeStr = String(format: "%02d:%02d", s.hour, s.minute)
        let title = s.enabled ? L("Плановая перезагрузка: \(when) в \(timeStr)") : L("Плановая перезагрузка выключена")
        _ = await busy(title, L("Сохраняю расписание…")) {
            _ = try await ssh.helper(["set-reboot-schedule"] + args)
            await loadSettings(force: true)
        }
    }

    /// Full settings archive from `sysupgrade -b`. Nil on failure.
    func downloadBackup() async -> Data? {
        var data: Data?
        _ = await busy(L("Резервная копия настроек"), L("Собираю архив настроек на Wi‑Fi роутере…")) {
            let out = try await ssh.helper("backup")
            guard let d = Data(base64Encoded: out.replacingOccurrences(of: "\n", with: "")), !d.isEmpty else {
                throw SSHError.failed(L("Wi‑Fi Роутер вернул пустой архив."))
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
            lastError = L("Адрес: латиница, цифры, точки и дефис, без http:// и пути.")
            return nil
        }
        if !via.isEmpty, !RouterStatus.isValidVPNName(via) {
            RouterStatus.noteInvalidVPNName(via)
            lastError = L("Некорректное имя интерфейса.")
            return nil
        }
        do {
            let out = try await ssh.helper(["diag", kind, h] + (via.isEmpty ? [] : [via]))
            let entryTitle = via.isEmpty ? L("Диагностика: \(kind) \(h)") : L("Диагностика: \(kind) \(h) через \(via)")
            note(.info, entryTitle, "")
            return out
        } catch {
            fail(L("Диагностика \(kind) \(h)"), error)
            return nil
        }
    }

    func checkPath(_ host: String) async -> PathCheck? {
        guard let out = await diagnose("path", host: host, via: "") else { return nil }
        return PathCheck.parse(out, host: host)
    }

    func restartWiFi() async {
        _ = await busy(L("Перезапуск Wi‑Fi"), L("Перезапускаю Wi‑Fi…")) {
            _ = try await ssh.helper("restart-wifi")
        }
    }

    /// Sends `reboot` to the router and switches local session state to `.connecting`.
    /// Returns `nil` when the command succeeded or a localized failure description.
    public func sendRebootCommand() async -> String? {
        guard connection == .connected || commandRunner != nil else {
            let reason = L("Нет подключения к Wi‑Fi роутеру.")
            lastError = reason
            return reason
        }
        let ok = await busy(L("Перезагрузка Wi‑Fi роутера"), L("Отправляю команду перезагрузки…")) {
            _ = try await ssh.helper("reboot")
        }
        guard ok else {
            return lastError ?? L("Не удалось отправить команду перезагрузки.")
        }
        stopPolling()
        if commandRunner == nil { ssh.dropMaster() }
        status = nil
        settings = nil
        connection = .connecting
        return nil
    }

    func waitForRouterAfterReboot(generation: UUID) async {
        busyText = L("Wi‑Fi Роутер перезагружается, жду его возвращения…")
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

    func rebootRouter() async {
        if isDemoMode {
            let ok = await busy(L("Wi‑Fi Роутер перезагружен (демо)"), L("Перезагружаю Wi‑Fi роутер…")) {
                _ = try await ssh.helper("reboot")
                if !RouterConnectFlow.isRunningTests {
                    try? await Task.sleep(for: .milliseconds(900))
                }
                await refresh()
                await loadJournal()
            }
            if ok {
                note(.info, L("Перезагрузка Wi‑Fi роутера"), L("симуляция в демо-режиме"))
            }
            return
        }
        let generation = sessionID
        guard await sendRebootCommand() == nil else { return }
        await waitForRouterAfterReboot(generation: generation)
    }

    /// App Intent entry point: awaits delivery of the `reboot` command before
    /// reporting success, then monitors reconnect asynchronously.
    public func triggerRebootFromIntent() async -> String? {
        let generation = sessionID
        if let failure = await sendRebootCommand() {
            return failure
        }
        Task { @MainActor [weak self] in
            await self?.waitForRouterAfterReboot(generation: generation)
        }
        return nil
    }

    // MARK: Ask before apply

    /// The one command dialog to show now (#9): ask, progress, Safe Apply
    /// confirm, or result.
    func commandDialog(at now: Date = Date()) -> CommandDialog? {
        CommandDialog.current(
            pending: pendingConfirm,
            connected: connection == .connected,
            isBusy: isBusy,
            stage: commandStage,
            lastSuccess: lastSuccess,
            lastError: lastError,
            hasFailureReport: pendingActionFailure != nil,
            ask: applyRequest,
            now: now,
            interfaceApplyReady: interfaceConfirmAllowed,
            interfaceConfirmWarning: interfaceConfirmWarning
        )
    }

    /// «Продолжить» waits while a port edit check is actively spinning.
    /// Once it succeeds (`.ready`) or fails (`.failed`), confirming is allowed
    /// (with an explicit warning on `.failed`) so a slow/unresponsive port
    /// never forces rollback of a valid change.
    private var interfaceConfirmAllowed: Bool {
        guard let mark = interfaceApplyWatch?.mark else { return true }
        switch mark {
        case .spinning:
            return false
        case .ready, .failed:
            return true
        }
    }

    private var interfaceConfirmWarning: String? {
        guard let watch = interfaceApplyWatch,
              case .failed(let reason) = watch.mark else { return nil }
        let detail = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty {
            return L("Не удалось подтвердить состояние интерфейса \(watch.port). Вы можете продолжить без подтверждения или отменить изменения.")
        }
        return L("Не удалось подтвердить состояние интерфейса \(watch.port): \(detail). Вы можете продолжить без подтверждения или отменить изменения.")
    }

    /// Shows «Отменить» / «Применить» and waits. True only for «Применить».
    /// A newer question replaces an older one, which is answered «no».
    func askToApply(title: String = L("Применить изменения?"), description: String) async -> Bool {
        answerApply(false)
        applyRequest = ApplyRequest(title: title, message: description)
        return await withCheckedContinuation { applyAnswer = $0 }
    }

    /// Asks first and runs `action` only after «Применить». «Отменить» sends nothing.
    func requestApply(title: String = L("Применить изменения?"), description: String, action: @escaping @MainActor () async -> Void) {
        Task { @MainActor in
            guard await askToApply(title: title, description: description) else { return }
            await action()
        }
    }

    /// Added to the question for changes applied through `guarded`.
    var applyRollbackNote: String {
        L("Если связь с Wi‑Fi роутером пропадёт, он сам вернёт прежние настройки.")
    }

    func bypassQuestion(_ device: LANDevice, on: Bool) -> String {
        on ? L("\(device.displayName) (\(device.ip)) будет ходить в интернет напрямую, мимо VPN.")
           : L("\(device.displayName) (\(device.ip)) снова пойдёт через VPN.")
    }

    /// `on` is the new state of «Доступ в интернет».
    func internetQuestion(_ device: LANDevice, on: Bool) -> String {
        on ? L("\(device.displayName) (\(device.ip)): интернет будет включён.")
           : L("\(device.displayName) (\(device.ip)): интернет будет выключен.")
    }

    /// Answer from the dialog. A stale `id` (another question is shown now) is ignored.
    func answerApply(_ apply: Bool, id: UUID? = nil) {
        if let id, applyRequest?.id != id { return }
        applyRequest = nil
        let answer = applyAnswer
        applyAnswer = nil
        answer?.resume(returning: apply)
    }

    // MARK: Safe apply

    /// Runs a change that can cut the app off from the router (Wi‑Fi, DHCP…)
    /// with an automatic rollback armed on the router first. The user then has
    /// `confirmSeconds` to keep it; silence or a lost connection restores the
    /// old settings.
    @discardableResult
    private func guarded(_ configs: [String], _ title: String, _ text: String, celebrate: Bool = true, showVerify: Bool = true, allowTransientDrop: Bool = true, _ work: () async throws -> Void) async -> Bool {
        let generation = sessionID
        let wasPending = pendingConfirm != nil
        var armed = false
        var dropped = false
        let ok = await busy(title, text, celebrate: celebrate) {
            _ = try await ssh.helper(["safe-arm", String(Self.confirmSeconds)] + configs, stdin: Data((title + "\n").utf8))
            armed = true
            do {
                try await work()
            } catch is CancellationError {
                // The change may already be on the router. Fail the busy
                // command so the armed snapshot is rolled back below.
                throw CancellationError()
            } catch where allowTransientDrop && SSHClient.isTransient(error) {
                // The change itself can drop the link (new Wi‑Fi settings).
                dropped = true
            }
        }
        guard generation == sessionID else { return false }
        if ok {
            if showVerify {
                setCommandStage(.verifying(description: L("Проверяю настройки Wi‑Fi роутера…")))
            }
            let synced = await syncPending(attempts: dropped ? 10 : 1)
            guard generation == sessionID else { return false }
            if Task.isCancelled {
                if case .verifying = commandStage {
                    setCommandStage(.idle)
                }
                return false
            }
            if !synced {
                // Never show «Продолжить» until the session responds again after a reload.
                ssh.dropMaster()
                if connection == .connected {
                    connection = .failed(L("Нет связи с Wi‑Fi роутером"))
                }
                if pendingConfirm == nil {
                    setPending(PendingChange(
                        titles: [title],
                        deadline: Date().addingTimeInterval(TimeInterval(Self.confirmSeconds))
                    ))
                }
            }
            if case .verifying = commandStage {
                setCommandStage(.idle)
            }
        } else if armed, connection == .connected {
            // The router rejected the values before changing anything.
            // A dropped session is left to the router's own rollback timer.
            // Rollback runs on a fresh task: this one may already be cancelled,
            // and a cancelled helper would skip safe-rollback.
            if wasPending { _ = await syncPending(attempts: 1) } else { await rollBackArmedChange() }
        }
        return ok
    }

    /// Sends safe-rollback even when the caller that armed the change was cancelled.
    private func rollBackArmedChange() async {
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = try? await self.ssh.helper("safe-rollback")
        }
        await task.value
    }

    /// Reads what the router is waiting to roll back. Retries while the
    /// connection comes back after a change. Returns `true` when the router answered.
    @discardableResult
    func syncPending(attempts: Int) async -> Bool {
        let generation = sessionID
        let ssh = self.ssh
        for i in 0..<max(attempts, 1) {
            guard generation == sessionID, !Task.isCancelled else { return false }
            if let out = try? await ssh.helper("safe-status", timeout: 8, lane: "poll") {
                guard generation == sessionID, !Task.isCancelled else { return false }
                switch PendingChange.parseStatus(out, existing: pendingConfirm) {
                case .armed(let now):
                    setPending(now)
                    return true
                case .notArmed:
                    if let old = pendingConfirm {
                        // Settled while we were away: rolled back on timeout, or
                        // kept from another device. Show whatever is there now.
                        stopInterfaceApplyWatch()
                        setPending(nil)
                        note(.info, L("Wi‑Fi Роутер больше не ждёт подтверждения"), old.titles.joined(separator: "; "))
                        await reloadAfterRollback()
                    } else {
                        stopInterfaceApplyWatch()
                        setPending(nil)
                    }
                    return true
                case .rollingBack(let rolling):
                    // Timer expired on the router and safe-rollback may still be running:
                    // keep pending visible as reverting instead of reloading stale data early.
                    setPending(rolling)
                    if i >= max(attempts, 1) - 1 {
                        return true
                    }
                }
            }
            guard generation == sessionID, !Task.isCancelled else { return false }
            if i < attempts - 1 {
                do {
                    try await Task.sleep(for: .milliseconds(1500))
                } catch {
                    return false
                }
            }
        }
        return false
    }

    /// Short responsiveness check before declaring the SSH session lost.
    private func probeSessionAlive() async -> Bool {
        guard connection == .connected else { return false }
        guard let out = try? await ssh.helper(["safe-status"], timeout: 5, lane: "health", retry: false) else {
            return false
        }
        return out.contains("armed=0") || out.contains("armed=1")
    }

    func confirmPending(id: UUID? = nil) async {
        let generation = sessionID
        guard let p = pendingConfirm else { return }
        if let id, p.id != id {
            // Stale window action: ID does not match active pending change.
            return
        }
        guard connection == .connected else { return }
        // A port edit is not «Готово» until the live port matches what was sent
        // and netifd. safe-confirm must not clear the rollback timer before that.
        guard interfaceConfirmAllowed else { return }
        let hadInterfaceChange = pendingIncludesInterfaceChange || interfaceApplyWatch != nil
        let hadScriptsUpgrade = pendingIncludesScriptsUpgrade
        let hadDnsmasqInstall = pendingDnsmasqInstallConfirm
        let retryAction = hadDnsmasqInstall ? pendingDnsmasqRetryAction : nil
        let ok = await busy(L("Изменения оставлены: \(p.titles.joined(separator: "; "))"), L("Подтверждаю изменения…"), celebrate: retryAction == nil) {
            let out = try await ssh.helper("safe-confirm")
            if out.contains("nothing pending") {
                throw SSHError.failed(L("Не успели: Wi‑Fi роутер уже вернул прежние настройки."))
            }
        }
        guard generation == sessionID else { return }
        if ok {
            if let current = pendingConfirm, (id == nil || current.id == id) {
                setPending(nil)
            }
            await loadDNS()
            if hadDnsmasqInstall {
                pendingDnsmasqInstallConfirm = false
                pendingDnsmasqRetryAction = nil
                await loadSplit(force: true)
                await loadPackages()
                await refresh()
                if let retryAction, dnsmasqSupportsNftset != false {
                    await retryAction()
                }
            }
            if hadInterfaceChange {
                if case .failed = interfaceApplyWatch?.mark {
                    stopInterfaceApplyWatch()
                }
                await loadInterfaces()
            }
            if hadScriptsUpgrade {
                if let devText = try? await ssh.helper("devices"), !devText.isEmpty {
                    devices = LANDevice.parse(devText)
                    lanPorts = LANPort.parse(devText)
                }
                if let healthOut = try? await ssh.helper("health", timeout: 15, lane: "poll"), !healthOut.isEmpty {
                    mergeHealth(healthOut)
                }
            }
        } else {
            let savedError = lastError
            let savedStage = commandStage
            pendingActionFailure = nil
            let synced = await syncPending(attempts: 1)
            guard generation == sessionID else { return }
            if !synced {
                ssh.dropMaster()
                if connection == .connected {
                    connection = .failed(L("Нет связи с Wi‑Fi роутером"))
                }
            }
            if pendingConfirm != nil {
                lastError = savedError
                commandStage = savedStage
                pendingActionFailure = nil
            } else if let savedError, !savedError.isEmpty {
                lastError = savedError
                commandStage = savedStage
                pendingActionFailure = nil
            }
        }
    }

    func revertPending(id: UUID? = nil) async {
        let generation = sessionID
        guard let p = pendingConfirm else { return }
        if let id, p.id != id {
            // Stale window action: ID does not match active pending change.
            return
        }
        let ok = await busy(L("Возвращены прежние настройки: \(p.titles.joined(separator: "; "))"), L("Возвращаю как было…")) {
            _ = try await ssh.helper("safe-rollback")
        }
        guard generation == sessionID else { return }
        if ok {
            stopInterfaceApplyWatch()
            if let current = pendingConfirm, (id == nil || current.id == id) {
                setPending(nil)
            }
            await reloadAfterRollback()
        } else {
            let savedError = lastError
            let savedStage = commandStage
            pendingActionFailure = nil
            let synced = await syncPending(attempts: 1)
            guard generation == sessionID else { return }
            if !synced {
                ssh.dropMaster()
                if connection == .connected {
                    connection = .failed(L("Нет связи с Wi‑Fi роутером"))
                }
            } else if pendingConfirm == nil {
                stopInterfaceApplyWatch()
            }
            if pendingConfirm != nil {
                lastError = savedError
                commandStage = savedStage
                pendingActionFailure = nil
            } else if let savedError, !savedError.isEmpty {
                lastError = savedError
                commandStage = savedStage
                pendingActionFailure = nil
            }
        }
    }

    private func setPending(_ p: PendingChange?) {
        pendingConfirm = p
        if p == nil {
            pendingIncludesInterfaceChange = false
            pendingIncludesScriptsUpgrade = false
        }
        pendingTask?.cancel()
        guard let p else { return }
        pendingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(p.deadline.timeIntervalSinceNow, 0) + 3))
            guard !Task.isCancelled, let self, self.pendingConfirm?.id == p.id else { return }
            self.stopInterfaceApplyWatch(markFailure: Self.interfaceWaitError)
            self.pendingConfirm = nil
            self.note(.info, L("Wi‑Fi Роутер вернул прежние настройки"), p.titles.joined(separator: "; ") + " — " + L("изменения не подтвердили вовремя"))
            await self.reloadAfterRollback()
        }
    }

    private func reloadAfterRollback() async {
        let generation = sessionID
        pendingDnsmasqInstallConfirm = false
        pendingIncludesInterfaceChange = false
        pendingIncludesScriptsUpgrade = false
        sessionHostKeyFingerprint = nil
        pendingDnsmasqRetryAction = nil
        try? await Task.sleep(for: .seconds(3))
        guard generation == sessionID else { return }
        async let s: Void = loadSettings(force: true)
        async let l: Void = loadLeases()
        async let d: Void = loadDNS(reportError: connection == .connected)
        async let i: Void = loadInterfaces()
        async let sp: Void = loadSplit(force: true)
        async let h: String? = try? await ssh.helper("health", timeout: 15, lane: "poll")
        _ = await (s, l, d, i, sp)
        if let healthOut = await h, !healthOut.isEmpty, generation == sessionID {
            mergeHealth(healthOut)
        }
    }

    // MARK: - Interface Passwords

    @discardableResult
    public func saveInterfacePassword(_ password: String, interface: String) -> Bool {
        guard !host.isEmpty else { return false }
        rememberSecret(password)
        if isDemoMode || DemoMode.isDemoHost(host) {
            demoInterfacePasswords[interface] = password
            return true
        }
        return Keychain.saveInterfacePassword(password, host: host, interface: interface)
    }

    public func interfacePassword(interface: String) -> String? {
        guard !host.isEmpty else { return nil }
        if isDemoMode || DemoMode.isDemoHost(host) {
            return demoInterfacePasswords[interface]
        }
        let pw = Keychain.interfacePassword(host: host, interface: interface)
        if let pw, !pw.isEmpty { rememberSecret(pw) }
        return pw
    }

    public func interfacePassword(_ interface: String) -> String? {
        interfacePassword(interface: interface)
    }

    public func removeInterfacePassword(interface: String) {
        guard !host.isEmpty else { return }
        if isDemoMode || DemoMode.isDemoHost(host) {
            demoInterfacePasswords.removeValue(forKey: interface)
            return
        }
        Keychain.removeInterfacePassword(host: host, interface: interface)
    }

    public func removeInterfacePassword(_ interface: String) {
        removeInterfacePassword(interface: interface)
    }

    // MARK: - Network Interfaces

    private nonisolated func fetchInterfacesSnapshot(ssh: SSHClient) async -> (String, [NetworkInterfaceInfo])? {
        do {
            let out = try await ssh.helper("iface-list", timeout: 20, lane: "poll")
            guard let data = out.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([NetworkInterfaceInfo].self, from: data) else {
                return nil
            }
            return (out, decoded)
        } catch {
            return nil
        }
    }

    public func loadInterfaces() async {
        let generation = sessionID
        if let running = interfacesTask {
            await running.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoadInterfaces(generation: generation)
        }
        interfacesTask = task
        await task.value
        if generation == sessionID, interfacesTask == task {
            interfacesTask = nil
        }
    }

    private func performLoadInterfaces(generation: UUID) async {
        isLoadingInterfaces = true
        defer { isLoadingInterfaces = false }
        let out: String
        do {
            out = try await ssh.helper("iface-list", timeout: 20, lane: "poll")
        } catch {
            // Task cancellation (navigation away or timeout gate) must not mark valid live interfaces stale.
            guard !(error is CancellationError), !Task.isCancelled, generation == sessionID else { return }
            let shown = status?.interfaces ?? []
            if shown.contains(where: { !$0.isStale }) {
                status?.interfaces = shown.map { var c = $0; c.isStale = true; return c }
            }
            return
        }
        guard generation == sessionID, !Task.isCancelled else { return }
        guard let data = out.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([NetworkInterfaceInfo].self, from: data) else {
            let shown = status?.interfaces ?? []
            if shown.contains(where: { !$0.isStale }) {
                status?.interfaces = shown.map { var c = $0; c.isStale = true; return c }
            }
            return
        }
        let merged = RouterStatus.mergeInterfaces(
            existing: status?.interfaces ?? [],
            incoming: decoded,
            isFullList: true
        )
        status?.interfaces = merged
        remember("iface-list", out)
        if !isDemoMode, let fp = currentHostKeyFingerprint {
            InterfaceCache.saveAsync(merged, forFingerprint: fp)
        }
    }

    @discardableResult
    public func ifaceUp(_ name: String) async -> Bool {
        let ok = await busy(L("Подъём интерфейса \(name)"), L("Поднимаю интерфейс \(name)…")) {
            _ = try await ssh.helper(["iface-up", name])
        }
        await refreshAfterInterfaceChange()
        return ok
    }

    @discardableResult
    public func ifaceDown(_ name: String) async -> Bool {
        let ok = await busy(L("Остановка интерфейса \(name)"), L("Останавливаю интерфейс \(name)…")) {
            _ = try await ssh.helper(["iface-down", name])
        }
        await refreshAfterInterfaceChange()
        return ok
    }

    @discardableResult
    public func ifaceDelete(_ name: String) async -> Bool {
        let ok = await guarded(["network", "firewall"], L("Удаление интерфейса \(name)"), L("Удаляю интерфейс \(name)…")) {
            _ = try await ssh.helper(["iface-delete", name])
        }
        removeInterfacePassword(interface: name)
        if ok {
            clearXrayActiveProfile(for: name)
            xraySubscriptions[name] = nil
            if status?.vpns.contains(where: { $0.id == name && $0.type == .xray }) == true {
                xrayUserAgent = XraySubscriptionFetch.defaultUserAgent
            }
            let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
            if !h.isEmpty && !isDemoMode && !DemoMode.isDemoHost(h) {
                Keychain.removeXraySubscriptionURL(host: h, interface: name)
            }
        }
        await refreshAfterInterfaceChange()
        return ok
    }

    /// The port that carries this SSH session cannot be edited. Apply does not send.
    func interfaceCarriesSession(_ port: String) -> Bool {
        status?.interfaces.first { $0.name == port }?.protection.isActiveSession == true
    }

    func interfaceApplyMark(for port: String) -> InterfaceApplyMark? {
        guard interfaceApplyWatch?.port == port else { return nil }
        return interfaceApplyWatch?.mark
    }

    /// While the spinner is up, that port cannot be opened again.
    func interfaceEditIsLocked(_ port: String) -> Bool {
        if case .spinning = interfaceApplyMark(for: port) { return true }
        return false
    }

    @discardableResult
    public func restartNetwork() async -> Bool {
        await guarded([], L("Перезапуск сети"), L("Перезапускаю сеть роутера…"), celebrate: false, showVerify: false) {
            _ = try await ssh.helper("network-restart", timeout: 10)
        }
    }

    @discardableResult
    public func loadInterfaceCreateOptions() async -> InterfaceCreateOptions? {
        guard connection == .connected else { return nil }
        do {
            let out = try await ssh.helper("iface-create-options", timeout: 6, lane: "poll")
            return InterfaceCreateOptions.parse(out)
        } catch {
            return nil
        }
    }

    public func createInterface(name: String, params: [String: String]) async -> Bool {
        var merged = params
        merged["create"] = "1"
        let ok = await ifaceSet(name, params: merged)
        if ok {
            await loadInterfaces()
        }
        return ok
    }

    /// Creates a new AmneziaWG vpn interface from a `.conf` file under Safe Apply (`network`, `firewall`),
    /// arming rollback BEFORE `apply-key` runs so «Отменить» leaves no interface, peer, or firewall zone behind.
    @discardableResult
    func createAmneziaWGInterface(
        name: String,
        config: AWGConfig,
        originalName: String,
        zone: String = "",
        mtu: String = ""
    ) async -> Bool {
        guard config.isComplete else {
            lastError = config.problems.joined(separator: ", ")
            commandStage = .error(description: lastError ?? "")
            return false
        }
        let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
        if let mtuError = InterfaceCreateRule.isValidMTU(mtuClean) {
            lastError = mtuError
            commandStage = .error(description: mtuError)
            return false
        }
        guard InterfaceStateRow.isOnePort(name), Self.isRouterName(host) else {
            lastError = L("Не удалось применить настройки интерфейса")
            commandStage = .error(description: lastError ?? "")
            return false
        }
        keyResult = nil
        let router = host
        let stamp = Self.stamp()
        let base = originalName
            .replacingOccurrences(of: ".conf", with: "")
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let remote = "/etc/vpnsplit/secrets/\(name)-\(base)-\(stamp).conf"
        var handshake = false
        var applied: KeyApplyResult?
        let title = L("Создание VPN \(name)")
        let ok = await guarded(["network", "firewall"], title, L("Ставлю конфигурацию на \(name)… VPN перезапустится"), celebrate: false, showVerify: false) {
            let q = SSHClient.quote
            let mtuArg = mtuClean.isEmpty ? "" : " \(q(mtuClean))"
            let upload = "umask 077; mkdir -p /etc/vpnsplit/secrets && set -C && cat > \(q(remote)) && \(SSHClient.helperCommand) apply-key \(q(name)) \(q(remote))\(mtuArg)"
            let r = try await ssh.run(upload, stdin: Data(config.raw.utf8), connectTimeout: 8)
            guard r.ok else { throw SSHError.failed(friendly(r.err)) }
            applied = Self.parseApply(r.out, iface: name, fallbackEndpoint: config.endpoint, fallbackAddress: config.address)
            keyResult = applied
            handshake = r.out.contains("handshake=1") || applied?.ok == true
            if !zone.isEmpty {
                try await self.sendInterfaceEdit(router: router, port: name, params: ["zone": zone])
            }
            await loadKeys()
            await loadInterfaces()
            if connection != .disconnected { await pollHealth() }
        }
        if ok {
            if pendingConfirm != nil {
                pendingIncludesInterfaceChange = true
            }
            noteVPNResult(name, handshake: handshake, title: title, result: applied)
        }
        return ok
    }

    /// Creates a new AmneziaWG vpn interface from a saved router key under Safe Apply (`network`, `firewall`),
    /// arming rollback BEFORE `apply-key` runs so «Отменить» leaves no interface, peer, or firewall zone behind.
    @discardableResult
    func createAmneziaWGInterface(
        name: String,
        savedKey: SavedKey,
        zone: String = "",
        mtu: String = ""
    ) async -> Bool {
        let mtuClean = mtu.trimmingCharacters(in: .whitespacesAndNewlines)
        if let mtuError = InterfaceCreateRule.isValidMTU(mtuClean) {
            lastError = mtuError
            commandStage = .error(description: mtuError)
            return false
        }
        guard InterfaceStateRow.isOnePort(name), Self.isRouterName(host) else {
            lastError = L("Не удалось применить настройки интерфейса")
            commandStage = .error(description: lastError ?? "")
            return false
        }
        keyResult = nil
        let router = host
        var handshake = false
        var applied: KeyApplyResult?
        let title = L("Создание VPN \(name)")
        let ok = await guarded(["network", "firewall"], title, L("Переключаю \(name) на «\(savedKey.title)»… VPN перезапустится"), celebrate: false, showVerify: false) {
            guard !savedKey.file.contains("/") && !savedKey.file.contains("\\") && !savedKey.file.contains("..") else {
                throw SSHError.failed(L("Недопустимое имя файла конфигурации"))
            }
            var args = ["apply-key", name, "/etc/vpnsplit/secrets/\(savedKey.file)"]
            if !mtuClean.isEmpty {
                args.append(mtuClean)
            }
            let out = try await ssh.helper(args)
            applied = Self.parseApply(out, iface: name, fallbackEndpoint: savedKey.endpoint, fallbackAddress: savedKey.address)
            keyResult = applied
            handshake = out.contains("handshake=1") || applied?.ok == true
            if !zone.isEmpty {
                try await self.sendInterfaceEdit(router: router, port: name, params: ["zone": zone])
            }
            await loadKeys()
            await loadInterfaces()
            if connection != .disconnected { await pollHealth() }
        }
        if ok {
            if pendingConfirm != nil {
                pendingIncludesInterfaceChange = true
            }
            noteVPNResult(name, handshake: handshake, title: title, result: applied)
        }
        return ok
    }

    public func ifaceSet(_ name: String, params: [String: String]) async -> Bool {
        let router = host
        guard InterfaceStateRow.isOnePort(name), Self.isRouterName(router) else {
            lastError = L("Не удалось применить настройки интерфейса")
            commandStage = .error(description: lastError ?? "")
            return false
        }
        if interfaceCarriesSession(name) {
            return false
        }
        interfaceLiveCorrection = nil
        stopInterfaceApplyWatch()
        if let pw = params["password"] { rememberSecret(pw) }
        let started = Date()
        let safeApplyTitle: String = {
            if params["proto"] == "pptp" && params["auto_gre"] != "0" && (params["create"] == "1" || params["auto_gre"] == "1") {
                return L("Настройка интерфейса \(name) и правила GRE")
            }
            if let uplink = params["uplink"], !uplink.isEmpty {
                return L("Настройка интерфейса \(name) и маршрута через \(uplink)")
            }
            return L("Настройка интерфейса \(name)")
        }()
        let ok = await guarded(["network", "firewall"], safeApplyTitle, L("Применяю параметры интерфейса \(name)…"), celebrate: false, showVerify: false) {
            do {
                try await self.sendInterfaceEdit(router: router, port: name, params: params)
            } catch {
                if error is CancellationError {
                    throw CancellationError()
                }
                if SSHClient.isTransient(error) {
                    if await !self.probeSessionAlive() {
                        if self.connection == .connected {
                            self.connection = .failed(L("Нет связи с Wi‑Fi роутером"))
                        }
                        throw SSHError.failed(L("Связь с Wi‑Fi роутером прервана"))
                    }
                }
                throw error
            }
            // «Выполняю…» stays up for a few seconds. The reload is not part of this wait.
            try await self.holdInterfaceProgress(since: started)
        }
        guard ok, connection == .connected else {
            if connection != .connected {
                releaseInterfaceProgress()
            }
            return false
        }
        if let pw = params["password"], !pw.isEmpty {
            saveInterfacePassword(pw, interface: name)
        }
        if pendingConfirm != nil {
            pendingIncludesInterfaceChange = true
        }
        let deadline = pendingConfirm?.deadline ?? Date().addingTimeInterval(TimeInterval(Self.confirmSeconds))
        interfaceWatchGeneration += 1
        let generation = interfaceWatchGeneration
        interfaceApplyWatch = InterfaceApplyWatch(port: name, mark: .spinning, deadline: deadline)
        var watchParams = params
        watchParams.removeValue(forKey: "create")
        let settled = await pollInterfaceApply(router: router, port: name, sent: watchParams, generation: generation)
        if !settled, interfaceApplyWatch?.mark == .spinning, interfaceWatchGeneration == generation {
            let sent = watchParams
            interfaceWatchTask = Task { [weak self] in
                await self?.watchInterfaceApply(router: router, port: name, sent: sent, generation: generation)
            }
        }
        return true
    }

    private var reportedCustomScripts: Set<String> = []
    @ObservationIgnored private let customScriptsDismissPrefix = "dismissedCustomScripts."
    private var customScriptsDismissRevision = 0

    private var customScriptsRouterScope: String {
        if let fp = sessionHostKeyFingerprint, !fp.isEmpty {
            return "fp:\(fp)"
        }
        return "host:\(host)"
    }

    private var customScriptsDismissKey: String {
        customScriptsDismissPrefix + customScriptsRouterScope
    }

    /// Custom routing scripts to show in `CustomScriptsBanner` after per-router dismissal filtering.
    var visibleCustomRoutingScripts: [String] {
        _ = customScriptsDismissRevision
        guard let st = status, !st.customRoutingScripts.isEmpty else { return [] }
        let sig = st.customRoutingScriptsEffectiveSignature
        if let dismissed = defaults.string(forKey: customScriptsDismissKey), dismissed == sig {
            return []
        }
        return st.customRoutingScripts
    }

    /// Hides `CustomScriptsBanner` for the current router until the set or contents of custom scripts change.
    func dismissCustomRoutingScriptsBanner() {
        guard let st = status, !st.customRoutingScripts.isEmpty else { return }
        defaults.set(st.customRoutingScriptsEffectiveSignature, forKey: customScriptsDismissKey)
        customScriptsDismissRevision &+= 1
    }

    private func clearDismissedCustomRoutingScripts() {
        guard defaults.string(forKey: customScriptsDismissKey) != nil else { return }
        defaults.removeObject(forKey: customScriptsDismissKey)
        customScriptsDismissRevision &+= 1
    }

    /// Starts Safe Apply upgrade of custom routing scripts from the banner button.
    func requestUpgradeCustomScripts() {
        runCancellable { [weak self] in
            guard let self else { return }
            _ = await self.upgradeCustomRoutingScripts()
        }
    }

    /// Upgrades custom routing scripts to the current standard templates under Safe Apply,
    /// preserving device bypass IPs and VPN server endpoints.
    @discardableResult
    func upgradeCustomRoutingScripts() async -> Bool {
        pendingIncludesScriptsUpgrade = true
        let ok = await guarded(
            ["scripts"],
            L("Скрипты маршрутизации"),
            L("Обновляю скрипты маршрутизации…"),
            celebrate: false,
            showVerify: true,
            allowTransientDrop: false
        ) {
            let out = try await ssh.helper("upgrade-scripts", timeout: 60)
            let kv = RouterStatus.parseKeyValues(out)
            guard kv["upgraded"] != nil || kv["custom_scripts"] != nil else {
                throw SSHError.failed(L("Wi‑Fi Роутер не подтвердил обновление скриптов."))
            }
            let remaining = (kv["custom_scripts"] ?? "")
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let sig = (kv["custom_scripts_sig"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            status?.customRoutingScripts = remaining
            status?.customRoutingScriptsSignature = sig
            if remaining.isEmpty {
                clearDismissedCustomRoutingScripts()
                reportedCustomScripts.removeAll()
            }
        }
        if ok {
            if let devText = try? await ssh.helper("devices"), !devText.isEmpty {
                devices = LANDevice.parse(devText)
                lanPorts = LANPort.parse(devText)
            }
        } else {
            pendingIncludesScriptsUpgrade = false
        }
        return ok
    }

    private func reportCustomScriptsIfNeeded(_ scripts: [String]) {
        let unseen = scripts.filter { !reportedCustomScripts.contains($0) }
        guard !unseen.isEmpty else { return }
        reportedCustomScripts.formUnion(unseen)
        note(
            .info,
            L("Пользовательский скрипт маршрутизации не обновлён"),
            unseen.joined(separator: ", ")
        )
    }

    /// Live UCI for one port. Does not rewrite the state file.
    func readLiveInterface(router: String, port: String) async -> InterfaceStateRow? {
        guard router == host, Self.isRouterName(router), InterfaceStateRow.isOnePort(port) else { return nil }
        guard connection == .connected else { return nil }
        guard let text = try? await ssh.helper(["iface-live", port], timeout: 8, lane: Self.liveInterfaceLane, retry: false) else {
            return nil
        }
        return InterfaceStateFile.parseLive(text, port: port)
    }

    func reportInterfaceLiveLoadError(port: String) {
        let msg = L("Не удалось загрузить параметры интерфейса \(port)")
        lastError = msg
        commandStage = .error(description: msg)
        note(.fail, L("Интерфейс \(port)"), msg)
    }

    func takeInterfaceLiveCorrection(for port: String) -> InterfaceEditorSeed? {
        guard interfaceLiveCorrection?.port == port else { return nil }
        let seed = interfaceLiveCorrection?.seed
        interfaceLiveCorrection = nil
        return seed
    }

    private static func isRouterName(_ router: String) -> Bool {
        !router.isEmpty && router.range(of: #"^\S+$"#, options: .regularExpression) != nil
    }

    /// Commit the port edit and start the reload without waiting for it.
    /// The progress dialog must not sit on netifd. A dropped session fails the send.
    private func sendInterfaceEdit(router: String, port: String, params: [String: String]) async throws {
        guard router == host, InterfaceStateRow.isOnePort(port) else {
            throw SSHError.failed(L("Не тот Wi‑Fi роутер"))
        }
        let stdinText = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined(separator: "\n") + "\n"
        let result = try await ssh.run(
            interfaceApplyScript(port: port),
            stdin: Data(stdinText.utf8),
            retry: false,
            timeout: 20,
            lane: "main"
        )
        guard result.ok else {
            let msg = result.err.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SSHError.failed(msg.isEmpty ? L("Команда завершилась с кодом \(result.code)") : msg)
        }
    }

    private func interfaceApplyScript(port: String) -> String {
        let helper = SSHClient.helperCommand
        let qPort = SSHClient.quote(port)
        return """
        PILOT_SKIP_RELOAD=1 \(helper) iface-set \(qPort) || exit $?
        # Trigger procd/rpcd reload events detached from SSH (same mechanism as LuCI).
        if command -v ubus >/dev/null 2>&1; then
          ubus call service event '{"type":"config.change","data":{"package":"network"}}' >/dev/null || exit $?
          ubus call service event '{"type":"config.change","data":{"package":"firewall"}}' >/dev/null || exit $?
        else
          /etc/init.d/network reload >/dev/null 2>&1 || exit $?
          fw4 reload >/dev/null 2>&1 || exit $?
        fi
        exit 0
        """
    }

    private func holdInterfaceProgress(since start: Date) async throws {
        let targetHold: TimeInterval = isDemoMode
            ? min(interfaceApplyProgressHold, RouterConnectFlow.isRunningTests ? 0 : 1.2)
            : interfaceApplyProgressHold
        let left = targetHold - Date().timeIntervalSince(start)
        if left > 0 {
            try? await Task.sleep(for: .seconds(left))
        }
        // The hold is inside a guarded apply. Swallowing cancel here would
        // report success and skip safe-rollback.
        try Task.checkCancellation()
    }

    /// One read of the shared file and this port's live state.
    private func compareInterfaceFile(router: String, port: String) async -> InterfaceFileVerdict {
        if connection != .connected { return .dropped }
        let fileText: String
        do {
            fileText = try await ssh.helper(["iface-state"], timeout: 5, lane: Self.liveInterfaceLane, retry: false)
        } catch {
            return Self.interfaceReadFailed(error)
        }
        let liveText: String
        do {
            liveText = try await ssh.helper(["iface-live", port], timeout: 5, lane: Self.liveInterfaceLane, retry: false)
        } catch {
            return Self.interfaceReadFailed(error)
        }
        guard let live = InterfaceStateFile.parseLive(liveText, port: port) else { return .unknown }
        let mine = InterfaceStateFile.parse(fileText).filter { $0.name == port }
        guard mine.count == 1, var row = mine.first else { return .wrong(live) }
        if row.matches(live) {
            for key in ["netifd_present", "netifd_up", "netifd_device"] {
                if let val = live.fields[key] {
                    row.fields[key] = val
                }
            }
            return .matched(row)
        }
        return .wrong(live)
    }

    private static func interfaceReadFailed(_ error: Error) -> InterfaceFileVerdict {
        if error is CancellationError || SSHClient.isTransient(error) {
            return .dropped
        }
        return .unknown
    }

    /// One rewrite of this port. Other ports stay on the router. Not called when the file already matches.
    @discardableResult
    private func rewriteInterfacePort(router: String, port: String, row: InterfaceStateRow) async -> Bool {
        guard router == host, row.name == port, InterfaceStateRow.isOnePort(port), Self.isRouterName(router) else { return false }
        guard connection == .connected else { return false }
        do {
            _ = try await ssh.helper(
                ["iface-state", router, port],
                stdin: Data(row.stdinBody().utf8),
                timeout: 10,
                lane: Self.liveInterfaceLane,
                retry: false
            )
            return true
        } catch {
            return false
        }
    }

    /// Clears a port watch. A failure string is kept when the spinner is still up;
    /// a ready mark is cleared when Safe Apply has rolled the change back.
    private func stopInterfaceApplyWatch(markFailure: String? = nil) {
        interfaceWatchGeneration += 1
        interfaceWatchTask?.cancel()
        interfaceWatchTask = nil
        switch interfaceApplyWatch?.mark {
        case .spinning where markFailure != nil:
            interfaceApplyWatch?.mark = .failed(markFailure ?? Self.interfaceWaitError)
        case .ready where markFailure != nil:
            interfaceApplyWatch = nil
        case _ where markFailure == nil:
            interfaceApplyWatch = nil
        default:
            break
        }
    }

    /// One read. True when the spinner has become «Готово» or an error.
    private func pollInterfaceApply(router: String, port: String, sent: [String: String], generation: Int) async -> Bool {
        guard interfaceWatchGeneration == generation, interfaceApplyWatch?.port == port else { return true }
        if connection != .connected || host != router {
            if case .spinning = interfaceApplyWatch?.mark {
                interfaceApplyWatch?.mark = .failed(L("Нет связи с Wi‑Fi роутером"))
            }
            return true
        }
        if Date() >= (interfaceApplyWatch?.deadline ?? .distantPast) {
            if case .spinning = interfaceApplyWatch?.mark {
                interfaceApplyWatch?.mark = .failed(Self.interfaceWaitError)
            }
            return true
        }
        switch await compareInterfaceFile(router: router, port: port) {
        case .matched(let row):
            guard interfaceWatchGeneration == generation else { return true }
            if row.matchesSent(sent), row.matchesNetifd(sent: sent) {
                var confirmed = row
                if confirmed.timestamp <= 0 {
                    confirmed.timestamp = Int(Date().timeIntervalSince1970)
                }
                adoptLiveInterface(confirmed)
                interfaceApplyWatch?.mark = .ready
                return true
            }
        case .wrong(let live):
            guard interfaceWatchGeneration == generation else { return true }
            // Rewrite this port only once the live row is the one we sent, and only
            // because the file does not already match it.
            if live.matchesSent(sent), live.matchesNetifd(sent: sent) {
                var confirmed = live
                if confirmed.timestamp <= 0 {
                    confirmed.timestamp = Int(Date().timeIntervalSince1970)
                }
                if interfaceApplyWatch?.didRewrite != true {
                    let rewritten = await rewriteInterfacePort(router: router, port: port, row: confirmed)
                    guard interfaceWatchGeneration == generation, connection == .connected else {
                        if connection != .connected, case .spinning = interfaceApplyWatch?.mark {
                            interfaceApplyWatch?.mark = .failed(L("Нет связи с Wi‑Fi роутером"))
                        }
                        return true
                    }
                    if rewritten {
                        interfaceApplyWatch?.didRewrite = true
                    } else {
                        if await !probeSessionAlive() {
                            ssh.dropMaster()
                            if connection == .connected {
                                connection = .failed(L("Нет связи с Wi‑Fi роутером"))
                            }
                            if case .spinning = interfaceApplyWatch?.mark {
                                interfaceApplyWatch?.mark = .failed(L("Нет связи с Wi‑Fi роутером"))
                            }
                            return true
                        }
                        return false
                    }
                }
                adoptLiveInterface(confirmed)
                interfaceApplyWatch?.mark = .ready
                return true
            }
        case .dropped:
            if await probeSessionAlive() {
                break
            }
            guard interfaceWatchGeneration == generation else { return true }
            ssh.dropMaster()
            if connection == .connected {
                connection = .failed(L("Нет связи с Wi‑Fi роутером"))
            }
            if case .spinning = interfaceApplyWatch?.mark {
                interfaceApplyWatch?.mark = .failed(L("Нет связи с Wi‑Fi роутером"))
            }
            return true
        case .failed, .unknown, .unconfirmed:
            break
        }
        return interfaceApplyWatch?.mark != .spinning
    }

    private func watchInterfaceApply(router: String, port: String, sent: [String: String], generation: Int) async {
        while !Task.isCancelled, interfaceWatchGeneration == generation, interfaceApplyWatch?.mark == .spinning {
            let deadline = interfaceApplyWatch?.deadline ?? Date()
            let pause = min(2, max(0, deadline.timeIntervalSinceNow))
            if pause > 0 {
                try? await Task.sleep(for: .seconds(pause))
            }
            if Task.isCancelled || interfaceWatchGeneration != generation { return }
            if await pollInterfaceApply(router: router, port: port, sent: sent, generation: generation) { return }
            if pause == 0 { return }
        }
    }

    /// Replaces one shown port. Every other port keeps its row, including its stale flag.
    private func adoptLiveInterface(_ row: InterfaceStateRow) {
        let confirmedAt = row.confirmedAt ?? Date()
        var list = status?.interfaces ?? []
        let replacement: NetworkInterfaceInfo
        if let index = list.firstIndex(where: { $0.name == row.name }) {
            let old = list[index]
            replacement = NetworkInterfaceInfo(
                name: old.name,
                device: row.netifdDevice ?? old.device,
                isUp: row.netifdUp ?? row.upState ?? old.upState,
                proto: row.proto.isEmpty ? old.proto : row.proto,
                ipAddress: row.text("ipaddr"),
                netmask: row.text("netmask"),
                gateway: row.text("gateway"),
                broadcast: row.text("broadcast"),
                dnsServers: row.dnsList,
                zone: row.text("zone") ?? old.zone,
                isVPN: old.isVPN,
                rxBytes: old.rxBytes,
                txBytes: old.txBytes,
                uptime: old.uptime,
                protection: old.protection,
                reqprefix: row.text("reqprefix"),
                ip6Address: row.text("ip6addr"),
                ip6Gateway: row.text("ip6gw"),
                ip6Prefix: row.text("ip6prefix"),
                isStale: false,
                lastConfirmedAt: confirmedAt
            )
            list[index] = replacement
        } else {
            replacement = NetworkInterfaceInfo(
                name: row.name,
                device: row.netifdDevice,
                isUp: row.netifdUp ?? row.upState,
                proto: row.proto.isEmpty ? "dhcp" : row.proto,
                ipAddress: row.text("ipaddr"),
                netmask: row.text("netmask"),
                gateway: row.text("gateway"),
                broadcast: row.text("broadcast"),
                dnsServers: row.dnsList,
                zone: row.text("zone"),
                reqprefix: row.text("reqprefix"),
                ip6Address: row.text("ip6addr"),
                ip6Gateway: row.text("ip6gw"),
                ip6Prefix: row.text("ip6prefix"),
                isStale: false,
                lastConfirmedAt: confirmedAt
            )
            list.append(replacement)
        }
        if status == nil {
            var created = RouterStatus()
            created.interfaces = list
            status = created
        } else {
            status?.interfaces = list
        }
    }

    private func releaseInterfaceProgress() {
        isBusy = false
        busyText = ""
        switch commandStage {
        case .executing, .verifying:
            commandStage = .idle
        default:
            break
        }
    }

    // MARK: Helpers

    /// Sets the command stage and keeps busy/success/error indicators in sync.
    func setCommandStage(_ stage: CommandExecutionStage) {
        commandStage = stage
        switch stage {
        case .idle:
            isBusy = false
            busyText = ""
        case .executing(let desc):
            isBusy = true
            busyText = desc
        case .verifying(let desc):
            isBusy = true
            busyText = desc
        case .success(let desc):
            isBusy = false
            flashSuccess(desc)
        case .error(let desc):
            isBusy = false
            lastError = desc
        }
    }

    @discardableResult
    private func busy(_ title: String, _ text: String, celebrate: Bool = true, _ work: () async throws -> Void) async -> Bool {
        let generation = sessionID
        guard RouterOperation.session == nil || RouterOperation.session == generation else { return false }
        guard !isBusy else {
            let msg = L("уже выполняется другая команда")
            lastError = msg
            commandStage = .error(description: msg)
            note(.fail, title, msg)
            return false
        }
        isBusy = true
        busyText = text
        commandStage = .executing(description: text)
        lastError = nil
        defer {
            if generation == sessionID {
                isBusy = false
                busyText = ""
                downloadFraction = nil
                if case .executing = commandStage {
                    commandStage = .idle
                } else if case .verifying = commandStage {
                    commandStage = .idle
                }
            }
        }
        let started = Date()
        do {
            try await RouterOperation.$session.withValue(generation) { try await work() }
            guard generation == sessionID else { return false }
            if celebrate {
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                let durationStr = ms < 1000 ? L("\(ms) мс") : String(format: L("%.1f с"), Double(ms) / 1000)
                note(.ok, title, L("выполнено за \(durationStr)"))
                commandStage = .success(description: title)
                flashSuccess(title)
            } else {
                commandStage = .idle
            }
            return true
        } catch is CancellationError {
            downloadEpoch += 1
            canCancelCommand = false
            isBusy = false
            busyText = ""
            downloadFraction = nil
            if generation == sessionID {
                commandStage = .idle
            }
            return false
        } catch {
            // Clear progress before the error is recorded so the dialog cannot
            // stay on the in-progress state.
            isBusy = false
            busyText = ""
            fail(title, error)
            return false
        }
    }

    public func clearErrorJournal() {
        errorJournal.removeAll()
    }

    public func dismissPendingFailure() {
        pendingActionFailure = nil
        // The failure report and `lastError` describe the same failure. Clearing only the
        // report would open a second «Не получилось» alert for that text.
        if case .error = commandStage {
            lastError = nil
            commandStage = .idle
        }
    }

    func savedPassword(for targetHost: String? = nil) -> String? {
        let h = (targetHost ?? host).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, canReadKeychainInCurrentContext else { return nil }
        let current = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if DemoMode.isDemoHost(h) { return nil }
        if h == current, let loaded = loadedKeychainPassword, !loaded.isEmpty {
            return loaded
        }
        let pw = Keychain.password(for: h)
        if h == current {
            noteLoadedPassword(pw)
        }
        return pw
    }

    func allKnownSecrets() -> [String] {
        var list: [String] = sessionSecrets
        if let p = password, !p.isEmpty { list.append(p) }
        if let loaded = loadedKeychainPassword, !loaded.isEmpty { list.append(loaded) }
        if let snap = autoConnectSnapshot, snap.host == host,
           let saved = snap.savedPassword, !saved.isEmpty {
            list.append(saved)
        }
        if let radios = settings?.radios {
            for radio in radios where !radio.key.isEmpty { list.append(radio.key) }
        }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty && !isDemoMode && !DemoMode.isDemoHost(trimmedHost) {
            list.append(contentsOf: Keychain.cachedSecrets(for: trimmedHost, includeRouterPassword: rememberPassword))
        }
        return list
    }

    @discardableResult
    private func warmKnownSecretsIfAllowed() -> Task<Void, Never>? {
        guard canReadKeychainInCurrentContext else { return nil }
        return warmKnownSecrets()
    }

    /// Loads saved router and interface passwords once into the in-memory session cache
    /// so UI redraws, refreshes, and error sanitization never touch Keychain.
    @discardableResult
    func warmKnownSecrets() -> Task<Void, Never>? {
        let targetHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetHost.isEmpty, !isDemoMode, !DemoMode.isDemoHost(targetHost) else { return nil }
        if Keychain.hasCachedPassword(for: targetHost), (loadedKeychainPassword?.isEmpty ?? true) {
            noteLoadedPassword(Keychain.password(for: targetHost))
        }
        for cached in Keychain.cachedSecrets(for: targetHost, includeRouterPassword: false) {
            rememberSecret(cached)
        }
        let needRouterPw = (password?.isEmpty ?? true)
            && (loadedKeychainPassword?.isEmpty ?? true)
            && (autoConnectSnapshot?.savedPassword?.isEmpty ?? true)
            && !Keychain.hasCachedPassword(for: targetHost)
        let ifaceNames = Keychain.interfacePasswordAccounts(for: targetHost)
            .filter { !Keychain.hasCachedInterfacePassword(host: targetHost, interface: $0) }
        let xraySubAccounts = Keychain.xraySubscriptionAccounts(for: targetHost)
            .filter { !Keychain.hasCachedXraySubscriptionURL(host: targetHost, interface: $0) }
        guard needRouterPw || !ifaceNames.isEmpty || !xraySubAccounts.isEmpty else { return nil }
        secretWarmupTask?.cancel()
        let task = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let routerPw = needRouterPw ? Keychain.password(for: targetHost) : nil
            var ifacePws: [String] = []
            for name in ifaceNames where !Task.isCancelled {
                if let pw = Keychain.interfacePassword(host: targetHost, interface: name), !pw.isEmpty {
                    ifacePws.append(pw)
                }
            }
            for subIface in xraySubAccounts where !Task.isCancelled {
                if let url = Keychain.xraySubscriptionURL(host: targetHost, interface: subIface), !url.isEmpty {
                    ifacePws.append(url)
                }
            }
            guard !Task.isCancelled else { return }
            let loadedIfaceSecrets = ifacePws
            let serviceRef = self
            await MainActor.run {
                guard let serviceRef, serviceRef.host.trimmingCharacters(in: .whitespacesAndNewlines) == targetHost else { return }
                serviceRef.noteLoadedPassword(routerPw)
                for pw in loadedIfaceSecrets {
                    serviceRef.rememberSecret(pw)
                }
            }
        }
        secretWarmupTask = task
        return task
    }

    private func noteLoadedPassword(_ value: String?) {
        guard let value else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        loadedKeychainPassword = trimmed
    }

    private func rememberSecret(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sessionSecrets.contains(trimmed) else { return }
        sessionSecrets.append(trimmed)
        if sessionSecrets.count > 32 {
            sessionSecrets.removeFirst(sessionSecrets.count - 32)
        }
    }

    private func redactSecrets(_ text: String) -> String {
        ErrorSanitizer.sanitize(text, knownSecrets: allKnownSecrets())
    }

    @discardableResult
    public func recordError(
        category: ErrorCategory,
        functionName: String,
        operationStage: String,
        outcome: ErrorOutcome,
        errorMessage: String,
        diagnosticContext: [String: String] = [:]
    ) -> ErrorJournalEvent {
        let event = ErrorJournalEvent(
            category: category,
            functionName: functionName,
            operationStage: operationStage,
            outcome: outcome,
            errorMessage: errorMessage,
            diagnosticContext: diagnosticContext,
            knownSecrets: allKnownSecrets()
        )
        errorJournal.append(event)
        if errorJournal.count > 500 { errorJournal.removeFirst(errorJournal.count - 500) }
        return event
    }

    public func generateDiagnosticReport(for event: ErrorJournalEvent? = nil) -> DiagnosticReport {
        let activitySnippet = activity.suffix(50).map { entry in
            "[\(entry.time.formatted(date: .omitted, time: .standard))] [\(entry.kind)] \(entry.title)\(entry.detail.isEmpty ? "" : " — " + entry.detail)"
        }.joined(separator: "\n")

        let cmdlogSnippet = journal.isEmpty ? L("Wi‑Fi Роутер недоступен (офлайн) или журнал команд пуст") : journal.split(whereSeparator: \.isNewline).suffix(60).joined(separator: "\n")

        let connState: String
        switch connection {
        case .connected: connState = L("Подключён (connected)")
        case .connecting: connState = L("Подключение (connecting)")
        case .disconnected: connState = L("Отключён (disconnected)")
        case .failed(let why): connState = L("Сбой подключения: \(why)")
        }

        let modelStr: String
        if let m = settings?.model, !m.isEmpty {
            modelStr = m
        } else if let h = status?.hostname, !h.isEmpty {
            modelStr = h
        } else {
            modelStr = L("Недоступно (офлайн)")
        }

        let fwStr: String
        if let fw = settings?.firmware, !fw.isEmpty {
            fwStr = fw
        } else {
            fwStr = L("Недоступно (офлайн)")
        }

        return DiagnosticReport(
            appVersion: AppBuildInfo.version,
            appBuild: AppBuildInfo.build,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            routerHost: host.isEmpty ? L("не указан") : host,
            routerModel: modelStr,
            routerFirmware: fwStr,
            connectionState: connState,
            targetError: event,
            recentErrors: errorJournal,
            sanitizedCmdlogSnippet: cmdlogSnippet,
            sanitizedActivitySnippet: activitySnippet,
            knownSecrets: allKnownSecrets()
        )
    }

    private func categorize(_ title: String) -> ErrorCategory {
        let t = title.lowercased()
            .replacingOccurrences(of: "wi‑fi роутер", with: "роутер")
            .replacingOccurrences(of: "wi-fi роутер", with: "роутер")
            .replacingOccurrences(of: "wi‑fi router", with: "router")
            .replacingOccurrences(of: "wi-fi router", with: "router")
        if t.contains("wi-fi") || t.contains("wi‑fi") || t.contains("эфир") || t.contains("channel") || t.contains("air") {
            return .wifi
        }
        if t.contains("интерфейс") || t.contains("interface") || t.contains("iface") {
            return .interfaces
        }
        if t.contains("режим") || t.contains("mode") || t.contains("домен") || t.contains("domain") || t.contains("vpn") || t.contains("vpn") || t.contains("маршрут") || t.contains("rout") {
            return .mode
        }
        if t.contains("dns") || t.contains("реклам") || t.contains("adblock") || t.contains("ad block") {
            return .dns
        }
        if t.contains("ssh") || t.contains("подключен") || t.contains("connect") || t.contains("host key") || t.contains("ключ") {
            return .ssh
        }
        if t.contains("парол") || t.contains("password") || t.contains("перезагрузк") || t.contains("reboot") || t.contains("индикатор") || t.contains("led") || t.contains("копи") || t.contains("backup") || t.contains("настройк") || t.contains("setting") || t.contains("систем") || t.contains("system") || t.contains("hostname") || t.contains("time zone") || t.contains("часовой") {
            return .system
        }
        return .general
    }

    private func fail(_ title: String, _ error: Error) {
        guard !(error is CancellationError) else {
            commandStage = .idle
            return
        }
        if handleUntrustedHostKeyIfNeeded(error) {
            let msg = hostKeyDiffers
                ? L("Ключ другой. Это может быть не ваш Wi‑Fi роутер.")
                : L("Ключ не подтверждён.")
            lastError = msg
            commandStage = .error(description: msg)
            let event = recordError(
                category: .ssh,
                functionName: title,
                operationStage: "execution",
                outcome: .confirmedFailure,
                errorMessage: msg,
                diagnosticContext: [
                    "router": host,
                    "connection": hostKeyDiffers ? "host_key_differs" : "host_key_untrusted"
                ]
            )
            pendingActionFailure = ActionFailure(title: title, message: msg, event: event)
            return
        }
        let rawErr = error.localizedDescription
        if !rawErr.contains("step="), rawErr.contains("dnsmasq does not support nftset") {
            dnsmasqSupportsNftset = false
            suppressingNftsetFailureReport = true
            lastError = nil
            pendingActionFailure = nil
            commandStage = .idle
            return
        }
        let msg = redactSecrets(friendly(rawErr))
        lastError = msg
        commandStage = .error(description: msg)
        note(.fail, title, msg)

        let cat = categorize(title)
        let outcome: ErrorOutcome
        if rawErr.contains("timed out") || rawErr.contains("Operation timed out") || rawErr.contains("Connection timed out") {
            outcome = .timeout
        } else {
            outcome = .confirmedFailure
        }

        let connDesc: String
        switch connection {
        case .connected: connDesc = "connected"
        case .connecting: connDesc = "connecting"
        case .disconnected: connDesc = "disconnected"
        case .failed(let why): connDesc = "failed: \(why)"
        }

        let event = recordError(
            category: cat,
            functionName: title,
            operationStage: "execution",
            outcome: outcome,
            errorMessage: msg,
            diagnosticContext: [
                "router": host,
                "connection": redactSecrets(connDesc),
                "rawError": redactSecrets(rawErr)
            ]
        )
        pendingActionFailure = ActionFailure(title: title, message: msg, event: event)
    }

    private func note(_ kind: ActivityEntry.Kind, _ title: String, _ detail: String) {
        let cleanTitle = redactSecrets(title)
        let cleanDetail = redactSecrets(detail)
        activity.append(ActivityEntry(time: Date(), kind: kind, title: cleanTitle, detail: cleanDetail))
        if activity.count > 500 { activity.removeFirst(activity.count - 500) }
    }

    private func flashSuccess(_ text: String) {
        successTask?.cancel()
        lastSuccess = text
        commandStage = .success(description: text)
        successTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.lastSuccess = nil
            if case .success = self?.commandStage {
                self?.commandStage = .idle
            }
        }
    }

    func friendly(_ err: String) -> String {
        let e = err.trimmingCharacters(in: .whitespacesAndNewlines)
        if let stepMsg = Self.friendlyDnsmasqInstallError(e) {
            return stepMsg
        }
        if e.contains("No route to host") || e.contains("timed out") || e.contains("Connection timed out") || e.contains("Operation timed out") {
            #if os(iOS)
            if localNetworkAccessGranted {
                return L("Wi‑Fi Роутер \(host) недоступен. Проверьте, что Wi‑Fi роутер включён и iPhone подключён к его сети.")
            } else {
                return L("Wi‑Fi Роутер не отвечает по адресу \(host). Если при первом запуске не был выдан доступ к локальной сети, разрешите его: Настройки → Конфиденциальность → Локальная сеть.")
            }
            #else
            return L("Wi‑Fi Роутер \(host) недоступен. Проверьте, что Wi‑Fi роутер включён и Mac подключён к его сети.")
            #endif
        }
        if e.contains("current password is wrong") {
            return L("Текущий пароль неверный.")
        }
        if e.contains("current password required") {
            return L("Введите текущий пароль.")
        }
        if e.contains("Permission denied") {
            return L("Неверный пароль администратора.")
        }
        if e.contains("Connection refused") {
            return L("На \(host) закрыт SSH (порт 22).")
        }
        if let stepMsg = Self.friendlyDnsmasqInstallError(e) {
            return stepMsg
        }
        if e.contains("dnsmasq does not support nftset") {
            return L("Установленный dnsmasq не поддерживает nftset. Установите пакет dnsmasq-full на Wi‑Fi роутере.")
        }
        if e.contains("could not install vpn scripts") {
            return L("Не удалось установить скрипты маршрутизации VPN на роутере.")
        }
        return e.isEmpty ? L("Неизвестная ошибка") : e
    }

    private static func friendlyDnsmasqInstallError(_ raw: String) -> String? {
        for line in raw.split(whereSeparator: \.isNewline) {
            let s = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard s.hasPrefix("step="), let colon = s.firstIndex(of: ":") else { continue }
            let step = String(s[s.index(s.startIndex, offsetBy: 5)..<colon]).trimmingCharacters(in: .whitespaces)
            let reasonRaw = String(s[s.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            let reason = translateDnsmasqStepReason(reasonRaw)
            switch step {
            case "check":
                return L("Шаг 1 (проверка): \(reason)")
            case "download":
                return L("Шаг 2 (загрузка): \(reason)")
            case "swap":
                return L("Шаг 3 (замена): \(reason). Вернули обычный dnsmasq.")
            case "verify":
                return L("Шаг 4 (проверка): \(reason). Вернули обычный dnsmasq.")
            default:
                return reason
            }
        }
        return nil
    }

    private static func translateDnsmasqStepReason(_ reason: String) -> String {
        if reason.contains("insufficient space") {
            return L("недостаточно свободного места на Wi‑Fi роутере (\(reason))")
        }
        if reason.contains("package manager not found") {
            return L("менеджер пакетов opkg/apk не найден")
        }
        if reason.contains("opkg update failed") || reason.contains("apk update failed") {
            return L("не удалось обновить список пакетов репозитория")
        }
        if reason.contains("not found in repository") {
            return L("пакет dnsmasq-full не найден в репозитории")
        }
        if reason.contains("failed to download dnsmasq-full") {
            return L("не удалось скачать пакет dnsmasq-full")
        }
        if reason.contains("failed to remove dnsmasq") {
            return L("не удалось удалить обычный пакет dnsmasq")
        }
        if reason.contains("failed to install dnsmasq-full") {
            return L("не удалось установить пакет dnsmasq-full")
        }
        if reason.contains("dnsmasq enable failed") {
            return L("не удалось включить службу dnsmasq в автозапуск")
        }
        if reason.contains("dnsmasq restart failed") {
            return L("не удалось запустить службу dnsmasq")
        }
        if reason.contains("dnsmasq is not running") {
            return L("служба dnsmasq не запустилась после установки")
        }
        if reason.contains("dnsmasq autostart is not enabled") {
            return L("автозапуск службы dnsmasq не включён")
        }
        if reason.contains("does not support nftset") {
            return L("установленный пакет по-прежнему не поддерживает nftset")
        }
        if reason.contains("did not complete") {
            return L("проверка установки не завершилась")
        }
        return reason
    }

    private static func stamp() -> String {
        UUID().uuidString
    }
}
