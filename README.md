# RouterPilot

RouterPilot is a SwiftUI app for iOS and macOS that monitors and manages an OpenWrt router over SSH. The interface is in Russian.

It shows router status (load, firmware, vpn headline, exit country, online devices) and traffic charts (live rates, usage, and per-device Overview-style speed sparklines with dynamic source/scope captions distinguishing full-traffic Wi‑Fi/port/netdev counters from internet-only conntrack alongside interactive 7-day / 30-day / monthly usage bar charts stored separately by scope matching the main `UsageChart` UI with a direction dropdown filter). It switches routing modes: automatic split vpn, all traffic through a vpn, a pinned vpn, provider-only, or a direct path without a vpn. When no VPN is configured or raised, VPN-specific controls and blocks are hidden (including in Diagnostics site-path checks) and replaced with clear status explanations. Built-in probes monitor WAN and vpn reachability separately and automatically fall back to the provider path when unpinned vpns stop responding. The app manages network interfaces (LuCI-faithful toolbar creation and editing of WAN, LAN, Unmanaged, and vpn interfaces with router protocol/device/zone discovery, explicit `defaultroute='0'` and `MTU` priority `.conf` → form → `1280` for AmneziaWG/WireGuard, pre-apply firewall zone verification, incompatibility and dangerous-edit warnings before applying, Xray subscription VPNs—created as `proto=none` until a profile is applied, with `xray0` `/30` drift detection and a Safe Apply parameter-fix sheet, full subscription/config cleanup on delete while preserving router HWID—inline `.conf` or saved key selection when creating AmneziaWG/WireGuard vpns—showing `wireguard` only when reported by the router—PPTP and L2TP VPN creation and cards in the VPN tab (with uplink binding, MPPE-128 encryption, auto-GRE firewall rule, package checks, and error diagnostics), DHCP, DHCPv6, Static, PPPoE, and AmneziaWG/WireGuard settings with automatic protocol-switch field cleanup, full peer/zone cleanup on delete, anti-lockout checks, and Curve25519 public key derivation), saved vpn configs (with full deletion for unassigned, spare, or active configs after explicit confirmation and optional slot replacement), routing rules (direct, vpn, tracked imported rule files/lists persisted on the router for confirmed immediate one-tap removal via Safe Apply, chunked `< 1000`-char `dnsmasq` lines validated with `dnsmasq --test` and restart liveness checks, and editable router-level `direct-psn` exceptions covering domains, IPv4 addresses, and CIDR subnets with HTTPS URL, local file, JSON/text import ignoring JSON dump IPs by default and warning over 500 entries), DNS servers, Port 53 DNS intercept, and ad blocking. It also manages LAN devices (names, local device icons, per-device routing, toggle-and-preset speed/time/schedule limits created on the phone's clock), Wi‑Fi (radios, country, channel and width including optional DFS, live radio status, MAC filter, WMM, client isolation, management-frame protection, and 802.11r/k/v roaming, plus a channel scan), DHCP leases, scheduled reboot, LEDs, diagnostics, an error journal with secret-sanitized diagnostic report export, and a command journal. Risky changes use Safe Apply confirmation in a unified ThinkingOrb sheet with an automatic rollback timer on the router. Settings backups (`sysupgrade -b`) are saved as password-encrypted `.rpbackup` archives (AES-256-GCM / PBKDF2) and can be decrypted offline with `scripts/decrypt-backup.py`. Local notifications report internet or vpn loss/recovery and device join/leave events; there is no push service. The Mac app also has a menu-bar status window. A home-screen / desktop widget shows a snapshot the app already wrote; the widget does not open SSH.

## Architecture

For the full architecture narrative and data flows, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

| Target | Role |
| --- | --- |
| `RouterPilot` | macOS executable (`Sources/RouterPilot`). Window, menu bar, login-item note. Depends on the two libraries below. |
| `RouterPilotKit` | Shared SwiftUI screens and `RouterService`: polling, commands, parsing, on-disk cache, discovery of SSH on the LAN, local alerts, widget snapshot. |
| `RouterPilotSSH` | SSH sessions (Citadel / swift-nio-ssh), connection pool, Keychain password storage. |
| Widget extensions | `iOS/RouterPilotWidget` and `Mac/RouterPilotWidget`. Read the App Group snapshot only. |
| Helper script | BusyBox shell embedded in `RouterPilotKit`. The app uploads it on connect so the router runs the matching version. Status, settings, and changes go through its commands, and missing routing (`tunnel-routes.sh`, `route.sh`), DNS (`dns-mode.sh`), hotplug, nftables split-set (`direct4`/`vpn4`), device-bypass, and watchdog (`failover.sh`/`vpnfailover`) scripts are deployed on demand during explicit user actions without overwriting existing router files. If the router has older or custom routing scripts, the app shows a banner with «Обновить» (Update) and «Оставить мои» (Keep mine): «Обновить» replaces them with the current version through Safe Apply, automatically carrying over your bypass devices and vpn server addresses, and saves a copy of your previous scripts; «Оставить мои» keeps your scripts unchanged and hides the banner until they change. Installing, upgrading, or removing those scripts also updates `/etc/sysupgrade.conf`, so `/etc/vpnsplit/` and RouterPilot's `/etc/hotplug.d/iface/` scripts (including the bypass-device list) survive an OpenWrt firmware upgrade that keeps settings. Other lines in that file are left as they are. |

iOS is an Xcode app (`iOS/RouterPilot`) that links the same Swift package. It registers a background refresh that rechecks health.

```
SwiftUI views
    → RouterService (RouterPilotKit)
        → SSH client / session pool (RouterPilotSSH)
            → helper script on the OpenWrt router
    → parsed models, local cache, widget snapshot
        → widget extension (read only)
```

LAN discovery only checks whether TCP port 22 is open. It does not log in.

## Requirements

- macOS 15 or later for the Mac app (`Package.swift`).
- iOS 27 for the Xcode app and widget.
- Swift 6.4 toolchain. SwiftUI macros need a full Xcode install (release or beta). Command Line Tools alone are not enough. `scripts/build-app.sh` sets `DEVELOPER_DIR` to Xcode when it is unset.
- An OpenWrt router with SSH. The helper uses BusyBox `sh` and the usual OpenWrt tools (`uci`, `nft`, `sysupgrade`). Subnet routing lists work with standard `dnsmasq`; domain-based routing lists (`nftset=`) require `dnsmasq-full`, which the app checks proactively and can install on explicit user confirmation via Safe Apply (`opkg` or `apk`). If `dnsmasq-full` is removed or rolled back later, the router automatically stashes domain `nftset=` configs aside so `dnsmasq` stays running, keeps IP/subnet lists working, surfaces a reinstall banner in the app, and restores them automatically once `dnsmasq-full` returns. Site-name catalog lists that use `include:` are expanded on the phone (depth limit 10, cycle guard, `@attr` / `@-attr` filters) before they are saved. A list that parses empty is reported before Safe Apply is armed, and that error is shown once. Subnet marks live in the runtime `pilot_prefix` chain; after a firewall reload removes them, `probe` and `ctl-tick` restore the missing rules from `prefix-files/*.meta` without duplicating them. The list row shows names and subnets separately and offers «Применить снова» when a part is not applied.

## Build and run

```sh
swift build
```

Mac app bundle (release binary, resources, optional widget plugin):

```sh
export RP_SIGN_IDENTITY="Your Certificate Name"
scripts/build-app.sh
# dist/RouterPilot.app
```

To avoid macOS Keychain password prompts after every rebuild, create a self-signed Code Signing certificate once in **Keychain Access**:

1. Open **Keychain Access** → **Certificate Assistant** → **Create a Certificate…**.
2. Enter a name (for example `RouterPilot Local Signing`), set **Identity Type** to `Self Signed Root`, **Certificate Type** to `Code Signing`, and create it in your `login` keychain.
3. Export `RP_SIGN_IDENTITY` with that certificate name before running `scripts/build-app.sh` (both the app and widget extension are signed with it).

Without `RP_SIGN_IDENTITY`, `scripts/build-app.sh` falls back to an ad-hoc signature (`-`) and prints a warning; macOS treats each ad-hoc build as a new binary and re-prompts for Keychain access.

If the widget `xcodebuild` fails, the script still packages the app and prints a warning.

iOS simulator (Xcode):

```sh
xcodebuild -project iOS/RouterPilot.xcodeproj -scheme RouterPilot \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/ios build
```

Pick an installed simulator name if that one is missing.

## Tests

GitHub Actions (`.github/workflows/ci.yml`) runs helper and Swift tests on pull requests. Run all three suites locally before pushing:

```sh
swift test
python3 Tests/test_routing_modes.py
python3 Tests/helper_regressions.py --work-dir "$(mktemp -d)"
```

`swift test` covers model and session parsing in `RouterPilotKit`. The Python tests run the helper offline with fake router commands. They do not connect to a router.

Before a pull request, run all three test suites.

For end-to-end acceptance, reproducible OpenWrt VM setup instructions, and the verified acceptance matrix, see [docs/ACCEPTANCE_MATRIX_PR4.md](docs/ACCEPTANCE_MATRIX_PR4.md). Release notes are listed in [CHANGELOG.md](CHANGELOG.md).

## Project layout

- `Package.swift` — Swift package: libraries, Mac executable, tests.
- `Sources/RouterPilot/` — macOS app entry point.
- `Sources/RouterPilotKit/` — UI, models, router service, embedded helper, resources.
- `Sources/RouterPilotSSH/` — SSH transport and Keychain.
- `iOS/` — iPhone app and widget Xcode project.
- `Mac/` — macOS widget Xcode project, copied into the app by `scripts/build-app.sh`.
- `scripts/` — Mac app packaging (`build-app.sh`), `.rpbackup` offline decryptor (`decrypt-backup.py`), OUI database builder (`make-oui.py`), icon and device-art helpers.
- `Tests/` — Swift package tests and offline Python helper tests.
- `LICENSE` — GNU General Public License v3.0.
- `docs/` — architecture overview ([ARCHITECTURE.md](docs/ARCHITECTURE.md)), acceptance verification matrix ([ACCEPTANCE_MATRIX_PR4.md](docs/ACCEPTANCE_MATRIX_PR4.md)), device icons specification ([DEVICE_ICONS_SPEC.md](docs/DEVICE_ICONS_SPEC.md)), and third-party notices ([THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md)).
- `Resources/` — Mac entitlements, app icon, container-migration plist.

## Demo Mode

You can explore RouterPilot interactively without a physical router by entering address `10.1.1.300` and password `Trevor` on the connection screen. Demo Mode runs an isolated in-memory OpenWrt 25.12 emulator (GL.iNet Flint 2 / GL-MT6000) with two Wi-Fi bands, wired and wireless home devices, 6 months of pre-populated traffic history, live-updating speed and load charts, and full in-memory mutations (VPNs, modes, interfaces, Wi-Fi, rules, DNS, diagnostics, simulated reboot, and backup) without making any network requests or writing anything to Keychain, `UserDefaults`, or real router profiles.

## Settings

App-level display preferences are persisted locally across launches and available in **Настройки → Отображение** on iOS, in **Система → Приложение** on both platforms, and in the **Вид** menu on macOS:

- **Единицы скорости (Speed units)** — switches live throughput readouts and charts between Mbit/s and MB/s.
- **Скрывать адреса (Hide addresses)** — off by default. When enabled, sensitive network addresses (device IP/MAC, external/WAN IP, gateway, DNS servers, router host, and VPN endpoints/addresses) stay in place but are masked with an iMessage-style invisible-ink effect for safe screenshots and screen sharing (falling back to a static blur/fill when **Reduce Motion** is enabled). Tapping a hidden field temporarily reveals it for a few seconds before hiding it again. While the toggle is on, text selection and the «Скопировать» context menu are disabled for masked values.
- **Оформление (Appearance)** — five themes: Стандартный, Кобальт, Изумруд, Индиго, and Графит. The four ambient themes use Liquid Glass surfaces and the bundled Manrope typeface.

## Connection security

The app talks to the router over SSH on the local network first (discovered gateways, or a host you type). Passwords and per-interface PPPoE credentials are stored in the system Keychain (using the local Data Protection Keychain on macOS with legacy fallback) when saved, and are purged together with RouterCache when you delete a router profile, trust a presented host key (`trustPresentedHostKey`), or forget a host key. On the first connection you confirm the exact displayed SSH host key (silent background key changes before tapping Trust are rejected, pooled sessions for that host are dropped on trust, and live-session reconnect key changes surface as untrusted-key warnings rather than offline errors). Router identity is tracked by its SHA-256 host-key fingerprint for automatic reconnection. Widget snapshots are stored in the App Group container with `completeFileProtectionUntilFirstUserAuthentication`. Destructive Shortcuts actions (`RebootRouterIntent`) require local device authentication (Face ID / Touch ID / passcode), explicit confirmation, and await command delivery.

## License

RouterPilot is licensed under the [GNU General Public License v3.0](LICENSE). The author is the GitHub account [Iwanbond](https://github.com/Iwanbond).

Third-party materials that are not covered by this license are listed in [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md).
