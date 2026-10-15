# Z5 — подсистема прошивки (RouterPilot 2.0)

## Scope

1. Клиент OpenWrt Firmware Selector / downloads metadata (`sysupgrade.openwrt.org` + `downloads.openwrt.org`).
2. Загрузка образа на роутер → `sysupgrade -T` → опционально `-c` / `-n`.
3. Мониторинг переподключения после записи.
4. UI: iOS **Настройки → Прошивка**; Mac **Система → Прошивка**.
5. Safety: подтверждения; по умолчанию только `-T`; отказ при несовпадении board/target.

## Persist policy: `/etc/vpnsplit` vs `/tmp`

| Путь | Живёт | Назначение | После `sysupgrade -c` | После `sysupgrade -n` |
|------|--------|------------|------------------------|------------------------|
| `/etc/vpnsplit/**` | Flash (overlay) | Сторож (`failover.sh`), secrets, device-names/rules, **текущий** `pilot.sh` | Обычно сохраняется, если попало в backup sysupgrade | **Пропадает** |
| `/tmp/**` | RAM | cmdlog, ctl state, **staged firmware** (`/tmp/pilot-fw.bin`), кэши | Пропадает при reboot | Пропадает |
| UCI `/etc/config/*` | Flash | Сеть, Wi‑Fi, system | Сохраняется (`-c`) | Сброс |

**Сторож** — proprietary capability под `/etc/vpnsplit` (не пакет upstream OpenWrt). Не смешивать с PathMode «Авто» (= split tunneling).

**Helper 2.0 (план):** целевой минимальный helper может жить в `/tmp` на чистом OpenWrt. **Сейчас** helper по-прежнему ставится в `/etc/vpnsplit/pilot.sh` при connect (Z1 сохранён). Образы прошивки **никогда** не складываются в `/etc` — только `/tmp/pilot-fw.bin`.

## Safety checklist

- [x] Default action = `sysupgrade -T` (flash не трогаем).
- [x] Live flash gated by `UserDefaults allowLiveFirmwareFlash` (default **false**) **and** shell `PILOT_ALLOW_LIVE_FLASH=1`.
- [x] Catalog match: `DISTRIB_TARGET` + `board_name` / `supported_devices`; иначе отказ.
- [x] SHA-256: каталог → локально → повтор на роутере после upload.
- [x] Re-run `-T` inside `fw-apply` immediately before write.
- [x] UI confirms: enable live; then keep (`-c`) / wipe (`-n`).
- [x] Image path must be under `/tmp`.
- [x] Reconnect wait after apply (longer than plain reboot).
- [x] Worker / Synara: **do not** enable live flash against a real router.

## Files

| File | Role |
|------|------|
| `Sources/RouterPilotKit/Model/FirmwareSelector.swift` | API client + match + download |
| `Sources/RouterPilotKit/Model/RouterHelperScript.swift` | `caps` board/target; `fw-sha` / `fw-test` / `fw-apply` / `fw-cleanup` |
| `Sources/RouterPilotKit/Model/RouterService.swift` | upload, test, apply, reconnect; live gate |
| `Sources/RouterPilotKit/Model/Models.swift` | `boardName`, `openwrtTarget`, … |
| `Sources/RouterPilotKit/Views/FirmwareView.swift` | UI panel |
| `Sources/RouterPilotKit/Views/SystemView.swift` | Mac embeds `FirmwareCard` |
| `Sources/RouterPilotKit/Views/MobileRoot.swift` | iOS route `.firmware` |

## Merge notes

- Keeps **Z1** helper fixes (cmdlog poll skip, `lan_v4_cidr`, `mac_of_ip` / `set-self-model`).
- Does **not** touch iosDesign / appMac worktrees.
- No dependency on Z2 transport yet (still SSH helper).
- Z6 may relocate Mac «Прошивка» into a dedicated sidebar group; panel is reusable.

## Caveats

- Live flash untested on hardware in this worker (dry-run only by policy).
- Local file import skips catalog board pre-check; relies on `sysupgrade -T`.
- Large image upload over SSH can take minutes on slow LAN.
- Host key may change after flash → existing «trust new key» flow.
- `-c` does not guarantee custom `/etc/vpnsplit` files unless listed in sysupgrade backup conffiles.
