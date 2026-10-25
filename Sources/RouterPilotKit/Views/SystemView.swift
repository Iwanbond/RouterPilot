import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// The router as a device: identity, administrator, LEDs, scheduled reboot,
/// backups and maintenance. On a phone the same cards are spread over
/// separate screens of the Router tab; this page keeps identity, facts and
/// maintenance.
struct SystemView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact

    var body: some View {
        ScrollView {
            if let s = service.settings {
                VStack(alignment: .leading, spacing: 16) {
                    AdaptiveStack {
                        RouterIdentityCard(settings: s)
                        DeviceInfoCard(settings: s)
                    }
                    LocalAlertsCard()
                    #if os(macOS)
                    HStack(alignment: .top, spacing: 16) {
                        AdminCard(settings: s)
                        VStack(spacing: 16) {
                            LEDsCard(settings: s)
                            RebootScheduleCard(settings: s)
                        }
                    }
                    HStack(alignment: .top, spacing: 16) {
                        BackupCard()
                        MaintenanceCard()
                    }
                    #else
                    MaintenanceCard()
                    #endif
                    AppBuildCard()
                }
                .padding(compact ? 16 : 20)
            } else {
                PagePlaceholder(icon: "gear.circle")
            }
        }
        .loadWhenConnected { await service.loadSettings() }
    }
}

/// Local internet and VPN alerts. The iPhone line does not promise background delivery.
struct LocalAlertsCard: View {
    @State private var on = LocalAlerts.shared.enabled

    var body: some View {
        Card(title: "Уведомления") {
            Toggle("Сообщать об интернете и VPN", isOn: Binding(
                get: { on },
                set: { value in
                    on = value
                    LocalAlerts.shared.enabled = value
                    if value { LocalAlerts.shared.requestOnce() }
                }
            ))
            .accessibilityIdentifier("alerts.enabled")
            #if os(iOS)
            Text("iPhone сообщает, только пока приложение открыто или если система сама дала короткий фон. В кармане вне дома уведомления не обещаны.")
                .font(.caption).foregroundStyle(.secondary)
            #else
            Text("Мак сообщает, пока приложение запущено, в том числе из строки меню. Если Мак не видит роутер, текст будет «Мак не видит роутер», а не пропадание интернета.")
                .font(.caption).foregroundStyle(.secondary)
            #endif
        }
    }
}

/// App version / CFBundleVersion at the bottom of System settings.
struct AppBuildCard: View {
    var body: some View {
        Card(title: "Приложение") {
            InfoRow("Версия", AppBuildInfo.version)
            InfoRow("Сборка", AppBuildInfo.build)
        }
        .accessibilityIdentifier("system.build")
    }
}

/// Host name and time zone.
struct RouterIdentityCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings
    @State private var hostnameDraft = ""
    @State private var zoneDraft: TimeZoneChoice?

    var body: some View {
        let s = settings
        Card(title: "Роутер") {
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("Имя")
                HStack {
                    TextField("OpenWrt", text: $hostnameDraft)
                        .inputField(.hostname)
                        .accessibilityIdentifier("router.hostname")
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
                ViewThatFits(in: .horizontal) {
                    HStack {
                        zonePicker
                        applyZone
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        zonePicker
                        applyZone
                    }
                }
                Text("Время на роутере: \(s.routerTime). От пояса зависят журнал программы-сторожа и время плановой перезагрузки.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: seed)
        .onChange(of: settings.hostname) { _, _ in seed() }
        .onChange(of: settings.zonename) { _, _ in seed() }
    }

    @ViewBuilder private var zonePicker: some View {
        let picker = Picker("Часовой пояс", selection: $zoneDraft) {
            ForEach(zoneOptions) { z in
                Text(z.title).tag(Optional(z))
            }
        }
        #if os(iOS)
        // The menu picker's own label wraps a long name but keeps the height
        // of one line, so the second line ran over the hint below.
        Menu {
            picker.pickerStyle(.inline)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(zoneDraft?.title ?? "Выберите")
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .imageScale(.small)
            }
        }
        .accessibilityLabel("Часовой пояс")
        .accessibilityValue(zoneDraft?.title ?? "")
        .accessibilityIdentifier("router.timeZone")
        #else
        picker.labelsHidden()
        #endif
    }

    private var applyZone: some View {
        Button("Применить") {
            if let z = zoneDraft { Task { await service.setTimeZone(z) } }
        }
        .disabled(zoneDraft == nil || zoneDraft?.zonename == settings.zonename || service.isBusy)
    }

    private func seed() {
        hostnameDraft = settings.hostname
        zoneDraft = TimeZoneChoice.common.first { $0.zonename == settings.zonename }
            ?? TimeZoneChoice(zonename: settings.zonename, tz: settings.timezone, title: settings.zonename)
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
}

struct DeviceInfoCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings

    var body: some View {
        let s = settings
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
            HStack(alignment: .firstTextBaseline) {
                Text(capsNote).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Обновить") { Task { await service.refreshCapabilities() } }
                    .font(.caption)
                    .disabled(service.isBusy || service.connection != .connected)
            }
        }
    }

    /// Model, firmware, packages and radio abilities are read once and kept
    /// until the router reports a change.
    private var capsNote: String {
        guard let at = service.capsUpdatedAt else { return "Сведения о роутере ещё не загружены" }
        return "Сведения о роутере от " + at.formatted(date: .abbreviated, time: .shortened) + ", обновляются сами после смены прошивки или пакетов"
    }
}

struct LEDsCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings

    var body: some View {
        let s = settings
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
}

struct MaintenanceCard: View {
    @Environment(RouterService.self) private var service
    @State private var confirmReboot = false

    var body: some View {
        Card(title: "Обслуживание") {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    buttons
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 10) {
                    buttons
                }
            }
            .disabled(service.isBusy)
            Text("Перезапуск Wi‑Fi занимает несколько секунд и обрывает беспроводные устройства. Перезагрузка роутера — около минуты без интернета.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .confirmationDialog("Перезагрузить роутер?", isPresented: $confirmReboot, titleVisibility: .visible) {
            Button("Перезагрузить", role: .destructive) {
                Task { await service.rebootRouter() }
            }
        } message: {
            Text("Интернет и Wi‑Fi пропадут примерно на минуту. Приложение само переподключится.")
        }
    }

    @ViewBuilder private var buttons: some View {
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
    }
}

/// Planned reboot through cron, in router time.
struct RebootScheduleCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings
    @State private var draft = RebootSchedule()

    var body: some View {
        Card(title: "Плановая перезагрузка") {
            Toggle("Перезагружать по расписанию", isOn: $draft.enabled)
                .toggleStyle(.switch)
            if draft.enabled {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        dayPicker.frame(maxWidth: 200)
                        Text("в")
                        timePickers
                        Spacer()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        dayPicker
                        HStack(spacing: 10) {
                            Text("в")
                            timePickers
                            Spacer()
                        }
                    }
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

    private var dayPicker: some View {
        Picker("", selection: $draft.weekday) {
            Text("Каждый день").tag(Int?.none)
            ForEach(0..<7, id: \.self) { d in
                Text("Каждое \(RebootSchedule.weekdays[d])").tag(Int?.some(d))
            }
        }
        .labelsHidden()
    }

    @ViewBuilder private var timePickers: some View {
        Picker("", selection: $draft.hour) {
            ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d", h)).tag(h) }
        }
        .labelsHidden().frame(minWidth: 64)
        Text(":")
        Picker("", selection: $draft.minute) {
            ForEach([0, 15, 30, 45], id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
        }
        .labelsHidden().frame(minWidth: 64)
    }
}

/// Downloads a sysupgrade settings archive: a save panel on the Mac, the
/// Files picker or the share sheet on iOS.
struct BackupCard: View {
    @Environment(RouterService.self) private var service
    @State private var savedTo: String?
    #if os(iOS)
    @State private var archive: BackupArchive?
    @State private var exporting = false
    #endif

    var body: some View {
        Card(title: "Резервная копия") {
            Text("Архив всех настроек роутера: сеть, Wi‑Fi, VPN-конфигурации, программа-сторож, правила. Пригодится после сброса или перепрошивки — его можно восстановить через веб‑интерфейс (Система → Резервное копирование).")
                .font(.callout).foregroundStyle(.secondary)
            Label("В архиве лежат ключи VPN и пароли. Храните его там же, где пароли, и никому не пересылайте.", systemImage: "key.fill")
                .font(.caption).foregroundStyle(.orange)
            #if os(macOS)
            HStack {
                Button {
                    Task { await save() }
                } label: {
                    Label("Сохранить на Mac…", systemImage: "square.and.arrow.down")
                }
                .disabled(service.connection != .connected || service.isBusy)
                Spacer()
            }
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { iosButtons; Spacer() }
                VStack(alignment: .leading, spacing: 10) { iosButtons }
            }
            #endif
            if let savedTo {
                Text("Сохранено: \(savedTo)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        #if os(iOS)
        .fileExporter(isPresented: $exporting, document: archive, contentType: .gzip,
                      defaultFilename: archive?.filename) { result in
            switch result {
            case .success(let url): savedTo = url.lastPathComponent
            case .failure(let error): service.lastError = "Не удалось сохранить архив: \(error.localizedDescription)"
            }
        }
        #endif
    }

    private static var filename: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return "router-backup-\(f.string(from: Date())).tar.gz"
    }

    #if os(macOS)
    private func save() async {
        guard let data = await service.downloadBackup() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.filename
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
    #else
    @ViewBuilder private var iosButtons: some View {
        Button {
            Task {
                if archive == nil { await download() }
                if archive != nil { exporting = true }
            }
        } label: {
            Label("Сохранить в Файлы…", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(.borderedProminent)
        .disabled(service.connection != .connected || service.isBusy)
        if let archive, let url = archive.temporaryURL {
            ShareLink(item: url) {
                Label("Отправить…", systemImage: "square.and.arrow.up")
            }
        } else {
            Button {
                Task { await download() }
            } label: {
                Label("Скачать для отправки", systemImage: "square.and.arrow.up")
            }
            .disabled(service.connection != .connected || service.isBusy)
        }
    }

    private func download() async {
        guard let data = await service.downloadBackup() else { return }
        archive = BackupArchive(data: data, filename: Self.filename)
    }
    #endif
}

#if os(iOS)
/// The downloaded archive, for the Files picker and the share sheet. The
/// share sheet needs a real file, so a copy goes to the temporary folder
/// (readable by this app only) and is replaced on the next download.
struct BackupArchive: FileDocument {
    static var readableContentTypes: [UTType] { [.gzip] }
    let data: Data
    let filename: String
    let temporaryURL: URL?

    init(data: Data, filename: String) {
        self.data = data
        self.filename = filename
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            temporaryURL = url
        } catch {
            temporaryURL = nil
        }
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        filename = configuration.file.filename ?? "router-backup.tar.gz"
        temporaryURL = nil
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#endif

/// Router administrator password (root: SSH and the web interface).
struct AdminCard: View {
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
                    secretField("чтобы сменить или снять", text: $old, kind: .password, showsToggle: true)
                    FieldLabel("Новый пароль")
                } else {
                    FieldLabel("Пароль")
                }
                secretField("не меньше 6 символов", text: $pw1, kind: .newPassword, showsToggle: !settings.passwordSet)
                FieldLabel("Ещё раз")
                secretField("повторите пароль", text: $pw2, kind: .newPassword)
                if let p = problem {
                    Text(p).font(.caption).foregroundStyle(.red)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions; Spacer() }
                VStack(alignment: .leading, spacing: 10) { actions }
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

    @ViewBuilder private var actions: some View {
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
    }

    private func secretField(_ prompt: String, text: Binding<String>, kind: FieldKind, showsToggle: Bool = false) -> some View {
        SecretField(prompt: prompt, text: text, kind: kind, revealed: $show, showsToggle: showsToggle)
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
