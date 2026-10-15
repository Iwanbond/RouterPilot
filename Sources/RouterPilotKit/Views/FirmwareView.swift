import SwiftUI
import UniformTypeIdentifiers

/// Full-page wrapper (iOS Система → Прошивка).
struct FirmwareView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact

    var body: some View {
        ScrollView {
            FirmwarePanel()
                .padding(compact ? 16 : 20)
        }
        .loadWhenConnected {
            await service.loadSettings()
            await service.refreshCapabilities()
        }
    }
}

/// Система → Прошивка: Firmware Selector catalog, upload, `sysupgrade -T`, optional live `-c/-n`.
struct FirmwarePanel: View {
    @Environment(RouterService.self) private var service

    @State private var versions: [String] = []
    @State private var latest: [String] = []
    @State private var selectedVersion = ""
    @State private var matched: FirmwareSelector.MatchedImage?
    @State private var catalogError: String?
    @State private var keep: FirmwareKeepConfig = .keep
    @State private var confirmTest = false
    @State private var confirmLive = false
    @State private var confirmEnableLive = false
    @State private var pickingFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusCard
            catalogCard
            if let matched { matchedCard(matched) }
            actionsCard
            safetyCard
        }
        .task {
            await service.loadSettings()
            await refreshCapabilitiesIfNeeded()
            if versions.isEmpty { await loadVersions() }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.data, .item], allowsMultipleSelection: false) { result in
            Task { await importLocal(result) }
        }
        .confirmationDialog("Проверить образ (sysupgrade -T)?", isPresented: $confirmTest, titleVisibility: .visible) {
            Button("Только проверка — без записи") {
                Task { await runTest() }
            }
        } message: {
            Text("Образ загрузится во временную память роутера (/tmp) и проверится. Flash не изменяется.")
        }
        .confirmationDialog("Разрешить запись прошивки?", isPresented: $confirmEnableLive, titleVisibility: .visible) {
            Button("Разрешить запись", role: .destructive) {
                service.allowLiveFirmwareFlash = true
            }
        } message: {
            Text("По умолчанию включена только проверка (-T). Запись на flash необратима без резервной копии. Не включайте на чужом или тестовом роутере без необходимости.")
        }
        .confirmationDialog(liveTitle, isPresented: $confirmLive, titleVisibility: .visible) {
            Button(keep == .keep ? "Прошить с сохранением (-c)" : "Прошить без настроек (-n)", role: .destructive) {
                Task { _ = await service.applyFirmware(keep: keep) }
            }
        } message: {
            Text(liveMessage)
        }
    }

    private var liveTitle: String {
        keep == .keep ? "Записать прошивку и сохранить настройки?" : "Записать прошивку без настроек?"
    }

    private var liveMessage: String {
        """
        Будет выполнен sysupgrade после повторного -T. Роутер перезагрузится на несколько минут.
        \(keep.detail)
        Убедитесь, что есть резервная копия.
        """
    }

    private var statusCard: some View {
        Card(title: "Текущая прошивка") {
            if let s = service.settings {
                InfoRow("Модель", s.model.isEmpty ? "—" : s.model)
                InfoRow("Плата (board)", s.boardName.isEmpty ? "—" : s.boardName)
                InfoRow("Target", s.openwrtTarget.isEmpty ? "—" : s.openwrtTarget)
                InfoRow("Версия", s.openwrtRelease.isEmpty ? s.firmware : s.openwrtRelease)
                InfoRow("Сборка", s.firmware.isEmpty ? "—" : s.firmware)
                if !s.sysupgradeAvailable {
                    Text("На роутере нет sysupgrade — прошивка из приложения недоступна.")
                        .font(.caption).foregroundStyle(.red)
                }
            } else {
                Text("Подключитесь к роутеру, чтобы увидеть плату и target.")
                    .foregroundStyle(.secondary)
            }
            phaseLabel
        }
    }

    @ViewBuilder private var phaseLabel: some View {
        switch service.firmwarePhase {
        case .idle:
            EmptyView()
        case .loadingCatalog:
            Text("Загрузка каталога…").font(.caption).foregroundStyle(.secondary)
        case .downloading:
            Text("Скачивание образа…").font(.caption).foregroundStyle(.secondary)
        case .uploading:
            Text("Загрузка на роутер (/tmp)…").font(.caption).foregroundStyle(.secondary)
        case .testing:
            Text("sysupgrade -T…").font(.caption).foregroundStyle(.secondary)
        case .testOK(let name):
            Label("Тест OK: \(name)", systemImage: "checkmark.seal")
                .font(.caption).foregroundStyle(.green)
        case .applying:
            Text("Запись прошивки…").font(.caption).foregroundStyle(.orange)
        case .waitingReconnect:
            Text("Ожидание роутера после перезагрузки…").font(.caption).foregroundStyle(.orange)
        case .done:
            Label("Готово — роутер снова на связи", systemImage: "checkmark.circle")
                .font(.caption).foregroundStyle(.green)
        case .failed(let m):
            Text(m).font(.caption).foregroundStyle(.red)
        }
    }

    private var catalogCard: some View {
        Card(title: "Каталог OpenWrt") {
            Text("Образы с downloads.openwrt.org по Firmware Selector API. Подбор строго по target и board_name роутера.")
                .font(.callout).foregroundStyle(.secondary)
            if versions.isEmpty {
                Button("Загрузить список версий") {
                    Task { await loadVersions() }
                }
                .disabled(service.isBusy)
            } else {
                Picker("Версия", selection: $selectedVersion) {
                    ForEach(versions, id: \.self) { v in
                        Text(latest.contains(v) ? "\(v) (новая)" : v).tag(v)
                    }
                }
                #if os(iOS)
                .pickerStyle(.navigationLink)
                #endif
                Button("Подобрать sysupgrade") {
                    Task { await matchCatalog() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedVersion.isEmpty || service.settings?.openwrtTarget.isEmpty == true || service.isBusy)
            }
            if let catalogError {
                Text(catalogError).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func matchedCard(_ m: FirmwareSelector.MatchedImage) -> some View {
        Card(title: "Найденный образ") {
            InfoRow("Профиль", m.profileTitle.isEmpty ? m.profileId : m.profileTitle)
            InfoRow("Файл", m.image.name)
            InfoRow("SHA-256", String((m.image.sha256 ?? "—").prefix(16)) + "…")
            Link("Открыть в браузере", destination: m.downloadURL)
                .font(.caption)
        }
    }

    private var actionsCard: some View {
        Card(title: "Действия") {
            Toggle(isOn: Binding(
                get: { service.allowLiveFirmwareFlash },
                set: { on in
                    if on { confirmEnableLive = true }
                    else { service.allowLiveFirmwareFlash = false }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Разрешить запись на flash")
                    Text("Выкл. = только sysupgrade -T (безопасно). Вкл. = можно -c/-n после успешного теста.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Picker("После записи", selection: $keep) {
                ForEach(FirmwareKeepConfig.allCases) { k in
                    Text(k.title).tag(k)
                }
            }
            Text(keep.detail).font(.caption).foregroundStyle(.secondary)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { buttons; Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: 10) { buttons }
            }
            .disabled(service.isBusy || service.connection != .connected)

            if !service.firmwareLog.isEmpty {
                Text("Журнал теста")
                    .font(.caption.weight(.semibold))
                Text(service.firmwareLog)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button {
            confirmTest = true
        } label: {
            Label("Проверить (-T)", systemImage: "checkmark.shield")
        }
        .buttonStyle(.borderedProminent)
        .disabled(matched == nil)

        Button {
            pickingFile = true
        } label: {
            Label("Локальный файл…", systemImage: "folder")
        }

        Button(role: .destructive) {
            confirmLive = true
        } label: {
            Label("Записать прошивку", systemImage: "flame")
        }
        .disabled(!service.allowLiveFirmwareFlash || !isTestOK)

        Button("Убрать образ с /tmp") {
            Task { await service.cleanupStagedFirmware() }
        }
        .disabled(service.connection != .connected)
    }

    private var isTestOK: Bool {
        if case .testOK = service.firmwarePhase { return true }
        return false
    }

    private var safetyCard: some View {
        Card(title: "Безопасность") {
            VStack(alignment: .leading, spacing: 6) {
                Label("По умолчанию только sysupgrade -T", systemImage: "1.circle")
                Label("Несовпадение board/target — отказ до загрузки", systemImage: "2.circle")
                Label("Образ только в /tmp, не в /etc и не в overlay", systemImage: "3.circle")
                Label("Запись -c/-n: двойное подтверждение + переключатель", systemImage: "4.circle")
                Label("Сторож и /etc/vpnsplit: см. docs/Z5-firmware.md", systemImage: "5.circle")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func refreshCapabilitiesIfNeeded() async {
        if service.settings?.boardName.isEmpty == true || service.settings?.openwrtTarget.isEmpty == true {
            await service.refreshCapabilities()
        }
    }

    private func loadVersions() async {
        catalogError = nil
        service.firmwarePhase = .loadingCatalog
        do {
            let result = try await FirmwareSelector.fetchVersions()
            latest = result.latest
            versions = result.versions
            if selectedVersion.isEmpty {
                selectedVersion = result.latest.first ?? result.versions.first ?? ""
            }
            service.firmwarePhase = .idle
        } catch {
            catalogError = error.localizedDescription
            service.firmwarePhase = .failed(error.localizedDescription)
        }
    }

    private func matchCatalog() async {
        catalogError = nil
        matched = nil
        guard let s = service.settings else { return }
        service.firmwarePhase = .loadingCatalog
        do {
            let m = try await FirmwareSelector.fetchMatchedSysupgrade(
                version: selectedVersion,
                target: s.openwrtTarget,
                boardName: s.boardName
            )
            try service.assertImageMatchesRouter(m)
            matched = m
            service.firmwarePhase = .idle
        } catch {
            catalogError = error.localizedDescription
            service.firmwarePhase = .failed(error.localizedDescription)
        }
    }

    private func runTest() async {
        guard let matched else { return }
        _ = await service.testFirmware(from: matched)
    }

    private func importLocal(_ result: Result<[URL], Error>) async {
        switch result {
        case .failure(let error):
            service.lastError = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                // Local files: still require -T; board mismatch is caught by sysupgrade itself.
                _ = await service.testFirmware(localData: data, fileName: url.lastPathComponent)
            } catch {
                service.lastError = error.localizedDescription
                service.firmwarePhase = .failed(error.localizedDescription)
            }
        }
    }
}

/// Mac «Система»: section title + full firmware panel inside the page ScrollView.
struct FirmwareCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Прошивка")
                .font(.title2.weight(.semibold))
            FirmwarePanel()
        }
    }
}
