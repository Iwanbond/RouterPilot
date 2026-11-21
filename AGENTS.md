# AGENTS.md — RouterPilot

## Git rules (strict)
- Work only in the branch named in the task. Never commit to, merge into, rebase or force-push `main`.
- Never change the default branch, repo visibility or permissions.
- Do not resolve merge conflicts on your own — stop and report.
- One commit per task item, clear message. No force-push, no history rewrite.
- Everything pushed to GitHub is in English only: commit messages, branch names, PR titles and descriptions, PR and review comments, code comments, and new repo docs. Commit format: `type(scope): summary (#N)`, where type is `fix`, `feat`, `refactor`, `test`, `docs` or `chore` and `#N` is the issue. Only user-facing UI strings stay in Russian.
- Before every push, check `git log <base>..HEAD` for non-English or off-format messages and fix them before pushing — once pushed, they are not rewritten.
- Before every push, scan the diff for secrets (passwords, keys, tokens, real configs). Never commit them.

## Workflow
- Read "Project structure & architecture" below first and go straight to the right file instead of searching.
- Use subagents for independent items.
- Do exactly what the task says. No scope creep — note extra findings in the report instead.
- Finish with `swift build`, `swift test`, `python3 Tests/helper_regressions.py --work-dir <tmp>`, `python3 Tests/test_routing_modes.py` — all green.
- Never weaken, skip or delete assertions to make tests pass. If a test fails for a real reason, fix the code.
- Write unit tests only. Do not test on a live router or the test VM — the owner does that.
- Keep this file current. If the project changes — architecture, data flow, helper subcommands, folder layout, ownership of a module, or product rules — update the matching section of `AGENTS.md` in the same commit. You may edit this file for that; do not leave it stale.
- Report: per item — commit SHA, tests added, anything left undone.

## Product rules
- No hardcoded internet-check targets (IPs, public DNS). Use the router's own config: WAN gateway, ISP DNS, user-set DNS. If nothing is available, report `unknown`, never invent an address.
- Unknown is not down. Stale or missing data must show as unknown, never as a false failure or a false recovery.
- Tunnel names are dynamic (any valid name), never hardcode `awg0`/`awg1`. Validate names with `^[A-Za-z0-9_.-]{1,15}$`, reject a leading `-`, and quote every shell substitution. OpenWrt `ifup`/`ifdown` read a leading dash as their own flag (`-a` touches every interface). Tunnels are identified by UCI configuration (proto `amneziawg|wireguard|openvpn|wg|tun`, peer, private_key) and kernel characteristics (`awg show`, `wg show`, `tun_flags`), supporting names without digits (`awg`) or custom names (`antizapret`).
- External watchdog dependencies (/etc/init.d/vpnfailover, /etc/vpnsplit/failover.sh) are completely removed. Routing is managed directly: `set-mode` applies routing policies immediately, and `probe` handles health and automatic failover to provider (`direct`) when all tunnels are stopped or inactive. The route, nftables rules and active state (`/tmp/vpnsplit.active`) are the sources of truth for the active connection. In `auto` (split routing), default route via WAN is normal for non-VPN domains and does not conflict with active split tunnels.
- Three independent concepts must remain separate: provider internet reachability, VPN tunnel reachability, and tunnel usage by routing. VPN status changes must not trigger internet outage/recovery alerts.
- Unified terminology: use «туннель» instead of «VPN» across UI copy, headlines, statuses and notifications («Туннель работает», «Туннель отключён», «Туннель не отвечает», «Всё через туннель», «Без туннеля»). Active routing tag («активен») is only shown when the selected tunnel is alive; an unresponsive tunnel shows «не отвечает», avoiding false active states.
- Never show or log passwords, keys or secrets (router, Wi-Fi, VPN, SSH) in UI, logs or tests.
- UI wording: neutral, no geographic references («Через провайдера», «Через туннель», «Прямой доступ»).
- DNS screen: keep the owner's labels («DNS-серверы», «Провайдерские / Локальные DNS», «Резолверы через туннель», «Перехват DNS-запросов (Port 53 redirect)»); do not rename UI text on this screen without the owner's approval. Issue #30 is about how the components are laid out, not wording. The badge says «сейчас: раздельно» only while a tunnel is up and the router mode is the split mode; otherwise it says everything goes through the provider, or that the path is unknown. The screen reloads the lists from the router on every visit, after Apply, and after Safe Apply confirm or rollback. A cached list is replaced unless the user has unsaved edits.
- Router card: a tunnel address is «Адрес в туннеле», one prefix form. «Внешний» names the router check and its age. The tunnel block and the Internet mode switcher stay only while a tunnel interface is up, including one that is up and not answering. When none exists or every tunnel is down, the card shows the provider path and a link to the mode screen. A reading that does not say is «неизвестно», not «туннель отключён».
- User commands and Safe Apply use the system centered alert on the window root (`commandStatusAlerts`), not a custom bottom card. Confirmation is «Отменить» (rollback) and «Продолжить» (keep). Closing the alert does not confirm. Without a session the alert says the router will roll back on its own timer, and confirm is not sent. A second command is refused while one is running. Background health polls do not open a dialog.
- Interface edit: the port that carries the current SSH session cannot be edited. Apply does not send, and the editor says so. Any other port shows «Выполняю…» for 3–5 seconds, then that dialog closes and the port shows a spinner in the list. That port cannot be opened again while the spinner is up. The spinner becomes «Готово» only when the live port matches what was sent. If it does not match within the 90-second Safe Apply window, the spinner becomes «Не удалось дождаться интерфейса» and Safe Apply rolls back on its existing timer. The progress dialog does not wait for network reload. A dropped SSH session is not success. `/tmp/pilot-ifaces` is rewritten for that one port only, and only when the file and the live port differ.
- PR descriptions in English (see Git rules): bug → fix → expected result → test.

## UI work (screens, navigation, layout)
- Change an existing app, not generate one. Never regenerate the whole UI or a whole view file from a chat prompt or a screenshot.
- Before changing UI, work in this order and stop if a later step would need something the earlier ones do not define:
  1. Screens and navigation: which screens and transitions are affected and what each screen is for.
  2. Data, states and actions: where the data comes from, which states it can be in, what the user can do.
  3. Layout: structure of the screen, built on the agreed requirements.
  4. Implementation: targeted edits in the existing views, then verify real navigation and every state.
- Keep fetching, interpretation and display separate. The UI reflects app state; it does not define it.
- Unknown, missing and confirmed failure are different states. Never collapse them in the UI.
- Do not invent data, status fields or routes to match a picture. Navigation must use real routes, not placeholder comments.
- Visual materials (mockups, screenshots, design files) are optional references. They do not define behaviour, data or navigation unless the task explicitly states agreed requirements.
- A visual task does not cover the helper, probes, SSH or Keychain. Change those only when the task names them. Agreed architectural changes are allowed; keep this file updated per Workflow.

## Project structure & architecture

RouterPilot is a SwiftUI app for macOS and iOS that manages an OpenWrt router over SSH. All router-side logic lives in one embedded BusyBox-ash helper. The app uploads it on every connect, calls its subcommands, and parses their `key=value` output.

### Top-level layout
| Path | What it is |
|---|---|
| `Package.swift` | SwiftPM, tools 6.4, macOS 14 / iOS 27. Targets: `RouterPilotSSH` (Citadel + swift-nio-ssh fork, NIO, DequeModule), `RouterPilotKit` (library product, resources `Sources/RouterPilotKit/Resources`), `RouterPilot` (macOS executable), test target `RouterPilotKitTests`. |
| `Sources/RouterPilot/RouterPilotApp.swift` | macOS app entry: `WindowGroup(id: "main")` with `ContentView` plus a `MenuBarExtra`. |
| `Sources/RouterPilotSSH/` | Transport layer: `SSHSessionPool.swift`, `Keychain.swift`. |
| `Sources/RouterPilotKit/` | Everything else: `Model/`, `SSH/SSHClient.swift`, `Discovery/`, `Views/`, `Resources/oui.txt`. |
| `iOS/RouterPilot.xcodeproj`, `iOS/RouterPilot/` | iOS app target (`RouterPilotApp.swift` → `ContentView`), Info.plist, entitlements. `iOS/build_number`. |
| `iOS/RouterPilotWidget/` | WidgetKit extension: `RouterPilotStatusWidget.swift`, `RouterPilotWidgetBundle.swift`. Reads `WidgetSnapshot` only, no SSH. |
| `Mac/RouterPilotWidget.xcodeproj`, `Mac/RouterPilotWidget/` | macOS widget extension. Its two `.swift` files are **symlinks** to the iOS widget sources. Edit the iOS ones. |
| `Resources/` | `AppIcon.icns`, `RouterPilot.entitlements` (App Group), `container-migration.plist`. Used by `build-app.sh`. |
| `scripts/build-app.sh` | `swift build -c release`, then assembles `dist/RouterPilot.app`, builds and embeds the Mac widget via xcodebuild, ad-hoc codesigns. |
| `scripts/decrypt-backup.py` | Standalone Python 3 CLI utility for decrypting `.rpbackup` archives using AES-256-GCM and PBKDF2 outside the app. |
| `scripts/make-oui.py` | Regenerates `Sources/RouterPilotKit/Resources/oui.txt`. |
| `scripts/make-icon.swift`, `scripts/export-device-art.swift` | Icon and device-art generators. |
| `Tests/RouterPilotKitTests/` | Swift XCTest suite (12 test files; see `Tests` below). |
| `Tests/helper_regressions.py`, `Tests/test_routing_modes.py` | Offline Python tests of the helper shell script. |
| `docs/` | `ACCEPTANCE_MATRIX_PR4.md` (reproducible acceptance matrix and OpenWrt QEMU VM stand verification, §7.7, §9), `DEVICE_ICONS_SPEC.md` (device icons and `clients-json` spec). |
| `README.md` | User-facing readme. PR notes go in PR descriptions, not here. |

### Source files: what each one owns
**RouterPilotSSH**
- `SSHSessionPool.swift`: `actor`-isolated in-process SSH client keyed by host, SHA256 password digest, and consolidated lane (`main`, `poll`, `stats`) so slow polls don't block stats while staying within Dropbear limits; a session channel per command. Drops stale pooled sessions on `NWPathMonitor` changes (`dropAndWait`, `drop(host:)`, `dropAll()`). Also owns host-key state: presented key, pinned key, user approval (`HostKeyPin`, `pinPresented`, `forgetHostKey`, `hasKnownHostKey`, dropbear-style fingerprints `pinnedHostKeyFingerprint` / `hostKeyFingerprint`), zero-touch router identity tracking (`setLastKnownHost`, `lastKnownHost`).
- `Keychain.swift`: Keychain storage for router passwords, interface credentials (PPPoE), pinned host keys and approval verdicts. `savePinnedHostKey` returns a Bool and keeps the old pin on failure. UserDefaults fallback is simulator-only. Has test overrides `secItem*Override`.

**RouterPilotKit/SSH**
- `SSHClient.swift`: nonisolated transport/retry wrapper over the pool with `@MainActor` `validateSession`/`commandRunner` hooks and read-only subcommand allowlists for `stats` and `poll` lanes. `run()` evicts stale sessions (`dropAndWait`) and retries transient failures once off the main actor; `helper(args…)` runs `PILOT_CLIENT=mac|ios sh /etc/vpnsplit/pilot.sh <args>` with each arg shell-quoted (`quote`), and `SSHResult` / `SSHError`.

**RouterPilotKit/Model**
- `RouterService.swift`: the `@Observable` app brain, one per app. It owns:
  - router selection and known hosts (`selectRouter`, `removeKnownHost`, `host` didSet resets the session);
  - router identity tracked by SHA256 host key fingerprint; `explicitlyDisconnected` state preventing unintended auto-reconnection upon discovery;
  - connect, which checks `/etc/vpnsplit/pilot.sh.ver` and uploads the helper over stdin only when missing or outdated;
  - host-key UI flow (`probeHostKey`, `trustPresentedHostKey`);
  - polling (`startPolling`, `pollHealth`, `refresh`, `mergeHealth`);
  - probe streaks and alerts (`noteProbeStreaks`, `updateLinkNote`, `deliverAlerts` → `LocalAlerts`);
  - live stats and charts (`sampleStats` → `rates`/`RatePoint`, `chartSegment`), `loadUsage`, `loadClientRates`;
  - network interface operations (`loadInterfaces`, `ifaceUp`, `ifaceDown`, `ifaceDelete`, `ifaceSet`, `readLiveInterface`, `takeInterfaceLiveCorrection`, `interfaceLiveCorrection`, `interfaceApplyWatch`, interface credentials). A port edit shows «Выполняю…» for 3–5 seconds, then a list spinner until the live port matches; the SSH-session port is not sent;
  - every mutating action (`setMode` + `modeArgument`, `applyKey`/`useKey`/`deleteKey`, `saveDNS`, `saveWiFi`, limits, blocks, leases, adblock, LEDs, reboot schedule, backup, diag);
  - safe-apply rollback (`askToApply`/`ApplyRequest`, `setPending`/`confirmPending`/`revertPending`, pending ID tracking, `CommandExecutionStage`, and `commandDialog`);
  - error journal & diagnostic reports (`errorJournal`, `ErrorJournalEvent`, `ActionFailure`, `buildDiagnosticReport`);
  - `RouterCache` and `publishWidgetSnapshot`.
- `Models.swift`: parsed router state and pure logic:
  - `InternetState`, `TunnelStatus` (alive = fresh handshake + answering probe), `HousePath`, `ModeApply` (incl. `.noTunnels`);
  - `InterfaceKind`, `ProtectionReason`, `InterfaceProtection`, `NetworkInterfaceInfo`;
  - `DeviceRate` (rx/tx rates, zero vs missing vs stale distinction), `DeviceRatePoint` (sparklines/history), `ClientRatesResponse`;
  - `CapabilityState` (`unknown`, `installed`, `notInstalled`) disentangling zapret/package installation capability from running process state;
  - `RouterStatus.parse(kv)`: tunnel discovery, `isValidTunnelName` `^[A-Za-z0-9_.-]{1,15}$` with no leading `-`, probe age/freshness, interfaces, legacy mode migration (`migratedFrom`);
  - `reading` (watchdog vs default route, via `named()`), `settled(for:)`, `modeApply(for:)`, card/path headlines;
  - also `DevicePath`, `PathMode` (`availableModes`), `PendingChange` with unique ID, and `CommandExecutionStage`.
- `RouterHelperScript.swift`: `static let text` holds the entire router helper (BusyBox ash). Also `path` `/etc/vpnsplit/pilot.sh` and `version` (FNV-1a of the text, invalidates `RouterCache`).
- `LocalAlerts.swift`: local notifications for internet/VPN loss and recovery. `consider(...)` state machine, 15-min de-dupe, quiet while the reading is cache/unknown. `HealthRefresh` lives here too. Test hooks are `onPost` and `resetTestingState`.
- `WidgetSnapshot.swift`: `WidgetSnapshot` (Codable glance: model, VPN headline, country, online devices, busiest Wi-Fi, `fromCache`) and `WidgetSnapshotStore` (App Group read/write).
- `RouterCache.swift`: last raw helper answers per router address, restored on launch. Dropped when the helper version changes. Wi-Fi keys are never cached.
- `InterfaceCache.swift`: network interfaces cached per router identity (SHA256 SSH host key fingerprint) to prevent data loss across transient disconnects and prevent cross-router data contamination.
- `InterfaceStateFile.swift`: parser and canonicalizer for `/tmp/pilot-ifaces` (`InterfaceStateRow`, `InterfaceStateFile`, `InterfaceLiveCorrection`, `InterfaceEditorSeed`, `InterfaceApplyMark`, `InterfaceApplyWatch`).
- `DeviceIdentity.swift`: `DeviceInfo` / `DeviceKind`, maker/model/picture from mDNS, UPnP, DHCP vendor and OUI. All local, no internet lookups. `dhcpOptionsFingerprint` and `upnpIconURL` come from `clients-json`.
- `ClientsJSON.swift`: parser for `clients-json`.
- `IconURLPolicy.swift`: accepts an icon URL only when it is `http` and the host is that device's literal address. `IconImageBytes` accepts only a bounded PNG or JPEG.
- `DeviceIconCache.swift`: ephemeral `URLSession` fetch (no cookies, no credentials, no redirects) with a byte cap while the body streams. `DeviceIconView.swift` shows the cached image or the existing SF Symbol.
- `DeviceLimits.swift`: per-device speed, daily time and schedule (`ctl-list` / `ctl-set`).
- `ScheduleClock.swift`: timezone semantics for schedules (phone wall-clock + IANA zone) and legacy-rule migration.
- `WiFiAir.swift`: parser for `wifi-air` (channels, utilisation, neighbours) and recommendations.
- `AWGConfig.swift`: AmneziaWG `.conf` parse/preserve. Same grammar as `parse_awg` in the helper. Curve25519 public key derivation (`derivePublicKey`).
- `ErrorJournal.swift`: structured error journal (`ErrorCategory`, `ErrorOutcome`, `ErrorJournalEvent`, `ActionFailure`) and strict security secret sanitizer (`ErrorSanitizer` masking passwords, tokens, hex keys, WG/AWG private keys, UCI options).
- `DiagnosticReport.swift`: diagnostic report generator and `DiagnosticReportDocument` file export conforming to `FileDocument`.
- `BackupCrypto.swift`: encrypted backup archive container format (`.rpbackup`: `RPBK01` magic, 16B salt, 12B nonce, AES-256-GCM ciphertext + 16B auth tag, PBKDF2-HMAC-SHA256 with 100,000 iterations). Encrypt and decrypt methods with password protection.
- `ExitCountry.swift`: exit-IP → country. The app calls a geo-IP service itself and caches per address.
- `AppBuildInfo.swift`: build/version info.

**RouterPilotKit/Discovery**
- `RouterDiscovery.swift`: LAN router discovery (TCP 22 probe only). On macOS the gateway comes from `/sbin/route -n get default` (`parseDefaultGateway`); otherwise it guesses the first address of each subnet.

**RouterPilotKit/Views** (Mac pages listed in the `Page` enum in `ContentView.swift`; iOS tabs in `MobileRoot.swift`)
- `ContentView.swift`: `Page` enum, the per-page loader (which `service.load*` each page calls), desktop sidebar root.
- `MobileRoot.swift`: phone/iPad tabs (`MobileTab`, `MobileRoute`). Maps the Mac pages onto 4 tabs.
- `StatusView`, `DesktopOverview`, `MobileOverview`, `OverviewSpeedCard`: router/tunnel cards (desktop and mobile overview) and isolated live speed sparkline card.
- `InterfacesListView`: network interfaces (WAN, LAN, tunnels, other). A port with a spinner cannot be opened; the spinner becomes «Готово» or «Не удалось дождаться интерфейса». `InterfaceEditView`: network interface editor. The SSH-session port explains that it cannot be changed and Apply does not send. `TunnelEditView`: AmneziaWG/WireGuard tunnel editor with auto-derived Curve25519 public key. `InternetRootView`: iOS Internet tab root.
- `ModeView`: routing modes. `RulesView`: split domains. `RulesImportSheet`: safe client-side rules import by HTTPS URL or text with diff calculation and Merge/Replace modes. `DNSView`: DNS + adblock. `KeysView`: AWG keys/tunnels. `ConfirmKeySheet`: confirmation sheet for applying or saving an AmneziaWG config.
- `DesktopDevices`, `MobileDevices`, `DeviceArt`, `DeviceLimitsEditor`, `DeviceTrafficView`: devices, limits, live traffic rates and sparklines.
- `WiFiView`, `WiFiAirView`: Wi-Fi. `LANView`: DHCP/leases. `SystemView`: system settings.
- `DiagnosticsView`: ping/trace/lookup/path, plus diagnostic report card. `JournalView`: router command log, activity log, error journal, and diagnostic report export sheet. `DiagnosticReportSheet`: native diagnostic report preview, native `ShareLink`, and `.fileExporter`.
- `ConnectView`: address/password/host-key screen. `RouterSelectionView`: saved/discovered routers, delete with confirmation.
- `ChartsView.swift`: `SpeedChart` (live VPN vs direct Mbit/s, `speedRow`, series split by `segment`, horizontal paging with `SpeedChartHeightInterpolator`), `LoadChart`, `UsageChart` (vnstat). `TrafficView.swift` just stacks these three. `SpeedFilter.swift`: chart filter.
- `SafeApplyBanner.swift`: `ApplyRequest`, `CommandDialog`, `SafeApplyBanner`, and `commandStatusAlerts` system alerts for ask, progress, result, and Safe Apply confirmation. The router still rolls back on its own timer.
- `MenuBarStatus`: macOS menu-bar item.
- Shared UI helpers: `Components`, `Fields`, `Glass`, `PlatformStyles`, `RouterArt`.

### Router helper (`RouterHelperScript.text` → `/etc/vpnsplit/pilot.sh`)
Read-only polls (not journaled): `status`, `health`, `probe`, `stats`, `devices`, `device-info`, `clients-json`, `client-rates`, `domains`, `dns`, `leases`, `settings`, `caps`, `usage`, `journal`, `keys`, `ctl-list`, `adblock`, `diag`, `wifi-air`, `wifi-scan`, `safe-status`, `cmdlog`, `iface-list`.

| Subcommand | Purpose |
|---|---|
| `client-rates` | Query per-device rx/tx traffic counters and computed rates (B/s) with delta timestamps, counter rollover protection, and zero vs missing distinction. |
| `iface-list`, `iface-up <name>`, `iface-down <name>`, `iface-delete <name>`, `iface-set <name>`, `iface-state`, `iface-live <name>` | Network interfaces: query list (JSON matching `NetworkInterfaceInfo`), up, down (anti-lockout protected), delete (anti-lockout and system protected), set (strict validation, secrets via stdin), read `/tmp/pilot-ifaces` or rewrite a single port's row (`iface-state`), and query live UCI/`ifstatus` state for one port (`iface-live`). |
| `health` | Fast local read, under 15 s: cron alive (restarts dead crond, `ensure_probe_cron`), state/force/full, default_dev, `zapret_installed`/`zapret`, tunnels + handshakes, cached probe file, legacy awg0/awg1 force migration (`migrated_from`). Never runs the probe itself. |
| `probe` | WAN probe through the WAN interface from config + per-tunnel probe through each tunnel's DNS. Writes `/tmp/pilot-probe`. Cron runs it 3×/min. |
| `status` | Full status: system info, `zapret_installed`/`zapret`, tunnels (endpoint, addr, handshake, rx/tx), per-tunnel ping, WAN probe (`probe_busy=1` when the lock is held), exit IP (cached `/tmp/pilot-exitip`), legacy awg0/awg1 force migration (`migrated_from`). |
| `stats` | Cheap counters for live charts (monotonic `uptime_s`, interfaces, CPU, mem, Wi-Fi leader). |
| `settings` / `caps` | Current mode/settings / hardware capabilities (`zapret_installed`), legacy awg0/awg1 force migration (`migrated_from`). |
| `set-mode <auto\|full\|<tunnel>\|wan\|direct>` | Routing policy. `full` installs `/etc/nftables.d/36-pilot-fullvpn.nft` and is refused when there are no tunnels. Pin goes to `/etc/vpnsplit/force`, active path to `/tmp/vpnsplit.active`. Automatic failover to provider (`direct`) when all tunnels are stopped. |
| `apply-key`, `keys`, `export-key <tunnel> <name>`, `delete-key`, `restart-tunnel` | AmneziaWG configs: uci `network.<if>`, saved configs in `/etc/vpnsplit/secrets`, uci backups in `/root/pilot-backups/`. |
| `dns`, `set-dns` | Resolvers in `/etc/vpnsplit/dns.conf`, regenerates `dns-mode.sh`, and manages Port 53 intercept (`redirect53`) via UCI firewall (`firewall.dnshijack`/`dnshijack6`) while removing legacy `/etc/nftables.d/34-pilot-dns53.nft`. |
| `domains`, `set-domains`, `set-bypass` | Split-tunnel domain lists. |
| `devices`, `device-info`, `clients-json`, `set-self-model`, `set-vendor-hook`, `set-name`, `set-alias`, `forget-device`, `set-block`, `migrate-block` | LAN devices, names (`device-names`), blocks (`35-pilot-block.nft`). `device-info` pipe stays nine fields. `clients-json` adds DHCP option 55 and a same-device icon URL. `set-vendor-hook` records option 60 and option 55. |
| `ctl-list`, `ctl-set`, `ctl-tick` (cron), `ctl-clear` | Per-device limits (`device-rules`, `/tmp/pilot-ctl`, `37-pilot-ctl.nft`). `ctl-set` performs dry-run validation with `nft -c -f /tmp/pilot_ctl_test.nft` before applying rules. |
| `leases`, `delete-lease`, `set-dhcp`, `set-upnp` | DHCP/UPnP. |
| `wifi-air`, `wifi-scan`, `set-wifi`, `restart-wifi` | Wi-Fi air, scan, SSID/key (key only via stdin). |
| `adblock`, `set-adblock` | Ad blocking. |
| `set-password`, `set-hostname`, `set-timezone`, `set-leds`, `set-reboot-schedule`, `reboot`, `backup`, `update-zapret` | System. |
| `usage` | vnstat totals. |
| `diag ping\|trace\|lookup\|path <host> [if]` | Diagnostics. The interface name is whitelisted. |
| `safe-arm`, `safe-timer`, `safe-confirm`, `safe-rollback`, `safe-status` | Snapshot + auto-rollback of risky config changes (`/tmp/pilot-safe`). |
| `cmdlog`, `cmdlog-clear` | Command journal `/tmp/pilot-cmdlog`. Secret-carrying commands log args as `(hidden)`. |

**Router files the helper owns**
- `/tmp`: `pilot-probe`, `pilot-probe.lock` (mkdir lock, stale after 30 s), `vpnsplit.active`, `pilot-exitip`, `pilot-cmdlog`, `pilot-ctl`, `pilot-safe/`, `pilot-mdns`, `pilot-devinfo`, `pilot-dhcp-vendor`, `pilot-wifi-*`, `pilot-ifaces`, `pilot-migrated-from`.
- `/etc/vpnsplit/`: `pilot.sh`, `force`, `dns.conf`, `dns-mode.sh`, `tunnel-routes.sh`, `zapret-lastresort.sh`, `secrets/`, `device-names`, `device-models`, `device-rules`, `blocked-ips`, `blocked-macs`, `timezones`.
- `/etc/nftables.d/35-pilot-block.nft`, `/etc/nftables.d/36-pilot-fullvpn.nft`, `/usr/share/nftables.d/ruleset-post/37-pilot-ctl.nft`.
- `/etc/hotplug.d/dhcp/40-pilot-vendor`.
- `/etc/crontabs/root` (lines tagged `# pilot-probe`, `# pilot-ctl`).
- `/root/pilot-backups/`.

### Data flow
1. Connect: `RouterService.connect` → `SSHSessionPool`, which checks the host-key pin (see `HostKeyPin`). The helper text is uploaded via stdin to `/etc/vpnsplit/pilot.sh`.
2. Router side: cron runs `pilot.sh probe` every 20 s, which writes `/tmp/pilot-probe`. `health` and `status` only read that file plus live counters.
3. App polls: `pollHealth` → `helper health`; `refresh` → `helper status`; `sampleStats` → `helper stats` (lane `stats`).
4. stdout is `key=value` lines → `RouterStatus.parse` / `StatsSample.parse` / other parsers in `Model/`.
5. `RouterService` state (`status`, `modeApply`, `rates`, `badInternet`/`badVPN`, `linkNote`) feeds SwiftUI views, `LocalAlerts.consider` (notifications) and `publishWidgetSnapshot` (App Group snapshot read by the widget extension).
6. Actions: `ssh.helper("set-…", args)`. Arguments are quoted by `SSHClient.quote`, and secrets go via stdin only.

### Where to change X
| Change | Go to |
|---|---|
| Internet check (targets, WAN detection, lock) | Helper: `wan_if_name`, `wan_ifstatus`, `user_dns_list`, `probe_wan`/`probe_wan_unlocked`, `acquire_probe_lock`, `run_probe`, `ensure_probe_cron`. App: `InternetState`, `isProbeFresh` in `Models.swift`. No hardcoded IPs/DNS for checks. |
| Tunnel discovery/list | Helper: `list_tunnels`, `remember_tunnel`, `valid_ifname`, `tunnel_dns`. App: `RouterStatus.parse`, `discoveredTunnelIDs`. |
| Tunnel probe targets | Helper: `tunnel_dns_candidates` (tunnel UCI DNS → peer DNS → saved `.conf` DNS → `dns.conf`; skips loopback/link-local/multicast and the router's own `network.*.ipaddr`). `run_probe` pings every present tunnel; idle tunnels (stale handshake) get 2 packets so the ping itself starts the handshake. |
| Routing modes | Helper: `set-mode`, `settings`, `full_on`/`full_off`. App: `PathMode`, `settled(for:)`, `modeApply(for:)`, `named()` in `Models.swift`; `RouterService.setMode` / `modeArgument`; `ModeView.swift`. |
| Host key / trust | `SSHSessionPool.swift` (`HostKeyPin`), `Keychain.swift`, `RouterService.probeHostKey` / `hostKeyGate` / `adoptSameProfilePin` / `trustPresentedHostKey`, `ConnectView.swift`, `RouterSelectionView.swift`. A reconnect checks the key before restoring a saved session. A different key warns and does not overwrite the pin. A new address is not a saved session unless the presented key is the pin already approved for this router. A host-key probe always finishes: match, new, changed, or timeout/unreachable. Cancelling a probe clears the in-flight flag so the next check is not a no-op. |
| Alerts | `RouterService.noteProbeStreaks` / `updateLinkNote` / `deliverAlerts`, `LocalAlerts.swift`. |
| Charts | Data: `RouterService.sampleStats` (`RatePoint`, `chartSegment`) is unchanged, including a zero tunnel rate while the active path is wan or direct. UI: `ChartsView.swift`, `SpeedFilter.swift`. `ChartSeriesMode.current` reads only the policy the latest status confirms (`full` and a non-empty force). `settings.mode` is optimistic and is not a chart input. An empty or missing force is unknown, so the charts stay split instead of inventing «Автоматически». Confirmed-down tunnel, or policy «Без туннеля» (`.direct`), draws «Без туннеля» — speed segments «Приём / Отдача / Все», legend «Приём», no «(оценка)» and no «Напрямую = …» note, tunnel bytes folded into reception and into the usage column «Трафик» at draw time. Policy «Всё через туннель» with the tunnel up draws «Только туннель»: no «Напрямую» series, and the «Все» headline, reception legend, upload line and usage «Всего» are the tunnel figures alone. Direct traffic is not added. Any other known policy with the tunnel up, and any unknown tunnel or policy, stays split («Туннель» and «Напрямую»). A filter segment that disappears switches to the nearest remaining one and the user's choice returns with the state. vnstat and `RatePoint` stay intact. The card title «Скорость» is not reused as a series name. |
| Tunnel traffic accounting | Tunnel bytes are always counted on the tunnel interface itself, never derived. History: helper `usage` returns `vnstat --json d 31` and `m 12`; `UsageReport` treats `awg*`/`wg*`/`tun*`/`tap*` and the tunnels from status as tunnels, and the provider as the physical WAN (`wan` or `providerInterface`, never a tunnel even when it is the default route). «Напрямую» is not measured: per period it is provider minus tunnel (`UsageReport.window`, clamped at zero). Live speed: helper `stats` reads the same interface counters from `/proc/net/dev`, falling back to `/sys/class/net/<if>/statistics`. In «Только туннель» `UsageWindow.displayed` copies the tunnel sums into `wanRx`/`wanTx`, so there `wan*` means the displayed total, not the provider; do not read them as provider bytes in that mode. The provider counts slightly more than the tunnel (encryption overhead and the router's own traffic); this is expected, not a chart error. |
| Widget | `WidgetSnapshot.swift` (data), `RouterService.publishWidgetSnapshot`, `iOS/RouterPilotWidget/RouterPilotStatusWidget.swift` (UI, shared with Mac via symlink). |
| UI strings (Russian, inline) | Card/path headlines in `Models.swift`; errors in `RouterService.swift` (`friendly`, `lastError`); everything else in the views. Helper stderr text reaches the UI as an error. |
| Discovery | `RouterDiscovery.swift`, `RouterSelectionView.swift`. |
| Pages/navigation | `ContentView.swift` (`Page`), `MobileRoot.swift`. |
| Network interfaces & state file | `InterfaceStateFile.swift`, `InterfaceCache.swift`, `InterfacesListView.swift`, `InterfaceEditView.swift`, `TunnelEditView.swift`, `RouterService` (`loadInterfaces`, `iface*`, `readLiveInterface`, `takeInterfaceLiveCorrection`, `interfaceApplyWatch`), helper (`iface-list`, `iface-up`, `iface-down`, `iface-delete`, `iface-set`, `iface-state`, `iface-live`). |
| DNS & Port 53 intercept | `DNSView.swift`, `DNSSettings` in `Models.swift`, `RouterService.loadDNS`/`saveDNS`, helper (`dns`, `set-dns`, `dns53_*`). |
| Safe Apply & command dialogs | `SafeApplyBanner.swift` (`ApplyRequest`, `CommandDialog`, `SafeApplyBanner`, `commandStatusAlerts`), `RouterService` (`askToApply`, `setPending`, `confirmPending`, `revertPending`, `commandDialog`), helper (`safe-arm`, `safe-timer`, `safe-confirm`, `safe-rollback`, `safe-status`). |
| Rules import | `RulesImportSheet.swift`, `RulesView.swift`, `RouterService.saveDomainLists`. |
| Per-device traffic rates | `DeviceRate`/`DeviceRatePoint`/`ClientRatesResponse` in `Models.swift`, `RouterService.loadClientRates`/`updateDeviceRates`, `DeviceTrafficView.swift`, helper (`client-rates`). |
| Device icons | `ClientsJSON.swift`, `IconURLPolicy.swift`, `DeviceIconCache.swift`, `DeviceIconView.swift`, helper (`clients-json`, `set-vendor-hook`), `docs/DEVICE_ICONS_SPEC.md`. |
| Error journal & diagnostics | `ErrorJournal.swift`, `DiagnosticReport.swift`, `JournalView.swift`, `DiagnosticReportSheet.swift`, `DiagnosticsView.swift`, `RouterService.errorJournal`/`buildDiagnosticReport`. |
| Encrypted backups | `BackupCrypto.swift`, `SystemView.swift`, `RouterService.downloadBackup`, `scripts/decrypt-backup.py`, helper (`backup`). |

### Tests
- `Tests/RouterPilotKitTests/ModelRegressionTests.swift`: pure parsing/logic. Covers `RouterStatus.parse`, tunnel names, `reading`/`settled`/`modeApply` (incl. no-tunnels), `parseDefaultGateway`, stats/usage parsing.
- `Tests/RouterPilotKitTests/InterfacesAndNavigationTests.swift`: interfaces JSON decoding & fallback generation, operational state and tunnel reachability differentiation, available actions per interface state, `Page.interfaces` and `MobileTab.internet` navigation properties.
- `Tests/RouterPilotKitTests/ChartsAndOverviewTests.swift`: `RatePoint` calculations, `SpeedFilter` modes, `UsageReport` 7-day/30-day/monthly windows and series, independent WAN internet state vs tunnel state, adaptive chart time axis stride and label boundaries.
- `Tests/RouterPilotKitTests/InterfaceAndTunnelEditTests.swift`: validations for `InterfaceEditView`, Curve25519 public key derivation and copy for `TunnelEditView`, absence of "VPN" in UI strings.
- `Tests/RouterPilotKitTests/RulesImportAndDNSTests.swift`: rules import (HTTPS-only, 1MB limit, 50k lines, 253 chars, comment stripping, sanitization, diff calculation), DHCP navigation mapping, DNS port 53 redirect, and unified terminology.
- `Tests/RouterPilotKitTests/SessionRegressionTests.swift`: `RouterService` behaviour with `commandRunner`/`probeHostKeyRunner`/`dropHostSessions` stubs. Covers setMode, alerts (`LocalAlerts.onPost`), host-key probe/pin (Keychain overrides), router selection/deletion, polling, zero-touch router identity tracking, explicit disconnect, auto-reconnection across app termination and foregrounding, Safe Apply confirmation/rollback actions, pending ID tracking, command execution states, error journal secret sanitization, failure dismissal without retry, and offline diagnostic report generation.
- `Tests/RouterPilotKitTests/BackupCryptoTests.swift`: AES-256-GCM / PBKDF2 encrypted backup archive roundtrip, wrong password rejection, corrupted header rejection, and Python CLI decryptor integration.
- `Tests/RouterPilotKitTests/CommandDialogFlowTests.swift`: single native `CommandDialog` state progression (`ask` → `progress` → `confirm`/`routerWillRevert` → `success`/`error`) without stacked alerts.
- `Tests/RouterPilotKitTests/DeviceIconTests.swift`: `IconURLPolicy` same-device HTTP literal-IP validation (IPv4/IPv6, no redirects) and `IconImageBytes` PNG/JPEG header and size bounds.
- `Tests/RouterPilotKitTests/InterfaceStaleDataTests.swift`: ensures stale/partial status never synthesizes fake interfaces, duplicates `wan6`, marks stale rows green, or exposes dnsmasq forwards as interface DNS.
- `Tests/RouterPilotKitTests/InterfaceStateFileTests.swift`: `/tmp/pilot-ifaces` parsing, per-port rewrite isolation, live correction seeds, and `InterfaceEditorSeed` field mapping.
- `Tests/RouterPilotKitTests/RoutingAndMigrationTests.swift`: legacy `awg0`/`awg1` migration banner formatting/dismissal persistence and neutral tunnel/routing wording.
- Run Swift tests: `swift test` (needs Xcode on the Mac).
- `Tests/helper_regressions.py --work-dir <tmp> [--source-root .]` (required arg): extracts `RouterHelperScript.text`, rewrites router paths into a temp fixture tree, and puts a Python mock on PATH for `uci nft ip ifup ifdown sleep awg logger date sysupgrade ifstatus ping pidof ps`. Mocks are driven by `uci.json`, `TEST_IFSTATUS`, `PING_OK`, `PING_SLEEP`, `PIDOF_ALIVE` and log calls to `commands.jsonl`. Runs `/bin/sh -n` first, then the subcommands.
- `Tests/test_routing_modes.py`: `set-mode` full/pin/rollback transactions, device direct bypass list and DeviceLimits invariance across mode switches, and `ctl-set` dry-run validation.
- `docs/ACCEPTANCE_MATRIX_PR4.md`: full PR4 acceptance matrix, automated test breakdown (Swift, helper, routing modes), OpenWrt QEMU VM testing guide, and hardware-only stand classification.
