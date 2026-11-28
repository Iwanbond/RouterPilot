# Changelog

All notable user-facing changes to RouterPilot are documented in this file.

## Release 2 (`release2` / `release2v1` / `release2v2`)

### Internet, Tunnels & Routing
- **Dynamic tunnel discovery & probes**: Automatically discovers WireGuard, AmneziaWG, and OpenVPN tunnels regardless of interface naming, derives WAN/tunnel probe targets strictly from router configuration (without hardcoded public IPs), and separates provider internet reachability, tunnel reachability, and active routing path ([#47](https://github.com/Iwanbond/RouterPilot/pull/47)).
- **Routing modes & failover**: Direct routing mode control (`auto`, `full`, pinned tunnel, `wan`, `direct`), automatic fallback to the provider path when unpinned tunnels stop responding, and automatic failback when a tunnel recovers ([#25](https://github.com/Iwanbond/RouterPilot/pull/25), [#47](https://github.com/Iwanbond/RouterPilot/pull/47)).
- **Full interface settings & DHCPv6**: Edit WAN, LAN, and tunnel settings (DHCP, DHCPv6, Static, PPPoE, AmneziaWG/WireGuard) with anti-lockout checks, single-address-per-row interface DNS pills, honest stale-cache indicators, and automatic editor dismissal on Apply ([#5](https://github.com/Iwanbond/RouterPilot/issues/5), [#6](https://github.com/Iwanbond/RouterPilot/issues/6), [#11](https://github.com/Iwanbond/RouterPilot/issues/11), [#18](https://github.com/Iwanbond/RouterPilot/issues/18), [#19](https://github.com/Iwanbond/RouterPilot/issues/19), [#20](https://github.com/Iwanbond/RouterPilot/issues/20), [#26](https://github.com/Iwanbond/RouterPilot/issues/26), [#32](https://github.com/Iwanbond/RouterPilot/issues/32), [#34](https://github.com/Iwanbond/RouterPilot/issues/34)).
- **AmneziaWG 2.0 & safe config parsing**: Added support for `I1`–`I5` init packets, Curve25519 public-key derivation, and strict command-injection validation ([#48](https://github.com/Iwanbond/RouterPilot/pull/48)).

### DNS & Split Tunneling
- **UCI-driven Port 53 DNS intercept**: Replaced custom nftables hijack scripts with standard OpenWrt UCI firewall rules (`dnshijack` / `dnshijack6`) and reloaded DNS settings on screen visits and rollbacks ([#29](https://github.com/Iwanbond/RouterPilot/issues/29), [#33](https://github.com/Iwanbond/RouterPilot/pull/33), [#35](https://github.com/Iwanbond/RouterPilot/issues/35)).
- **Domain rules import**: Added HTTPS/text split-routing list import for provider and tunnel lists ([#25](https://github.com/Iwanbond/RouterPilot/pull/25)).

### Devices, Charts & Shortcuts
- **Per-device traffic rates & local icons**: Added live per-client throughput sparklines, DHCP/mDNS/OUI device fingerprinting, and local same-device UPnP icon loading ([#4](https://github.com/Iwanbond/RouterPilot/pull/4), [#13](https://github.com/Iwanbond/RouterPilot/issues/13), [#48](https://github.com/Iwanbond/RouterPilot/pull/48)).
- **Traffic charts**: Fixed overlapping chart time axes, anchored live telemetry to the device clock across NTP jumps, and aligned speed/usage series labels with the active path mode ([#7](https://github.com/Iwanbond/RouterPilot/issues/7), [#43](https://github.com/Iwanbond/RouterPilot/pull/43)).
- **Siri & App Intents**: Added informational Shortcuts (connected devices count, today's traffic, tunnel status, router status) and Face ID / Touch ID / passcode-gated router reboot with explicit confirmation ([#48](https://github.com/Iwanbond/RouterPilot/pull/48)).

### Connection, Safe Apply, Security & Diagnostics
- **Native command & Safe Apply dialogs**: Consolidated command progress, confirmation («Отменить» / «Продолжить»), and offline rollback notice into native system alerts, with monotonic router rollback timers and per-round tokens ([#9](https://github.com/Iwanbond/RouterPilot/issues/9), [#48](https://github.com/Iwanbond/RouterPilot/pull/48)).
- **Host-key verification & Keychain hardening**: Added interactive SSH host-key verification sheet (`RouterConnectSheet`), reconnect host-key checks with credential/cache purging on change or deletion, local Data Protection Keychain storage, and automatic `pilot.sh` MD5 integrity verification on connect ([#10](https://github.com/Iwanbond/RouterPilot/issues/10), [#27](https://github.com/Iwanbond/RouterPilot/issues/27), [#28](https://github.com/Iwanbond/RouterPilot/issues/28), [#46](https://github.com/Iwanbond/RouterPilot/issues/46), [#48](https://github.com/Iwanbond/RouterPilot/pull/48)).
- **Error journal & diagnostic report**: Added a structured error journal and secret-sanitized diagnostic report sheet with toolbar Share support ([#8](https://github.com/Iwanbond/RouterPilot/issues/8), [#42](https://github.com/Iwanbond/RouterPilot/issues/42)).
