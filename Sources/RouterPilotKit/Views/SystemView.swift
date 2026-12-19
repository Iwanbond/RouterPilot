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
                ThemedGlassContainer(spacing: 16) {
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
                }
            } else {
                PagePlaceholder(icon: "gear.circle")
            }
        }
        .screenRefreshable()
        .loadWhenConnected { await service.loadSettings() }
    }
}

/// Local internet, vpn, and device presence alerts. The iPhone line does not promise background delivery.
struct LocalAlertsCard: View {
    @State private var on = LocalAlerts.shared.enabled
    @State private var devicePresenceOn = LocalAlerts.shared.devicePresenceEnabled
    @State private var mutedCount = LocalAlerts.shared.mutedDeviceMACs.count

    var body: some View {
        Card(title: L("Уведомления")) {
            Toggle(L("Сообщать об интернете и VPN"), isOn: Binding(
                get: { on },
                set: { value in
                    on = value
                    LocalAlerts.shared.enabled = value
                    if value { LocalAlerts.shared.requestOnce() }
                }
            ))
            .accessibilityIdentifier("alerts.enabled")
            #if os(iOS)
            Text(L("iPhone сообщает, только пока приложение открыто или если система сама дала короткий фон. В кармане вне дома уведомления не обещаны."))
                .font(.caption).foregroundStyle(.secondary)
            #else
            Text(L("Мак сообщает, пока приложение запущено, в том числе из строки меню. Если Мак не видит Wi‑Fi роутер, текст будет «Мак не видит Wi‑Fi роутер», а не пропадание интернета."))
                .font(.caption).foregroundStyle(.secondary)
            #endif

            Divider()

            Toggle(L("Сообщать о подключении и отключении устройств"), isOn: Binding(
                get: { devicePresenceOn },
                set: { value in
                    devicePresenceOn = value
                    LocalAlerts.shared.devicePresenceEnabled = value
                    if value { LocalAlerts.shared.requestOnce() }
                }
            ))
            .accessibilityIdentifier("alerts.devicePresence")

            Text(L("Уведомление придёт, когда устройство подключится или пропадёт из сети на несколько проверок подряд."))
                .font(.caption).foregroundStyle(.secondary)

            if mutedCount > 0 {
                HStack {
                    Text(L("Уведомления выключены для \(mutedCount) устр."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Включить для всех")) {
                        LocalAlerts.shared.clearMutedDevices()
                        mutedCount = 0
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("alerts.unmuteAll")
                }
            }
        }
        .onAppear {
            on = LocalAlerts.shared.enabled
            devicePresenceOn = LocalAlerts.shared.devicePresenceEnabled
            mutedCount = LocalAlerts.shared.mutedDeviceMACs.count
        }
    }
}

/// App version / CFBundleVersion and display unit settings at the bottom of System settings.
struct AppBuildCard: View {
    @AppStorage(AppDesignTheme.storageKey) private var themeRaw = AppDesignTheme.standard.rawValue
    @AppStorage(SpeedDisplayUnit.storageKey) private var speedUnitRaw = SpeedDisplayUnit.mbps.rawValue
    @AppStorage(AddressPrivacy.storageKey) private var hideAddresses = false

    var body: some View {
        Card(title: L("Приложение")) {
            Picker(L("Оформление"), selection: $themeRaw) {
                ForEach(AppDesignTheme.allCases) { theme in
                    Label {
                        Text(theme.title)
                    } icon: {
                        theme.menuSwatch
                    }
                    .tag(theme.rawValue)
                }
            }
            .accessibilityIdentifier("system.designTheme")
            Picker(L("Единицы скорости"), selection: $speedUnitRaw) {
                ForEach(SpeedDisplayUnit.allCases) { unit in
                    Text(unit.title).tag(unit.rawValue)
                }
            }
            .accessibilityIdentifier("system.speedUnit")
            Toggle(L("Скрывать адреса"), isOn: $hideAddresses)
                .toggleStyle(.switch)
                .accessibilityIdentifier("system.hideAddresses")
            Divider()
            InfoRow(L("Версия"), AppBuildInfo.version)
            InfoRow(L("Сборка"), AppBuildInfo.build)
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
        Card(title: L("Wi‑Fi Роутер")) {
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel(L("Имя"))
                HStack {
                    TextField("OpenWrt", text: $hostnameDraft)
                        .inputField(.hostname)
                        .accessibilityIdentifier("router.hostname")
                    Button(L("Сохранить")) {
                        let name = hostnameDraft
                        service.requestApply(description: L("Имя Wi‑Fi роутера: \(name). \(service.applyRollbackNote)")) {
                            await service.setHostname(name)
                        }
                    }
                    .primaryActionButtonStyle()
                    .disabled(!hostnameValid || hostnameDraft == s.hostname || service.isBusy)
                }
                if !hostnameValid {
                    Text(L("Только латинские буквы, цифры и дефис.")).font(.caption).foregroundStyle(.red)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel(L("Часовой пояс"))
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
                Text(L("Время на Wi‑Fi роутере: \(s.routerTime). От пояса зависят журналы и время плановой перезагрузки."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: seed)
        .onChange(of: settings.hostname) { _, _ in seed() }
        .onChange(of: settings.zonename) { _, _ in seed() }
    }

    @ViewBuilder private var zonePicker: some View {
        let picker = Picker(L("Часовой пояс"), selection: $zoneDraft) {
            ForEach(zoneOptions) { z in
                Text(z.title).tag(Optional(z))
            }
        }
        #if os(iOS)
        // The menu picker's own label wraps a long name but keeps the height
        // of one line, so the second line ran over the hint below.
        Menu {
            if let title = zoneDraft?.title {
                LabeledContent(L("Часовой пояс"), value: title)
            }
            picker.pickerStyle(.inline)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(zoneDraft?.title ?? L("Выберите"))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .imageScale(.small)
            }
        }
        .accessibilityLabel(L("Часовой пояс"))
        .accessibilityValue(zoneDraft?.title ?? "")
        .accessibilityIdentifier("router.timeZone")
        #else
        picker.labelsHidden()
        #endif
    }

    private var applyZone: some View {
        Button(L("Применить")) {
            if let z = zoneDraft {
                service.requestApply(description: L("Часовой пояс: \(z.title).")) {
                    await service.setTimeZone(z)
                }
            }
        }
        .primaryActionButtonStyle()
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
        Card(title: L("Об устройстве")) {
            InfoRow(L("Модель"), s.model)
            InfoRow(L("Прошивка"), s.firmware)
            InfoRow(L("Ядро"), s.kernel)
            if let st = service.status {
                InfoRow(L("Работает без перезагрузки"), Format.age(st.uptimeSeconds))
                InfoRow(L("Память"), s.memTotalKB > 0 ? L("свободно \(Format.megabytes(st.memAvailKB)) из \(Format.megabytes(s.memTotalKB))") : Format.megabytes(st.memAvailKB))
            }
            if s.overlayTotalKB > 0 {
                let used = Double(s.overlayUsedKB) / Double(s.overlayTotalKB)
                VStack(alignment: .leading, spacing: 4) {
                    InfoRow(L("Хранилище настроек"), L("занято \(Format.megabytes(s.overlayUsedKB)) из \(Format.megabytes(s.overlayTotalKB))"))
                    ProgressView(value: used)
                        .tint(used > 0.85 ? .orange : .accentColor)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(capsNote).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(L("Обновить")) { Task { await service.refreshCapabilities() } }
                    .font(.caption)
                    .disabled(service.isBusy || service.connection != .connected)
            }
        }
    }

    /// Model, firmware, packages and radio abilities are read once and kept
    /// until the router reports a change.
    private var capsNote: String {
        guard let at = service.capsUpdatedAt else { return L("Сведения о Wi‑Fi роутере ещё не загружены") }
        return L("Сведения о Wi‑Fi роутере от \(at.formatted(date: .abbreviated, time: .shortened)), обновляются сами после смены прошивки или пакетов")
    }
}

struct LEDsCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings

    var body: some View {
        let s = settings
        Card(title: L("Индикаторы")) {
            Toggle(isOn: Binding(
                get: { s.ledsOn },
                set: { on in
                    service.requestApply(description: on ? L("Индикаторы на корпусе будут включены.") : L("Индикаторы на корпусе будут погашены.")) {
                        await service.setLEDs(on)
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Светодиоды на корпусе"))
                    Text(s.ledsOn
                         ? L("Верхний показывает интернет, нижний — VPN. Мигание оранжевым — что‑то не так.")
                         : L("Все индикаторы погашены, в том числе после перезагрузки. Состояние смотрите в приложении."))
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
        Card(title: L("Обслуживание")) {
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
            Text(L("Перезапуск Wi‑Fi занимает несколько секунд и обрывает беспроводные устройства. Перезагрузка Wi‑Fi роутера — около минуты без интернета."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .confirmationDialog(L("Перезагрузить Wi‑Fi роутер?"), isPresented: $confirmReboot, titleVisibility: .visible) {
            Button(L("Перезагрузить"), role: .destructive) {
                Task { await service.rebootRouter() }
            }
        } message: {
            Text(L("Интернет и Wi‑Fi пропадут примерно на минуту. Приложение само переподключится."))
        }
    }

    @ViewBuilder private var buttons: some View {
        Button {
            service.requestApply(description: L("Wi‑Fi будет перезапущен, беспроводные устройства на несколько секунд отключатся.")) {
                await service.restartWiFi()
            }
        } label: {
            Label(L("Перезапустить Wi‑Fi"), systemImage: "wifi")
        }
        Button(role: .destructive) {
            confirmReboot = true
        } label: {
            Label(L("Перезагрузить Wi‑Fi роутер"), systemImage: "power")
        }
    }
}

/// Planned reboot through cron, in router time.
struct RebootScheduleCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings
    @State private var draft = RebootSchedule()

    var body: some View {
        Card(title: L("Плановая перезагрузка")) {
            Toggle(L("Перезагружать по расписанию"), isOn: $draft.enabled)
                .toggleStyle(.switch)
            if draft.enabled {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        dayPicker.frame(maxWidth: 200)
                        Text(L("в"))
                        timePickers
                        Spacer()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        dayPicker
                        HStack(spacing: 10) {
                            Text(L("в"))
                            timePickers
                            Spacer()
                        }
                    }
                }
                let zone = settings.zonename.isEmpty ? L("пояс не задан") : settings.zonename
                Text(L("Время по часам Wi‑Fi роутера (\(zone)). Сейчас там \(settings.routerTime). Выбирайте ночь, когда сетью никто не пользуется."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L("Wi‑Fi Роутер работает без плановых перезагрузок. Включите, если со временем он начинает тормозить."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(L("Отменить")) { draft = settings.reboot }
                    .cancelActionButtonStyle()
                    .disabled(draft == settings.reboot)
                Button(L("Сохранить")) {
                    let d = draft
                    service.requestApply(description: L("Wi‑Fi Роутер сохранит расписание перезагрузки.")) {
                        await service.setRebootSchedule(d)
                    }
                }
                .primaryActionButtonStyle()
                .disabled(draft == settings.reboot || service.isBusy)
            }
        }
        .onAppear { draft = settings.reboot }
        .onChange(of: settings.reboot) { _, new in draft = new }
    }

    private var dayPicker: some View {
        Picker("", selection: $draft.weekday) {
            Text(L("Каждый день")).tag(Int?.none)
            ForEach(0..<7, id: \.self) { d in
                Text(L("Каждое \(RebootSchedule.weekdays[d])")).tag(Int?.some(d))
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
/// Files picker or the share sheet on iOS. Supports AES-GCM encryption with password.
struct BackupCard: View {
    @Environment(RouterService.self) private var service
    @State private var savedTo: String?
    @State private var encrypt = true
    @State private var password = ""
    @State private var showPassword = false

    @State private var showRestoreSheet = false
    @State private var pendingRestoreData: Data?
    @State private var pendingRestoreFilename: String = ""
    @State private var restorePassword = ""
    @State private var showRestoreSecret = false
    @State private var restoreStatus: String?
    @State private var restoreReadTask: Task<Void, Never>?

    #if os(iOS)
    @State private var archive: BackupArchive?
    @State private var exporting = false
    @State private var importing = false
    @State private var restoreHandoff = ImportSheetHandoff<(Data, String)>()
    #endif

    var body: some View {
        Card(title: L("Резервная копия")) {
            Text(L("Архив всех настроек Wi‑Fi роутера: сеть, Wi‑Fi, конфигурации VPN, правила. Пригодится после сброса или перепрошивки — его можно восстановить через веб‑интерфейс (Система → Резервное копирование)."))
                .font(.callout).foregroundStyle(.secondary)
            Label(L("В архиве лежат ключи VPN и пароли. Храните его там же, где пароли, и никому не пересылайте."), systemImage: "key.fill")
                .font(.caption).foregroundStyle(.orange)

            Toggle(L("Защитить архив паролем (AES-GCM)"), isOn: $encrypt)
            if encrypt {
                SecretField(
                    prompt: L("Пароль для шифрования архива"),
                    text: $password,
                    kind: .newPassword,
                    revealed: $showPassword,
                    showsToggle: true
                )
            }

            #if os(macOS)
            HStack(spacing: 12) {
                Button {
                    Task { await save() }
                } label: {
                    Label(L("Сохранить на Mac…"), systemImage: "square.and.arrow.down")
                }
                .disabled(service.connection != .connected || service.isBusy)

                Button {
                    chooseFileToRestore()
                } label: {
                    Label(L("Восстановить из .rpbackup…"), systemImage: "lock.open.fill")
                }
                Spacer()
            }
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { iosButtons; Spacer() }
                VStack(alignment: .leading, spacing: 10) { iosButtons }
            }
            #endif
            if let savedTo {
                Text(L("Сохранено: \(savedTo)")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let restoreStatus {
                Text(restoreStatus).font(.caption).foregroundStyle(.green).textSelection(.enabled)
            }
        }
        .sheet(isPresented: $showRestoreSheet) {
            restoreSheetView
        }
        #if os(iOS)
        .fileCopyImporter(
            isPresented: $importing,
            allowedContentTypes: FileImportContentTypes.backupArchive,
            onDismiss: {
                if let (data, filename) = restoreHandoff.pickerDidDismiss(hasActiveSheet: showRestoreSheet) {
                    presentRestoreSheet(data: data, filename: filename)
                }
            }
        ) { result in
            switch result {
            case .success(let url):
                readBackupForRestore(url)
            case .failure(let error):
                restoreHandoff.cancel()
                service.lastError = L("Ошибка выбора файла: \(error.localizedDescription)")
            }
        }
        .fileExporter(isPresented: $exporting, document: archive, contentType: .data,
                      defaultFilename: archive?.filename) { result in
            switch result {
            case .success(let url): savedTo = url.lastPathComponent
            case .failure(let error): service.lastError = L("Не удалось сохранить архив: \(error.localizedDescription)")
            }
        }
        .onChange(of: archive) { old, new in
            if let old, old.temporaryURL != new?.temporaryURL {
                old.cleanup()
            }
        }
        .onDisappear {
            restoreReadTask?.cancel()
            restoreReadTask = nil
            restoreHandoff.cancel()
            archive?.cleanup()
        }
        #else
        .onDisappear {
            restoreReadTask?.cancel()
            restoreReadTask = nil
        }
        #endif
    }

    private var restoreSheetView: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(L("Введите пароль для расшифровки файла «\(pendingRestoreFilename)»:"))
                    .font(.callout)
                    .foregroundStyle(.secondary)

                SecretField(
                    prompt: L("Пароль архива"),
                    text: $restorePassword,
                    kind: .password,
                    revealed: $showRestoreSecret,
                    showsToggle: true
                )

                HStack {
                    Button(L("Отмена")) {
                        showRestoreSheet = false
                        pendingRestoreData = nil
                    }
                    .cancelActionButtonStyle()
                    Spacer()
                    Button(L("Расшифровать")) {
                        Task { await decryptAndSave() }
                    }
                    .primaryActionButtonStyle()
                    .disabled(restorePassword.isEmpty)
                }
            }
            .padding(20)
            .frame(minWidth: 320)
            .navigationTitle(L("Расшифровка архива"))
        }
    }

    private var filename: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let ext = encrypt ? "rpbackup" : "tar.gz"
        return "router-backup-\(f.string(from: Date())).\(ext)"
    }

    private func prepareBackupData() async -> (Data, String)? {
        guard let raw = await service.downloadBackup() else { return nil }
        if encrypt {
            guard !password.isEmpty else {
                service.lastError = L("Задайте пароль для шифрования архива.")
                return nil
            }
            do {
                let pw = password
                let enc = try await Task.detached(priority: .userInitiated) {
                    try BackupCrypto.encrypt(data: raw, password: pw)
                }.value
                return (enc, filename)
            } catch {
                service.lastError = L("Ошибка шифрования: \(error.localizedDescription)")
                return nil
            }
        }
        return (raw, filename)
    }

    private func decryptAndSave() async {
        guard let data = pendingRestoreData else { return }
        do {
            let pw = restorePassword
            let decrypted = try await Task.detached(priority: .userInitiated) {
                try BackupCrypto.decrypt(encryptedData: data, password: pw)
            }.value
            showRestoreSheet = false
            pendingRestoreData = nil
            #if os(macOS)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = pendingRestoreFilename
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try decrypted.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            restoreStatus = L("Архив расшифрован: \(url.path)")
            #else
            archive = BackupArchive(data: decrypted, filename: pendingRestoreFilename)
            exporting = true
            restoreStatus = L("Архив успешно расшифрован.")
            #endif
        } catch {
            service.lastError = error.localizedDescription
        }
    }

    private func presentRestoreSheet(data: Data, filename: String) {
        pendingRestoreData = data
        pendingRestoreFilename = filename
        restorePassword = ""
        showRestoreSheet = true
    }

    private static func restoredArchiveFilename(for url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        return base.hasSuffix(".tar") ? base + ".gz" : base + ".tar.gz"
    }

    private func readBackupForRestore(_ url: URL) {
        restoreReadTask?.cancel()
        let filename = Self.restoredArchiveFilename(for: url)
        restoreReadTask = Task { @MainActor in
            defer { restoreReadTask = nil }
            let data: Data
            do {
                data = try await ImportedFileReader.readData(
                    from: url,
                    maxBytes: ImportedFileReader.maxBackupBytes
                )
            } catch is CancellationError {
                return
            } catch {
                #if os(iOS)
                restoreHandoff.cancel()
                #endif
                service.lastError = L("Не удалось прочитать файл: \(error.localizedDescription)")
                return
            }
            guard !Task.isCancelled else { return }
            #if os(iOS)
            if let (readyData, readyFilename) = restoreHandoff.deliver(
                (data, filename),
                hasActiveSheet: showRestoreSheet
            ) {
                presentRestoreSheet(data: readyData, filename: readyFilename)
            }
            #else
            guard !showRestoreSheet else { return }
            presentRestoreSheet(data: data, filename: filename)
            #endif
        }
    }

    #if os(macOS)
    private func save() async {
        guard let (data, name) = await prepareBackupData() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            savedTo = url.path
            restoreStatus = nil
        } catch {
            service.lastError = L("Не удалось сохранить архив: \(error.localizedDescription)")
        }
    }

    private func chooseFileToRestore() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = FileImportContentTypes.backupArchive
        guard panel.runModal() == .OK, let url = panel.url else { return }
        readBackupForRestore(url)
    }
    #else
    @ViewBuilder private var iosButtons: some View {
        Button {
            Task {
                await download()
                if archive != nil { exporting = true }
            }
        } label: {
            Label(L("Сохранить в Файлы…"), systemImage: "square.and.arrow.down")
        }
        .primaryActionButtonStyle()
        .disabled(service.connection != .connected || service.isBusy)
        if let archive, let url = archive.temporaryURL {
            ShareLink(item: url) {
                Label(L("Отправить…"), systemImage: "square.and.arrow.up")
            }
        }
        Button {
            restoreHandoff.beginPick()
            importing = true
        } label: {
            Label(L("Восстановить из .rpbackup…"), systemImage: "lock.open.fill")
        }
    }

    private func download() async {
        guard let (data, name) = await prepareBackupData() else { return }
        archive = BackupArchive(data: data, filename: name)
    }
    #endif
}

#if os(iOS)
/// The downloaded archive, for the Files picker and the share sheet. The
/// share sheet needs a real file, so a copy goes to the temporary folder
/// (readable by this app only) and is replaced on the next download.
struct BackupArchive: FileDocument, Equatable {
    static var readableContentTypes: [UTType] { [.gzip, .data] }
    let data: Data
    let filename: String
    let temporaryURL: URL?

    init(data: Data, filename: String) {
        self.data = data
        self.filename = filename
        let uniqueDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = uniqueDir.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: uniqueDir, withIntermediateDirectories: true)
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

    func cleanup() {
        guard let temporaryURL else { return }
        let dir = temporaryURL.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: dir)
    }

    static func == (lhs: BackupArchive, rhs: BackupArchive) -> Bool {
        lhs.temporaryURL == rhs.temporaryURL && lhs.data == rhs.data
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

    var body: some View {
        Card(title: L("Администратор")) {
            HStack(spacing: 8) {
                StatusDot(ok: settings.passwordSet, neutral: !settings.passwordSet)
                Text(settings.passwordSet ? L("Пароль установлен") : L("Пароля нет — вход свободный"))
                    .fontWeight(.medium)
                Spacer()
            }
            Text(L("Это пароль root: им защищены и SSH, и веб‑интерфейс Wi‑Fi роутера. После смены пароля текущая сессия завершится — нужно будет войти с новым паролем."))
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                if settings.passwordSet {
                    FieldLabel(L("Текущий пароль"))
                    secretField(L("чтобы сменить пароль"), text: $old, kind: .password, showsToggle: true)
                    FieldLabel(L("Новый пароль"))
                } else {
                    FieldLabel(L("Пароль"))
                }
                secretField(L("не меньше 6 символов"), text: $pw1, kind: .newPassword, showsToggle: !settings.passwordSet)
                FieldLabel(L("Ещё раз"))
                secretField(L("повторите пароль"), text: $pw2, kind: .newPassword)
                if let p = problem {
                    Text(p).font(.caption).foregroundStyle(.red)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions; Spacer() }
                VStack(alignment: .leading, spacing: 10) { actions }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Button(settings.passwordSet ? L("Сменить пароль") : L("Установить пароль")) {
            let o = old, p = pw1
            Task {
                if await service.setRouterPassword(p, old: o) {
                    old = ""; pw1 = ""; pw2 = ""; show = false
                }
            }
        }
        .primaryActionButtonStyle()
        .disabled(!canChange || service.isBusy)
    }

    private func secretField(_ prompt: String, text: Binding<String>, kind: FieldKind, showsToggle: Bool = false) -> some View {
        SecretField(prompt: prompt, text: text, kind: kind, revealed: $show, showsToggle: showsToggle)
    }

    private var canChange: Bool {
        problem == nil && !pw1.isEmpty && (!settings.passwordSet || !old.isEmpty)
    }

    private var problem: String? {
        if settings.passwordSet, old.isEmpty, (!pw1.isEmpty || !pw2.isEmpty) {
            return L("Сначала введите текущий пароль.")
        }
        guard !pw1.isEmpty || !pw2.isEmpty else { return nil }
        if pw1.count < 6 { return L("Пароль короче 6 символов.") }
        if pw1.contains(where: { $0.isWhitespace }) { return L("Без пробелов.") }
        if pw1 != pw2 { return L("Пароли не совпадают.") }
        if settings.passwordSet, !old.isEmpty, old == pw1 { return L("Новый пароль совпадает с текущим.") }
        return nil
    }
}

/// Own screen on the router settings tab. Not a card inside System.
struct PackagesView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact

    var body: some View {
        ScrollView {
            PackagesCard()
                .padding(compact ? 16 : 20)
        }
        .screenRefreshable()
        .loadWhenConnected { await service.loadPackages() }
    }
}

/// Packages the router can install. Installed and missing stay separate; an unread status is neither.
struct PackagesCard: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        Card(title: L("Приложения")) {
            if service.packageManager == "none" {
                Text(L("На роутере нет opkg и apk, установить пакет нельзя."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if service.packageManager.isEmpty {
                Text(L("Состояние пакетов неизвестно."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                packageSection(title: L("Установленные"), offers: installedOffers, installing: false)
                packageSection(title: L("Не установленные"), offers: missingOffers, installing: true)
            }
            Text(L("Установка идёт средствами Wi‑Fi роутера. Программа ставится, но сама не включается и маршруты не меняет."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("system.packages")
    }

    private var installedOffers: [RouterAppOffer] {
        RouterAppOffer.all.filter { $0.installed(service.packageReports) == true }
    }

    private var missingOffers: [RouterAppOffer] {
        RouterAppOffer.all.filter { $0.installed(service.packageReports) == false }
    }

    @ViewBuilder
    private func packageSection(title: String, offers: [RouterAppOffer], installing: Bool) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
        if offers.isEmpty {
            Text(L("Нет пакетов в этом разделе."))
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            ForEach(offers) { offer in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(offer.heading)
                            .font(.subheadline.weight(.medium))
                        Text(offer.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if installing {
                        Button(L("Установить")) {
                            Task { await service.installPackages(offer.packages) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(service.connection != .connected || service.isBusy)
                        .accessibilityIdentifier("system.install.\(offer.id)")
                    }
                }
            }
        }
    }
}
