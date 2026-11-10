# RouterPilot

RouterPilot is a SwiftUI app for iOS and macOS that monitors and manages an OpenWrt router over SSH. The interface is in Russian.

It shows router status (load, firmware, VPN headline, exit country, online devices) and traffic charts (live rates and usage). It switches routing modes: automatic split tunneling, all traffic through VPN, a pinned primary tunnel, provider-only, or a direct path with no VPN. A watchdog can fail over tunnels when the path is not pinned. The app manages saved VPN tunnel configs, per-domain bypass and force-tunnel lists, DNS and ad blocking, LAN devices (names, per-device routing and limits), Wi‑Fi (radios and a channel scan), DHCP leases, scheduled reboot, LEDs, diagnostics, and a command journal. It can download a full settings archive (`sysupgrade -b`). Local notifications report internet or VPN loss and recovery; there is no push service. The Mac app also has a menu-bar status window. A home-screen / desktop widget shows a snapshot the app already wrote; the widget does not open SSH.

## Architecture

| Target | Role |
| --- | --- |
| `RouterPilot` | macOS executable (`Sources/RouterPilot`). Window, menu bar, login-item note. Depends on the two libraries below. |
| `RouterPilotKit` | Shared SwiftUI screens and `RouterService`: polling, commands, parsing, on-disk cache, discovery of SSH on the LAN, local alerts, widget snapshot. |
| `RouterPilotSSH` | SSH sessions (Citadel / swift-nio-ssh), connection pool, Keychain password storage. |
| Widget extensions | `iOS/RouterPilotWidget` and `Mac/RouterPilotWidget`. Read the App Group snapshot only. |
| Helper script | BusyBox shell embedded in `RouterPilotKit`. The app uploads it on connect so the router runs the matching version. Status, settings, and changes go through its commands. |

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

- macOS 14 or later for the Mac app (`Package.swift`).
- iOS 27 for the Xcode app and widget.
- Swift 6.4 toolchain. SwiftUI macros need a full Xcode install (release or beta). Command Line Tools alone are not enough. `scripts/build-app.sh` sets `DEVELOPER_DIR` to Xcode when it is unset.
- An OpenWrt router with SSH. The helper uses BusyBox `sh` and the usual OpenWrt tools (`uci`, `nft`, `sysupgrade`).

## Build and run

```sh
swift build
```

Mac app bundle (release binary, resources, optional widget plugin, ad-hoc signature):

```sh
scripts/build-app.sh
# dist/RouterPilot.app
```

If the widget `xcodebuild` fails, the script still packages the app and prints a warning.

iOS simulator (Xcode):

```sh
xcodebuild -project iOS/RouterPilot.xcodeproj -scheme RouterPilot \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/ios build
```

Pick an installed simulator name if that one is missing.

## Tests

There is no CI. Run tests locally.

```sh
swift test
python3 Tests/test_routing_modes.py
python3 Tests/helper_regressions.py --work-dir "$(mktemp -d)"
```

`swift test` covers model and session parsing in `RouterPilotKit`. The Python tests run the helper offline with fake router commands. They do not connect to a router.

For end-to-end acceptance, reproducible OpenWrt VM setup instructions, and the verified acceptance matrix, see [docs/ACCEPTANCE_MATRIX_PR4.md](file:///Users/vanya/Documents/RouterPilot/docs/ACCEPTANCE_MATRIX_PR4.md).

## Project layout

- `Package.swift` — Swift package: libraries, Mac executable, tests.
- `Sources/RouterPilot/` — macOS app entry point.
- `Sources/RouterPilotKit/` — UI, models, router service, embedded helper, resources.
- `Sources/RouterPilotSSH/` — SSH transport and Keychain.
- `iOS/` — iPhone app and widget Xcode project.
- `Mac/` — macOS widget Xcode project, copied into the app by `scripts/build-app.sh`.
- `scripts/` — Mac app packaging, icon and device-art helpers.
- `Tests/` — Swift package tests and offline Python helper tests.
- `Resources/` — Mac entitlements, app icon, container-migration plist.

## Connection security

The app talks to the router over SSH on the local network first (discovered gateways, or a host you type). The password is stored in the system Keychain when you choose to remember it. On the first connection you confirm the SSH host key; if that key later changes, login is blocked until you accept the new key.

<!-- Sample note: documentation-only marker for the Cursor In Review list. -->
