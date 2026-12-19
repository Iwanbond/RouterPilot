import SwiftUI

struct WiFiView: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        ScrollView {
            if let s = service.settings {
                ThemedGlassContainer(spacing: 16) {
                    VStack(alignment: .leading, spacing: 16) {
                        AdaptiveStack {
                            ForEach(s.radios) { r in
                                VStack(alignment: .leading, spacing: 12) {
                                    WiFiCard(radio: r)
                                    if r.on { ChannelLoadCard(id: r.id) }
                                }
                            }
                        }
                        Card(title: L("Подсказки")) { WiFiHints() }
                    }
                    .pagePadding()
                }
            } else {
                PagePlaceholder(icon: "wifi")
            }
        }
        .screenRefreshable()
        .loadWhenConnected {
            let needDevices = service.devices.isEmpty
            async let settings: Void = service.loadSettings()
            async let split: Void = needDevices ? service.loadSplit() : ()
            _ = await (settings, split)
        }
    }
}

struct WiFiHints: View {
    var body: some View {
        Bullet(L("2,4 ГГц бьёт дальше и сквозь стены, 5 ГГц быстрее, но слабее за препятствиями. Одинаковое название у обеих сетей позволит устройствам самим выбирать диапазон."))
        Bullet(L("Если соседские сети мешают, смените канал. На 2,4 ГГц меньше всего пересекаются каналы 1, 6 и 11."))
        Bullet(L("Широкий канал быстрее, но чувствительнее к помехам. На 2,4 ГГц надёжнее 20 МГц."))
        Bullet(L("Каналы с обнаружением радаров (DFS) можно включить отдельно. После выбора такого канала сеть может молчать около минуты, пока роутер слушает радары."))
        Bullet(L("Страна задаёт разрешённые каналы, ширину и мощность. Неверная страна прячет сеть от части устройств."))
        Bullet(L("Скрытая сеть не видна в списке, подключаться к ней придётся вручную по названию."))
    }
}

/// Editable card for one Wi‑Fi band.
struct WiFiCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    let radio: WiFiRadio
    @State private var draft: WiFiRadio
    @State private var showKey = false
    @State private var showDFS = false
    @State private var showAdvanced = false
    @State private var channelResetAfterCountry = false

    init(radio: WiFiRadio) {
        self.radio = radio
        _draft = State(initialValue: radio)
        _showDFS = State(initialValue: radio.currentChannelIsDFS)
    }

    var body: some View {
        Card(title: "Wi‑Fi \(radio.bandTitle)", trailing: radio.on ? L("\(radio.clients) устр.") : L("выключена")) {
            WiFiLiveStatus(radio: radio)
            Toggle(L("Сеть включена"), isOn: $draft.on)
                .toggleStyle(.switch)
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel(L("Название сети"))
                TextField(L("Название"), text: $draft.ssid).inputField(.ssid)
                    .accessibilityIdentifier("wifi.ssid")
            }
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel(L("Пароль"))
                SecretField(prompt: L("Не меньше 8 символов"), text: $draft.key, kind: .newPassword, revealed: $showKey, id: "wifi.key")
                if let p = problem {
                    Text(p).font(.caption).foregroundStyle(.red)
                }
            }
            Toggle(L("Скрытая сеть (не видна в списке)"), isOn: $draft.hidden)
                #if os(iOS)
                .toggleStyle(.switch)
                #else
                .toggleStyle(.checkbox)
                #endif

            Divider()
            if compact {
                VStack(alignment: .leading, spacing: 10) {
                    labeled(L("Защита"), encryptionPicker)
                    labeled(L("Страна"), countryPicker)
                    labeled(L("Канал"), channelPicker)
                    labeled(L("Ширина канала"), widthPicker)
                    labeled(L("Мощность"), powerPicker)
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text(L("Защита")).foregroundStyle(.secondary)
                        encryptionPicker
                    }
                    GridRow {
                        Text(L("Страна")).foregroundStyle(.secondary)
                        countryPicker
                    }
                    GridRow {
                        Text(L("Канал")).foregroundStyle(.secondary)
                        channelPicker
                    }
                    GridRow {
                        Text(L("Ширина канала")).foregroundStyle(.secondary)
                        widthPicker
                    }
                    GridRow {
                        Text(L("Мощность")).foregroundStyle(.secondary)
                        powerPicker
                    }
                }
                .font(.callout)
            }

            Text(L("Страна задаёт, какие каналы, ширина и мощность разрешены и увидят ли сеть ваши устройства. Меняйте её, только если роутер привезён из другой страны или клиенты не видят сеть."))
                .font(.caption).foregroundStyle(.secondary)
            if draft.country != radio.country {
                Text(L("Список каналов уже показан для новой страны. Точный набор драйвер подтвердит после применения."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if channelResetAfterCountry {
                Text(L("Прежний канал в этой стране недоступен, выбран автоматический режим."))
                    .font(.caption).foregroundStyle(.orange)
            }
            if draft.band == "6g", !WiFiChannelPlan.allows6GHz(country: draft.country) {
                Text(L("В этой стране диапазон 6 ГГц для Wi‑Fi не выделен."))
                    .font(.caption).foregroundStyle(.orange)
            }

            Toggle(L("Показать каналы DFS"), isOn: $showDFS)
                #if os(iOS)
                .toggleStyle(.switch)
                #else
                .toggleStyle(.checkbox)
                #endif
            Text(L("DFS — каналы, которые делят эфир с радарами. Их меньше занимают соседи, но после включения роутер около минуты слушает эфир и сеть в это время недоступна."))
                .font(.caption).foregroundStyle(.secondary)
            if channelIsDFS(draft.channel) {
                Text(L("Выбран канал DFS: после применения сеть может пропасть примерно на минуту."))
                    .font(.caption).foregroundStyle(.orange)
            }
            if let widthWarning {
                Text(widthWarning).font(.caption).foregroundStyle(.red)
            }

            WiFiAdvancedSection(draft: $draft, expanded: $showAdvanced, devices: service.devices)

            HStack {
                if !radio.on {
                    Text(L("Сеть выключена")).font(.caption).foregroundStyle(.secondary)
                } else if radio.channel == "auto" {
                    Text(L("Канал выбирается сам")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if draft != radio {
                    Button(L("Отменить")) {
                        draft = radio
                        channelResetAfterCountry = false
                    }
                        .cancelActionButtonStyle()
                }
                Button(L("Применить")) {
                    let r = draft
                    service.requestApply(description: L("Wi‑Fi \(r.bandTitle): новые настройки, устройства могут переподключиться. \(service.applyRollbackNote)")) {
                        await service.saveWiFi(r)
                    }
                }
                .primaryActionButtonStyle()
                .disabled(draft == radio || problem != nil || service.isBusy)
            }
            if draft != radio {
                Text(changeNote)
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .onChange(of: radio) { _, new in
            draft = new
            channelResetAfterCountry = false
            if new.currentChannelIsDFS { showDFS = true }
        }
        .onChange(of: draft.country) { _, _ in
            channelResetAfterCountry = draft.resetChannelIfUnavailable(reportedCountry: radio.country)
            if draft.currentChannelIsDFS { showDFS = true }
        }
    }

    private func labeled(_ title: String, _ control: some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            FieldLabel(title)
            control
        }
    }

    private var encryptionPicker: some View {
        Picker("", selection: $draft.encryption) {
            ForEach(encryptionChoices, id: \.id) { e in Text(e.title).tag(e.id) }
        }
        .labelsHidden()
    }

    private var countryPicker: some View {
        Picker("", selection: $draft.country) {
            ForEach(countryChoices) { c in Text(c.title).tag(c.code) }
        }
        .labelsHidden()
    }

    private var channelPicker: some View {
        Picker("", selection: $draft.channel) {
            Text(L("Автоматически")).tag("auto")
            ForEach(draft.channelChoices(includeDFS: showDFS, reportedCountry: radio.country), id: \.self) { c in
                Text(channelTitle(c)).tag(c)
            }
        }
        .labelsHidden()
    }

    private var widthPicker: some View {
        Picker("", selection: $draft.htmode) {
            ForEach(radio.widthChoices, id: \.self) { m in Text(WiFiRadio.widthTitle(m)).tag(m) }
        }
        .labelsHidden()
    }

    private var powerPicker: some View {
        Picker("", selection: $draft.txpower) {
            ForEach(powerChoices, id: \.id) { p in Text(p.title).tag(p.id) }
        }
        .labelsHidden()
    }

    private var encryptionChoices: [(id: String, title: String)] {
        var list = WiFiRadio.encryptions
        if !list.contains(where: { $0.id == radio.encryption }), !radio.encryption.isEmpty {
            list.insert((radio.encryption, radio.encryption), at: 0)
        }
        return list
    }

    private var countryChoices: [WiFiCountry] {
        var list = WiFiCountry.all
        if !draft.country.isEmpty, !list.contains(where: { $0.code == draft.country }) {
            list.insert(WiFiCountry.named(draft.country), at: 1)
        }
        return list
    }

    private var powerChoices: [(id: String, title: String)] {
        var list = WiFiRadio.powers
        if !list.contains(where: { $0.id == radio.txpower }) {
            list.append((radio.txpower, L("\(radio.txpower) дБм")))
        }
        return list
    }

    private func channelTitle(_ channel: String) -> String {
        if channelIsDFS(channel) {
            return L("\(channel) · DFS")
        }
        return channel
    }

    private func channelIsDFS(_ channel: String) -> Bool {
        if draft.country.uppercased() == radio.country.uppercased(), draft.dfsChannels.contains(channel) {
            return true
        }
        return WiFiChannelPlan.isDFS(channel: channel, band: draft.band, country: draft.country)
            || WiFiChannelPlan.isDFS(channel: channel, band: draft.band)
    }

    private var widthWarning: String? {
        WiFiChannelPlan.warning(channel: draft.channel, htmode: draft.htmode, band: draft.band)
    }

    private var changeNote: String {
        let base: String
        if draft.key != radio.key || draft.ssid != radio.ssid {
            base = L("После применения Wi‑Fi перезапустится, устройства переподключатся сами, если не менялись название и пароль. Иначе на каждом устройстве сеть надо выбрать заново.")
        } else {
            base = L("После применения Wi‑Fi перезапустится, устройства переподключатся сами.")
        }
        var parts = [base]
        if draft.encryption == "sae", radio.encryption != "sae" {
            parts.append(L("Только WPA3: старые телефоны, телевизоры и умные устройства могут перестать подключаться."))
        }
        if !draft.wmm {
            parts.append(L("Без WMM скорость упадёт до старых режимов 802.11a/g."))
        }
        return parts.joined(separator: " ")
    }

    private var problem: String? {
        WiFiValidator.problem(radio: draft)
    }
}

struct WiFiLiveStatus: View {
    let radio: WiFiRadio

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            InfoRow(L("Сейчас в эфире"), radio.on ? radio.liveStatusLine : L("сеть выключена"))
            if radio.on {
                Text(L("Это фактические мощность, стандарт, частота и уровень шума. Их задаёт драйвер, а не только выбранные пункты."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct WiFiAdvancedSection: View {
    @Binding var draft: WiFiRadio
    @Binding var expanded: Bool
    let devices: [LANDevice]

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(L("WMM (приоритет голоса и видео)"), isOn: $draft.wmm)
                    .toggleStyle(.switch)
                Text(L("WMM нужен современным скоростям. Выключайте только если очень старое устройство не подключается. Без WMM скорость ограничивается режимами 802.11a/g."))
                    .font(.caption).foregroundStyle(.secondary)
                if !draft.wmm {
                    Text(L("WMM выключен: клиенты не смогут использовать Wi‑Fi 4/5/6 на полной скорости."))
                        .font(.caption).foregroundStyle(.orange)
                }

                Toggle(L("Изолировать клиентов друг от друга"), isOn: $draft.isolate)
                    .toggleStyle(.switch)
                Text(L("Устройства в этой сети видят интернет и роутер, но не видят друг друга. Полезно для гостевой сети и умных устройств."))
                    .font(.caption).foregroundStyle(.secondary)

                WiFiMACFilterEditor(draft: $draft, devices: devices)

                Picker(L("Защита служебных кадров"), selection: $draft.ieee80211w) {
                    Text(L("Как решит драйвер")).tag("")
                    Text(L("Выключена")).tag("0")
                    Text(L("По возможности")).tag("1")
                    Text(L("Обязательна")).tag("2")
                }
                Text(L("Защита служебных кадров (802.11w) мешает подделке отключения. Для WPA3 она обязательна. Старые клиенты могут не подключиться, если поставить «Обязательна»."))
                    .font(.caption).foregroundStyle(.secondary)

                Toggle(L("Отключать клиентов со слабым сигналом"), isOn: $draft.disassocLowAck)
                    .toggleStyle(.switch)
                Text(L("Роутер сбрасывает устройство, которое перестало отвечать. Обычно лучше оставить включённым. Выключите, если клиент на краю покрытия постоянно отваливается."))
                    .font(.caption).foregroundStyle(.secondary)

                Toggle(L("Групповые пакеты отправлять каждому отдельно"), isOn: $draft.multicastToUnicast)
                    .toggleStyle(.switch)
                Text(L("Помогает IPTV и обнаружению устройств в сети. На загруженной сети может чуть снизить скорость."))
                    .font(.caption).foregroundStyle(.secondary)

                if draft.band == "2g" {
                    Toggle(L("Разрешить 40 МГц даже рядом с соседскими сетями"), isOn: $draft.noscan)
                        .toggleStyle(.switch)
                    Text(L("Обычно роутер сужает канал до 20 МГц, если рядом много сетей. Включайте только если эфир свободен и нужна большая скорость."))
                        .font(.caption).foregroundStyle(.secondary)
                }

                Divider()
                Text(L("Роуминг между точками доступа"))
                    .font(.headline)
                Text(L("Эти пункты нужны, когда дома несколько точек с одним именем сети. На одном роутере их обычно можно не трогать."))
                    .font(.caption).foregroundStyle(.secondary)

                Toggle(L("Быстрый роуминг (802.11r)"), isOn: $draft.ieee80211r)
                    .toggleStyle(.switch)
                Text(L("Телефон переключается между точками без полной повторной проверки пароля. Некоторые старые устройства из‑за этого не подключаются."))
                    .font(.caption).foregroundStyle(.secondary)
                if draft.ieee80211r {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Идентификатор группы роуминга"))
                        TextField("4f57", text: $draft.mobilityDomain)
                            .inputField(.hostname)
                        Text(L("Четыре шестнадцатеричные цифры. На всех точках одной сети значение должно совпадать."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle(L("Роуминг через кабель, а не по воздуху"), isOn: $draft.ftOverDS)
                        .toggleStyle(.switch)
                    Text(L("Точки обмениваются ключами по Ethernet. Включайте, если точки соединены кабелем."))
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle(L("Ключи роуминга считает сам роутер"), isOn: $draft.ftPSKGenerateLocal)
                        .toggleStyle(.switch)
                }

                Toggle(L("Подсказки соседних точек (802.11k)"), isOn: $draft.ieee80211k)
                    .toggleStyle(.switch)
                Text(L("Роутер сообщает клиенту список соседних точек, чтобы тот быстрее нашёл лучшую."))
                    .font(.caption).foregroundStyle(.secondary)

                Toggle(L("Просьба перейти на лучшую точку (802.11v)"), isOn: $draft.bssTransition)
                    .toggleStyle(.switch)
                Text(L("Роутер может предложить устройству перейти на другую точку, если там свободнее."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 10)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Дополнительно"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                if !expanded {
                    Text(L("Фильтр устройств, изоляция, WMM, защита кадров и роуминг"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct WiFiMACFilterEditor: View {
    @Binding var draft: WiFiRadio
    let devices: [LANDevice]
    @State private var manualMAC = ""
    @State private var pickMAC = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L("Фильтр по устройствам"), selection: $draft.macfilter) {
                Text(L("Выключен")).tag("disable")
                Text(L("Пускать только выбранные")).tag("allow")
                Text(L("Не пускать выбранные")).tag("deny")
            }
            Text(filterHint)
                .font(.caption).foregroundStyle(.secondary)

            if draft.macfilter != "disable" {
                ForEach(draft.maclist, id: \.self) { mac in
                    HStack {
                        Text(deviceTitle(mac))
                        Spacer()
                        Text(mac).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .sensitiveAddress(mac)
                        Button {
                            draft.maclist.removeAll { $0 == mac }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help(L("Убрать из списка"))
                    }
                }
                if !knownDevices.isEmpty {
                    Picker(L("Добавить известное устройство"), selection: $pickMAC) {
                        Text(L("Выберите устройство")).tag("")
                        ForEach(knownDevices, id: \.mac) { d in
                            Text(d.displayName).tag(d.mac.lowercased())
                        }
                    }
                    .onChange(of: pickMAC) { _, mac in
                        addMAC(mac)
                        pickMAC = ""
                    }
                }
                HStack {
                    TextField(L("MAC-адрес"), text: $manualMAC)
                        .inputField(.address)
                    Button(L("Добавить")) { addMAC(manualMAC) }
                        .disabled(WiFiMAC.normalize(manualMAC) == nil)
                }
                if draft.macfilter == "allow", draft.maclist.isEmpty {
                    Text(L("Список пуст: в режиме «только выбранные» никто не подключится."))
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private var filterHint: String {
        switch draft.macfilter {
        case "allow":
            return L("Подключатся только устройства из списка. Удобно для узкой сети, но новый телефон придётся добавить вручную.")
        case "deny":
            return L("Устройства из списка не смогут подключиться. Остальные работают как обычно.")
        default:
            return L("Фильтр выключен: к сети может подключиться любое устройство с верным паролем.")
        }
    }

    private var knownDevices: [LANDevice] {
        var seen = Set<String>()
        return devices.filter { d in
            guard let mac = WiFiMAC.normalize(d.mac) else { return false }
            if draft.maclist.contains(mac) { return false }
            return seen.insert(mac).inserted
        }
    }

    private func deviceTitle(_ mac: String) -> String {
        devices.first { WiFiMAC.normalize($0.mac) == mac }?.displayName ?? L("Устройство")
    }

    private func addMAC(_ raw: String) {
        guard let mac = WiFiMAC.normalize(raw) else { return }
        if !draft.maclist.contains(mac) { draft.maclist.append(mac) }
        manualMAC = ""
    }
}

public enum WiFiValidator {
    public static func problem(ssid: String, key: String) -> String? {
        if ssid.trimmingCharacters(in: .whitespaces).isEmpty { return L("Название не может быть пустым.") }
        if ssid.utf8.count > 32 { return L("Название сети не может превышать 32 байта (в UTF-8).") }
        if ssid.contains(where: { $0.isNewline || ($0.isASCII && ($0.asciiValue! < 0x20 || $0.asciiValue! == 0x7F)) }) { return L("Название сети не может содержать управляющие символы и переводы строк.") }
        let isPrintableASCII = key.allSatisfy { $0.isASCII && $0.asciiValue! >= 0x20 && $0.asciiValue! <= 0x7E }
        let is64Hex = key.count == 64 && key.allSatisfy { $0.isHexDigit }
        if !isPrintableASCII {
            return L("Пароль Wi‑Fi может содержать только печатные символы ASCII.")
        }
        if key.count < 8 {
            return L("Пароль короче 8 символов.")
        }
        if key.count > 63 && !is64Hex {
            return L("Пароль длиннее 63 символов (допускается ровно 64 только в виде 16-ричного ключа).")
        }
        return nil
    }

    static func problem(radio: WiFiRadio) -> String? {
        if let basic = problem(ssid: radio.ssid, key: radio.key) { return basic }
        if !WiFiCountry.isValidCode(radio.country) {
            return L("Код страны должен состоять из двух латинских букв.")
        }
        if let width = WiFiChannelPlan.warning(channel: radio.channel, htmode: radio.htmode, band: radio.band) {
            return width
        }
        if radio.ieee80211r {
            let md = radio.mobilityDomain
            if !md.isEmpty, md.count != 4 || !md.allSatisfy(\.isHexDigit) {
                return L("Идентификатор группы роуминга — ровно 4 шестнадцатеричные цифры.")
            }
        }
        if radio.macfilter != "disable" {
            for mac in radio.maclist where WiFiMAC.normalize(mac) == nil {
                return L("В списке фильтра есть неверный MAC-адрес.")
            }
        }
        return nil
    }
}
