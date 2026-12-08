# Changelog

All notable user-facing changes to RouterPilot are documented in this file.

## 2.0.1 (2026-12-08)

### Interface Polish
- **Native SwiftUI 26/27**: Adopted native system controls and layouts with availability guards (confirm-role buttons, reserved icon width in lists, centered inline titles, system container margins) and marked sensitive fields as privacy-sensitive ([#62](https://github.com/Iwanbond/RouterPilot/pull/62)).
- **Unified Working… and Safe Apply sheet**: Progress and the Safe Apply confirmation now appear in one ThinkingOrb sheet without closing and reopening, and a crash when a sheet and a dialog closed at the same time is fixed ([#49](https://github.com/Iwanbond/RouterPilot/issues/49), [#50](https://github.com/Iwanbond/RouterPilot/issues/50), [#62](https://github.com/Iwanbond/RouterPilot/pull/62)).
- **Cleaner forms**: Removed example placeholders and repeated text, and hid VPN blocks when no VPN is configured or up ([#65](https://github.com/Iwanbond/RouterPilot/issues/65), [#62](https://github.com/Iwanbond/RouterPilot/pull/62)).

### New VPN Protocols
- **Xray subscription VPN**: Add an Xray vpn from a subscription link, load the server list, and pick a server or use the automatic choice; supports Xray JSON, sing-box JSON, Clash YAML, and `vless`/`hysteria2`/`trojan` links. The subscription link is stored in the Keychain, and a custom User-Agent can be set ([#67](https://github.com/Iwanbond/RouterPilot/issues/67), [#62](https://github.com/Iwanbond/RouterPilot/pull/62)).
- **PPTP and L2TP**: Create PPTP and L2TP vpn connections in the app with uplink binding, MPPE encryption, an automatic GRE firewall rule, protocol package checks, and readable authentication and encryption errors ([#62](https://github.com/Iwanbond/RouterPilot/pull/62)).

### AmneziaWG
- **Inline configuration import**: Create an AmneziaWG/WireGuard interface from the toolbar and import a `.conf` file or a saved configuration right in the creation form ([#55](https://github.com/Iwanbond/RouterPilot/issues/55)).
- **Reliable config parsing**: Configuration files are read in UTF-8 and UTF-16, including multiple `Address` lines and IPv6 server endpoints, consistently in the app and on the router ([#55](https://github.com/Iwanbond/RouterPilot/issues/55), [#58](https://github.com/Iwanbond/RouterPilot/issues/58)).
- **Clean creation and deletion**: A failed tunnel creation is rolled back, deleted tunnels no longer leave orphan peer entries, and creating an AmneziaWG tunnel is protected by Safe Apply ([#54](https://github.com/Iwanbond/RouterPilot/issues/54), [#55](https://github.com/Iwanbond/RouterPilot/issues/55)).
- **Explicit routing defaults**: Explicit `defaultroute`, MTU precedence (configuration file → form → default), and firewall zone checks when creating interfaces ([#63](https://github.com/Iwanbond/RouterPilot/issues/63)).

### Router Scripts
- **Scripts deployed on demand**: The app carries the router's routing, DNS, hotplug, and watchdog scripts, installs missing ones during explicit user actions, and versions the routing scripts ([#68](https://github.com/Iwanbond/RouterPilot/issues/68), [#62](https://github.com/Iwanbond/RouterPilot/pull/62)).
- **Update banner for custom scripts**: If the router has older or custom routing scripts, the app shows a banner with «Обновить» / «Оставить мои». «Обновить» replaces them with the current version through Safe Apply and automatically carries over bypass devices and vpn server addresses; a copy of the previous scripts is saved ([#62](https://github.com/Iwanbond/RouterPilot/pull/62)).
- **Domain lists survive dnsmasq-full removal**: If `dnsmasq-full` is removed, domain-based lists are kept aside while IP/subnet lists keep working; the app offers to reinstall `dnsmasq-full`, and the domain lists return automatically when it is back ([#62](https://github.com/Iwanbond/RouterPilot/pull/62)).

### Also
- **Route catalogs and packages**: Ready-made routing lists from a catalog of subnets, services, and sites, a router packages card in Settings, and scenario presets for new interfaces ([#62](https://github.com/Iwanbond/RouterPilot/pull/62)).
- **Safe rules saving**: Large domain lists are split into short `dnsmasq` lines and validated before restart; JSON imports skip shared IP addresses by default and warn above 500 entries; imported rule files can be removed in one tap ([#56](https://github.com/Iwanbond/RouterPilot/issues/56), [#57](https://github.com/Iwanbond/RouterPilot/issues/57)).
- **Per-device traffic**: Separate per-device Speed and Usage cards (days, weeks, months, direction filter) and a speed unit selector (Mbit/s by default) ([#53](https://github.com/Iwanbond/RouterPilot/issues/53)).
- **Limits & Schedule and notifications**: Redesigned Limits & Schedule with toggles and presets, and local notifications when devices join or leave the network ([#52](https://github.com/Iwanbond/RouterPilot/issues/52), [#40](https://github.com/Iwanbond/RouterPilot/issues/40)).

## Release 2 (`release2` / `release2v1` / `release2v2`)

### Internet, VPNs & Routing
- **Dynamic vpn discovery & probes**: Automatically discovers WireGuard, AmneziaWG, and OpenVPN vpns regardless of interface naming, derives WAN/vpn probe targets strictly from router configuration (without hardcoded public IPs), and separates provider internet reachability, vpn reachability, and active routing path ([#47](https://github.com/Iwanbond/RouterPilot/pull/47)).
- **Routing modes & failover**: Direct routing mode control (`auto`, `full`, pinned vpn, `wan`, `direct`), automatic fallback to the provider path when unpinned vpns stop responding, and automatic failback when a vpn recovers ([#25](https://github.com/Iwanbond/RouterPilot/pull/25), [#47](https://github.com/Iwanbond/RouterPilot/pull/47)).
- **Full interface settings & DHCPv6**: Edit WAN, LAN, and vpn settings (DHCP, DHCPv6, Static, PPPoE, AmneziaWG/WireGuard) with anti-lockout checks, single-address-per-row interface DNS pills, honest stale-cache indicators, and automatic editor dismissal on Apply ([#5](https://github.com/Iwanbond/RouterPilot/issues/5), [#6](https://github.com/Iwanbond/RouterPilot/issues/6), [#11](https://github.com/Iwanbond/RouterPilot/issues/11), [#18](https://github.com/Iwanbond/RouterPilot/issues/18), [#19](https://github.com/Iwanbond/RouterPilot/issues/19), [#20](https://github.com/Iwanbond/RouterPilot/issues/20), [#26](https://github.com/Iwanbond/RouterPilot/issues/26), [#32](https://github.com/Iwanbond/RouterPilot/issues/32), [#34](https://github.com/Iwanbond/RouterPilot/issues/34)).
- **AmneziaWG 2.0 & safe config parsing**: Added support for `I1`–`I5` init packets, Curve25519 public-key derivation, and strict command-injection validation ([#48](https://github.com/Iwanbond/RouterPilot/pull/48)).

### DNS & Split VPN
- **UCI-driven Port 53 DNS intercept**: Replaced custom nftables hijack scripts with standard OpenWrt UCI firewall rules (`dnshijack` / `dnshijack6`) and reloaded DNS settings on screen visits and rollbacks ([#29](https://github.com/Iwanbond/RouterPilot/issues/29), [#33](https://github.com/Iwanbond/RouterPilot/pull/33), [#35](https://github.com/Iwanbond/RouterPilot/issues/35)).
- **Domain rules import**: Added HTTPS/text split-routing list import for provider and vpn lists ([#25](https://github.com/Iwanbond/RouterPilot/pull/25)).

### Devices, Charts & Shortcuts
- **Per-device traffic rates & local icons**: Added live per-client throughput sparklines, DHCP/mDNS/OUI device fingerprinting, and local same-device UPnP icon loading ([#4](https://github.com/Iwanbond/RouterPilot/pull/4), [#13](https://github.com/Iwanbond/RouterPilot/issues/13), [#48](https://github.com/Iwanbond/RouterPilot/pull/48)).
- **Traffic charts**: Fixed overlapping chart time axes, anchored live telemetry to the device clock across NTP jumps, and aligned speed/usage series labels with the active path mode ([#7](https://github.com/Iwanbond/RouterPilot/issues/7), [#43](https://github.com/Iwanbond/RouterPilot/pull/43)).
- **Siri & App Intents**: Added informational Shortcuts (connected devices count, today's traffic, vpn status, router status) and Face ID / Touch ID / passcode-gated router reboot with explicit confirmation ([#48](https://github.com/Iwanbond/RouterPilot/pull/48)).

### Connection, Safe Apply, Security & Diagnostics
- **Native command & Safe Apply dialogs**: Consolidated command progress, confirmation («Отменить» / «Продолжить»), and offline rollback notice into native system alerts, with monotonic router rollback timers and per-round tokens ([#9](https://github.com/Iwanbond/RouterPilot/issues/9), [#48](https://github.com/Iwanbond/RouterPilot/pull/48)).
- **Host-key verification & Keychain hardening**: Added interactive SSH host-key verification sheet (`RouterConnectSheet`), reconnect host-key checks with credential/cache purging on change or deletion, local Data Protection Keychain storage, and automatic `pilot.sh` MD5 integrity verification on connect ([#10](https://github.com/Iwanbond/RouterPilot/issues/10), [#27](https://github.com/Iwanbond/RouterPilot/issues/27), [#28](https://github.com/Iwanbond/RouterPilot/issues/28), [#46](https://github.com/Iwanbond/RouterPilot/issues/46), [#48](https://github.com/Iwanbond/RouterPilot/pull/48)).
- **Error journal & diagnostic report**: Added a structured error journal and secret-sanitized diagnostic report sheet with toolbar Share support ([#8](https://github.com/Iwanbond/RouterPilot/issues/8), [#42](https://github.com/Iwanbond/RouterPilot/issues/42)).
