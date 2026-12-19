# RouterPilot Architecture

RouterPilot is a SwiftUI application for macOS and iOS (with WidgetKit extensions and a macOS menu bar extra) that manages an OpenWrt router over SSH. All router-side logic lives in a single embedded BusyBox `ash` helper script (`/etc/vpnsplit/pilot.sh`) deployed automatically when missing or outdated.

---

## 1. System Overview & Core Principles

- **Thin client + single embedded helper**: The app uploads `RouterHelperScript.text` to `/etc/vpnsplit/pilot.sh`, invokes its subcommands over SSH, and parses their `key=value` or JSON output. It installs only an allowlisted set of router packages (`kmod-amneziawg`, `amneziawg-tools`, `luci-proto-amneziawg`, `amneziawg`, `xray-core`, `kmod-tun`, `adblock-fast`, `banip`, `https-dns-proxy`, `ppp-mod-pptp`, `kmod-gre`, `kmod-nf-nathelper-pptp`, `xl2tpd`, `dnsmasq-full`) through the router's own `opkg` or `apk` (`pkg-status`, `pkg-add`, and Safe Apply `dnsmasq-install`). Installing a package does not configure a vpn. Route lists are downloaded on the phone and uploaded as files; Xray does not read them. Domain-based routing lists require `dnsmasq-full` (`nftset` support), checked proactively via `domains`/`caps` (`dnsmasq_nftset=1|0`).
- **Separation of three network concepts**: Provider internet reachability, vpn reachability, and active routing policy are tracked independently. VPN state changes never trigger internet outage/recovery alerts.
- **Unknown is not down**: Missing, stale, or unconfirmed readings remain `unknown` across parsers, state, alerts, charts, and UI — never collapsed into false failure or false recovery.
- **Dynamic vpn discovery**: VPN names are never hardcoded (`awg0`/`awg1` are legacy migration inputs only). Valid names match `^[A-Za-z0-9_.-]{1,15}$` with no leading `-`, discovered from UCI configuration and kernel state (`awg show`, `wg show`, `tun_flags`).
- **No hardcoded probe targets**: WAN and vpn reachability probes derive targets exclusively from the router's own configuration (WAN gateway, ISP DNS, vpn/user DNS). When no target exists, the probe reports `unknown`.
- **No external watchdog dependencies**: Routing is managed directly by `pilot.sh` (`set-mode` applies policies immediately; cron-driven `probe` handles health checks and automatic failover/failback).
- **Secret isolation**: Passwords, Wi-Fi keys, WireGuard/AmneziaWG keys, and interface credentials are never passed in argv, cached to disk, logged in `cmdlog`, or emitted in diagnostic reports. They travel over SSH `stdin` only and are stored in the platform Keychain.

---

## 2. Repository Layout & Target Graph

```mermaid
flowchart LR
  subgraph Apps["App & Extension Targets"]
    MacApp["RouterPilot (macOS App + MenuBarExtra)"]
    IOSApp["iOS/RouterPilot (iOS App + BGTask)"]
    IOSWidget["iOS/RouterPilotWidget (WidgetKit)"]
    MacWidget["Mac/RouterPilotWidget (symlinks to iOS widget)"]
  end

  subgraph Core["SwiftPM Modules"]
    Kit["RouterPilotKit (Model, SSHClient, Discovery, Views, Resources)"]
    SSH["RouterPilotSSH (SSHSessionPool, Keychain)"]
  end

  subgraph Deps["External Dependencies"]
    Citadel["Citadel >= 0.12.1"]
    NIOSSH["Wellz26/swift-nio-ssh 0.3.4..<0.4.0"]
    NIO["swift-nio >= 2.81.0"]
    Cols["swift-collections 1.1.0..<1.6.0 (DequeModule)"]
  end

  subgraph Shared["Shared Storage"]
    AppGroup["App Group: group.local.vanya.routerpilot (widget-snapshot.json)"]
    Keychain["Keychain (passwords, host-key pins)"]
  end

  MacApp --> Kit
  MacApp --> SSH
  IOSApp --> Kit
  Kit --> SSH
  SSH --> Citadel
  SSH --> NIOSSH
  SSH --> NIO
  SSH --> Cols

  Kit -. writes .-> AppGroup
  IOSWidget -. reads only .-> AppGroup
  MacWidget -. reads only .-> AppGroup
  SSH <--> Keychain
```

### Top-level layout

| Path | Purpose |
|---|---|
| `Package.swift` | SwiftPM manifest (`swift-tools-version:6.4`, Swift 5 language mode, `.macOS(.v15)` / `.iOS(.v27)`). Defines `RouterPilotSSH`, `RouterPilotKit` (library product + `Resources`), `RouterPilot` (macOS executable), and `RouterPilotKitTests`. |
| `AGENTS.md` | Repository rules, workflow, product invariants, and UI guidelines. |
| `Sources/RouterPilot/RouterPilotApp.swift` | macOS entry point (`WindowGroup(id: "main")` + `MenuBarExtra`), legacy password migration, and `SMAppService.mainApp` login item registration. |
| `Sources/RouterPilotSSH/` | SSH session pool, host-key pinning, and Keychain storage (`SSHSessionPool.swift`, `Keychain.swift`). |
| `Sources/RouterPilotKit/` | Shared app library: `Model/`, `SSH/SSHClient.swift`, `Discovery/`, `Views/`, `Resources/oui.txt`, `Resources/Localizable.xcstrings`, `Resources/Fonts/Manrope.ttf`, `Resources/Fonts/OFL.txt`. |
| `iOS/RouterPilot.xcodeproj`, `iOS/RouterPilot/` | iOS app target (`RouterPilotApp.swift` → `ContentView`, `BGTaskScheduler` for `HealthRefresh.taskID`), `Info.plist`, entitlements, `iOS/build_number`. |
| `iOS/RouterPilotWidget/` | WidgetKit extension (`RouterPilotStatusWidget.swift`, `RouterPilotWidgetBundle.swift`). Reads `WidgetSnapshot` from App Group only; no SSH. |
| `Mac/RouterPilotWidget.xcodeproj`, `Mac/RouterPilotWidget/` | macOS widget extension. Its two `.swift` files are **symlinks** to `iOS/RouterPilotWidget/`. Always edit the iOS sources. |
| `Resources/` | `AppIcon.icns`, `RouterPilot.entitlements` (sandbox, network client, user-selected files, App Group), `container-migration.plist`. |
| `scripts/build-app.sh` | Release build script: `swift build -c release`, assembles `dist/RouterPilot.app`, builds/embeds `Mac/RouterPilotWidget` via `xcodebuild`, codesigns app and widget with `RP_SIGN_IDENTITY` (or ad-hoc `-` with warning when unset). |
| `scripts/decrypt-backup.py` | Standalone Python 3 CLI for decrypting `.rpbackup` archives (AES-256-GCM + PBKDF2-HMAC-SHA256) outside the app. |
| `scripts/make-oui.py` | Regenerates `Sources/RouterPilotKit/Resources/oui.txt`. |
| `scripts/make-icon.swift`, `scripts/export-device-art.swift` | App icon and device artwork generators. |
| `Tests/RouterPilotKitTests/` | Swift XCTest and Swift Testing suite (29 test files). |
| `Tests/helper_regressions.py`, `Tests/test_routing_modes.py` | Offline Python test suites for the embedded OpenWrt helper script. |
| `.github/workflows/ci.yml` | GitHub Actions: helper tests on `ubuntu-latest`, `swift build` and `swift test` on the `xcode-27` runner. Runs on pull requests and on pushes to `release2` and `release2v2`. |
| `docs/` | `ARCHITECTURE.md` (this document: system architecture, module ownership, helper protocol, data flows, and testing architecture), `ACCEPTANCE_MATRIX_PR4.md` (PR4 acceptance matrix and OpenWrt QEMU VM stand verification), `DEVICE_ICONS_SPEC.md` (`clients-json` and local icon spec). |
| `README.md` | User-facing documentation. |

---

## 3. Transport & Security Layer

### SSH session pooling & lanes (`Sources/RouterPilotSSH/SSHSessionPool.swift`)
- `SSHSessionPool` is a shared `actor` keyed by `(host, SHA256(password), lane)`.
- **Consolidated lanes**: To keep slow polls from blocking live charts while staying within OpenWrt Dropbear connection limits, lanes normalize to at most **3** connections per router:
  - `"stats"` ← `"stats"`
  - `"poll"` ← `"health"`, `"status"`, `"poll"`
  - `"main"` ← everything else (interactive actions, `iface-live`, helper upload)
- **Cipher & framing**: Configures `AES128CTR` + `DiffieHellmanGroup14Sha256` (Dropbear on OpenWrt lacks AES-GCM), Darwin TCP keepalive (15 s idle / 5 s interval / 3 probes), handshake timeout (`connectTimeout + 8s`), 5 s channel-open guard (`SSHExecAttempt`), and `allowRemoteHalfClosure` so Dropbear's post-EOF `ExitStatus` arrives.
- **Eviction & network changes**: Connections are retired on transport closure, timeout, or inactive channel; a `CancellationError` retires a connection only if no other exec is in flight on that lane. A lazy `NWPathMonitor` tracks interface/status signatures and calls `dropAllAndWait()` (up to 300 ms channel-close wait) on network transitions or loss of connectivity.

### Command wrapper & retry policy (`Sources/RouterPilotKit/SSH/SSHClient.swift`)
- Nonisolated transport/retry wrapper over `SSHSessionPool` with `@MainActor` hooks (`validateSession`, `commandRunner`) for session-generation guards and unit testing.
- **Lane allowlists**:
  - `stats` lane: `stats`, `client-rates`
  - `poll` lane: `health`, `status`, `safe-status`, `probe`, `stats`, `client-rates`, `client-usage`, `iface-list`, `iface-create-options` (`iface-live` is intentionally omitted so a slow `iface-list` cannot starve interface apply-watch polling)
  - Non-`main` lanes reject shell metacharacters (`;`, `|`, `&`, `` ` ``, `$(`, `\n`).
- **Retry semantics**: `run()` evicts the stale lane (`dropAndWait`) and retries once after 150 ms on transient transport failures (`code == 255` with `isTransientTransport`). Mutating helper subcommands (`set-password`, `set-mode`, `set-wifi`, `apply-key`, `safe-arm`, `iface-up`, `iface-down`, `iface-delete`, `xray-apply`, `xray-stop`, `upgrade-scripts`, …) are excluded from retry, and commands where `commandMayHaveStarted` is true are never retried.
- **Quoting & stdin**: `helper(args…)` invokes `PILOT_CLIENT=mac|ios sh /etc/vpnsplit/pilot.sh <args>` with every argument shell-quoted by `SSHClient.quote(_:)`. Sensitive payloads (`stdin: Data?`) are streamed over the SSH exec channel followed by output-side EOF.

### Host-key pinning & Keychain (`SSHSessionPool.swift`, `Keychain.swift`)
- **TOFU / Pinning**: `HostKeyPinning` (`NIOSSHClientServerAuthenticationDelegate`) records the presented key (`sshPresentedHostKey.<host>`) and posts `HostKeyPin.presentedKeyDidChangeNotification` so `RouterService` bumps `hostKeyProbeRevision` asynchronously on `@MainActor`; succeeds only when `HostKeyPin.verdict == .matches`. `SingleShotAuth` re-verifies `.matches` before offering password authentication once for `root` (never `"none"`). Live-session reconnects catching a host-key mismatch (`handleUntrustedHostKeyIfNeeded` in `performRefresh`, `performPollHealth`, and `fail`) transition directly to `showUntrustedHostKey()` instead of `"Нет связи"`.
- **Fingerprints, TOCTOU guard & identity**: Dropbear-style `SHA256:<unpadded-base64>` fingerprints identify routers across IP changes (`setLastKnownHost(_:forFingerprint:)`). `ConnectView` passes the exact displayed key (`expectedKey`) to `RouterService.trustPresentedHostKey(expectedKey:for:)`: if the presented key changed in the background before Trust was tapped, pinning is refused and UI refreshes; on match, pooled sessions for that host are dropped (`dropHostSessions`) before pinning via `SSHSessionPool.pinHostKey`, and saved router/interface passwords plus `RouterCache` are purged (`forgetHostKey` performs the same purge). `HostKeyPin.pin` rolls back the pin if saving the approval verdict fails.
- **Keychain storage** (`Keychain.swift`): Uses `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` across five services. On macOS, Data Protection Keychain (`kSecUseDataProtectionKeychain = true`, `kSecAttrSynchronizable = false`) availability is probed once per process launch and cached: if unavailable (`-34018` / `errSecMissingEntitlement`), all Keychain operations target the legacy login keychain directly without retrying Data Protection on every call; when Data Protection is available, missing items found in the legacy store are read without UI (`kSecUseAuthenticationUIFail`), written and read-verified in Data Protection before deleting the legacy copy. A single lock-protected in-memory session cache holds loaded secrets (router password, interface passwords, Xray subscription URLs), pinned host keys, approval verdicts, and material revisions so UI redraws, clicks, refreshes, and error sanitization never re-query Keychain (`resetSessionCache()` clears the cache on disconnect and host switches; iOS Keychain storage behavior is unchanged):
  - `RouterPilot.router-password`
  - `RouterPilot.interface-password` (account `"\(host):\(interface)"`, indexed per host and swept on `deleteAllInterfacePasswords(for:)`)
  - `RouterPilot.xray-subscription` (account `"\(host):\(interface)"`, indexed per host and swept on `deleteAllXraySubscriptions(for:)`)
  - `RouterPilot.ssh-host-key`
  - `RouterPilot.ssh-host-key-approved`
  - `UserDefaults` fallback is `#if targetEnvironment(simulator)` only and actively purged on device/macOS builds. Legacy macOS password files are migrated and deleted (`migrateAndPurgeLegacyFiles`, with path-traversal protection in `legacyURL`). `RouterService.removeKnownHost`, `trustPresentedHostKey`, and `forgetHostKey` purge `Keychain.delete`, `Keychain.deleteAllInterfacePasswords`, and `RouterCache.remove`. Test hooks: `secItem*Override`, `dataProtectionAvailableOverride`, `legacyPasswordsDirOverride`, `resetTestingOverrides()`, `resetSessionCache()`.

### Additional security primitives
- **Encrypted backups (`BackupCrypto.swift` + `scripts/decrypt-backup.py`)**: Container `[RPBK01 (6 B)][Salt (16 B)][Nonce (12 B)][AES-256-GCM Ciphertext + 16 B Tag]`, key derived with PBKDF2-HMAC-SHA256 (`100,000` iterations, 32-byte key).
- **Log & report sanitization (`ErrorJournal.swift`, `DiagnosticReport.swift`, `RouterService.swift`)**: `ErrorSanitizer.sanitize(_:knownSecrets:)` redacts explicit secrets, key-value secret pairs (including JSON `"key":"value"`), UCI password/key options, WireGuard/AWG private/preshared keys, standalone Curve25519 base64 keys, 64-hex keys, and `Bearer` tokens. `RouterService` preloads Keychain router/interface passwords and Xray subscription URLs once per session into the unified in-memory Keychain cache off `@MainActor` via `warmKnownSecrets()` on `start` (when auto-connecting) and `connect` (prior to SSH; never on `performRefresh` or `loadInterfaces`), reads `allKnownSecrets()` purely from in-memory secrets + `Keychain.cachedSecrets(for:includeRouterPassword:)`, and redacts `activity`, `connection` failures, `ErrorJournalEvent` (`errorMessage`, `diagnosticContext`), and `DiagnosticReport.connectionState`. `LANDevice.parse` logs only field counts and line lengths for discarded lines (`malformedLineLogSummary`).
- **Local device icon policy (`IconURLPolicy.swift`)**: Accepts `http://` only, requires the host to match the device's literal IPv4 or bracketed IPv6 address, forbids credentials/fragments/redirects, and `IconImageBytes` enforces PNG/JPEG magic bytes within `33 B .. 256 KiB`.

---

## 4. App State, Caching & Data Flow

```mermaid
flowchart TD
  Connect["RouterService.connect(with:)"] --> Pin["HostKeyGate / HostKeyPinning"]
  Pin --> Deploy["Check /etc/vpnsplit/pilot.sh.ver -> upload pilot.sh via stdin if outdated"]
  Deploy --> Polls

  subgraph Router["OpenWrt Router"]
    Cron["crond: pilot.sh probe (every 20 s)"] --> ProbeFile["/tmp/pilot-probe"]
    Helper["/etc/vpnsplit/pilot.sh"]
    ProbeFile -. read by health/status .-> Helper
  end

  subgraph Polls["App Poll Loops (RouterService)"]
    StatsLoop["sampleStats (every 3 s, lane: stats)"]
    HealthLoop["pollHealth (every 10 s, lane: poll)"]
    StatusLoop["refresh: status + iface-list (every 60 s, lane: poll)"]
    SplitLoop["loadSplit (every 60 s)"]
  end

  StatsLoop --> Helper
  HealthLoop --> Helper
  StatusLoop --> Helper
  SplitLoop --> Helper

  Helper -->|"key=value / JSON"| Parsers["Models.swift / ClientsJSON / InterfaceStateFile"]
  Parsers --> State["@Observable RouterService state"]

  State --> Views["SwiftUI Views (macOS & iOS)"]
  State --> Alerts["LocalAlerts.consider (15-min dedupe)"]
  State --> Widget["WidgetSnapshotStore (App Group JSON, throttled 30 s)"]
  State --> Caches["RouterCache (by host) & InterfaceCache (by host-key fingerprint)"]
```

### Connection & polling lifecycle (`RouterService.swift`)
1. **Connect**: Resets `explicitlyDisconnected`, restores disk cache if switching hosts, verifies host-key pin via `admitHostKeyBeforeSession()`, checks `-x /etc/vpnsplit/pilot.sh`, `/etc/vpnsplit/pilot.sh.ver` against `RouterHelperScript.version`, and `md5sum /etc/vpnsplit/pilot.sh` against `RouterHelperScript.md5` in a single SSH check (uploading atomically via `pilot.sh.tmp.$$` only when missing, stale, or damaged), persists password if requested, and transitions to `.connected`.
2. **Startup sync**: Runs `syncPending(attempts: 1)` and `refresh()` concurrently, reports client model (`reportSelfModel()`), then starts polling loops.
3. **Polling cadences**:
   - `stats` (`lane: "stats"`, 4 s timeout) every **3 s**: feeds live `rates` (up to 240 `RatePoint` samples, ~12 min; `SpeedChart` and `LoadChart` display a sliding 60 s window via `ChartTimeAxisConfig.liveWindowSeconds`), anchoring each continuous segment to the device's local clock (`receivedAt`) and stepping by monotonic `uptime_s` across NTP jumps, plus per-device `deviceRates`/`deviceRateHistory` (60 samples).
   - `health` (`lane: "health"` → `"poll"`, 15 s timeout) every **10 s**: fast local read; 2 consecutive failures mark `.failed`.
   - `status` + `iface-list` (`lane: "poll"`, 25 s / 20 s timeout) every **60 s** (skipped while `isBusy`): 3 consecutive failures mark `.failed`.
   - `loadSplit()` every **60 s**.
4. **Background & wake**: On iOS, loops pause when `sceneInBackground` is true and schedule `LocalAlerts.schedule()` (`BGTaskScheduler` `HealthRefresh.taskID`). Foregrounding (iOS) and wake (macOS) use `runCoalescedResume(attempts:dropStaleSockets:)`.

### Caching & persistence
- **`CachePersistence` actor**: Serializes disk writes (`RouterCache.saveAsync`, `InterfaceCache.saveAsync`, and `WidgetSnapshotStore.publish`) to utility background tasks off `@MainActor`, eliminating main-thread stalls and frame drops during frequent health and stats ticks.
- **`RouterCache`**: Per-host JSON (`Caches/RouterPilot/router-<host>.json`) storing raw responses for `caps`, `settings`, `status`, `devices`, `domains`, `leases`, `dns`, `adblock`, `wifi-air`, `device-info`, `clients-json`, and `iface-list`. Strips `wifi*_key=` before writing; invalidated whenever `RouterHelperScript.version` changes. Restored with `statusFromCache = true`.
- **`InterfaceCache`**: Per-router-identity JSON (`Caches/RouterPilot/interfaces-<fingerprint>.json`) keyed by SHA-256 SSH host-key fingerprint to prevent cross-router contamination; restored rows are marked `isStale = true`.
- **`WidgetSnapshotStore`**: Writes `widget-snapshot.json` into App Group `group.local.vanya.routerpilot` via background `CachePersistence` (throttled to 30 s during polls) with `.atomic` and `.completeFileProtectionUntilFirstUserAuthentication`, clearing any `UserDefaults` duplicate when the container file URL is available (`UserDefaults` is used only when `containerURL` is `nil`). Widgets read this snapshot only.
- **`LocalAlerts`**: Stateful notification deduplicator (15-min `repeatWindow`, keyed by router fingerprint or host). Stays silent while readings are cached or `unknown`; `unreachable` alerts are macOS-only.

---

## 5. Source Modules & Ownership

### `Sources/RouterPilotSSH/`
- `SSHSessionPool.swift`: Pooled NIOSSH/Citadel client, lanes, `NWPathMonitor`, `HostKeyPin`, `HostKeyPinning`, `SingleShotAuth`, zero-touch router identity tracking.
- `Keychain.swift`: Platform Keychain wrapper, legacy password migration, simulator fallback, unit-test overrides.

### `Sources/RouterPilotKit/SSH/`
- `SSHClient.swift`: Nonisolated retry/quoting/allowlist transport over `SSHSessionPool`, `SSHResult`, `SSHError`, `@MainActor` test/session hooks. Implements strict lane command allowlists, newline-safe POSIX shell argument escaping, idempotency checks before retry (mutating commands are rejected from retries after start), and error message secret sanitization.

### `Sources/RouterPilotKit/Model/` (36 files)
- `RouterService.swift`: `@Observable` app coordinator (sessions, host-key gate, Demo Mode lifecycle & isolation, helper deployment, polling, probe streaks & alerts, live stats, per-device `client-usage` state, interface creation discovery `loadInterfaceCreateOptions()`, interfaces & apply-watch, all mutating actions, Safe Apply & `commandDialog`, error journal & `generateDiagnosticReport`, caches, widget snapshots).
- `DemoMode.swift`: Demo Mode trigger (`10.1.1.300` / `Trevor`), router address validation (`isValidRouterAddress`, permitting `10.1.1.300` while rejecting other invalid IPv4 strings), thread-safe offline network-isolation guard (`isOfflineActive`), offline RFC 5737 exit-IP country resolution, and offline synthetic route catalog entries.
- `DemoRouterEmulator.swift`: In-memory `actor` emulating a GL.iNet Flint 2 (`GL-MT6000`) on OpenWrt 25.12 directly at the `SSHClient` boundary — pre-populating 6 months of home traffic history (~700–1000 GB/month) across WAN, VPNs, and wired/wireless devices, advancing live counters on each `stats` tick, and supporting full in-memory mutations plus Safe Apply snapshots/rollback with zero network or storage side effects.
- `TelemetryCoordinator.swift`: Telemetry rate calculation engine, 32-bit counter rollover handling, NTP jump smoothing, source/scope/accuracy propagation, and per-device rate history buffer.
- `Models.swift`: Pure domain models and parsers with synthesized/custom `Equatable` implementations (`RouterStatus`, `UsageReport`, `DNSSettings`, `RouterSettings`, `VPNStatus`, `NetworkInterfaceInfo`, `ClientUsageResponse`, `ClientTrafficAccuracy`) — `InternetState`, `VPNStatus`, `CapabilityState`, `HousePath`, `ModeApply`, `PathMode`, `ChartSeriesMode`, `VPNCardMode`, `NetworkInterfaceInfo` (`InterfaceKind`, `InterfaceProtection`, `ProtectionReason`, `InterfaceOperationalState`, `InterfaceAction`), `DeviceRate`/`DeviceRatePoint`/`ClientRatesResponse`, `PendingChange`, `CommandExecutionStage`, `RouterStatus.parse`.
- `RoutingRuleEntry.swift`: Validation and normalization for manually entered domain, IPv4, and IPv4/CIDR routing rules (`RulesView` → `set-domains`). Extra tokens after the first field must be `@` attributes; other trailing text is rejected.
- `RouterHelperScript.swift`: Embedded BusyBox `ash` script (`text`), `path` (`/etc/vpnsplit/pilot.sh`), and 64-bit FNV-1a `version`.
- `LocalAlerts.swift`: Notification state machine (`consider`, `considerDevices`), muted-MAC preferences, and iOS `HealthRefresh` background task identifier.
- `DevicePresenceTracker.swift`: MAC-keyed per-router device presence tracker with silent initial baseline and 3-poll departure debounce.
- `WidgetSnapshot.swift`: `WidgetSnapshot` Codable payload and `WidgetSnapshotStore` container-first reader/writer (`completeFileProtectionUntilFirstUserAuthentication` file protection, purging `UserDefaults` duplicates when `fileURL` exists).
- `RouterCache.swift`: Versioned per-host raw helper cache (excludes Wi-Fi keys), async write offloading via `CachePersistence`.
- `InterfaceCache.swift`: Fingerprint-keyed interface snapshot cache.
- `InterfaceStateFile.swift`: `/tmp/pilot-ifaces` & `iface-live` parser, canonicalizer, `InterfaceLiveCorrection`, `InterfaceEditorSeed`, `InterfaceApplyWatch`.
- `InterfaceEditWarningGuard.swift`: Pure validator for dangerous manual interface edits and creations (VPN/tun proto changes, VPN in `wan` or removed from `vpn` zone, IPv4 subnet overlaps across LAN/WAN/tun, duplicate IPv4 `dhcp` clients on the same device, `*6` interfaces misconfigured as IPv4 `dhcp`, switching a working IPv4 interface to IPv6-only protocols via `.ipv6OnlyProtoDropsWorkingIPv4`, and disruptive WAN changes) with zero false alarms on dual NAT, bridge mode, or private-subnet DHCP WAN. `InterfaceProtocolFields` in `Models.swift` keeps protocol-specific UCI option cleanup (`dhcp`, `dhcpv6`, `static`, `pppoe`, `pptp`, `l2tp`, `none`) in one place.
- `RulesImporter.swift`: HTTPS-only/SSRF-safe rule list downloader, parser, and diff calculator.
- `XrayParameterGuard.swift`: Audits Xray UCI parameters (`proto=static`, `/30` subnet without gateway, `defaultroute=0`, `peerdns=0`, table `100`, `vpn` zone with `masq`/`mtu_fix`, `lan → vpn` forwarding, `/30` overlap detection) and proposes a conflict-free `/30` address.
- `DeviceIdentity.swift`: Local device fingerprinting (`DeviceInfo`/`DeviceKind`) from mDNS, UPnP, DHCP vendor/options, and bundled `oui.txt` (warmed up asynchronously via `OUI.warmUp()`).
- `ClientsJSON.swift`: Parser for `clients-json` (DHCP option 55 fingerprint and same-device UPnP icon URL), parsed asynchronously in detached background tasks.
- `IconURLPolicy.swift`: Same-device literal-IP HTTP URL validator and bounded PNG/JPEG byte checker.
- `DeviceIconCache.swift`: Ephemeral `URLSession` icon fetcher with in-flight request deduplication and negative cache (1-hour TTL for TCP RST / unreachable ports).
- `DeviceLimits.swift`: Per-device speed, daily time, and schedule models (`ctl-list` / `ctl-set`).
- `ScheduleClock.swift`: Phone wall-clock + IANA timezone semantics and legacy-rule migration.
- `Localization.swift`: `RouterPilotLocalization` (`L(_:)`, `LR(_:)`) resolving Russian source strings and US English translations from `Bundle.module` (`Resources/Localizable.xcstrings`), with `@TaskLocal` locale override for unit tests.
- `AppDesignTheme.swift`: Persisted `"appDesignTheme"` visual design theme (`standard`, `cobalt`, `emerald`, `indigo`, `slate`, `amberWood`), deep-black-top ambient dark-to-glow gradient palettes with subtle `AmbientBackgroundView` breathing animation (respecting Reduce Motion), smoked dark Liquid Glass card/list tokens (`cardGlassTint`, `floatingGlassTint`, `cardFillColor`, `listRowFillColor`), and bundled SIL OFL 1.1 `Manrope` (`Resources/Fonts/Manrope.ttf`) CoreText registration bound strictly to the five ambient glass themes.
- `AddressPrivacy.swift`: Persisted `"hideSensitiveAddresses"` privacy setting, copy-blocking policy, and `@MainActor @Observable AddressRevealController` tap-to-reveal timer.

### `Sources/RouterPilotKit/Intents/`
- `RouterIntents.swift`: Siri Shortcuts and App Intents definitions. Exposes safe informational intents (`GetConnectedDevicesCountIntent`, `GetTodayTrafficIntent`, `GetVPNStatusIntent`, `GetRouterStatusIntent`) via `RouterPilotShortcuts: AppShortcutsProvider`, and guards `RebootRouterIntent` behind `authenticationPolicy = .requiresLocalDeviceAuthentication`, mandatory `requestConfirmation`, and awaited `reboot` delivery via `RouterService.triggerRebootFromIntent()` (throwing `RouterIntentError.rebootFailed` on disconnect/failure).
- `WiFiAir.swift`: `wifi-air` parser (channels, utilization, neighbors) and channel recommendations.
- `WiFiRadioSettings.swift`: Country catalog, country-aware 2.4/5/6 GHz channel tables (non-DFS and DFS), MAC-list normalization, DFS/channel-width compatibility, `WiFiRadio.parse`, and the `set-wifi` stdin body. The Wi-Fi card uses the driver channel list while the country is unchanged, and switches to the regulatory table as soon as the draft country changes.
- `AWGConfig.swift`: AmneziaWG `.conf` parser/formatter (matches helper `parse_awg`) and Curve25519 public-key derivation (`derivePublicKey`). Validates AWG 2.0 init packet grammar for `I1`–`I5` (`<b 0xHEX>`, `<r N>`, `<rd N>`, `<rc N>`, `<t>`) and strictly defends against command injection (disallows command substitutions `$(...)` / backticks anywhere in the file and forbids exact command directives like `PostUp`, `PreUp`, `PostDown`, `PreDown`, `Exec`, `Execute`, `Command`, `Script`, `Hook`).
- `ErrorJournal.swift`: Structured error log (`ErrorCategory`, `ErrorOutcome`, `ErrorJournalEvent`, `ActionFailure`) and `ErrorSanitizer`.
- `DiagnosticReport.swift`: Sanitized diagnostic report generator and `DiagnosticReportDocument` (`FileDocument`).
- `BackupCrypto.swift`: `.rpbackup` AES-256-GCM / PBKDF2-HMAC-SHA256 encryption/decryption.
- `ExitCountry.swift`: Exit-IP → country lookup (performed client-side and cached per IP).
- `AppBuildInfo.swift`: Build and version metadata.

### `Sources/RouterPilotKit/Discovery/` (1 file)
- `RouterDiscovery.swift`: LAN TCP-22 discovery; parses `/sbin/route -n get default` on macOS (`parseDefaultGateway`), otherwise probes subnet gateways.

### `Sources/RouterPilotKit/Views/` (48 files + `ThinkingOrbs/`)
- **Navigation & roots**: `ContentView.swift` (macOS sidebar & `Page`), `MobileRoot.swift` (iOS tabs & `MobileRoute`), `InternetRootView.swift` (iOS Internet tab root), `MenuBarStatus.swift` (macOS menu bar extra). On iOS, `RouterPilotApp` observes `scenePhase` and calls `RouterService.didEnterBackground` / `didBecomeActive` (stats polling pauses in background and `chartSegment` breaks so charts re-anchor on resume).
- **Overview & connection**: `StatusView.swift`, `DesktopOverview.swift`, `MobileOverview.swift`, `OverviewSpeedCard.swift`, `ConnectView.swift`, `RouterConnectSheet.swift` (iOS modal login & SSH host-key wizard), `RouterSelectionView.swift`.
- **Network, routing & vpns**: `InterfacesListView.swift`, `InterfaceCreateView.swift`, `InterfaceEditView.swift`, `VPNEditView.swift`, `ModeView.swift`, `KeysView.swift`, `ConfirmKeySheet.swift`, `XrayParameterFixSheet.swift`, `RulesView.swift`, `DNSView.swift`, `LANView.swift`.
- **Devices & traffic**: `DesktopDevices.swift`, `MobileDevices.swift` (`ScrollView` + `.pagePadding()` `DeviceScreen` with poll-isolated `DeviceUsageSection`), `DeviceArt.swift`, `DeviceIconView.swift`, `DeviceLimitsEditor.swift`, `DeviceTrafficView.swift`, `DeviceUsageView.swift`, `UsagePagerChart.swift` (shared 3-page usage pager, `@GestureState` cancel recovery, `UsagePagerMath`, explicit `.chartXScale` domain), `ChartsView.swift`, `TrafficView.swift`, `SpeedFilter.swift`.
- **Wi-Fi, system & diagnostics**: `WiFiView.swift` (primary radio card plus collapsible Advanced: country, DFS channels, live status, MAC filter with known-device picker, WMM, isolation, 802.11w, `disassoc_low_ack`, multicast-to-unicast, 2.4 GHz `noscan`, 802.11r/k/v), `WiFiAirView.swift`, `SystemView.swift`, `DiagnosticsView.swift`, `JournalView.swift`, `DiagnosticReportSheet.swift`.
- **Command & Safe Apply alerts**: `SafeApplyBanner.swift` (`ApplyRequest`, `CommandDialog`, `CommandAlertCoordinator`, `commandStatusAlerts`).
- **Shared UI primitives**: `Components.swift`, `Fields.swift`, `Glass.swift` (`ThemedGlassContainer` groups Liquid Glass cards in ambient themes), `PlatformStyles.swift` (`fileCopyImporter` / `DocumentCopyPicker` present `UIDocumentPickerViewController(..., asCopy: true)` on iOS), `RouterArt.swift`, `SensitiveAddressView.swift` (`.sensitiveAddress(...)` invisible-ink modifier with Reduce Motion fallback and `ExternalAddressLineView`), `ThinkingOrbs/` (vendored pure-Swift MIT dotted 3D orb animations).

---

## 6. Router-Side Architecture (`/etc/vpnsplit/pilot.sh`)

### Deployment & versioning
- `RouterHelperScript.version` computes a 64-bit FNV-1a hash (`0xcbf29ce484222325` / `0x100000001b3`) of `RouterHelperScript.text` as lowercase hex; `RouterHelperScript.md5` computes its lowercase 32-hex MD5 digest.
- On connect, `RouterService` verifies `-x /etc/vpnsplit/pilot.sh`, `/etc/vpnsplit/pilot.sh.ver` against `RouterHelperScript.version`, and `md5sum /etc/vpnsplit/pilot.sh` against `RouterHelperScript.md5` in one SSH check, uploading via `stdin` to `/etc/vpnsplit/pilot.sh.tmp.$$` → `chmod 755` → atomic `mv -f` only when missing, stale, or damaged.

### Subcommand reference (89 subcommands)
- **Read-only polls skipped from `/tmp/pilot-cmdlog`** (31 commands + `cmdlog` + 0-arg `iface-state`):
  `status`, `health`, `probe`, `devices`, `domains`, `leases`, `dns`, `stats`, `wifi-air`, `device-info`, `clients-json`, `client-rates`, `client-usage`, `ctl-list`, `settings`, `caps`, `usage`, `journal`, `adblock`, `diag`, `safe-status`, `wifi-scan`, `keys`, `iface-list`, `iface-live`, `iface-create-options`, `zone-lines`, `name-lines`, `pkg-status`, `xray-check`, `xray-ua-get`, plus `cmdlog` and `iface-state` (when called with no arguments).
- **Secret-hiding commands** (logged in `/tmp/pilot-cmdlog` with `args=(hidden)`): `set-password`, `apply-key`, `export-key`, `delete-key`, `detach-key`, `set-wifi`, `iface-set`, `xray-hwid`, `xray-ua-set`, `xray-fetch`, `xray-apply`, `xray-setup`, `xray-stop`.
- **VPN-cache invalidators** (`rm -f /tmp/pilot-tuns.cache`): `apply-key`, `delete-key`, `detach-key`, `iface-up`, `iface-down`, `iface-delete`, `iface-set`, `restart-vpn`, `set-mode`, `xray-apply`, `xray-setup`, `xray-stop`, and `safe-rollback` (which also removes `/tmp/pilot-ifaces`).

| Domain | Subcommands | Purpose |
|---|---|---|
| Core status & telemetry | `health`, `probe`, `status`, `stats`, `settings`, `caps`, `usage`, `journal` | Fast health read (`domain_rules_disabled=1\|0`, `custom_scripts=`, `custom_scripts_sig=`), cron reachability probe (also triggers `reconcile_dnsmasq_nftset` on capability changes and `prefix_restore_rules` so a firewall reload cannot drop `pilot_prefix` subnet marks and throttled `client-usage` every 300 s), full status, live `/proc/net/dev` + CPU/mem counters, settings/capabilities (`zapret_installed`, `rule_sources_supported`, legacy `migrated_from`), `vnstat` JSON history, system log. |
| Network interfaces | `iface-create-options`, `iface-list`, `iface-up`, `iface-down`, `iface-delete`, `iface-set` (`create=1` creates a new section), `iface-state`, `iface-live`, `network-restart` | Router protocol (`/lib/netifd/proto`, `ppp.sh` + `pppoe.so`/`pptp.so`), device (`/sys/class/net` + Wi‑Fi SSID `label`/`usedBy` from `iw`/`uci show wireless`/`brif` + `@alias` + `usedBy`), and firewall zone discovery; single-pass UCI + `ubus` JSON listing prioritizing live `ubus`/`ifstatus` runtime `ipAddress`/`netmask`/`gateway` over stale UCI values and exposing `uciIpAddress` so missing runtime addresses surface as «Адрес не получен» (while extracting `l3_device` for PPTP/L2TP), with anti-lockout flags and PPTP/L2TP error codes; `iface-set` deletes incompatible UCI options when switching protocols (matching `InterfaceProtocolFields`: `ipaddr`/`netmask`/`gateway`/`broadcast`, `username`/`password`/`pppd_options`/`server`/`uplink` + `pilot_gre_*`, `reqprefix`, `ip6addr`/`ip6gw`/`ip6prefix`, and `dns` on protocol change); validated `stdin` edit, `/tmp/pilot-ifaces` read/rewrite, and background `network-restart`. |
| Routing, domains & DNS | `set-mode`, `upgrade-scripts`, `domains`, `set-domains`, `dns`, `set-dns`, `zone-put`, `zone-del`, `zone-lines`, `name-put`, `name-del`, `name-lines`, `pkg-status`, `pkg-add`, `dnsmasq-install` | Routing policy (`auto`/`full`/`<vpn>`/`wan`/`direct`), `upgrade-scripts` (Safe Apply upgrade of custom `route.sh`/`tunnel-routes.sh`/`30-pc-bypass` to standard templates with `*.pre-pilot` backups, preserving UCI/`tunnel-routes.sh` endpoints and IPv4-validated deduped `BYPASS_IPS`), `domains` (also emits `dnsmasq_nftset=1\|0` and `domain_rules_disabled=1\|0`, reading both `dnsmasq.d` and `/etc/vpnsplit/disabled-dnsmasq`), single-pass `awk` stdin validation for split-vpn domain lists (`user-{direct,vpn}.conf`) written in `< 1000`-char `server=`/`nftset=` chunks, verified with `dnsmasq --test` and post-restart `pidof dnsmasq` (auto-restoring prior configs on failure), tracked imported rule source manifests, editable router exceptions, IPv4/CIDR rules (`user-{direct,vpn}-ips` + `nft` sets `direct4`/`vpn4`), and `zone_file:`/`name_file:` lists. `name-put` and `set-domains` reject domain writes when `dnsmasq --version` reports no `nftset` (leaving `dnsmasq.d` untouched, while `set-dns` refreshes only `/etc/vpnsplit/disabled-dnsmasq` and `safe-rollback` never writes `nftset=` into `dnsmasq.d`); when missing, the UI offers explicit consent to run `dnsmasq-install <check\|download\|swap\|verify\|rollback>` under Safe Apply (checking free space and repo index, pre-downloading `dnsmasq-full` and rollback `dnsmasq` — download fails when the rollback package was not saved, swap does not remove `dnsmasq` until that file is present, and a failed restore is non-zero — preserving `/etc/config/dhcp`, verifying live `dnsmasq` + `nftset` and restoring `/etc/vpnsplit/disabled-dnsmasq`, or immediately stashing pilot `nftset=` files and setting `/etc/vpnsplit/domain-rules-disabled` in `dnsmasq_install_restore` before restarting `dnsmasq`, and automatically retrying the pending domain list on confirm). `pkg-status` / `pkg-add` read and install allowlisted packages. DNS resolvers (`/etc/vpnsplit/dns.conf`) and Port 53 UCI firewall intercept. |
| VPNs & keys | `apply-key`, `keys`, `export-key`, `delete-key`, `detach-key`, `restart-vpn`, `xray-hwid`, `xray-ua-get`, `xray-ua-set`, `xray-fetch`, `xray-check`, `xray-setup`, `xray-apply`, `xray-stop` | AmneziaWG/WireGuard config validation (`parse_awg` matching `AWGConfig`: UTF-8/UTF-16 BOM, `<c>`, empty `I1-I5`, multi-`Address`, global `[IPv6]:port`, `MTU` `576..9200`, `ListenPort`, `DNS`), explicit `defaultroute='0'`, `nohostroute='1'`, `route_allowed_ips='0'`, and `MTU` precedence (`.conf` → form → `1280`), UCI `network.<if>` management with automatic rollback of newly created `interface`/`_peer` sections on failure, `/etc/vpnsplit/secrets` storage, safe key detachment (`detach-key` and `delete-key` detaching matching active/spare slots, clearing `force`/endpoint refs, failing `/tmp/vpnsplit.active` over), UCI backups in `/root/pilot-backups/`, `list_vpns` treats UCI proto `amneziawg|wireguard|openvpn|wg|tun|pptp|l2tp` as a vpn (skipping dynamic `pptp-*`/`l2tp-*`/`pppoe-*` sysfs clones) and ignores orphan `*_peer` sections without a base interface, while `vpn_netdev` resolves kernel `pptp-<if>`/`l2tp-<if>` (`l3_device`) for `health`/`status` (`${d}_dev`, `${d}_present`, `${d}_endpoint`, `${d}_addr`, `${d}_rx`/`tx`), `probe`, `stats`, `resolve_wan_dev`, `set-mode`, `tunnel-routes.sh`, and `failover.sh`. For Xray: `vpn_type` detects `xray` by UCI/tun device/`/etc/xray/config.json` without `awg`/`wg` handshake checks; `xray-hwid` generates `/etc/xray/hwid` (`0600`) once and returns a masked string; `xray-fetch` downloads the subscription URL from `stdin` and sends `x-hwid` plus `RouterPilot/<version> (OpenWrt; Linux)` by default (or an explicit validated user-configured User-Agent stored in `/etc/xray/sub.ua`, `0600`, managed via `xray-ua-get` / `xray-ua-set` and removed on `iface-delete`; invalid agents are rejected before `curl`). The app accepts a JSON array of Xray configs, one Xray object, sing-box JSON, Clash YAML, and a plain or base64 URI list (`vless`, `hysteria2`/`hy2`, `trojan`). `vmess` and `ss` links are not parsed. An unsupported body is `XraySubscriptionError.unsupportedFormat` («Формат подписки не поддерживается.») and is not saved or passed to `xray-apply`. `xray-check` audits live UCI (`proto=static`, `/30`, no `gateway`, `defaultroute=0`, `peerdns=0`, table `100`, `vpn` zone with `masq`/`mtu_fix`, `lan → vpn` forwarding, and `/30` subnet overlap); `xray-setup` creates or repairs the same canonical UCI without a profile; `xray-apply` validates via `xray run -test`, refuses to silently overwrite or reload on UCI drift unless `repair` is passed, writes `/etc/xray/config.json` (`0600`), configures or repairs static `xray0` (`/30`, table `100`, zone `vpn`), or reloads on clean server switch. |
| Devices & limits | `devices`, `device-info`, `clients-json`, `client-rates`, `client-usage`, `set-self-model`, `set-vendor-hook`, `set-name`, `set-alias`, `forget-device`, `set-block`, `migrate-block`, `set-bypass`, `ctl-list`, `ctl-set`, `ctl-tick`, `ctl-clear` | LAN client inventory (9-field pipe `device-info` + `clients-json` with DHCP opt 55 & UPnP icon URL), client-perspective per-device rx/tx rates (`client-rates`) and 31-day/12-month usage (`client-usage` with dynamic Wi‑Fi station discovery, single-client LAN port hardware counters bypassing `flow_offloading`, and `netdev pilot_usage` fallback), nftables blocks (`35-pilot-block.nft`), direct bypass (`30-pc-bypass`), and speed/time/schedule limits (`37-pilot-ctl.nft` with `nft -c -f` dry-run). `ctl-tick` also runs `prefix_restore_rules` before the device-limit tick. |
| Wi-Fi & LAN | `wifi-air`, `wifi-scan`, `set-wifi`, `restart-wifi`, `leases`, `delete-lease`, `set-dhcp`, `set-upnp` | Radio utilization/neighbor scan; `settings`/`caps` emit country, DFS channel lists, MAC filter, WMM/isolation/roaming flags, and live tx power/mode/frequency/noise; `set-wifi` writes those UCI options from `stdin` (key via `stdin`) after validating country, MAC list, mobility domain, and channel/width pairs; DHCP leases/settings, UPnP. |
| System, adblock & diag | `adblock`, `set-adblock`, `set-password`, `set-hostname`, `set-timezone`, `set-leds`, `set-reboot-schedule`, `reboot`, `backup`, `update-zapret`, `diag` | Adblock-fast, router password (`stdin`), hostname/TZ/LEDs/scheduled reboot, tar.gz backup stream, zapret2 update, whitelisted `diag ping|trace|lookup|path`. |
| Safe Apply & log | `safe-arm`, `safe-timer`, `safe-confirm`, `safe-rollback`, `safe-status`, `cmdlog`, `cmdlog-clear` | `0700`/`0600` UCI + `dhcp` / `rules` / `scripts` side-file snapshots (`dnsmasq.d/*.conf`, `user-*-ips`, `rule-sources/`, `*.pre-pilot` script backups), monotonic `deadline_mono` + round `token` auto-rollback, unconditional `uci -q revert`, 800–1200 line ring-buffer command journal. |

### Router filesystem & OpenWrt integration
- **`/tmp/`**: `pilot-probe`, `pilot-probe.lock` (`mkdir` lock, stale > 30 s), `pilot-dnsmasq-nftset` (RAM cache of `dnsmasq --version` nftset state), `vpnsplit.active`, `vpnsplit.dns-mode`, `pilot-exitip`, `pilot-cmdlog`, `pilot-ctl`, `pilot-safe/` (`0700`/`0600`, stores `<config>.cfg`, `deadline_mono`, `token`, `timer`, `titles`, and `side.{names,mdns,leases,bypass}` when `dhcp` is guarded; atomic rename to `.done`/`.run`), `pilot-mdns`, `pilot-devinfo`, `pilot-devinfo.lock` (stale > 20 s), `pilot-ssdp-at`, `pilot-dhcp-vendor`, `pilot-ifaces`, `pilot-migrated-from`, `pilot-tuns.cache`, `pilot-wifi-prev`, `pilot-client-rates-prev`, `pilot-client-usage.lock` (stale > 20 s), `pilot-client-usage-at`, `pilot-air1.*`, `pilot-air2.*`.
- **`/etc/vpnsplit/`**: `pilot.sh`, `pilot.sh.ver` (written by app), `force`, `dns.conf`, `domain-rules-disabled`, `disabled-dnsmasq/` (`0700`/`0600` flash stash for suspended `nftset=` domain `.conf` files when `dnsmasq-full` is missing), `route.sh`, `tunnel-routes.sh`, `dns-mode.sh`, `failover.sh` (last four deployed on demand when missing without overwriting existing files), `zapret-lastresort.sh`, `secrets/`, `rule-sources/` (`0700`/`0600` `*.src` manifests tracking imported rule files/URLs/lists), `client-usage/` (`0700`/`0600` `snaps.tsv`, `ports.tsv`, 31-day `daily.tsv`, 12-month `monthly.tsv`, and `schema.ver`), `user-direct-ips`, `user-vpn-ips`, `prefix-files/` (`0700`/`0600` prefix lists with a `.meta` target and set name; `domains` also reports any other prefix file in this directory, including one the router already kept, and does not rewrite it until `zone-put` or `zone-del`; `prefix_restore_rules`, `zone-put`, `zone-del`, and `_rules_restore_lists` serialize via `/tmp/pilot-prefix.lock` with a 30 s stale timeout; `prefix_restore_rules` reads `nft list chain inet fw4 pilot_prefix` once per run with exact `@<set>` matching and runs during `probe`, `ctl-tick`, and immediately after `trigger_config_change firewall` in `safe-rollback`; `prefix_direct_rules_last` skips missing sets and finishes ordering remaining `direct` rules), `name-files/` (`0700`/`0600` domain lists with a `.meta` target; dnsmasq conf is `pilot-name-<name>.conf`; `safe-rollback` for `rules` removes prefix and name files added after arm and puts their nft sets and dnsmasq confs back), `device-names`, `device-models`, `device-rules`, `blocked-ips`, `blocked-macs`, `timezones`, `leds-off`.
- **Firewall & nftables**: `/etc/nftables.d/31-vpnsplit-direct.nft` (set `direct4`), `/etc/nftables.d/34-pilot-vpn.nft` (set `vpn4`), `/etc/nftables.d/35-pilot-block.nft`, `/etc/nftables.d/36-pilot-fullvpn.nft`, `/usr/share/nftables.d/ruleset-post/37-pilot-ctl.nft` (and removes legacy `/etc/nftables.d/34-pilot-dns53.nft`).
- **OpenWrt hooks & configs**: `/etc/hotplug.d/dhcp/40-pilot-vendor`, `/etc/hotplug.d/iface/{30-pc-bypass,31-vpnsplit,40-vpnsplit-routes,41-awg-restart}`, `/etc/hotplug.d/net/99-vpnsplit-routes`, `/etc/dnsmasq.d/{user-direct,user-vpn,bypass-vpn-domains,direct-psn,pilot-zone-*,pilot-name-*}.conf`, `/etc/init.d/{pilot-leds,vpnfailover}` (deployed when missing alongside `failover.sh` upon VPN setup), `/etc/crontabs/root` (`# pilot-probe`, `# pilot-ctl`, `# pilot-reboot`), `/etc/sysupgrade.conf` (RouterPilot adds `/etc/vpnsplit/` and its iface hotplug scripts when those scripts are installed or migrated, and drops a line when the matching file is removed), `/root/pilot-backups/` (`0700` dir / `0600` files via `ensure_backup_dir` & `save_backup_uci`).
- **UCI configs**: `network`, `firewall`, `dhcp`, `wireless`, `system`, `upnpd`, `adblock-fast` (read/write); `dropbear` (read-only).

---

## 7. Key Subsystems

### Probes, dynamic vpns & routing failover
- **Probe cron**: `ensure_probe_cron` installs 3 staggered `# pilot-probe` cron entries (0 s / +20 s / +40 s) and restarts dead `crond`. `health` and `status` read `/tmp/pilot-probe` without running probes themselves.
- **Target discovery**: WAN probes resolve the WAN interface from UCI firewall zone `wan` (or non-LAN proto fallback with `set -f` glob guard in `wan_if_name`), ping its gateway and up to 4 unique non-local IPv4s from `ifstatus` DNS + user DNS. VPN probes gather IPv4 candidates from vpn UCI DNS → peer DNS → saved `.conf` → active `ubus`/`ifstatus` runtime `dns-server` (`pptp|l2tp|openvpn|tun|xray`) → `dns.conf` across `vpn_dns_candidates`, `tunnel-routes.sh` (`alive`), and `failover.sh` (`vpn_probes`), skipping loopback/link-local/multicast and router IPs; when no DNS candidates exist at all, routing liveness probes (`alive`, `failover.sh`, `vpn_has_fresh_handshake`) try fallback public targets via the tunnel device instead of marking a working tunnel dead immediately (while `probe` continues to report `unknown`). Idle vpns (handshake ≥ 180 s) receive 2 ping packets to initiate handshake.
- **On-demand router script deployment & versioned upgrades**: `pilot.sh` creates missing routing/DNS/hotplug/nftables/bypass/watchdog scripts atomically (never touching them on login or read-only polls, and never overwriting foreign or user-edited files): `route.sh`, `tunnel-routes.sh`, hotplugs (`31-vpnsplit`, `40-vpnsplit-routes`, `41-awg-restart`, `99-vpnsplit-routes`), and watchdog (`failover.sh` + `/etc/init.d/vpnfailover`) are deployed once a VPN interface exists (`apply-key`, VPN `iface-set`, `restart-vpn`, or `set-mode` when VPNs exist); `dns-mode.sh` is deployed on `set-dns` / `set-mode`; `30-pc-bypass` is created on `set-bypass <ip> on`; `31-vpnsplit-direct.nft` / `34-pilot-vpn.nft` are created and loaded via `fw4 reload` when adding domains/prefixes. For `route.sh`, `tunnel-routes.sh`, and `30-pc-bypass`, each script embeds `# pilot-script-ver: <N>` and `write_versioned_script` atomically upgrades unmodified older RouterPilot templates (matching released MD5 hashes after normalizing `PRIMARY_EP`/`BACKUP_EP`/`BYPASS_IPS`) while preserving those parameters via shared helpers (`_pilot_resolve_eps` checks UCI endpoints first and falls back to `PRIMARY_EP`/`BACKUP_EP` in double, single, or unquoted form; `_pilot_extract_bypass_ips` parses `BYPASS_IPS` in any quote style, validates IPv4s, and deduplicates). Manually edited or foreign scripts are left untouched, logged to `/tmp/pilot-custom-scripts`, and surfaced in `health`/`status` (`custom_scripts=`, `custom_scripts_sig=`) and `CustomScriptsBanner` / `RouterService` notifications. `CustomScriptsBanner` offers «Обновить» (Safe Apply `safe-arm scripts` → `upgrade-scripts` saving `*.pre-pilot` copies and archiving `30-pc-bypass.pre-pilot` to `/root/pilot-backups/` on `safe-confirm`, or restoring copies on rollback/error) and «Оставить мои» (persists per-router dismissal keyed by `custom_scripts_sig` until files change). `30-pc-bypass` propagates `ip route replace table 200` and `ip rule add` failures non-zero. `sync_sysupgrade_conf` runs on those same installs, versioned upgrades, `upgrade-scripts` migrations, `set-vendor-hook`, `set-leds`, and when `safe-rollback` touches scripts/rules/bypass (not on unrelated rollbacks): it stages in `/tmp/` (RAM) and only writes `/etc/sysupgrade.conf` when `cmp -s` detects real differences, keeping `/etc/vpnsplit/`, `/etc/hotplug.d/iface/{30-pc-bypass,31-vpnsplit,40-vpnsplit-routes,41-awg-restart}`, `/etc/hotplug.d/net/99-vpnsplit-routes`, `/etc/hotplug.d/dhcp/40-pilot-vendor`, `/etc/init.d/vpnfailover`, and `/etc/init.d/pilot-leds` aligned with disk state. Existing comments, blank lines, and other paths are kept; a path already listed is not duplicated; a missing conf file is created; an unchanged file causes zero flash writes; a managed line is removed only when that file is gone. Read-only polls do not touch the file.
- **Routing modes (`set-mode`)**:
  - `full`: refuses when no vpns exist; installs `inet fw4 pilot_fullvpn` (`/etc/nftables.d/36-pilot-fullvpn.nft`, clearing `0x200` mark on `br-lan` except mail ports `143, 465, 587, 993, 995`), comments `#fullvpn#` in split dnsmasq lists, applies `tunnel-routes.sh`, sets `dnsmasq` to `GLOBAL_DNS` (`/tmp/vpnsplit.dns-mode` = `full`), clears `/etc/vpnsplit/force`.
  - `auto`: removes `full` rules and `/etc/vpnsplit/force`; selects a vpn that answered a probe, or falls back to `direct`. PPTP, L2TP, OpenVPN, tun, and Xray are not selected or given metric 1 from netdev existence alone. Then applies `tunnel-routes.sh` and `dns-mode.sh tunnel|direct force`. In `auto` mode, if `vpn` rule lists exist with no `direct` lists, `tunnel-routes.sh` routes only `fwmark 0x100` traffic through `table 100` (active VPN) while leaving other traffic direct via WAN; otherwise active traffic defaults through the VPN and `fwmark 0x200` / `table 200` carries `direct` lists and `30-pc-bypass` hosts via WAN. WAN device and gateway are one pair: `0.0.0.0` is not a gateway, PPP installs `default dev` without `via`, a missing half is not borrowed from another route, and live `wg*`/`awg*`/`tun*`/`tap*` devices are excluded. Endpoint pin, metric 100, and table 100 `ip route` failures exit non-zero.
  - `<vpn>` / `wan` / `direct`: pins `/etc/vpnsplit/force` and `/tmp/vpnsplit.active` and applies `tunnel-routes.sh` + `dns-mode.sh tunnel|direct force`.
  - On any failure of `tunnel-routes.sh`, `dns-mode.sh`, or `dnsmasq`, `set-mode` rolls back and exits non-zero without printing `mode=`/`state=`.
- **Automatic failover/failback**: Inside `probe` (and `failover.sh`), when `/tmp/vpnsplit.active` is missing or empty, it is restored from `force` / live VPN / `direct`. When `/etc/vpnsplit/force` is empty and `36-pilot-fullvpn.nft` is absent, if all vpns stop answering, active path switches to `direct`; when a vpn answers again, it fails back to that vpn and refreshes `tunnel-routes.sh`, `dns-mode.sh tunnel`, `zapret`, and LAN flows.

### Safe Apply & interface apply-watch
Risky mutations wrap changes in `safe-arm 90 <configs>`, snapshotting `/etc/config/<c>` (first-snapshot-wins, plus `$NAMES`, `$MDNS_CACHE`, `PILOT_DHCP_LEASES`/`/tmp/dhcp.leases`, and `30-pc-bypass` side files when `dhcp` is guarded) with `0700`/`0600` permissions, writing monotonic `deadline_mono` (migrating legacy epoch `deadline`) plus a unique round `token`, and spawning `safe-timer <token>` on the router. Both `safe-timer` and `safe-rollback timer <token>` verify the token before rolling back; `safe-rollback` unconditionally runs `uci -q revert` for every snapshotted config before checking `md5sum`, removes `/tmp/pilot-tuns.cache` and `/tmp/pilot-ifaces`, and restores `dhcp` side files + bypass `ip rule` entries when present. On the app side, `PendingChange.parseStatus` distinguishes `.notArmed`, `.armed`, and `.rollingBack` (`armed=1` with `remaining <= 0`), `RouterService.syncPending` exits promptly on `Task` cancellation without reloading stale state early, `RouterService.guarded` preserves connection state without dropping SSH when `syncPending` is cancelled, `reloadAfterRollback()` refreshes split-vpn/device lists via `loadSplit(force: true)`, and `InterfaceEditView.performSave` invokes `service.revertPending()` if a follow-up `setDHCP` fails after `ifaceSet` succeeded. Interface edits additionally decouple network reload from the progress dialog:

```mermaid
sequenceDiagram
  participant UI as InterfaceEditView / InterfacesListView
  participant App as RouterService
  participant Router as OpenWrt (pilot.sh)

  UI->>App: ifaceSet(port, params)
  Note over App: Rejects immediately if interfaceCarriesSession(port)
  App->>Router: safe-arm 90 network firewall
  Router-->>Router: Snapshot /etc/config/{network,firewall} + start 90 s safe-timer
  App->>Router: PILOT_SKIP_RELOAD=1 iface-set <port> (params via stdin)
  App->>Router: Background: network reload; fw4 reload
  App->>UI: Hold "Выполняю…" dialog for ~4 s, then close dialog
  App->>UI: Set InterfaceApplyWatch(.spinning) — port locked in list

  loop Every 2 s (lane: main/iface) up to 90 s deadline
    App->>Router: iface-state + iface-live <port> (UCI only)
    alt Live row matches sent fields and netifd (matchesSent and matchesNetifd)
      opt /tmp/pilot-ifaces differs from live
        App->>Router: iface-state <router> <port> (rewrite single port row)
      end
      App->>UI: InterfaceApplyWatch(.ready). «Продолжить» stays disabled until then
    else Deadline expires
      App->>UI: Spinner -> "Не удалось дождаться интерфейса"
      Router-->>Router: safe-timer triggers safe-rollback (restores changed configs)
    end
  end

  alt User taps "Продолжить" only while the watch is .ready, or there is no interface watch
    App->>Router: safe-confirm (atomic mv pilot-safe -> .done)
  else User taps "Отменить"
    App->>Router: safe-rollback
  end
```

### DNS & Port 53 intercept
- `dns` reads `/etc/vpnsplit/dns.conf`, active Port 53 redirect state (`dns53_active`), `/tmp/vpnsplit.dns-mode`, and `dnsmasq` servers.
- `set-dns` validates IPv4s from `stdin`, backs up `dns.conf` to `/root/pilot-backups/` (restoring on failure), updates `dns.conf`, applies Port 53 redirect via UCI firewall (`firewall.dnshijack` IPv4 / `firewall.dnshijack6` IPv6 matching LAN→port 53 targeting the router, while deleting legacy `/etc/nftables.d/34-pilot-dns53.nft` and reloading `fw4`), deploys `dns-mode.sh` if missing, runs `tunnel-routes.sh` (if present) and `dns-mode.sh tunnel|direct force`, updates `user-direct.conf` / `user-vpn.conf` and `pilot-name-*.conf`, validates with `dnsmasq --test`, and restarts `dnsmasq`.
- In `DNSSettings`, `currentPathBadge(vpnUp:)` treats both `mode == "tunnel"` and legacy `mode == "vpn"` as split DNS when VPN is up, and `RouterService.saveDNS` surfaces non-transient helper errors immediately instead of masking them as SSH drops.
- In the UI (`DNSView`), lists reload on every visit, after Apply, and after Safe Apply confirm/rollback unless unsaved edits exist.

### Traffic accounting & charts
- **Counters**: VPN bytes are always counted on the vpn interface itself, never derived. History: helper `usage` returns `vnstat --json d 31` and `m 12`. Live speed: helper `stats` reads the same interface counters from `/proc/net/dev`, falling back to `/sys/class/net/<if>/statistics` when the interface is missing there.
- **Which interface is what (`UsageReport`, `RouterService` provider detection)**: `awg*`/`wg*`/`tun*`/`tap*` and the vpns from `status` are vpns. The provider is the physical WAN (`wan` or `providerInterface`), never a vpn, even when a vpn is the default route.
- **«Напрямую» is not measured**: per period it is `max(0, provider - vpn)` (`UsageReport.window`); live, `RouterService.sampleStats` takes the same remainder and `visibleDirectMbps` hides it while it is within about 5.5% of the vpn rate (encapsulation, not real bypass). The provider always counts slightly more than the vpn (encryption overhead and the router's own traffic); this is expected, not a chart error.
- **Display modes (`ChartSeriesMode` in `Models.swift`)**: Derived solely from confirmed `status` (`full` + non-empty `force`), never from optimistic `settings.mode`:
  - `.noVPN`: Confirmed-down vpn or `.direct` policy — folds vpn bytes into reception; single-path labels.
  - `.vpnOnly`: `.full` policy with vpn up — hides direct series; reception/upload/totals show vpn figures only.
  - `.split`: Any other known policy with vpn up, or any unknown vpn/policy state — shows separate vpn and direct series.
- **`wan*` trap in «Только VPN»**: `UsageWindow.displayed` copies the vpn sums into `wanRx`/`wanTx`, so in `.vpnOnly` `wan*` means the displayed total, not provider bytes. Do not read them as provider traffic in that mode.
- **Display only, data untouched**: modes change what is drawn, never what is collected. Folding vpn bytes into reception in `.noVPN` happens at render time; `RatePoint`, `vnstat` and helper commands are unchanged, and switching back restores the split, past days included.
- **Custom approach, not a bug**: The charts treat the provider interface as the total and the vpn as a subset of it, not as two independent totals that should be added together. «Напрямую» is the remainder `max(0, provider − vpn)`. After the user disables the vpn interface (or the policy is «Без VPN»), vnstat may still contain historic vpn counters; `.noVPN` folds those bytes into the single reception series at draw time (`UsageReport.SeriesItem.displayed`, `UsageWindow.displayed`, `RatePoint.displayedDirectDown`: reception = remainder + vpn), labeled «Трафик» on the usage chart and «Приём» on the speed chart. «Всего» stays the provider total, which already includes the vpn, so this is not provider + vpn. While the live path is `wan` or `direct`, `sampleStats` also skips current vpn interface deltas (`directMode`). The fold is a deliberate display choice so a disabled vpn is shown as one path without dropping earlier vpn traffic and without counting it twice; collected counters stay unchanged, and switching the mode back restores the split, past days included.
- **Labels follow the mode (`SpeedFilter.title(for:)`, `receptionTitle(for:)`)**: in `.noVPN` the direct series is «Приём» (speed) and «Трафик» (usage); «(оценка)» and the «"Напрямую" = …» note appear only in `.split`. «Скорость» is the card title only, never a series, segment or legend name.
- **Filter fallback (`SpeedFilterSelection`)**: when the chosen segment disappears with a mode change, the nearest allowed segment is shown; the user's choice is restored when the segment returns, unless the user picked another segment meanwhile.
- **Timing**: the mode switches only after the next confirmed status poll, so after a policy change or vpn stop the charts may keep the old layout for a few seconds.
- **Per-device rates & usage (Qualcomm & MediaTek, `flow_offloading`-aware, client perspective)**:
  - **Unified engine, fast lock & RAM fallback**: `stats`, `client-rates`, `probe` (`cron_ram` every 20 s + 300 s flash flush), and `client-usage` (including «Обновить») all share `usage_run_tick` in `pilot.sh`, serialized under a single `flock` lock (`/tmp/pilot-usage.lock`, `mkdir` fallback if `flock` is unavailable). `stats` and `client-rates` wait at most **0.5 s** on the lock; on contention they return the previous RAM snapshot (`dev_cached=1`, `dev_rate=`, `cached: true`) with fresh WAN/vpn interface counters, without touching `acc_wan`/`acc_cli` (`TelemetryCoordinator` preserves prior live rates and keeps `previousClientStats` unadvanced). Live RAM accumulators live in `/tmp/pilot-usage-ram`; persistent ledgers flush to `/etc/vpnsplit/client-usage/` at most once per **60 s** (`client-usage <mac> force`) or **300 s** (`probe` cron). Calling `client-usage` without `force` or `cron` reads RAM + ledgers with zero flash writes, and `schema.ver=2` is never rewritten once `2`.
  - **CPU & tick latency budget (Xiaomi AX6000, OpenWrt 25.12, `mt7915e`)**:
    - `usage_detect_platform` results cache for **60 s** (`/tmp/pilot-usage-plat.cache`).
    - `nft list flowtables` and `netdev pilot_usage` table/chain/rule synchronization run **only in `usage` mode** and at most once per **300 s** (`/tmp/pilot-usage-nft-sync-at`), using a single `awk` pass instead of per-MAC `tr|grep` loops; counter dumps cache for **60 s** (`/tmp/pilot-usage-nft.cache`). `stats`, `client-rates`, and `cron_ram` read solely from cache (`0` `nft` invocations).
    - `conntrack -L` executes on every tick only when fallback tier is `ct` (throttled to **>= 20 s** on NSS/WED platforms when no client is in `ct`).
    - Measured `pilot.sh stats` latency on Xiaomi AX6000: **1.14–1.62 s** before optimization (`c68eeb0c`) → **0.48–0.52 s** warm steady state after optimization, restoring the **4 s** `stats` / `client-rates` SSH timeout budget (`~0.5 s` tick + max `0.5 s` lock wait).
  - **Read-only tiered counter selection** (reads router state only; never modifies `flow_offloading*`/`nf_conntrack_acct`, never reads PPE debugfs, and never adds rules to `inet fw4 forward`):
    1. **Wi‑Fi stations (`dump_wifi_stations`)**: discovers AP wireless interfaces dynamically via `/sys/class/net/br-lan/brif/*` (`wireless`/`phy80211`) plus `phy*-ap*`, `wlan*`, `ath*`, `ra[0-9]*`, `rax[0-9]*` (skipping client/STA `managed` interfaces via `iw dev <if> info`), sums stations across roaming APs (`+=`), emits `connected time` (`dev_wconn=`), and supports 64-bit `rx bytes64`/`tx bytes64`. Active whenever `ath11k`/`ath12k` `nss_offload` and MediaTek `wed_enable` are both off (never downgraded to `conntrack` merely by `tier_override=ct` for wired/netdev fallback, preserving honest `W` traffic under `flow_offloading=1`, `shortcut-fe`, or wired hardware offload). Scope: `all` («Весь трафик»).
    2. **Single-client wired LAN ports (`dump_wired_port_counters`)**: reads `/sys/class/net/<port>/statistics/{rx,tx}_bytes` for any non-Wi‑Fi bridge port with **exactly 1** non-local MAC in `brctl showmacs br-lan` (falling back to `bridge fdb show br br-lan`), unique across wired ports. Scope: `all` («Весь трафик»).
       - Idle FDB timeouts are preserved via `/etc/vpnsplit/client-usage/ports.tsv` (`port_if\tmac\tport_rx\tport_tx`): when a device temporarily ages out of FDB while no other MAC appears on that port, its port ownership/baseline is retained so zero traffic is lost on return; if another live MAC appears in FDB on that port, it immediately evicts the old idle MAC (`live_port_owner`), resets its baseline cleanly with 0 delta, and accumulates independently.
       - A second MAC appearing mid-day marks the port multi-MAC, clears `ports.tsv` ownership, and falls back seamlessly to `netdev` or `conntrack` with rate segment breaks (`TelemetryCoordinator`).
    3. **`netdev pilot_usage` hooks on flowtable LAN devices**: hardware offload (`flow_offloading_hw`, `flags offload`, `qca_nss_ecm`/`ecm`, `mtk_ppe`, `wed_enable`) is checked **before** `shortcut-fe`/`fast-classifier` (`_UD_HW_OFFLOAD` > `_UD_SFE`). Without hardware offload, `pilot_usage` attaches `ingress` (`ether saddr`) and `egress` (`ether daddr`) chains at `priority -160` (`< 0`, running before `nft` flowtable) on the LAN interfaces discovered from `nft list flowtables` in `usage` mode (excluding WAN/VLAN-on-WAN/PPPoE/vpn names and rebuilding chains when flowtable `devices` or `ifindex` changes). Preferred over `conntrack` under software offload and Qualcomm `shortcut-fe` / `fast-classifier` (`sfe_cm_sync_rule` syncs conntrack counters via `nf_ct_acct_add`, so `conntrack` stays a valid `internet`-scope fallback). Requires Linux kernel `>= 5.16` for `netdev egress`; if `< 5.16` or chain creation fails, `pilot_usage` cleans up and silently falls back to `conntrack` with zero stderr/log noise. Scope: `all` («Весь трафик»).
    4. **`conntrack` accounting tier**: default fallback tier under hardware flowtable (`flags offload`), Qualcomm NSS ECM (`qca_nss_ecm`/`ecm`), MediaTek PPE/WED (`mtk_ppe`/`wed_enable`), unsupported `netdev egress`, or WAN reconciliation escalation. Reads `conntrack -L -o id` (falling back to `/proc/net/nf_conntrack`) when `nf_conntrack_acct == 1`, resolves IPv4 + IPv6 via `ip neigh` + `dhcp.leases` + `/proc/net/arp`, excludes LAN↔LAN and router IPs (`ip -o addr show dev br-lan`), handles SNAT and DNAT/inbound direction (`reply_src`/`reply_dst`), retains short-lived/closed flows in a 120 s TTL cache (`/tmp/pilot-usage-ct` with `#ct` header so empty intervals don't trigger false cold starts), and filters MediaTek `~2^32` / above-link-speed single-flow outliers. Scope: `internet` («Только интернет»).
  - **WAN reconciliation, wraparound & hysteresis (`65%` / `75%`)**: All four engine modes (`stats`, `rates`, `usage`, `cron_ram`) sample `/proc/uptime` + `/proc/net/dev` inside the lock right beside client counters (`RouterService` uses a **4 s** `stats` / `client-rates` SSH budget). Across active windows (`1 <= dt <= 20` s, cumulative WAN payload `>= 2 MiB`), source switches, station/port resets, cached-`netdev` ticks, and lock-busy fallbacks are excluded from `acc_wan`/`acc_cli`. 32-bit `iw`/port wraparound uses a dynamic `dt`/link-speed window (up to 256 MiB) blocked whenever Wi‑Fi `connected time` drops so reconnects reset cleanly (`rate = 0`) instead of wrapping. If summed client deltas drop below `65%` of WAN payload for 2 consecutive windows, fallback tiers escalate to `conntrack` when available (`tier_override=ct`), and reset cleanly back (`tier_override=""`) after **3 consecutive windows >= 75%** (`65–74%` deadband holds `ct`). When still mismatched or `ct_acct=0`, `partial: true` (`«≈ неточно»`) surfaces with `accuracy_reason`. Dynamic speed footers (`ClientTrafficAccuracy.speedFooter(scope:source:)`) in `MobileDevices.swift` and `DesktopDevices.swift` reflect the active counter source and scope («Весь трафик» vs «Только интернет»).
  - **Known limitation (closed-app cron gaps)**: when the app is closed, only the 20 s `probe` cron (`cron_ram`) samples `conntrack`, so short connections that start and close between cron ticks are missed. WAN reconciliation skips coarse intervals (`dt > 20` s) so cron gaps are never misclassified as an offload failure.
  - **Client-perspective direction & v1→v2 migration**: AP `iw tx_bytes` / LAN port `statistics/tx_bytes` / `nft egress daddr` / `conntrack` reply-to-client map to client Download (`rx`), while AP `iw rx_bytes` / LAN port `statistics/rx_bytes` / `nft ingress saddr` / `conntrack` orig-from-client map to client Upload (`tx`). `v1→v2` swaps legacy `daily.tsv`/`monthly.tsv` rows once when `schema.ver != 2` (avoiding double-flips on `1e10ae8e` upgrades where `schema.ver == 2` already exists without `#v2` headers), rebases `snaps.tsv` with zero delta whenever `#v2` is absent on `snaps.tsv`, and writes `schema.ver=2` **only after** `snaps.tsv`, `ports.tsv`, `daily.tsv`, and `monthly.tsv` all carry `#v2` (without rewriting `schema.ver` when already `2`).
  - **31-day daily + 12-month scope-separated ledger & live refresh**: `/etc/vpnsplit/client-usage/daily.tsv` (up to 31 days) and `monthly.tsv` (up to 12 months) keep `all` (`day\tmac\trx\ttx`, `month\tmac\tip\trx\ttx`) and `internet` (`...\tinternet`) totals in strictly separate records alongside separate RAM accumulators so switching tiers on the same day never mixes full-LAN and internet-only bytes. Interactive refreshes from `DeviceUsageView` run via `RouterService.loadClientUsage(..., forceRefresh: true)` (`client-usage <mac> force`), while passive loads omit `force` and skip flash flushes.

### Device identity, local icons & limits
- Local-only fingerprinting (`DeviceIdentity`) combines mDNS, UPnP, DHCP option 60/55 (`40-pilot-vendor` hotplug + `clients-json`), and bundled `oui.txt`.
- `DeviceIconCache` fetches same-device UPnP icons validated by `IconURLPolicy` with an ephemeral `URLSession` (no cookies, credentials, or redirects) and streaming 256 KiB cap.
- Per-device limits (`DeviceLimits`, `ScheduleClock`, `DeviceLimitsEditor` toggle-and-preset speed/daily-limit/bedtime/schedule cards creating rules on the phone's clock with non-geographic clock-difference notice, `ctl-set`/`ctl-tick`) validate generated nftables rules via `nft -c -f /tmp/pilot_ctl_test.nft` before applying `/usr/share/nftables.d/ruleset-post/37-pilot-ctl.nft`. Read-only informational App Intents in `RouterIntents.swift` declare `supportedModes = .background` on iOS/macOS 26+.

---

## 8. UI & Navigation Architecture

### Platform navigation mapping

| Section / Tab | macOS (`ContentView.PageGroup` / `Page`) | iOS (`MobileRoot.MobileTab`) |
|---|---|---|
| Overview | `.overview`: `.status`, `.traffic` | `.overview` («Роутер»): `MobileOverview` (`.status`), `.traffic` |
| Internet & vpns | `.internet`: `.interfaces`, `.mode`, `.vpns`, `.rules`, `.dns`, `.lan` | `.internet` («Интернет»): `InternetRootView` → `.interfaces`, `.mode`, `.vpns`, `.rules`, `.dns`, `.lan` |
| Home network | `.home`: `.devices`, `.wifi` | `.network` («Сеть»): `NetworkHome` → `.devices`, `.wifi` |
| Router & settings | `.router`: `.system`, `.diagnostics`, `.journal` (+ separate `.connection`) | `.router` («Настройки»): `RouterHome` → `.system`, `.diagnostics`, `.journal`, `.connection` (disconnect) |

iOS deep-link routes (`MobileRoute`): `.page(Page)`, `.wifiBand(Int)`, `.wifiSettings(Int)`, `.devices(DeviceGroup)`, `.device(String)`, `.password`, `.leds`, `.rebootSchedule`, `.backup`.

iOS login (`RouterConnectSheet`) verifies the SSH host key before the password field. A matching key uses the green flood and checkmark. A different key uses the same flood in red with a cross, then «Показать SSH‑ключ» reveals the key on the device and the new key. «Сохранить» plays the green flood with «SSH ключ обновлён» and continues to the password. «Отмена» dismisses the sheet and asks whether to delete that router. A wrong password is shown on the password step; closing the sheet clears that failure so the router list does not open a second retry screen. Auto-connect waits for the SSH attempt itself and does not fail the session on a fixed 3-second UI timer.

### Command & Safe Apply alert state machine (`SafeApplyBanner.swift`)
- User commands and Safe Apply flow through `commandStatusAlerts(inSheet:deferConfirm:isClosing:onReadyToDismiss:)`, coordinated by `CommandAlertCoordinator` with an `alertScopes` stack (`RouterConnectSheet` also pushes/pops a scope while open) so modal sheets own dialogs while open and the window root owns them otherwise:
  - Native system `.alert` presents `.ask`, `.success`, `.error`, and `.failureReport`.
  - One compact modal `.sheet` (`CommandOverlaySheetHost`, stable `command-overlay` identity) presents `.progress`, `.confirm`, and `.routerWillRevert` with the shared 204 pt `AnimatedOrbView`. All transitions between `.progress`, `.confirm`, and `.routerWillRevert` stay in-sheet (`CommandAlertCoordinator.isInSheetContentTransition` skips `switchGap` for any overlay-to-overlay swap, and `isOverlayStillPresented` reuses an exiting overlay sheet if `.confirm` arrives during orb exit). Safe Apply uses `TimelineView` (1 s) for the countdown (iOS freezes `TimelineView` inside `.alert` messages). Cancel / primary actions use Liquid Glass (`cancelActionButtonStyle`, `primaryActionButtonStyle`).
  - `CommandStatusAlerts` enforces at most one active presentation at a time (`visibleAlert` is suppressed while `visibleOverlaySheet != nil`), and sheets (`InterfaceCreateView`, `InterfaceEditView`, `VPNEditView`) set `isClosing` and defer `dismiss()` to `onReadyToDismiss` until `CommandAlertCoordinator.dismissWaitDuration(...)` confirms any active `.alert`, overlay `.sheet`, or failure-report sheet has finished dismissing. `InterfaceCreateView` (`onSubmitCreate` / `onAfterDisappear`), `InterfaceEditView` (`onSaveAction`), `KeysView`, and `RulesView` (`pendingSheetAction`) hand off their apply actions via `.sheet(..., onDismiss:)` so root overlays run cleanly after sheet dismissal.
- **`CommandDialog.current(...)` priority order**:
  1. `.routerWillRevert` (`pending != nil && !connected` — confirmation disabled, «Понятно» only, informs that router will roll back on timer)
  2. `.progress` (`isBusy` — «Проверка» / «Выполняю…»)
  3. `.error` (when `pending != nil && stage == .error && lastError != nil`, so confirm/rollback errors are never shadowed)
  4. `.confirm` (`pending != nil && !isBusy` — live 1 s countdown, «Отменить» / «Продолжить»)
  5. `.ask` (`ask != nil` — «Отменить» / «Применить»)
  6. `.error` (`lastError != nil && !hasFailureReport`)
  7. `.success` (`lastSuccess != nil && pending == nil`)
- `CommandAlertCoordinator` enforces `switchGap = 550 ms`, `overlayExitSettleInterval = 250 ms` (when leaving `.progress` to a non-overlay alert or `nil`), and `minimumPresentDuration = 350 ms` across `.alert` and overlay-sheet transitions (except in-sheet overlay transitions), so UIKit never drops rapid alert/sheet swaps, and caps consecutive dropped-presentation retries at `maxDroppedRetries = 3` for critical states (`.ask`, `.confirm`, `.progress`, `.failureReport`). System dismissal never confirms or answers, and always clears any exiting progress overlay state (`exitingProgressDialog`). `lastAlertTransitionAt` is `@ObservationIgnored` so transition timestamps never trigger SwiftUI graph invalidation.

---

## 9. Where to Change X

| Area | Files & symbols |
|---|---|
| Internet check (targets, WAN detection, lock) | Helper: `wan_if_name`, `wan_ifstatus`, `user_dns_list`, `probe_wan`/`probe_wan_unlocked`, `acquire_probe_lock`, `run_probe`, `ensure_probe_cron`. App: `InternetState`, `isProbeFresh` in `Models.swift`. |
| VPN discovery & probe targets | Helper: `list_vpns`, `remember_vpn`, `valid_ifname`, `vpn_type`, `vpn_netdev`, `vpn_if_ipv4`, `vpn_dns`, `vpn_dns_candidates`, `run_probe`. App: `VPNStatus` (`alive`, `device`), `RouterStatus.parse`, `isValidVPNName`, `discoveredVPNIDs`, `vpn(named:)`, `vpnProbePending` in `Models.swift`; `RouterService.mergeHealth`. |
| Routing modes & failover | Helper: `set-mode`, `settings`, `full_on`/`full_off`, `probe` failover. App: `PathMode`, `settled(for:)`, `modeApply(for:)`, `named()` in `Models.swift`; `RouterService.setMode` / `modeArgument`; `ModeView.swift`. |
| Host key & trust | `SSHSessionPool.swift` (`HostKeyPin`, `HostKeyPinning`, `SingleShotAuth`), `Keychain.swift`, `RouterService.probeHostKey` / `admitHostKeyBeforeSession` / `adoptSameProfilePin` / `trustPresentedHostKey`, `ConnectView.swift`, `RouterSelectionView.swift`. |
| Alerts | `RouterService.noteProbeStreaks` / `updateLinkNote` / `deliverAlerts`, `LocalAlerts.swift`. |
| Charts & traffic accounting | `RouterService.sampleStats` (`RatePoint`, `chartSegment`), `ChartSeriesMode` & `UsageReport` & `UsageChartDomain` in `Models.swift`, `UsagePagerChart.swift` (`UsagePagerChart`, `UsagePagerMath`, `UsageScrollEdge.compute`), `ChartsView.swift`, `SpeedFilter.swift`, helper `stats` / `usage`. |
| Widget | `WidgetSnapshot.swift`, `RouterService.publishWidgetSnapshot`, `iOS/RouterPilotWidget/RouterPilotStatusWidget.swift` (shared with Mac via symlink). |
| UI copy (Russian, inline) | Card/path headlines in `Models.swift`; errors in `RouterService.swift` (`friendly`, `lastError`); view labels in `Views/`. Helper `stderr` reaches UI as error text. |
| Discovery & navigation | `RouterDiscovery.swift`, `RouterSelectionView.swift`, `ContentView.swift` (`Page`), `MobileRoot.swift` (`MobileTab`, `MobileRoute`). |
| Network interfaces & state file | `InterfaceStateFile.swift`, `InterfaceCache.swift`, `InterfaceEditWarningGuard.swift`, `InterfacesListView.swift` (`InterfaceKind.sectionTitle` grouping, toolbar Add button, responsive `ViewThatFits` action buttons, `onDismiss` handoff via `pendingCreateAction`/`pendingEditAction`), `InterfaceCreateView.swift` (`InterfaceCreatePreset` scenarios with auto-name/auto-zone and scenario-filtered `recommendedDevices`, `InterfaceCreateOptions` & `InterfaceCreateRule` LuCI discovery, Wi‑Fi SSID `displayTitle`, advanced device/alias toggle + collapsible OpenWrt `DisclosureGroup`, optional `amneziawg`/`wireguard`/`pptp`/`l2tp` gated by `iface-create-options`, `.commandStatusAlerts(inSheet: true, deferConfirm: isSaving || isClosing, isClosing:, onReadyToDismiss:, onAfterDisappear:)`, and AmneziaWG/WireGuard/PPPoE/PPTP/L2TP protocol support with inline `.conf` or saved key import skipping pre-apply backup), `InterfaceEditView.swift` (basic card + collapsible «Требования провайдера» and «Параметры OpenWrt» cards, `onSaveAction` handoff), `VPNEditView.swift`, `RouterService` (`loadInterfaceCreateOptions`, `loadInterfaces`, `createInterface`, `iface*`, `interfaceApplyWatch`), helper `iface-*`. |
| DNS & Port 53 intercept | `DNSView.swift`, `DNSSettings` in `Models.swift`, `RouterService.loadDNS`/`saveDNS`, helper `dns` / `set-dns` / `dns53_*`. |
| Safe Apply & command dialogs | `SafeApplyBanner.swift` (`ApplyRequest`, `CommandDialog`, `CommandOverlaySheetHost`, `SafeApplyConfirmContent`, `CommandAlertCoordinator`, `commandStatusAlerts`, deferred `DiagnosticReportSheet` after alert dismissal), `ThinkingOrbs/AnimatedOrbView.swift` (shared 204 pt orb for sign-in, «Выполняю…», and Safe Apply), `PlatformStyles.swift` (`primaryActionButtonStyle`, `cancelActionButtonStyle` equal `.regular` default sizing), `RouterService` (`askToApply`, `guarded`, `setPending`, `confirmPending` refusing `safe-confirm` until `interfaceApplyWatch` is `.ready` (`matchesSent` and `matchesNetifd`; a stale `isUp` is not enough) and then reloading `loadInterfaces()`, `revertPending`, `createInterface`, `createAmneziaWGInterface` arming `network`/`firewall` before `apply-key`, `interfaceApplyScript` emitting `ubus call service event` `config.change` for `network` and `firewall`, `commandDialog`), `InterfaceCreateView.swift` (dismisses on apply before root Safe Apply confirm), helper `safe-*` (`safe-arm` refuses when `/var/run/rpcd/snapshot-files` exists; `safe-rollback` triggers `config.change` events; `iface-live` reports live `netifd_present`/`netifd_up`/`netifd_device`; `iface-delete` removes named and anonymous `amneziawg_<if>`/`wireguard_<if>` peers). |
| Rules import | `RouteCatalog.swift` (phone downloads published lists from jsDelivr indexes of allow-domains and domain-list-community, plus the ipdeny aggregated index; splits plain names from IPv4 prefixes, expands `include:` recursively using value-type `IncludeState` with `minDepth` diamond handling, cycle guard, file/byte caps (`100` files / `8 MB`), incremental `onProgress`, `@attr` must-have and `@-attr` must-not filters, strict child include error reporting (`CatalogError.includeFailed`), strips `domain:` / `@attributes` / `#` comments, and still skips `keyword:` and `regexp:`. `installCatalogList` rejects an empty parse or child include failure before `safe-arm`), `RouteCatalogLabels.swift` (human titles), `RouteCatalogSheet.swift` (source, then letter, then list), `RulesView.swift` (`ZoneFileRow` shows name and subnet status separately and offers «Применить снова» through Safe Apply (`reapplyRouteList`, guarded by `isBusy` + `sessionID` with strict throwing reads of both `zone-lines` and `name-lines` so transient SSH errors abort cleanly without partial overwrites) when a part is not applied; Direct/VPN cards add a list and show one editable file; lines open by subnet or site group; router exceptions stay manual entries; `DnsmasqDisabledBanner` & `RulesInactiveBadge` mark domain rules inactive when `domainRulesDisabled` / `dnsmasqSupportsNftset == false` while keeping IP/CIDR rules active; mode banner uses `RouterStatus.rulesModeDisplay(for:)` so loaded status with empty `force` and `full=0` shows «Автоматически», nil status shows loading, and corrupt `force` shows unknown while keeping `routingPolicy` unchanged for charts), `RouterService.applyDomains` (`zone_file:` and `name_file:` metadata only), `RouterService.safeApplyRulesSummary` (Safe Apply description sums `RouteListFile.merge` list counts plus manual entries). `RulesImporter.swift` provides the HTTPS/SSRF-safe rule parser and diff helper. |
| Router packages | `PackagesView` on the router settings tab (`Page.packages` in `PageGroup.router` and `MobileTab.router`, not inside System or Internet), `PackagesCard` (installed and not-installed offers), `RouterService.loadPackages` / `installPackages`, helper `pkg-status` / `pkg-add`. |
| AWG key onboarding | `KeysView.swift` (`ImportMode.store` vs `.apply`, `ConfirmDeleteAssignedKeySheet` allowing unassigned/spare/active config deletion with slot detach or replacement), UTF-8 BOM / UTF-16 `.conf` decoding (`AWGConfig.decodeText`), `RouterService.saveKeyOnly` (file-only; success copy points to `useKey` / →), `applyKey`/`useKey` (skipping `export-key` backup on new/empty slots; helper rolls back new sections on failure), `deleteKey(_:replacement:)`, `noteVPNResult`. |
| Per-device rates, usage & icons | `DeviceRate`/`ClientRatesResponse`/`ClientUsageResponse`/`DeviceUsageSeries` (zero-filled contiguous daily/monthly buckets & stable calendar row IDs)/`DeviceUsageDirection` in `Models.swift`, `DeviceTrafficView.swift` (Overview-style speed), `DeviceUsageView.swift` (`Equatable`, `(deviceID, mac)`-isolated adapter over shared `UsagePagerChart` + direction dropdown menu), `MobileDevices.swift` (`ScrollView` + `.pagePadding()` `DeviceScreen` so `ScreenEdgeSlide` reaches both screen edges), `ClientsJSON.swift`, `IconURLPolicy.swift`, `DeviceIconCache.swift`, `DeviceIconView.swift`, `RouterService` (`loadClientUsage`, `ClientUsageLoadState`), helper `client-rates` / `client-usage` / `clients-json` / `set-vendor-hook`, `docs/DEVICE_ICONS_SPEC.md`. |
| Error journal & diagnostics | `ErrorJournal.swift`, `DiagnosticReport.swift`, `JournalView.swift`, `DiagnosticReportSheet.swift`, `DiagnosticsView.swift`, `RouterService.errorJournal` / `generateDiagnosticReport`. |
| Encrypted backups | `BackupCrypto.swift`, `SystemView.swift`, `RouterService.downloadBackup`, `scripts/decrypt-backup.py`, helper `backup`. |

---

## 10. Testing & Build Architecture

All automated tests run completely offline without a live router or VM.

### Swift XCTest suite (`swift test`, 31 files in `Tests/RouterPilotKitTests/`)
- `DemoModeTests.swift`: Router address validation (`10.1.1.300` trigger vs invalid IPv4 rejection), `10.1.1.300` + `Trevor` login & wrong-password rejection, zero-network / Keychain / `UserDefaults` / real-profile isolation, 6-month pre-populated router & per-device traffic history with live counter growth, and end-to-end in-memory mutations (VPNs, configs, modes, interfaces, Wi-Fi + Safe Apply rollback + air scan, rules, DNS, LEDs, reboot schedule, diagnostics, simulated reboot, backup, journal).
- `AddressPrivacyTests.swift`: Hide-addresses persistence, copy blocking, and tap-to-reveal timing.
- `AppDesignThemeTests.swift`: Theme titles, ambient-glass flags, Manrope binding, and stored-value fallback.
- `AppIntentsTests.swift`: Safe informational shortcuts, `RebootRouterIntent.authenticationPolicy == .requiresLocalDeviceAuthentication`, awaited reboot command execution and error propagation.
- `DevicePresenceTests.swift`: `DevicePresenceTracker` baseline, join/leave debounce (3 polls), rename, IP change, flapping, muted MACs, router-scope isolation, and `RouterService` integration.
- `TransportAndSecurityTests.swift`: `SSHClient` lane allowlist/quoting/retry guards, `SSHSessionPool` timeout handling, `ErrorSanitizer` + `DiagnosticReport`/activity/connection redaction, `RulesImporter` SSRF/userinfo blocking, `WidgetSnapshotStore` file protection & `UserDefaults` deduplication.
- `ModelRegressionTests.swift`: `RouterStatus.parse`, vpn validation, `AWGConfig` & Curve25519, schedules/timezones, `UsageReport`, `WidgetSnapshot`, `Keychain.legacyURL`, `HostKeyPin`, `parseDefaultGateway`.
- `InterfacesAndNavigationTests.swift`: `iface-list` JSON decoding, fallbacks, operational/vpn states, fingerprint-keyed `InterfaceCache`, coalesced `loadInterfaces`, `Page`/`MobileTab` mapping.
- `ChartsAndOverviewTests.swift`: `RatePoint`, `SpeedFilter`, `UsageReport` windows/modes, monotonic uptime segments, per-device rate deltas, overview card visibility.
- `InterfaceAndVPNEditTests.swift`: `InterfaceEditView` validations, `VPNEditView` Curve25519 derivation & AWG config building, terminology checks.
- `RulesImportAndDNSTests.swift`: HTTPS-only/capped rules import, sanitization, Merge/Replace diffs, JSON string and hostname/domain/ip lists, unrecognized-format errors, reverse-DNS zone rejection (`in-addr.arpa`, `ip6.arpa`), DHCP navigation, DNS Port 53 redirect, reload/badge rules.
- `SessionRegressionTests.swift`: `RouterService` integration tests via `commandRunner`, `probeHostKeyRunner`, `dropHostSessions`, `LocalAlerts.onPost`, and `Keychain.secItem*Override` (setMode, host-switch isolation, host-key trust, explicit disconnect/auto-reconnect, Safe Apply, error sanitization, diagnostic reports).
- `KeychainSessionCacheTests.swift`: macOS single-store Data Protection probe, UI-less lossless migration (`kSecUseAuthenticationUIFail`), and zero-growth Keychain access counts across refreshes, UI redraws, and error sanitization.
- `BackupCryptoTests.swift`: `.rpbackup` AES-256-GCM / PBKDF2 roundtrip, tamper/wrong-password rejection, and `scripts/decrypt-backup.py` interop.
- `CommandDialogFlowTests.swift`: `CommandDialog` priority order, `CommandAlertCoordinator` timing/retries, and sheet-to-root deferral.
- `DeviceIconTests.swift`: `IconURLPolicy` same-device literal-IP checks, `IconImageBytes` PNG/JPEG bounds, `ClientsJSON` parsing.
- `InterfaceStaleDataTests.swift`: Prevents stale/partial status from synthesizing fake interfaces, merging `wan`/`wan6`, marking unknown as up, or leaking dnsmasq forwards into interface DNS.
- `InterfaceStateFileTests.swift`: `/tmp/pilot-ifaces` parsing, single-port rewrite isolation, SSH-session-port guard, `ubus` `config.change` apply script, live `netifd` verification (`netifd_present`/`netifd_up`/`netifd_device`), `confirmPending` blocked until sent fields match live netifd, `createInterface` reload, AWG Safe Apply ordering, and 90 s timeout.
- `RoutingAndMigrationTests.swift`: Legacy `awg0`/`awg1` migration banner formatting/dismissal and neutral routing copy.
- `ConcurrencyAndCacheTests.swift`, `KeychainSessionCacheTests.swift`, `TelemetryCoordinatorTests.swift`, `SwiftTestingModernSuite.swift`: Concurrency/cache isolation, Keychain host-key pinning, telemetry rate math, and Swift Testing checks.
- `InterfaceEditWarningGuardTests.swift`: Dangerous manual edit/create warnings and zero-false-alarm checks.
- `LocalizationTests.swift`: English/Russian localization resolution, Info.plist/xcstrings validation, and source-key completeness against `Localizable.xcstrings`.
- `RouteCatalogTests.swift`, `UIStateRegressionTests.swift`: Catalog index parsing/labels, package report parsing, VPN presence/mode states, and `PathCheck` presentation.
- `XrayModelTests.swift`, `XrayParameterGuardTests.swift`, `XraySecurityTests.swift`, `XraySubscriptionTests.swift`: Xray status/health, `/30` parameter audit, Keychain/sanitization, and subscription parsing/User-Agent validation.
- `WiFiRadioSettingsTests.swift`: Wi‑Fi UCI parsing, DFS channel visibility, channel/width compatibility, MAC/country validation, and `set-wifi` stdin body.

### Offline Python helper suites
- **`Tests/helper_regressions.py --work-dir <tmp> [--source-root .]`**: Extracts `RouterHelperScript.text`, rewrites router paths (including `/etc/sysupgrade.conf`) into a temporary fixture directory, runs `/bin/sh -n` syntax validation, and places a Python mock binary on `PATH` for 16 commands (`uci`, `nft`, `ip`, `ifup`, `ifdown`, `sleep`, `awg`, `logger`, `date`, `sysupgrade`, `ifstatus`, `ping`, `pidof`, `ps`, `iw`, `fw4`) plus `/etc/init.d` stubs (`cron`, `system`, `dnsmasq`, `network`). Driven by fixture files and env vars; logs every call to `commands.jsonl`.
- **`Tests/test_routing_modes.py`**: Extracts `RouterHelperScript.text` with rewritten routing/nft/ctl paths and mock `nft`/`sleep` binaries to verify `set-mode` transactions/rollback, direct-bypass and `DeviceLimits` invariance, `ctl-set` `nft -c -f` dry-run validation, legacy `awg0`/`awg1` force migration, and `auto` failover to `direct`.

### GitHub Actions
`.github/workflows/ci.yml` is the check that appears on a pull request. The helper job runs both Python suites on `ubuntu-latest`. The Swift job runs `swift build` and `swift test` on the GitHub-hosted `xcode-27` image (macOS 27, Xcode 27). A new push to the same ref cancels the previous run.

### Release packaging
- `scripts/build-app.sh`: Builds release binary (`swift build -c release`), bundles `RouterPilot_RouterPilotKit.bundle`, `AppIcon.icns`, and `container-migration.plist` into `dist/RouterPilot.app`, builds and embeds `Mac/RouterPilotWidget` (`RouterPilotWidget.appex`) via `xcodebuild`, and codesigns both app and widget with `$RP_SIGN_IDENTITY` (or ad-hoc `-` with a warning when unset) using `Resources/RouterPilot.entitlements`.
- Manual hardware / OpenWrt QEMU VM verification is documented in `docs/ACCEPTANCE_MATRIX_PR4.md`.
