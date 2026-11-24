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
- Read `docs/ARCHITECTURE.md` first and go straight to the right file instead of searching.
- Use subagents for independent items.
- Do exactly what the task says. No scope creep — note extra findings in the report instead.
- Finish with `swift build`, `swift test`, `python3 Tests/helper_regressions.py --work-dir <tmp>`, `python3 Tests/test_routing_modes.py` — all green.
- Never weaken, skip or delete assertions to make tests pass. If a test fails for a real reason, fix the code.
- Write unit tests only. Do not test on a live router or the test VM — the owner does that.
- Keep docs current. If the project changes — architecture, data flow, helper subcommands, folder layout, or module ownership — update `docs/ARCHITECTURE.md` in the same commit; if workflow or product rules change, update `AGENTS.md`. Do not leave either stale.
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
- App Intents and Siri Shortcuts: when adding new features, queries, or telemetry, keep App Intents and Siri Shortcuts updated (`Sources/RouterPilotKit/Intents/RouterIntents.swift`). Safe informational queries (connected devices count, today's consumed traffic, tunnel state and exit country, router status) are first-class and exposed via `RouterPilotShortcuts: AppShortcutsProvider` with natural Russian voice phrases (`\(.applicationName)`). Siri must **never** execute disruptive router actions (rebooting, changing routing modes, modifying network interfaces) silently or automatically. Disruptive actions must strictly enforce explicit user confirmation (`requestConfirmation`) and unlocked device, and must never be exposed as silent voice shortcuts.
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
- A visual task does not cover the helper, probes, SSH or Keychain. Change those only when the task names them. Agreed architectural changes are allowed; keep `docs/ARCHITECTURE.md` updated per Workflow.

## Architecture
See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the repository layout, target graph, SSH transport & security layer, data flow, source module ownership, embedded OpenWrt helper (`/etc/vpnsplit/pilot.sh`), key subsystems, "Where to change X" map, and test/build architecture.

## Skills
Use the matching installed skill (read its `SKILL.md` from your agent's skills directory before starting work):

| Skill | What it does | When to use |
|---|---|---|
| `swiftui-specialist` | Apple authoritative SwiftUI best practices and performance guidance (`@Observable`, `@Entry`/Environment, `@Animatable`/`AnimatableValues`, dataflow, soft-deprecated APIs). | Writing, reviewing, or refactoring SwiftUI views, state/environment propagation, animations, or fixing SwiftUI performance/invalidation issues. |
| `swiftui-whats-new-27` | SDK 27 SwiftUI API changes, deprecations, and compiler fixes (`@State` macro init/redeclaration errors, `@ContentBuilder` ambiguity, `reorderable`, `AsyncImage(request:)`, `ToolbarOverflowMenu`, item-bound `alert`/`confirmationDialog`, `swipeActionsContainer`). | Resolving SwiftUI compile errors after Xcode 27 / iOS 27 SDK updates (always consult before touching `@State` init errors) or adopting SDK 27 SwiftUI APIs. |
| `swiftui-expert-skill` | Practical SwiftUI review and refactoring checklist for iOS/macOS layout, safe areas, Liquid Glass, list performance, and view composition. | General SwiftUI layout, styling, or view-composition reviews alongside `swiftui-specialist`. |
| `swift-concurrency` | Diagnoses Swift Concurrency issues, `@MainActor`/actor isolation, `Sendable`, task cancellation, data races, and Swift 6 migration. | Changing `SSHSessionPool` actor logic, `RouterService` polling/async tasks, or resolving Swift concurrency/Sendable warnings. |
| `app-resizability` | Modernizes window/layout adaptation for dynamically resizing windows, multi-window scenes, iPad split-screen / Stage Manager, and foldable layouts. | Fixing macOS/iPadOS window resize glitches, multi-window layout bugs, or adapting screens for resizable containers. |
| `app-intents-specialist` | Apple authoritative App Intents guidance (execution model, `AppEntity`/`EntityQuery`, `AppEnum`, `@Dependency`, Shortcuts, `WidgetConfigurationIntent`). | Adding or modifying Shortcuts, App Intents, or configurable WidgetKit intents. |
| `app-intents-whats-new-27` | iOS 26/27 App Intents API changes (`supportedModes`/`IntentModes`, `continueInForeground`, `UndoableIntent`, deprecations). | Adopting SDK 26/27 App Intents features or migrating off deprecated App Intents APIs (e.g. `openAppWhenRun`). |
| `building-document-based-swiftui-applications` | SwiftUI `Document` protocol (`DocumentGroup`, `DocumentReader`/`DocumentWriter`, `FileWrapper`, document open/save/export flows). | Working on document export/import flows or migrating `FileDocument` types (such as `DiagnosticReportDocument`). |
| `modernize-tests` | Guides migrating XCTest suites to Swift Testing (`@Test`, `#expect`, parameterized tests) and modernizing assertions. | Explicitly requested test-suite modernization or migration from XCTest to Swift Testing (do not rewrite existing tests unasked). |
| `audit-xcode-security-settings` | Audits and progressively enables Xcode security build settings, compiler warnings, static analyzer checkers, and Enhanced Security hardening. | Reviewing or hardening `iOS/RouterPilot.xcodeproj` or `Mac/RouterPilotWidget.xcodeproj` build settings and compiler security flags. |
| `xctrace` | Authoritative CLI workflow for Instruments (`xctrace`) — capturing, symbolizing, and triaging `.trace`/`.atrc` files for CPU, memory, and hangs. | Profiling performance, memory growth, UI hangs, or analyzing `.trace` / `.atrc` files from the command line. |
| `device-interaction` | Verifies app UI on a simulator or device via screenshots, UI hierarchy inspection, and touch/click interactions. | Only when the owner explicitly asks to verify UI behavior on a simulator/device (normal tasks stay unit-test-only per Workflow). |
| `adopt-c-bounds-safety` | Guide for C `-fbounds-safety` annotations (`__counted_by`, `__sized_by`, etc.), build flags, and runtime bounds debugging. | Only if C/Objective-C code using or adopting `-fbounds-safety` is added or reviewed. |
