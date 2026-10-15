# Комплексный генеральный план: Аудит кодовой базы и архитектурный переход к универсальному клиенту OpenWrt (RouterPilot 2.0)

> **Аудит оркестратора 2.0** (worktree `803acc90e7ed`, ветка `synara/routerpilot-2-codebase-audit`).  
> Установка текущей версии — только через **iosDesign**; 2.0 не подменяет её.  
> Живые тесты функций — на стороне пользователя.

### Статус пунктов 1.1 (после аудита + Z1)

| # | Вердикт | Статус |
|---|---------|--------|
| 1 `set-self-model` MAC | Подтверждён | **Исправлено (Z1):** `mac_of_ip` (neigh `dev br-lan` → leases → reservation) |
| 2 `device-info` V/S без `add` | Ложное срабатывание на HEAD | Уже было `add` для I/V/S; не трогали |
| 3 cmdlog / polling | Подтверждён (вымывание ring, не бесконечный рост) | **Исправлено (Z1):** poll-команды не пишутся в журнал |
| 4 `/24` в `pilot_ctl` | Подтверждён | **Исправлено (Z1):** `lan_v4_cidr` (br-lan / UCI / fallback) |
| 5 Catalyst model | Код верен, `SUPPORTS_MACCATALYST=NO` | Отложено (не user-facing) |
| 6 Swift 6 concurrency | Долг; `swiftLanguageModes: [.v5]` | Отложено (не блокер сборки) |

**Z1 scope:** только helper в `RouterHelperScript.swift` (общий для iOS + Mac). Далее по GO: Z2+.

### Доменная модель VPN (согласовано с пользователем)

- **«Автоматически»** = режим **раздельного туннелирования** (split tunneling): политика маршрутизации. Это не «режим сторожа».
- **«Сторож»** = отдельная **логическая capability**: собственная программа на роутере (сейчас `failover.sh` / watchdog под vpnsplit). В upstream OpenWrt как пакета не существует. Поддержку сохраняем; в модели/UI не смешивать с PathMode Auto/split.
- **«Всё через VPN»** = full-tunnel вариант политики; наличие Сторожа ортогонально.

---

## 1. Архитектурный диагноз и аудит кодовой базы

Сейчас проект решает задачу управления конкретным роутером (Xiaomi AX6000) с преднастроенной прошивкой. Наша цель — превратить RouterPilot в **универсальный, безопасный и визуально простой пульт управления любым роутером с OpenWrt**, доступный как начинающим пользователям, так и энтузиастам.

### 1.1. Что сломано прямо сейчас (Критические баги и дефекты)

#### 1. Определение MAC-адреса в `set-self-model` ломается на статических IP
* **Файл:** `Sources/RouterPilotKit/Model/RouterHelperScript.swift` (~L850)
* **Суть проблемы:**
  ```sh
  mac=$(ip -4 neigh show "$cip" 2>/dev/null | awk -v ip="$cip" 'tolower($1)==tolower(ip) && $2=="lladdr" {print tolower($3); exit}')
  ```
  Команда `ip -4 neigh show "$cip"` (без указания `dev br-lan`) выводит строку вида:
  `192.168.1.123 dev br-lan lladdr aa:bb:cc:dd:ee:ff REACHABLE`
  Поле `$2` здесь — это `"dev"`, а не `"lladdr"`. Условие `$2=="lladdr"` **никогда не выполняется**, `awk` возвращает пустую строку, и скрипт падает на поиск в `/tmp/dhcp.leases`. Если у пользователя на iPhone задан статический IP в настройках Wi-Fi, устройство не попадает в `dhcp.leases`, и команда завершается ошибкой `unknown client mac`.
* **Решение:** явно указывать интерфейс: `ip -4 neigh show "$cip" dev br-lan` или динамически искать поле `lladdr` в цикле `awk`.

#### 2. Потеря устройств без mDNS в `device-info`
* **Файл:** `Sources/RouterPilotKit/Model/RouterHelperScript.swift` (~L820–834)
* **Суть проблемы:** функция `add($2)` наполняет массив вывода `o` **только** для строк `$1=="I"` (кэш `$DEVINFO`). Для строк `$1=="V"` (`$DHCP_VC`) и `$1=="S"` (`$SELF_MODELS`) вызов `add` отсутствует.
  Если устройство не отвечает на mDNS/UPnP-зондирование, оно отсутствует в `$DEVINFO`. Даже если включен DHCP vendor hook и класс зафиксирован, в выводе `device-info` это устройство **никогда не появится**.
* **Решение:** вызывать `add($2)` и для `$1=="V"`, и для `$1=="S"`.

#### 3. Переполнение журнала `/tmp/pilot-cmdlog` из-за поллинга
* **Файл:** `Sources/RouterPilotKit/Model/RouterHelperScript.swift` (~L27–38)
* **Суть проблемы:** логируются абсолютно все команды, кроме самого `cmdlog`. Фоновый поллинг статуса, устройств, эфира и лимитов (каждые 3 секунды) забивает кольцевой буфер на 1200 строк за 10–15 минут, полностью вымывая полезные действия пользователя.
* **Решение:** исключить команды чтения и поллинга (`status|devices|domains|leases|dns|stats|wifi-air|device-info|ctl-list`) из логирования.

#### 4. Хардкод подсети `/24` в `pilot_ctl`
* **Файл:** `Sources/RouterPilotKit/Model/RouterHelperScript.swift` (~L401–402)
* **Суть проблемы:** выражение `net=${lan%.*}.0/24` предполагает подсеть `/24`. Если пользователь настроил роутер на `/16` или `/23`, локальный трафик не будет распознан как локальный.

#### 5. Определение модели устройства на Mac Catalyst
* **Файл:** `Sources/RouterPilotKit/Model/DeviceIdentity.swift` (~L359)
* **Суть проблемы:** в блоке `#if os(iOS)` Mac Catalyst возвращает в `uname(&uts).machine` архитектуру (`arm64`), а не модель Mac. Регулярное выражение отклоняет строку.
* **Решение:** `#if os(iOS) && !targetEnvironment(macCatalyst)`.

#### 6. Ошибки Swift Concurrency (Swift 6 Mode)
* `ExitCountry.swift`: изолированное свойство `@MainActor static let sources` вызывается из `nonisolated static func fetch`.
* `RulesView.swift`: статическое свойство `RouterService.confirmSeconds` вызывается из неизолированного контекста `forgetWarning`.

### 1.2. Что устарело и мешает масштабированию (Технический долг)

| Компонент | Текущая реализация | В чём ограничение | Целевое решение |
| :--- | :--- | :--- | :--- |
| **Синглтон `RouterService`** | Единственный экземпляр, хост в `UserDefaults` (`routerHost`). | Невозможно управлять несколькими роутерами. | `DeviceManager` со списком профилей `RouterProfile`. |
| **Транспорт (SSH)** | Хардкод пользователя `root` и порта `22`. | Нет входа по HTTPS (LuCI), нельзя сменить SSH-порт и логин. | Протокол `RouterTransport` (`UbusHTTPSTransport` + `SSHTransport`). |
| **Привязка к `vpnsplit`** | В коде захардкожены интерфейсы `awg0`, `awg1`, пути `/etc/vpnsplit/`. | Приложение падает или зависает на чистом OpenWrt без кастомного демона. | Абстрактная модель VPN-провайдеров на базе стандартного UCI и nftables. |
| **Хелпер `pilot.sh`** | Монолитный скрипт на ~2000 строк в `/etc/vpnsplit/pilot.sh`. | Требует запись во flash `/etc`, что невозможно на чистых системах или при нехватке памяти. | Минимальный скрипт в `/tmp/` + стандартные RPC-вызовы ubus. |
| **Арт роутера** | Единственный зашитый рендер Xiaomi AX6000. | Несоответствие внешнего вида на других роутерах. | Универсальные векторные модели по типу корпуса. |

---

## 2. Спецификация нового функционала

### 2.1. Мульти-девайс менеджер (`DeviceManager`)
* Поддержка одновременного сохранения нескольких роутеров.
* Модель профиля: `RouterProfile` с `id: UUID`, `name`, `endpoint` (HTTPS/SSH), `credentials`, `lastCaps`.
* Пароли в Keychain по `UUID` профиля (не по IP).

### 2.2. Двойной транспорт: HTTPS (LuCI ubus RPC) + SSH
1. **HTTPS LuCI:** `POST /ubus` → `session.login` → JSON-RPC (`system.info`, `uci`, `network.device`).
2. **SSH:** кастомный порт и логин; Citadel на iOS, OpenSSH на macOS.

### 2.3. Движок возможностей (Router Capabilities Engine)
При подключении: CPU/плата, версия OpenWrt, свободный `/overlay`, kmod-wireguard / kmod-amneziawg, Wi-Fi чипы.

### 2.4. Вкладка «VPN и Защита» (всегда)
* Если VPN поддерживается — полный пульт.
* Если нет — диагностика + кнопки «Обновить прошивку» / «Установить модуль AWG».

### 2.5. Модули и расширения
Каталог поверх `opkg`/`apk`: AmneziaWG, Подкоп, Zapret, Adblock Fast / AdGuard Home; индикатор Flash.

### 2.6. Подсистема прошивки
OpenWrt Firmware Selector API, `sysupgrade -T`, `-c`/`-n`, мониторинг переподключения.

---

## 3. Разделение интерфейса: macOS vs iOS

### 3.1. macOS
NavigationSplitView, 5 групп Sidebar: Обзор, VPN и Защита, Домашняя сеть, Модули, Система и Прошивка. Селектор роутеров в Toolbar/Sidebar.

### 3.2. iOS
Строго 4 вкладки TabView: Обзор, VPN, Сеть, Система. Модули и прошивка — вложенные экраны в «Система». Селектор роутеров в navigation title.

### 3.3. Матрица
| Возможность | macOS | iOS |
| Выбор роутера | Sidebar toolbar | Nav title menu |
| Сводка / трафик | Обзор | Таб Обзор |
| VPN | VPN и Защита | Таб VPN |
| Сеть / устройства | Домашняя сеть | Таб Сеть |
| Модули | Sidebar Модули | Система → Модули |
| Прошивка / бэкап | Система | Система → пункты |

---

## 4. Пошаговый план внедрения

Z1 Чистка багов и Swift 6 → Z2 Транспорт и Мульти-роутер → Z3 Capabilities Engine → Z4 Менеджер модулей → Z5 Движок прошивки → Z6 Сборка UI (macOS 5 / iOS 4).

### Заход 1 — стабилизация
**Сделано в коде:** ip neigh / `mac_of_ip` в `set-self-model`, cmdlog exclusions, LAN CIDR в `pilot_ctl`.  
**Не делать:** device-info V+S (уже ок).  
**Опционально позже:** Catalyst guard, ExitCountry + RulesView concurrency.

### Заход 2 — транспорт и мульти-роутер
`RouterTransport`, `UbusHTTPSTransport`, SSH без hardcode root/22, `DeviceManager` + Keychain по UUID.

### Заход 3 — capabilities и VPN status
**Сделано (Z3):** `RouterCapabilities` из `caps` (overlay, kmod-wg/awg, wifi, zapret/adblock, vpnsplit, `watchdog_present`); `VPNSupportStatus` ready|needsPackage|unsupported; `RoutingPolicy` / `WatchdogCapability` разделены (Auto≠Сторож); VPN tab всегда доступен + CTA stubs Z4/Z5; пути vpnsplit за `VPNLayout`; embeddable views для Z6.

### Заход 4 — пакеты
**Сделано (Z4):** `PackageManager` / `pkg-status|install|remove` (opkg|apk, dry-run default); каталог AmneziaWG/Подкоп/Zapret/Adblock/AdGuard Home (без Сторожа); Mac «Модули» + iOS Настройки→Модули.

### Заход 5 — sysupgrade
**Сделано (Z5):** Firmware Selector client, upload → `sysupgrade -T`, optional `-c/-n` behind live-flash guard, reconnect wait, UI Система→Прошивка. См. [docs/Z5-firmware.md](Z5-firmware.md). Persist: образы только `/tmp`; Сторож/`pilot.sh` — `/etc/vpnsplit`.

### Заход 6 — UI
DesktopRoot 5 групп, MobileRoot 4 таба, универсальный DeviceArt.
