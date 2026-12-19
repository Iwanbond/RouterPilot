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
    @State private var showCurrentKey = false
    @State private var changingPassword = false
    @State private var newPassword = ""
    @State private var showNewKey = false
    @State private var showDFS = false
    @State private var showAdvanced = false
    @State private var channelResetAfterCountry = false
    @State private var channelResetAfterDFS = false

    init(radio: WiFiRadio) {
        self.radio = radio
        _draft = State(initialValue: radio)
        _showDFS = State(initialValue: radio.currentChannelIsDFS && radio.hasDFSChannels(reportedCountry: radio.country))
    }

    private var availableDFS: [String] {
        draft.availableDFSChannels(reportedCountry: radio.country)
    }

    private var channelFieldTitle: String {
        if showDFS, !availableDFS.isEmpty {
            return L("Канал (включая DFS)")
        }
        return L("Канал")
    }

    var body: some View {
        let dfsChannels = availableDFS
        Card(title: "Wi‑Fi \(radio.bandTitle)", trailing: radio.on ? L("\(radio.clients) устр.") : L("выключена")) {
            VStack(alignment: .leading, spacing: 16) {
                WiFiLiveStatus(radio: radio)

                Divider()

                VStack(alignment: .leading, spacing: 14) {
                    WiFiToggleRow(title: L("Сеть включена"), isOn: $draft.on)

                    VStack(alignment: .leading, spacing: 8) {
                        WiFiFieldTitle(L("Название сети"))
                        TextField(L("Название"), text: $draft.ssid).inputField(.ssid)
                            .themedFont(.body)
                            .accessibilityIdentifier("wifi.ssid")
                    }

                    passwordSection

                    if let p = problem {
                        Text(p)
                            .themedFont(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    WiFiToggleRow(title: L("Скрытая сеть (не видна в списке)"), isOn: $draft.hidden, checkboxOnMac: true)
                }

                Divider()

                VStack(alignment: .leading, spacing: 12) {
                    if compact {
                        WiFiLabeledControl(title: L("Защита")) { encryptionPicker }
                        WiFiLabeledControl(title: L("Страна")) { countryPicker }
                        WiFiLabeledControl(title: channelFieldTitle) { channelPicker }
                        if !dfsChannels.isEmpty {
                            dfsControl(channels: dfsChannels)
                        }
                        WiFiLabeledControl(title: L("Ширина канала")) { widthPicker }
                        WiFiLabeledControl(title: L("Мощность")) { powerPicker }
                    } else {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                            GridRow {
                                Text(L("Защита")).foregroundStyle(.secondary)
                                encryptionPicker
                            }
                            GridRow {
                                Text(L("Страна")).foregroundStyle(.secondary)
                                countryPicker
                            }
                            GridRow {
                                Text(channelFieldTitle).foregroundStyle(.secondary)
                                channelPicker
                            }
                        }
                        .themedFont(.callout)

                        if !dfsChannels.isEmpty {
                            dfsControl(channels: dfsChannels)
                        }

                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                            GridRow {
                                Text(L("Ширина канала")).foregroundStyle(.secondary)
                                widthPicker
                            }
                            GridRow {
                                Text(L("Мощность")).foregroundStyle(.secondary)
                                powerPicker
                            }
                        }
                        .themedFont(.callout)
                    }

                    if draft.country != radio.country {
                        Text(L("Список каналов уже показан для новой страны. Точный набор драйвер подтвердит после применения."))
                            .themedFont(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if channelResetAfterCountry {
                        Text(L("Прежний канал в этой стране недоступен, выбран автоматический режим."))
                            .themedFont(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if channelResetAfterDFS {
                        Text(L("DFS-канал сброшен на «Автоматически»."))
                            .themedFont(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if draft.band == "6g", !WiFiChannelPlan.allows6GHz(country: draft.country) {
                        Text(L("В этой стране диапазон 6 ГГц для Wi‑Fi не выделен."))
                            .themedFont(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if channelIsDFS(draft.channel) {
                        Text(L("Выбран канал DFS: после применения сеть может пропасть примерно на минуту."))
                            .themedFont(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let widthWarning {
                        Text(widthWarning)
                            .themedFont(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text(L("Страна задаёт разрешённые каналы, ширину и мощность. Меняйте её, только если роутер из другого региона или устройства не видят сеть."))
                        .themedFont(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()
                WiFiAdvancedSection(draft: $draft, expanded: $showAdvanced, devices: service.devices)

                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        if !radio.on {
                            Text(L("Сеть выключена")).themedFont(.footnote).foregroundStyle(.secondary)
                        } else if radio.channel == "auto" {
                            Text(L("Канал выбирается сам")).themedFont(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if hasChanges {
                            Button(L("Отменить")) {
                                draft = radio
                                changingPassword = false
                                newPassword = ""
                                showNewKey = false
                                channelResetAfterCountry = false
                                channelResetAfterDFS = false
                                showDFS = radio.currentChannelIsDFS && radio.hasDFSChannels(reportedCountry: radio.country)
                            }
                            .cancelActionButtonStyle()
                        }
                        Button(L("Применить")) {
                            var payload = draft
                            // Never send `key=` unless the user explicitly chose to change the password;
                            // `pilot.sh set-wifi` preserves the router's existing password when omitted.
                            payload.key = changingPassword ? newPassword : ""
                            let applyNote = changingPassword
                                ? L("Wi‑Fi \(payload.bandTitle): будет изменён пароль, все устройства (включая умный дом) отключатся и потребуют новый пароль. \(service.applyRollbackNote)")
                                : L("Wi‑Fi \(payload.bandTitle): новые настройки, устройства могут переподключиться. \(service.applyRollbackNote)")
                            service.requestApply(description: applyNote) {
                                await service.saveWiFi(payload)
                            }
                        }
                        .primaryActionButtonStyle()
                        .disabled(!hasChanges || problem != nil || service.isBusy)
                    }
                    if hasChanges {
                        Text(changeNote)
                            .themedFont(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .onChange(of: radio) { _, new in
            draft = new
            changingPassword = false
            newPassword = ""
            showCurrentKey = false
            showNewKey = false
            channelResetAfterCountry = false
            channelResetAfterDFS = false
            showDFS = new.currentChannelIsDFS && new.hasDFSChannels(reportedCountry: new.country)
        }
        .onChange(of: draft.country) { _, _ in
            channelResetAfterDFS = false
            channelResetAfterCountry = draft.resetChannelIfUnavailable(reportedCountry: radio.country)
            if !draft.hasDFSChannels(reportedCountry: radio.country) {
                showDFS = false
            } else if draft.currentChannelIsDFS {
                showDFS = true
            }
        }
        .onChange(of: showDFS) { _, includeDFS in
            if includeDFS {
                channelResetAfterDFS = false
            } else if draft.resetChannelIfDFS(reportedCountry: radio.country) {
                channelResetAfterDFS = true
            }
        }
        .onChange(of: draft.channel) { _, newChannel in
            if newChannel != "auto" {
                channelResetAfterDFS = false
                channelResetAfterCountry = false
            }
        }
    }

    @ViewBuilder
    private func dfsControl(channels: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            WiFiToggleRow(title: L("Показать каналы DFS"), isOn: $showDFS, checkboxOnMac: true)
            if showDFS {
                let summary = WiFiChannelPlan.formatChannelSummary(channels)
                Text(L("В список «Канал» добавлены DFS (\(channels.count)): \(summary). После выбора такого канала роутер около минуты слушает радары."))
                    .themedFont(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var encryptionPicker: some View {
        Picker("", selection: $draft.encryption) {
            ForEach(encryptionChoices, id: \.id) { e in Text(e.title).tag(e.id) }
        }
        .labelsHidden()
        .accessibilityLabel(L("Защита"))
    }

    private var countryPicker: some View {
        Picker("", selection: $draft.country) {
            ForEach(countryChoices) { c in Text(c.title).tag(c.code) }
        }
        .labelsHidden()
        .accessibilityLabel(L("Страна"))
    }

    private var channelPicker: some View {
        Picker("", selection: $draft.channel) {
            Text(L("Автоматически")).tag("auto")
            ForEach(draft.channelChoices(includeDFS: showDFS, reportedCountry: radio.country), id: \.self) { c in
                Text(channelTitle(c)).tag(c)
            }
        }
        .labelsHidden()
        .accessibilityLabel(channelFieldTitle)
    }

    private var widthPicker: some View {
        Picker("", selection: $draft.htmode) {
            ForEach(radio.widthChoices, id: \.self) { m in Text(WiFiRadio.widthTitle(m)).tag(m) }
        }
        .labelsHidden()
        .accessibilityLabel(L("Ширина канала"))
    }

    private var powerPicker: some View {
        Picker("", selection: $draft.txpower) {
            ForEach(powerChoices, id: \.id) { p in Text(p.title).tag(p.id) }
        }
        .labelsHidden()
        .accessibilityLabel(L("Мощность"))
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
        draft.isDFSChannel(channel, reportedCountry: radio.country)
    }

    private var widthWarning: String? {
        WiFiChannelPlan.warning(channel: draft.channel, htmode: draft.htmode, band: draft.band)
    }

    @ViewBuilder
    private var passwordSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            WiFiFieldTitle(L("Пароль"))

            if changingPassword {
                SecretField(
                    prompt: L("Новый пароль (не меньше 8 символов)"),
                    text: $newPassword,
                    kind: .newPassword,
                    revealed: $showNewKey,
                    id: "wifi.key"
                )
                Text(L("После смены пароля все подключённые устройства (включая умный дом) отключатся — новый пароль придётся ввести на каждом из них."))
                    .themedFont(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)

                Button(L("Не менять")) {
                    changingPassword = false
                    newPassword = ""
                    showNewKey = false
                }
                .themedFont(.subheadline, weight: .medium)
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .accessibilityIdentifier("wifi.key.cancelChange")
            } else {
                if !radio.key.isEmpty {
                    HStack(spacing: 12) {
                        Text(showCurrentKey ? radio.key : "••••••••••••")
                            .font(.body.monospaced())
                            .foregroundStyle(showCurrentKey ? .primary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 12)

                        Button {
                            showCurrentKey.toggle()
                        } label: {
                            Image(systemName: showCurrentKey ? "eye.slash" : "eye")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showCurrentKey ? L("Скрыть пароль") : L("Показать пароль"))
                    }
                    .frame(minHeight: 44)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    Text(L("Текущий пароль сохранён на роутере и не изменится, пока вы не нажмёте «Изменить пароль»."))
                        .themedFont(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(L("Изменить пароль")) {
                    changingPassword = true
                    newPassword = ""
                    showNewKey = false
                }
                .themedFont(.subheadline, weight: .medium)
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .accessibilityIdentifier("wifi.key.change")
            }
        }
    }

    private var hasChanges: Bool {
        draft != radio || (changingPassword && !newPassword.isEmpty)
    }

    private var changeNote: String {
        let base: String
        if changingPassword || draft.ssid != radio.ssid {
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
        WiFiValidator.problem(radio: draft, newPassword: changingPassword ? newPassword : nil)
    }
}

struct WiFiLiveStatus: View {
    let radio: WiFiRadio

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            InfoRow(L("Сейчас в эфире"), radio.on ? radio.liveStatusLine : L("сеть выключена"))
            if radio.on {
                Text(L("Это фактические мощность, стандарт, частота и уровень шума. Их задаёт драйвер, а не только выбранные пункты."))
                    .themedFont(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct WiFiFieldTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .themedFont(.subheadline, weight: .medium)
            .foregroundStyle(.secondary)
    }
}

private struct WiFiSectionHeader: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .themedFont(.subheadline, weight: .semibold)
            .foregroundStyle(.secondary)
    }
}

private struct WiFiToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var checkboxOnMac: Bool = false

    var body: some View {
        let toggle = Toggle(isOn: $isOn) {
            Text(title)
                .themedFont(.body)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        #if os(iOS)
        toggle
            .toggleStyle(.switch)
            .frame(minHeight: 36)
            .padding(.trailing, 2)
        #else
        if checkboxOnMac {
            toggle.toggleStyle(.checkbox)
        } else {
            toggle.toggleStyle(.switch)
        }
        #endif
    }
}

private struct WiFiLabeledControl<Control: View>: View {
    @Environment(\.isCompactWidth) private var compact
    let title: String
    @ViewBuilder let control: Control

    var body: some View {
        if compact {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    Text(title)
                        .themedFont(.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    control
                        .themedFont(.body)
                }
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    WiFiFieldTitle(title)
                    control
                        .themedFont(.body)
                        .frame(minHeight: 36, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            LabeledContent {
                control
            } label: {
                Text(title).foregroundStyle(.secondary)
            }
            .themedFont(.callout)
        }
    }
}

struct WiFiAdvancedSection: View {
    @Binding var draft: WiFiRadio
    @Binding var expanded: Bool
    let devices: [LANDevice]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    expanded.toggle()
                }
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Дополнительно"))
                            .themedFont(.headline)
                            .foregroundStyle(.primary)
                        if !expanded {
                            Text(L("Фильтр устройств, изоляция, WMM, защита кадров и роуминг"))
                                .themedFont(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("wifi.advanced.toggle")

            if expanded {
                VStack(alignment: .leading, spacing: 16) {
                    // Group 1: Clients & compatibility
                    VStack(alignment: .leading, spacing: 12) {
                        WiFiSectionHeader(L("Клиенты и совместимость"))

                        WiFiToggleRow(title: L("WMM (приоритет голоса и видео)"), isOn: $draft.wmm)
                        if !draft.wmm {
                            Text(L("WMM выключен: клиенты не смогут использовать Wi‑Fi 4/5/6 на полной скорости."))
                                .themedFont(.footnote)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        WiFiToggleRow(title: L("Отключать клиентов со слабым сигналом"), isOn: $draft.disassocLowAck)
                        WiFiToggleRow(title: L("Групповые пакеты отправлять каждому отдельно"), isOn: $draft.multicastToUnicast)

                        if draft.band == "2g" {
                            WiFiToggleRow(title: L("Разрешить 40 МГц даже рядом с соседскими сетями"), isOn: $draft.noscan)
                        }

                        Text(compatibilityFooter)
                            .themedFont(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()

                    // Group 2: Security & access
                    VStack(alignment: .leading, spacing: 12) {
                        WiFiSectionHeader(L("Безопасность и доступ"))

                        WiFiToggleRow(title: L("Изолировать клиентов друг от друга"), isOn: $draft.isolate)

                        WiFiLabeledControl(title: L("Защита служебных кадров (802.11w)")) {
                            Picker("", selection: $draft.ieee80211w) {
                                Text(L("Как решит драйвер")).tag("")
                                Text(L("Выключена")).tag("0")
                                Text(L("По возможности")).tag("1")
                                Text(L("Обязательна")).tag("2")
                            }
                            .labelsHidden()
                            .accessibilityLabel(L("Защита служебных кадров (802.11w)"))
                        }

                        WiFiMACFilterEditor(draft: $draft, devices: devices)

                        Text(L("Изоляция скрывает устройства друг от друга, 802.11w защищает от подделки отключений (обязательна для WPA3), а фильтр по MAC ограничивает доступ по списку."))
                            .themedFont(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()

                    // Group 3: Roaming
                    VStack(alignment: .leading, spacing: 12) {
                        WiFiSectionHeader(L("Роуминг между точками доступа"))

                        WiFiToggleRow(title: L("Быстрый роуминг (802.11r)"), isOn: $draft.ieee80211r)
                        if draft.ieee80211r {
                            VStack(alignment: .leading, spacing: 8) {
                                WiFiFieldTitle(L("Идентификатор группы роуминга"))
                                TextField("4f57", text: $draft.mobilityDomain)
                                    .inputField(.hostname)
                                    .themedFont(.body)
                                Text(L("Четыре шестнадцатеричные цифры. На всех точках одной сети значение должно совпадать."))
                                    .themedFont(.footnote)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            WiFiToggleRow(title: L("Роуминг через кабель, а не по воздуху"), isOn: $draft.ftOverDS)
                            WiFiToggleRow(title: L("Ключи роуминга считает сам роутер"), isOn: $draft.ftPSKGenerateLocal)
                        }

                        WiFiToggleRow(title: L("Подсказки соседних точек (802.11k)"), isOn: $draft.ieee80211k)
                        WiFiToggleRow(title: L("Просьба перейти на лучшую точку (802.11v)"), isOn: $draft.bssTransition)

                        Text(L("Нужно, когда дома несколько точек с одним именем сети: 802.11r ускоряет переключение (старые устройства могут не подключиться), а 802.11k/v помогают выбрать лучшую точку."))
                            .themedFont(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private var compatibilityFooter: String {
        if draft.band == "2g" {
            return L("WMM нужен для полных скоростей Wi‑Fi. Сброс слабых клиентов и преобразование групповых пакетов улучшают стабильность и IPTV, а 40 МГц рядом с соседями стоит включать только в свободном эфире.")
        }
        return L("WMM нужен для полных скоростей Wi‑Fi. Сброс слабых клиентов улучшает стабильность, а преобразование групповых пакетов помогает IPTV и обнаружению устройств.")
    }
}

struct WiFiMACFilterEditor: View {
    @Binding var draft: WiFiRadio
    let devices: [LANDevice]
    @State private var manualMAC = ""
    @State private var pickMAC = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WiFiLabeledControl(title: L("Фильтр по устройствам")) {
                Picker("", selection: $draft.macfilter) {
                    Text(L("Выключен")).tag("disable")
                    Text(L("Пускать только выбранные")).tag("allow")
                    Text(L("Не пускать выбранные")).tag("deny")
                }
                .labelsHidden()
                .accessibilityLabel(L("Фильтр по устройствам"))
            }

            if draft.macfilter != "disable" {
                ForEach(draft.maclist, id: \.self) { mac in
                    HStack(spacing: 10) {
                        Text(deviceTitle(mac))
                            .themedFont(.body)
                        Spacer()
                        Text(mac).font(.footnote.monospaced()).foregroundStyle(.secondary)
                            .sensitiveAddress(mac)
                        Button {
                            draft.maclist.removeAll { $0 == mac }
                        } label: {
                            Image(systemName: "minus.circle")
                                .font(.body)
                                .frame(minWidth: 36, minHeight: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .help(L("Убрать из списка"))
                    }
                }
                if !knownDevices.isEmpty {
                    WiFiLabeledControl(title: L("Добавить известное устройство")) {
                        Picker("", selection: $pickMAC) {
                            Text(L("Выберите устройство")).tag("")
                            ForEach(knownDevices, id: \.mac) { d in
                                Text(d.displayName).tag(d.mac.lowercased())
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel(L("Добавить известное устройство"))
                        .onChange(of: pickMAC) { _, mac in
                            addMAC(mac)
                            pickMAC = ""
                        }
                    }
                }
                HStack(spacing: 10) {
                    TextField(L("MAC-адрес"), text: $manualMAC)
                        .inputField(.address)
                        .themedFont(.body)
                    Button(L("Добавить")) { addMAC(manualMAC) }
                        .themedFont(.subheadline, weight: .medium)
                        .buttonStyle(.bordered)
                        .disabled(WiFiMAC.normalize(manualMAC) == nil)
                }
                if draft.macfilter == "allow", draft.maclist.isEmpty {
                    Text(L("Список пуст: в режиме «только выбранные» никто не подключится."))
                        .themedFont(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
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
    public static func problem(ssid: String) -> String? {
        if ssid.trimmingCharacters(in: .whitespaces).isEmpty { return L("Название не может быть пустым.") }
        if ssid.utf8.count > 32 { return L("Название сети не может превышать 32 байта (в UTF-8).") }
        if ssid.contains(where: { $0.isNewline || ($0.isASCII && ($0.asciiValue! < 0x20 || $0.asciiValue! == 0x7F)) }) { return L("Название сети не может содержать управляющие символы и переводы строк.") }
        return nil
    }

    public static func problem(key: String) -> String? {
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

    public static func problem(ssid: String, key: String) -> String? {
        if let s = problem(ssid: ssid) { return s }
        return problem(key: key)
    }

    static func problem(radio: WiFiRadio, newPassword: String? = nil) -> String? {
        if let basic = problem(ssid: radio.ssid) { return basic }
        if let newPassword {
            if let keyProblem = problem(key: newPassword) { return keyProblem }
        } else if !radio.key.isEmpty {
            if let keyProblem = problem(key: radio.key) { return keyProblem }
        }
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
