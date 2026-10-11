import SwiftUI
import AppKit

/// The router as a device: identity, administrator, LEDs, scheduled reboot,
/// backups and maintenance.
struct SystemView: View {
    @Environment(RouterService.self) private var service
    @State private var hostnameDraft = ""
    @State private var zoneDraft: TimeZoneChoice?
    @State private var confirmReboot = false

    var body: some View {
        ScrollView {
            if let s = service.settings {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        routerCard(s)
                        infoCard(s)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        AdminCard(settings: s)
                        VStack(spacing: 16) {
                            ledsCard(s)
                            RebootScheduleCard(settings: s)
                        }
                    }
                    HStack(alignment: .top, spacing: 16) {
                        BackupCard()
                        maintenanceCard
                    }
                }
                .padding(20)
            } else {
                PagePlaceholder(icon: "gearshape")
            }
        }
        .loadWhenConnected { await service.loadSettings(); seed() }
        .onChange(of: service.settings?.hostname) { _, _ in seed() }
        .onChange(of: service.settings?.zonename) { _, _ in seed() }
        .confirmationDialog("Перезагрузить роутер?", isPresented: $confirmReboot, titleVisibility: .visible) {
            Button("Перезагрузить", role: .destructive) {
                Task { await service.rebootRouter() }
            }
        } message: {
            Text("Интернет и Wi‑Fi пропадут примерно на минуту. Приложение само переподключится.")
        }
    }

    private func seed() {
        guard let s = service.settings else { return }
        hostnameDraft = s.hostname
        zoneDraft = TimeZoneChoice.common.first { $0.zonename == s.zonename }
            ?? TimeZoneChoice(zonename: s.zonename, tz: s.timezone, title: s.zonename)
    }

    // MARK: Router

    private func routerCard(_ s: RouterSettings) -> some View {
        Card(title: "Роутер") {
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("Имя")
                HStack {
                    TextField("OpenWrt", text: $hostnameDraft)
                        .textFieldStyle(.roundedBorder)
                    Button("Сохранить") {
                        Task { await service.setHostname(hostnameDraft) }
                    }
                    .disabled(!hostnameValid || hostnameDraft == s.hostname || service.isBusy)
                }
                if !hostnameValid {
                    Text("Только латинские буквы, цифры и дефис.").font(.caption).foregroundStyle(.red)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("Часовой пояс")
                HStack {
                    Picker("", selection: $zoneDraft) {
                        ForEach(zoneOptions) { z in
                            Text(z.title).tag(Optional(z))
                        }
                    }
                    .labelsHidden()
                    Button("Применить") {
                        if let z = zoneDraft { Task { await service.setTimeZone(z) } }
                    }
                    .disabled(zoneDraft == nil || zoneDraft?.zonename == s.zonename || service.isBusy)
                }
                Text("Время на роутере: \(s.routerTime). От пояса зависят журнал сторожа и время плановой перезагрузки.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var zoneOptions: [TimeZoneChoice] {
        var list = TimeZoneChoice.common
        if let z = zoneDraft, !list.contains(where: { $0.zonename == z.zonename }) {
            list.insert(z, at: 0)
        }
        return list
    }

    private var hostnameValid: Bool {
        !hostnameDraft.isEmpty && hostnameDraft.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil
    }

    private func infoCard(_ s: RouterSettings) -> some View {
        Card(title: "Об устройстве") {
            InfoRow("Модель", s.model)
            InfoRow("Прошивка", s.firmware)
            InfoRow("Ядро", s.kernel)
            if let st = service.status {
                InfoRow("Работает без перезагрузки", Format.age(st.uptimeSeconds))
                InfoRow("Память", s.memTotalKB > 0 ? "свободно \(Format.megabytes(st.memAvailKB)) из \(Format.megabytes(s.memTotalKB))" : Format.megabytes(st.memAvailKB))
            }
            if s.overlayTotalKB > 0 {
                let used = Double(s.overlayUsedKB) / Double(s.overlayTotalKB)
                VStack(alignment: .leading, spacing: 4) {
                    InfoRow("Хранилище настроек", "занято \(Format.megabytes(s.overlayUsedKB)) из \(Format.megabytes(s.overlayTotalKB))")
                    ProgressView(value: used)
                        .tint(used > 0.85 ? .orange : .accentColor)
                }
            }
        }
    }

    // MARK: LEDs

    private func ledsCard(_ s: RouterSettings) -> some View {
        Card(title: "Индикаторы") {
            Toggle(isOn: Binding(
                get: { s.ledsOn },
                set: { on in Task { await service.setLEDs(on) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Светодиоды на корпусе")
                    Text(s.ledsOn
                         ? "Верхний показывает интернет, нижний — VPN. Мигание оранжевым — что‑то не так."
                         : "Все индикаторы погашены, в том числе после перезагрузки. Состояние смотрите в приложении.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(service.isBusy)
        }
    }

    // MARK: Maintenance

    private var maintenanceCard: some View {
        Card(title: "Обслуживание") {
            HStack(spacing: 12) {
                Button {
                    Task { await service.restartWiFi() }
                } label: {
                    Label("Перезапустить Wi‑Fi", systemImage: "wifi")
                }
                Button(role: .destructive) {
                    confirmReboot = true
                } label: {
                    Label("Перезагрузить роутер", systemImage: "power")
                }
                Spacer()
            }
            .disabled(service.isBusy)
            Text("Перезапуск Wi‑Fi занимает несколько секунд и обрывает беспроводные устройства. Перезагрузка роутера — около минуты без интернета.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Planned reboot through cron, in router time.
private struct RebootScheduleCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings
    @State private var draft = RebootSchedule()

    var body: some View {
        Card(title: "Плановая перезагрузка") {
            Toggle("Перезагружать по расписанию", isOn: $draft.enabled)
                .toggleStyle(.switch)
            if draft.enabled {
                HStack(spacing: 10) {
                    Picker("", selection: $draft.weekday) {
                        Text("Каждый день").tag(Int?.none)
                        ForEach(0..<7, id: \.self) { d in
                            Text("Каждое \(RebootSchedule.weekdays[d])").tag(Int?.some(d))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                    Text("в")
                    Picker("", selection: $draft.hour) {
                        ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d", h)).tag(h) }
                    }
                    .labelsHidden().frame(width: 64)
                    Text(":")
                    Picker("", selection: $draft.minute) {
                        ForEach([0, 15, 30, 45], id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
                    }
                    .labelsHidden().frame(width: 64)
                    Spacer()
                }
                Text("Время по часам роутера (\(settings.zonename.isEmpty ? "пояс не задан" : settings.zonename)). Сейчас там \(settings.routerTime). Выбирайте ночь, когда сетью никто не пользуется.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Роутер работает без плановых перезагрузок. Включите, если со временем он начинает тормозить.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Отменить") { draft = settings.reboot }.disabled(draft == settings.reboot)
                Button("Сохранить") {
                    let d = draft
                    Task { await service.setRebootSchedule(d) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft == settings.reboot || service.isBusy)
            }
        }
        .onAppear { draft = settings.reboot }
        .onChange(of: settings.reboot) { _, new in draft = new }
    }
}

/// Downloads a sysupgrade settings archive to the Mac.
private struct BackupCard: View {
    @Environment(RouterService.self) private var service
    @State private var savedTo: String?

    var body: some View {
        Card(title: "Резервная копия") {
            Text("Архив всех настроек роутера: сеть, Wi‑Fi, VPN-конфигурации, сторож, правила. Пригодится после сброса или перепрошивки — его можно восстановить через веб‑интерфейс (Система → Резервное копирование).")
                .font(.callout).foregroundStyle(.secondary)
            Label("В архиве лежат ключи VPN и пароли. Храните его там же, где пароли, и никому не пересылайте.", systemImage: "key.fill")
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Button {
                    Task { await save() }
                } label: {
                    Label("Сохранить на Mac…", systemImage: "square.and.arrow.down")
                }
                .disabled(service.connection != .connected || service.isBusy)
                Spacer()
            }
            if let savedTo {
                Text("Сохранено: \(savedTo)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private func save() async {
        guard let data = await service.downloadBackup() else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "router-backup-\(f.string(from: Date())).tar.gz"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            savedTo = url.path
        } catch {
            service.lastError = "Не удалось сохранить архив: \(error.localizedDescription)"
        }
    }
}

/// Router administrator password (root: SSH and the web interface).
private struct AdminCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings
    @State private var old = ""
    @State private var pw1 = ""
    @State private var pw2 = ""
    @State private var show = false
    @State private var confirmClear = false

    var body: some View {
        Card(title: "Администратор") {
            HStack(spacing: 8) {
                StatusDot(ok: settings.passwordSet, neutral: !settings.passwordSet)
                Text(settings.passwordSet ? "Пароль установлен" : "Пароля нет — вход свободный")
                    .fontWeight(.medium)
                Spacer()
            }
            Text("Это пароль root: им защищены и SSH, и веб‑интерфейс роутера. Приложение после смены само перелогинится" + (service.rememberPassword ? " и запомнит пароль." : "."))
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                if settings.passwordSet {
                    FieldLabel("Текущий пароль")
                    secretField("чтобы сменить или снять", text: $old, showsToggle: true)
                    FieldLabel("Новый пароль")
                } else {
                    FieldLabel("Пароль")
                }
                secretField("не меньше 6 символов", text: $pw1, showsToggle: !settings.passwordSet)
                FieldLabel("Ещё раз")
                secretField("повторите пароль", text: $pw2)
                if let p = problem {
                    Text(p).font(.caption).foregroundStyle(.red)
                }
            }
            HStack {
                Button(settings.passwordSet ? "Сменить пароль" : "Установить пароль") {
                    let o = old, p = pw1
                    Task {
                        if await service.setRouterPassword(p, old: o) {
                            old = ""; pw1 = ""; pw2 = ""; show = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canChange || service.isBusy)
                if settings.passwordSet {
                    Button("Снять пароль", role: .destructive) { confirmClear = true }
                        .disabled(old.isEmpty || service.isBusy)
                }
                Spacer()
            }
            .confirmationDialog("Снять пароль с роутера?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Снять", role: .destructive) {
                    let o = old
                    Task {
                        if await service.setRouterPassword("", old: o) {
                            old = ""; pw1 = ""; pw2 = ""; show = false
                        }
                    }
                }
            } message: {
                Text("Вход по SSH и в веб‑интерфейс станет свободным для всех в локальной сети. Нужен текущий пароль — он уже введён в поле выше.")
            }
        }
    }

    private func secretField(_ prompt: String, text: Binding<String>, showsToggle: Bool = false) -> some View {
        HStack {
            Group {
                if show {
                    TextField(prompt, text: text)
                } else {
                    SecureField(prompt, text: text)
                }
            }
            .textFieldStyle(.roundedBorder)
            if showsToggle {
                Button {
                    show.toggle()
                } label: {
                    Image(systemName: show ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private var canChange: Bool {
        problem == nil && !pw1.isEmpty && (!settings.passwordSet || !old.isEmpty)
    }

    private var problem: String? {
        if settings.passwordSet, old.isEmpty, (!pw1.isEmpty || !pw2.isEmpty) {
            return "Сначала введите текущий пароль."
        }
        guard !pw1.isEmpty || !pw2.isEmpty else { return nil }
        if pw1.count < 6 { return "Пароль короче 6 символов." }
        if pw1.contains(where: { $0.isWhitespace }) { return "Без пробелов." }
        if pw1 != pw2 { return "Пароли не совпадают." }
        if settings.passwordSet, !old.isEmpty, old == pw1 { return "Новый пароль совпадает с текущим." }
        return nil
    }
}
