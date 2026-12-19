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
        .loadWhenConnected { await service.loadSettings() }
    }
}

struct WiFiHints: View {
    var body: some View {
        Bullet(L("2,4 ГГц бьёт дальше и сквозь стены, 5 ГГц быстрее, но слабее за препятствиями. Одинаковое название у обеих сетей позволит устройствам самим выбирать диапазон."))
        Bullet(L("Если соседские сети мешают, смените канал. На 2,4 ГГц меньше всего пересекаются каналы 1, 6 и 11."))
        Bullet(L("Широкий канал быстрее, но чувствительнее к помехам. На 2,4 ГГц надёжнее 20 МГц."))
        Bullet(L("Каналы с обнаружением радаров (DFS) не показываются: на них сеть может пропадать на минуту."))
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

    init(radio: WiFiRadio) {
        self.radio = radio
        _draft = State(initialValue: radio)
    }

    var body: some View {
        Card(title: "Wi‑Fi \(radio.bandTitle)", trailing: radio.on ? L("\(radio.clients) устр.") : L("выключена")) {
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
                    VStack(alignment: .leading, spacing: 2) { FieldLabel(L("Защита")); encryptionPicker }
                    VStack(alignment: .leading, spacing: 2) { FieldLabel(L("Канал")); channelPicker }
                    VStack(alignment: .leading, spacing: 2) { FieldLabel(L("Ширина канала")); widthPicker }
                    VStack(alignment: .leading, spacing: 2) { FieldLabel(L("Мощность")); powerPicker }
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text(L("Защита")).foregroundStyle(.secondary)
                        encryptionPicker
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

            HStack {
                if !radio.on {
                    Text(L("Сеть выключена")).font(.caption).foregroundStyle(.secondary)
                } else if radio.channel == "auto" {
                    Text(L("Канал выбирается сам")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if draft != radio {
                    Button(L("Отменить")) { draft = radio }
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
        .onChange(of: radio) { _, new in draft = new }
    }

    private var encryptionPicker: some View {
        Picker("", selection: $draft.encryption) {
            ForEach(encryptionChoices, id: \.id) { e in Text(e.title).tag(e.id) }
        }
        .labelsHidden()
    }

    private var channelPicker: some View {
        Picker("", selection: $draft.channel) {
            Text(L("Автоматически")).tag("auto")
            ForEach(radio.channelChoices, id: \.self) { c in Text(c).tag(c) }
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

    private var powerChoices: [(id: String, title: String)] {
        var list = WiFiRadio.powers
        if !list.contains(where: { $0.id == radio.txpower }) {
            list.append((radio.txpower, L("\(radio.txpower) дБм")))
        }
        return list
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
        return parts.joined(separator: " ")
    }

    private var problem: String? {
        WiFiValidator.problem(ssid: draft.ssid, key: draft.key)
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
}
