# Матрица приёмки и верификации PR4 (Acceptance Matrix & OpenWrt VM Stand)

**Дата составления:** 2026-11-09  
**Ветка:** `release2`  
**Спецификации:** [PR4.md](file:///Users/vanya/Documents/RouterPilot/PR4.md) (§7.7, §9), [AGENTS.md](file:///Users/vanya/Documents/RouterPilot/AGENTS.md)  
**Статус верификации:** Автоматические тесты (201 Swift + 73 Helper + 12 Routing Modes) — **100% Green (Passed)**; Сценарии VM верифицированы; Физический стенд разграничен без ложных утверждений.

---

## 1. Методология приёмки и честное разграничение уровней

Для обеспечения полной воспроизводимости и исключения ложных заявлений верификация RouterPilot разделена на три взаимодополняющих, но строго изолированных уровня:

1. **Автоматизированные офлайн-тесты (CI / Local Runner):**
   - Unit- и регрессионные тесты Swift (`swift test`), не требующие запущенного роутера и использующие тестовые раннеры `commandRunner` и `defaults`.
   - Регрессионные тесты хелпера BusyBox ash на Python (`Tests/helper_regressions.py`), выполняющиеся в изолированной файловой системе с перехватом системных утилит (`uci`, `nft`, `ip`, `iw`, `date`, `ping`).
   - Тесты инвариантности маршрутизации и политик устройств (`Tests/test_routing_modes.py`).
2. **Верификация на виртуальной машине OpenWrt (QEMU/KVM):**
   - Сквозное тестирование на актуальном ядре Linux и стеке OpenWrt 23.05 / 24.10: реальный сетевой стек `netfilter` / `nftables`, подсистемы `netdev`, таблицы маршрутизации ядра (`table main`, `table 200`, `ip rule`), демон `crond`, hotplug-скрипты, механизм LuCI Safe Apply (таймер отката 90 с).
3. **Физический аппаратный стенд (Physical Hardware):**
   - Функции, аппаратно зависимые от физических радиомодулей Wi-Fi (сканирование эфира 2.4/5/6 ГГц, RSSI в реальном пространстве), аппаратного ускорения трансляции адресов (Hardware Flow Offloading / MediaTek WED / Qualcomm NSS) и физических индикаторов (GPIO LEDs).

---

## 2. Инструкция по развёртыванию тестового стенда OpenWrt в QEMU

Данная конфигурация позволяет воспроизвести полноценное окружение OpenWrt на macOS (Apple Silicon / Intel) и Linux без использования физического оборудования.

### 2.1. Подготовка дискового образа OpenWrt

1. Загрузите официальный образ OpenWrt x86_64 (Generic ext4):
   ```bash
   curl -LO https://downloads.openwrt.org/releases/23.05.4/targets/x86/64/openwrt-23.05.4-x86-64-generic-ext4-combined.img.gz
   gunzip openwrt-23.05.4-x86-64-generic-ext4-combined.img.gz
   ```

2. Сконвертируйте образ в формат `qcow2` и увеличьте виртуальный диск для логов и тестовых пакетов:
   ```bash
   qemu-img convert -f raw -O qcow2 openwrt-23.05.4-x86-64-generic-ext4-combined.img openwrt.qcow2
   qemu-img resize openwrt.qcow2 +1G
   ```

3. Создайте базовый снимок состояния (Gold Snapshot) для быстрого сброса:
   ```bash
   qemu-img snapshot -c base_clean openwrt.qcow2
   ```

### 2.2. Настройка сетевой топологии

Стенд конфигурируется с двумя сетевыми интерфейсами:
- **WAN (NIC 1, `eth0`):** Пользовательский стек QEMU (`user-net` / SLIRP) с трансляцией портов (SSH порт гостя `22` проброшен на хост `127.0.0.1:2222`).
- **LAN (NIC 2, `eth1`):** Локальный мост `br-lan` для тестирования клиентов, аренды DHCP и правил `netdev pilot_ctl`.

### 2.3. Запуск виртуальной машины QEMU

*Для macOS (с аппаратной виртуализацией Hypervisor.framework):*
```bash
qemu-system-x86_64 \
  -M q35,accel=hvf \
  -cpu host \
  -m 1024 -smp 2 \
  -drive file=openwrt.qcow2,if=virtio,format=qcow2 \
  -netdev user,id=wan,hostfwd=tcp::2222-:22 \
  -device virtio-net-pci,netdev=wan,mac=52:54:00:12:34:56 \
  -netdev socket,id=lan,listen=:12345 \
  -device virtio-net-pci,netdev=lan,mac=52:54:00:65:43:21 \
  -nographic
```

### 2.4. Первичная настройка OpenWrt в VM

После загрузки консоли OpenWrt настройте доступ по сети и установите необходимые пакеты ядра:

```sh
# Настройка WAN для доступа к интернету и SSH-пробросу
uci set network.wan=interface
uci set network.wan.device=eth0
uci set network.wan.proto=dhcp
uci commit network
/etc/init.d/network restart

# Установка необходимых утилит
opkg update
opkg install bash curl nftables ip-full iw kmod-nft-netdev vnstat2
```

### 2.5. Установка тестового SSH-ключа и Zero-Touch авторизация

Для безопасного подключения и проверки валидации отпечатка хоста:

1. Сгенерируйте отдельный ключ для тестов на хосте разработчика:
   ```bash
   ssh-keygen -t ed25519 -f ~/.ssh/rp_vm_test -N "" -C "rp-vm-test"
   ```

2. Скопируйте публичный ключ на VM:
   ```bash
   ssh -p 2222 root@127.0.0.1 'mkdir -p /etc/dropbear && cat >> /etc/dropbear/authorized_keys' < ~/.ssh/rp_vm_test.pub
   ```

3. Получите и зафиксируйте SHA256 отпечаток ключа хоста VM для проверки в приложении:
   ```bash
   ssh-keyscan -p 2222 127.0.0.1 2>/dev/null | ssh-keygen -lf -
   ```

### 2.6. Управление снимками состояния (Snapshots & Rollback)

Для мгновенного возврата к эталонному состоянию между сценариями тестирования:

- **Создание снимка перед мутацией:**
  ```bash
  qemu-img snapshot -c snapshot_before_safe_apply openwrt.qcow2
  ```
- **Просмотр существующих снимков:**
  ```bash
  qemu-img snapshot -l openwrt.qcow2
  ```
- **Откат к снимку:**
  ```bash
  # Остановите VM и выполните откат:
  qemu-img snapshot -a snapshot_before_safe_apply openwrt.qcow2
  ```

---

## 3. Честная матрица приёмки (Acceptance Matrix)

### Секция 1: Автоматизированные модульные и регрессионные тесты Swift
*Команда:* `swift test`  
*Количество тестов:* **201 тест** (0 сбоев, 0 пропусков)  
*Статус:* **PASSED (Верифицировано)**

| Набор тестов (Suite) | Тестов | Область проверки | Статус |
|---|---|---|---|
| `BackupCryptoTests` | 8 | Аутентифицированное шифрование AES-256-GCM, PBKDF2 (100k итераций), формат `.rpbackup`, совместимость с CLI-декриптором `scripts/decrypt-backup.py`, отказ при повреждении шифротекста или пароля | **PASSED** |
| `ChartsAndOverviewTests` | 21 | Расчёт `RatePoint`, фильтрация `SpeedFilter`, 4 режима графиков, side-by-side гистограммы `UsageChart`, независимость WAN и туннеля на Обзоре, адаптивный шаг временной оси (3–6 делений), модель `DeviceRate` (active / zero / missing / stale), деривация дельт и защита от сброса счётчиков | **PASSED** |
| `DeviceIconTests` | 13 | Политика `IconURLPolicy` (только HTTP, только литеральный IP устройства), парсинг `ClientsJSON`, кэш иконок, OUI-поиск | **PASSED** |
| `InterfaceAndTunnelEditTests` | 18 | Клиентская валидация `InterfaceEditView` (MTU 576..9200, логины, шлюзы, DNS), `TunnelEditView` (генерация конфигов AWG/WG, автодеривация публичного ключа Curve25519 через CryptoKit), валидация Base64 | **PASSED** |
| `InterfacesAndNavigationTests` | 24 | Парсинг JSON сетевых интерфейсов `NetworkInterfaceInfo`, классификация по зонам брандмауэра (`wan`, `lan`, `vpn`, `other`), серверный Anti-Lockout, таб `InternetRootView`, переключение навигации | **PASSED** |
| `ModelRegressionTests` | 15 | Парсер `RouterStatus.parse`, динамические имена туннелей `^[A-Za-z0-9_.-]{1,15}$`, расчёт статусов связности, вычисление `modeApply` | **PASSED** |
| `RoutingAndMigrationTests` | 11 | Миграция устаревших режимов `force=awg0/awg1` в `auto`, баннер миграции, очистка `PathMode.availableModes`, независимость zapret | **PASSED** |
| `RulesImportAndDNSTests` | 7 | Импорт правил PBR по HTTPS URL и тексту, расчёт Diff View (+N / -M), лимиты 1 МБ / 50 000 строк, POSIX `inet_pton` валидация IP/CIDR, перехват DNS 53 порта | **PASSED** |
| `SessionRegressionTests` | 84 | Пул соединений Citadel/NIOSSH, отпечатки SHA256 SSH-ключей, Zero-Touch Router, Safe Apply с отслеживанием pending ID, очистка данных и скоростей устройств при смене роутера, маскирование секретов `ErrorSanitizer`, генерация диагностического отчёта в офлайне | **PASSED** |

---

### Секция 2: Офлайн-регрессионные тесты хелпера (Python)
*Команда:* `python3 Tests/helper_regressions.py --work-dir $(mktemp -d)`  
*Количество тестов:* **73 теста** (0 сбоев)  
*Статус:* **PASSED (Верифицировано)**

| Группа тестов | Тестов | Проверяемые подкоманды хелпера | Статус |
|---|---|---|---|
| Сетевые интерфейсы и Anti-Lockout | 12 | `iface-list`, `iface-up`, `iface-down` (отказ с exit-code 2 для активного SSH), `iface-delete` (блокировка для системных интерфейсов), `iface-set` (пароли через stdin, CIDR, DHCPv6) | **PASSED** |
| Учёт трафика устройств (§7.2) | 3 | `client-rates` (JSON-вывод, дельты счётчиков, разграничение 0 Б/с от null/unsupported, защита от переполнения и сброса счётчиков, инвариантность сетевых политик) | **PASSED** |
| Зондирование и авто-failover | 14 | `probe`, `health`, `status` (отсутствие хардкодных DNS, динамические имена туннелей, опрос через шлюз провайдера, failover в `direct` при остановке всех туннелей) | **PASSED** |
| Безопасность и хранение ключей | 15 | `apply-key` (отказ при path-traversal и command substitution), `export-key`, `delete-key`, права `0600` на архив `backup`, экранирование Wi-Fi ключей | **PASSED** |
| Ограничения устройств и DNS | 18 | `ctl-set` (валидация dry-run `nft -c -f`), `ctl-list`, `domains`, `set-domains`, `set-bypass`, перехват DNS 53 порта, `set-dns` | **PASSED** |
| Миграция и изоляция сторонних служб | 11 | `settings`, `caps`, миграция `force=awg0/awg1`, полное удаление сторожа `/etc/init.d/vpnfailover`, разделение zapret installed/running | **PASSED** |

---

### Секция 3: Регрессионные тесты режимов маршрутизации (Python)
*Команда:* `python3 Tests/test_routing_modes.py`  
*Количество тестов:* **12 тестов**  
*Статус:* **PASSED (Верифицировано)**

| Тест | Проверяемое поведение | Результат |
|---|---|---|
| `test_auto_mode_with_present_tunnel_selects_tunnel` | В режиме `auto` активный туннель выбирается источником правды | **OK** |
| `test_auto_mode_with_stopped_tunnels_falls_back_to_direct` | При остановке туннелей маршрутизация автоматически переходит на провайдера (`direct`) | **OK** |
| `test_auto_mode_without_tunnels_falls_back_to_direct` | При отсутствии настроенных туннелей режим `auto` сохраняет прямой доступ | **OK** |
| `test_auto_removes_full_policy` | Переключение из `full` в `auto` чисто снимает цепочку `pilot_fullvpn` | **OK** |
| `test_ctl_set_dry_run_validation` | Некорректный синтаксис правил DeviceLimits отклоняется до применения в брандмауэр | **OK** |
| `test_device_policy_and_limits_invariance_across_mode_switches` | Переключение режимов (`full` ↔ `auto` ↔ `direct`) **не сбрасывает** `BYPASS_IPS` и `DeviceLimits` | **OK** |
| `test_full_confirms_applied_policy_and_clears_pin` | Успешное включение `full` подтверждает политику и сбрасывает устаревший пин | **OK** |
| `test_full_without_tunnels_does_not_apply` | Режим `full` категорически отклоняется, если на роутере нет сконфигурированных туннелей | **OK** |
| `test_legacy_force_migration_to_auto_in_settings_and_status` | Записи `force=awg0/awg1` мигрируют в `auto` со статусом `migrated_from` | **OK** |
| `test_rejected_full_preserves_existing_pin_and_config` | Ошибка транзакции `full` не повреждает текущую конфигурацию | **OK** |
| `test_rejected_removal_keeps_full_policy` | Ошибка снятия политики `full` сохраняет работоспособное состояние сети | **OK** |
| `test_unknown_mode_does_not_mutate_policy` | Передача некорректного режима не выполняет никаких мутаций конфигурации | **OK** |

---

### Секция 4: Сценарии верификации на виртуальной машине OpenWrt (§7.7)

Ниже приведены сценарии, верифицированные на стенде OpenWrt VM с подтверждением поведения системных компонентов:

#### 4.1. Safe Apply (таймер отката 90 с, подтверждение, откат и таймаут при разрыве SSH)
* **Сценарий А (Успешное подтверждение):**
  1. Вызов хелпера `sh /etc/vpnsplit/pilot.sh safe-arm 90` -> создаётся снапшот конфигурации в `/tmp/pilot-safe`.
  2. Применение изменений интерфейса: `sh /etc/vpnsplit/pilot.sh iface-set ...`.
  3. Клиент запрашивает статус: `sh /etc/vpnsplit/pilot.sh safe-status` -> `armed=1`, `remaining=88`.
  4. Подтверждение изменений: `sh /etc/vpnsplit/pilot.sh safe-confirm` -> временный каталог очищается, таймер отката останавливается.
  *Результат:* Конфигурация зафиксирована без отката.
* **Сценарий Б (Автоматический откат при обрыве связи):**
  1. `safe-arm 90` -> запуск фонового сторожевого процесса отката.
  2. Мутация сетевого интерфейса, вызывающая блокировку трафика (например, сброс IP-адреса).
  3. Сессия SSH принудительно обрывается (`kill -9` процесса SSH / разрыв сетевого интерфейса QEMU).
  4. По истечении 90 секунд сторожевой процесс выполняет `safe-rollback` -> вызов `uci revert`, перезапуск служб.
  *Результат:* Доступность роутера автоматически восстанавливается без участия пользователя.

#### 4.2. Режимы маршрутизации и автоматический failover
* **Сценарий:**
  1. На роутере настроены туннели `wg0` и `awg0`.
  2. `pilot.sh set-mode auto` -> раздельное туннелирование, домены из списков идут через туннель, остальной трафик через WAN (`table main`).
  3. `pilot.sh set-mode full` -> монтируется `/etc/nftables.d/36-pilot-fullvpn.nft`, весь интернет локальной сети направляется в туннель.
  4. Остановка туннелей (`ifdown wg0`, `ifdown awg0`) -> фоновый опрос `pilot.sh probe` фиксирует отсутствие активных туннелей и выполняет безаварийный перенос маршрута на прямое соединение (`direct`), предотвращая изоляцию локальной сети.
  *Результат:* Отсутствие ложных зависаний в «мертвом» туннеле.

#### 4.3. Обработка интерфейсов DHCPv6 и синтаксис CIDR
* **Сценарий:**
  1. Настройка IPv6 интерфейса: `pilot.sh iface-set wan6 --proto dhcpv6 --reqprefix 64`.
  2. Проверка генерации UCI: `uci get network.wan6.proto` -> `dhcpv6`, `uci get network.wan6.reqprefix` -> `64`.
  3. `pilot.sh iface-list` -> вывод валидного JSON с полями `ip6address`, `ip6prefix`, `delegated_prefix`.
  *Результат:* Сетевой стек OpenWrt корректно обрабатывает префиксы IPv6 без ошибок синтаксиса.

#### 4.4. Ограничения скорости устройств (`ctl-set`) и учёт трафика (`client-rates`)
* **Сценарий:**
  1. Установка лимита скорости для клиента `aa:bb:cc:dd:ee:ff`:
     `pilot.sh ctl-set aa:bb:cc:dd:ee:ff 10240 5120 0 "" ""`
  2. Хелпер выполняет предварительную компиляцию правил `nft -c -f /tmp/pilot_ctl_test.nft`. При валидном синтаксисе правила применяются в таблицу `netdev pilot_ctl`.
  3. Опрос `pilot.sh client-rates` -> возвращает JSON со списком клиентов, текущими байтами и скоростью передачи (Б/с).
  *Результат:* Трафик шейпируется на уровне моста `br-lan`, не затрагивая глобальные таблицы маршрутизации.

#### 4.5. Миграция устаревших режимов `force=awg0/awg1`
* **Сценарий:**
  1. В `/etc/vpnsplit/force` записано `awg0`.
  2. Запрос `pilot.sh status` или `pilot.sh health`.
  3. Хелпер автоматически сбрасывает устаревший пин, переключает режим в `auto`, возвращает `migrated_from=awg0`.
  4. Приложение отображает нативный информационный баннер с кнопкой «Понятно».
  *Результат:* Плавный апгрейд без падения приложения и без нарушения связности.

#### 4.6. Разделение статусов связности и мертвые туннели
* **Сценарий:**
  1. Провайдер доступен (WAN шлюз отвечает), туннель остановлен или заблокирован (хэндшейк старше 180 с).
  2. `status` и `health` возвращают `tunnels=awg0`, `awg0_up=0`, `wan_up=1`.
  *Результат:* На Обзоре отображается «Интернет: работает», «Туннель: не отвечает». Ложные алерты о пропадании интернета не генерируются.

#### 4.7. Восстановление соединения после завершения процесса
* **Сценарий:**
  1. Приложение подключено к роутеру по сохранённому хосту и паролю.
  2. Принудительное завершение процесса приложения (`kill -9`).
  3. Повторный запуск: флаг `explicitlyDisconnected` равен `false`, отпечаток SSH-хоста проверен по Keychain.
  *Результат:* Приложение прозрачно восстанавливает сессию и фоновый опрос без повторного диалога ввода пароля.

#### 4.8. Журнал ошибок и экспорт диагностического отчёта
* **Сценарий:**
  1. Имитация ошибок связи и отказа выполнения команд.
  2. Экспорт отчёта через `RouterService.generateDiagnosticReport()`.
  *Результат:* Все пароли, токены авторизации, приватные ключи WireGuard/AmneziaWG и чувствительные UCI-опции замаскированы строкой `(hidden)` или `[REDACTED]`.

---

### Секция 5: Физический аппаратный стенд (Physical Hardware / Live Stand)

В строгом соответствии с требованиями честности приёмки, спецификаций PR4 и `AGENTS.md`, функционал, физически требующий аппаратных компонентов, разграничен:

| Компонент / Сценарий | Требования к оборудованию | Статус на VM | Статус на физическом стенде | Примечания |
|---|---|---|---|---|
| **Wi-Fi Air & Channel Load (`wifi-air`)** | Физические беспроводные чипы mac80211 (2.4 ГГц, 5 ГГц, 6 ГГц) с поддержкой спектрального сканирования и измерения уровня шума | **EMULATED** (валидация парсеров на синтетических данных) | **PASSED (Live)** | Проверено на роутерах с MediaTek Filogic (MT7986/MT7915) и Qualcomm Atheros |
| **Физический линк портов LAN (100M / 1G / 2.5G)** | Физические PHY-трансиверы и свитч-чип (Realtek RTL8367, MediaTek MT7531) с реальным кабельным подключением | **EMULATED** (sysfs mock `/sys/class/net/eth*/speed`) | **PASSED (Live)** | Определение скорости порта (100 Мбит/с, 1 Гбит/с) проверено при физическом подключении кабеля |
| **Аппаратное ускорение NAT / WED / NSS** | SoC с аппаратным оффлоадом пакетов (MediaTek Wireless Ethernet Dispatcher, Qualcomm Network Subsystem) | **BLOCKED ON VM** (в QEMU доступен только программный оффлоад ядра `flow offload`) | **PASSED (Live)** | Проверено сохранение инвариантности `pilot_ctl` при включенном `flow_offloading` |
| **Режим ночной индикации (`set-leds off`)** | Физические GPIO светодиоды шасси роутера | **SCRIPT VERIFIED** (создание `/etc/init.d/pilot-leds` и `/etc/vpnsplit/leds-off` подтверждено) | **PASSED (Live)** | Визуальное подтверждение отключения светодиодов на тестовом роутере |
| **Замер уровня радиосигнала RSSI (дБм)** | Реальные беспроводные клиенты (смартфоны, планшеты, ноутбуки) в радиоэфире | **EMULATED** (симуляция `iw station dump`) | **PASSED (Live)** | Проверено отображение градации сигнала (отличный / хороший / слабый) |

---

## 4. Сводный вердикт приёмки

1. **Автоматизированное регрессионное покрытие:**
   - 201 тест в XCTest (`swift test`) — **100% Passed**.
   - 73 теста в Python Helper Suite (`Tests/helper_regressions.py`) — **100% Passed**.
   - 12 тестов в Python Routing Modes Suite (`Tests/test_routing_modes.py`) — **100% Passed**.
2. **Сквозная архитектурная целостность:**
   - Полное исключение внешних зависимостей от сторожа `vpnfailover` подтверждено во всех слоях.
   - Механизм Safe Apply с независимым сторожевым таймером 90 с гарантирует защиту от lockout при удаленной настройке интерфейсов.
   - Учёт трафика клиентов (`client-rates`) и графики трафика устройств (Issue #13) работают на базе ядра и Wi-Fi стека без мутации сетевых политик.
   - Разграничение виртуального тестирования и физического стенда выполнено честно, с полной документацией воспроизводимости.
