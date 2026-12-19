import SwiftUI
import RouterPilotSSH

public struct ConnectView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    let initialHost: String
    @State private var hostField = ""
    @State private var passwordField = ""
    @State private var showPassword = false
    @State private var probeTask: Task<Void, Never>?

    public init(initialHost: String = "") {
        self.initialHost = initialHost
        _hostField = State(initialValue: initialHost)
    }

    #if os(iOS)
    private let fieldWidth: CGFloat = .infinity
    #else
    private let fieldWidth: CGFloat = 260
    #endif

    private var currentHost: String {
        let trimmed = hostField.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? service.host : trimmed
    }

    var hostStatus: HostKeyState {
        _ = service.hostKeyProbeRevision
        return service.hostStatus(for: currentHost)
    }

    private var isDemoTarget: Bool {
        DemoMode.isDemoHost(currentHost)
    }

    private var isCurrentHostValid: Bool {
        DemoMode.isValidRouterAddress(currentHost)
    }

    static func canConnect(hostStatus: HostKeyState, password: String, connection: ConnectionState = .disconnected, host: String = "192.168.1.1") -> Bool {
        DemoMode.isValidRouterAddress(host) && hostStatus == .verified && !password.isEmpty && connection != .connecting
    }

    var canConnect: Bool {
        Self.canConnect(hostStatus: hostStatus, password: passwordField, connection: service.connection, host: currentHost)
    }

    public var body: some View {
        @Bindable var service = service
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                #if os(macOS)
                Button {
                    dismiss()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L("Wi‑Fi Роутеры"))
                            .font(.subheadline)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 2)
                #endif

                if isDemoTarget {
                    Card(title: L("Демо-режим")) {
                        HStack(spacing: 10) {
                            DemoModeBadge()
                            Text(L("Локальная эмуляция роутера без подключения к сети и без сохранения данных."))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    HostKeyVerificationCard(service: service, host: currentHost, status: hostStatus, passwordField: $passwordField)
                }

                Card(title: L("Вход на Wi‑Fi роутер")) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text(L("Адрес")).foregroundStyle(.secondary)
                            TextField("", text: $hostField)
                                .inputField(.address)
                                #if os(iOS)
                                .textContentType(.username)
                                #endif
                                .frame(maxWidth: fieldWidth)
                                .onSubmit { connect() }
                                .accessibilityIdentifier("connect.host")
                        }
                        GridRow {
                            Text(L("Пароль")).foregroundStyle(.secondary)
                            SecretField(prompt: L("пароль администратора"), text: $passwordField, revealed: $showPassword, id: "connect.password")
                                .frame(maxWidth: fieldWidth)
                                .disabled(hostStatus != .verified)
                                .onSubmit { connect() }
                        }
                    }

                    #if os(iOS)
                    if !isDemoTarget {
                        Toggle(L("Запомнить пароль"), isOn: $service.rememberPassword)
                    }
                    Button(service.needsPassword ? L("Войти") : L("Подключиться")) { connect() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canConnect)
                    #else
                    HStack(spacing: 12) {
                        Button(service.needsPassword ? L("Войти") : L("Подключиться")) { connect() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canConnect)
                        if !isDemoTarget {
                            Toggle(L("Запомнить пароль"), isOn: $service.rememberPassword)
                                .toggleStyle(.checkbox)
                        }
                        Spacer()
                    }
                    #endif

                    if !currentHost.isEmpty && !isCurrentHostValid {
                        Label(L("Введите корректный IP-адрес или имя хоста."), systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    } else if hostStatus != .verified {
                        Label(L("Подтвердите ключ безопасности выше для продолжения."), systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else if service.connection == .connecting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L("Подключение к Wi‑Fi роутеру…"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else if case .failed(let why) = service.connection, !service.hostKeyChanged {
                        Label(why, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(.callout)
                    } else {
                        Text(isDemoTarget
                             ? L("Введите пароль для входа в демо-режим.")
                             : L("Введите пароль root (тот же, что для веб‑интерфейса Wi‑Fi роутера)."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            #if os(macOS)
            .frame(maxWidth: 580)
            .padding(.top, 36)
            #endif
            .pagePadding()
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollContentBackground(.hidden)
        .pageBackground()
        .navigationTitle(currentHost.isEmpty ? L("Подключение") : currentHost)
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            if !initialHost.isEmpty {
                hostField = initialHost
                service.selectRouter(initialHost)
            } else if hostField.isEmpty {
                hostField = service.host
            }
            if hostStatus == .verified && service.rememberPassword {
                passwordField = service.savedPassword(for: currentHost) ?? ""
            } else {
                passwordField = ""
            }
            probeTask?.cancel()
            if service.connection != .connected || service.host != currentHost {
                probeTask = Task {
                    await service.probeHostKey(for: currentHost, force: true)
                }
            }
        }
        .onDisappear {
            probeTask?.cancel()
            probeTask = nil
            // Do not drop active pooled sessions when ConnectView disappears
            // right after a successful connect() transition.
            if service.connection != .connected || service.host != currentHost {
                service.cancelHostKeyProbe(for: currentHost)
                if DemoMode.isDemoHost(currentHost) {
                    service.cancelDemoHostSelectionIfNeeded()
                } else if service.connection != .connected && !service.hasAuthorizedConnection(for: currentHost) {
                    service.forgetUntrustedHostKey(for: currentHost)
                }
            }
        }
        .onChange(of: service.host) { _, newHost in
            let trimmed = newHost.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                hostField = ""
                passwordField = ""
                dismiss()
                return
            }
            if hostField.trimmingCharacters(in: .whitespacesAndNewlines) != trimmed {
                hostField = trimmed
            }
        }
        .onChange(of: hostField) { oldHost, newHost in
            let oldTrimmed = oldHost.trimmingCharacters(in: .whitespaces)
            let newTrimmed = newHost.trimmingCharacters(in: .whitespaces)
            guard oldTrimmed != newTrimmed else { return }
            passwordField = ""
            service.password = nil
            probeTask?.cancel()
            if !oldTrimmed.isEmpty {
                service.cancelHostKeyProbe(for: oldTrimmed)
            }
            let target = currentHost
            guard !target.isEmpty, DemoMode.isValidRouterAddress(target) else { return }
            probeTask = Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                await service.probeHostKey(for: target, force: true)
            }
        }
        .onChange(of: service.password) { _, new in
            if service.connection != .disconnected {
                passwordField = new ?? ""
            }
        }
        .onChange(of: hostStatus) { _, newStatus in
            if newStatus == .verified {
                if passwordField.isEmpty && service.rememberPassword {
                    passwordField = service.savedPassword(for: currentHost) ?? ""
                }
            } else {
                passwordField = ""
            }
        }
    }

    #if os(iOS)
    public static var submitTitle: String { L("Готово") }
    public static var scanHint: String { L("Проверяются первый адрес текущей Wi‑Fi-сети и обычные адреса Wi‑Fi роутеров.") }
    public static var notFoundHint: String { L("iPhone должен быть подключён к Wi‑Fi роутера: через мобильный интернет Wi‑Fi роутер недоступен. Если при первом запуске iOS спрашивала про доступ к устройствам в локальной сети, его нужно разрешить: Настройки → Конфиденциальность и безопасность → Локальная сеть → RouterPilot.") }
    #else
    public static var submitTitle: String { L("Войти") }
    public static var scanHint: String { L("Проверяются шлюз этого Mac и обычные адреса Wi‑Fi роутеров.") }
    public static var notFoundHint: String { L("Mac должен быть в сети Wi‑Fi роутера (192.168.1.0/24). Если одновременно подключены кабель и Wi‑Fi к одной и же сети, macOS путает маршруты и Wi‑Fi роутер пропадает. Оставьте один интерфейс.") }
    #endif

    private func connect() {
        let h = hostField.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty, canConnect else { return }
        service.host = h
        Task { await service.connect(with: passwordField) }
    }
}

public enum HostKeyState: Sendable, Equatable {
    case verified
    case needsRegistration
    case needsApproval
    case differs
    case awaitingResponse
    /// The check finished without a key. This is not a host-key change.
    case unavailable(String)
}

private struct HostKeyVerificationCard: View {
    let service: RouterService
    let host: String
    let status: HostKeyState
    @Binding var passwordField: String
    @State private var confirmForget = false

    private var pinnedFingerprint: String? {
        service.pinnedHostKeyFingerprint(for: host)
    }

    var body: some View {
        let shownKey = service.presentedHostKey(for: host)
        let presentedFingerprint = shownKey.flatMap { SSHSessionPool.dropbearFingerprint(openSSHPublicKey: $0) }
        Card(title: L("Безопасность соединения (SSH Host Key)")) {
            VStack(alignment: .leading, spacing: 12) {
                switch status {
                case .verified:
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.title3)
                        Text(L("Ключи совпадают. Подлинность Wi‑Fi роутера подтверждена."))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                case .needsRegistration:
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                            .font(.title3)
                        Text(L("Новый Wi‑Fi роутер: подтвердите ключ хоста"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                case .needsApproval:
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                            .font(.title3)
                        Text(L("Ключ Wi‑Fi роутера ожидает подтверждения"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                case .differs:
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.title3)
                        Text(L("Внимание! Ключ хоста отличается от сохранённого."))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                case .awaitingResponse:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L("Проверка ключа Wi‑Fi роутера…"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                case .unavailable(let message):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "wifi.exclamationmark")
                                .foregroundStyle(.orange)
                                .font(.title3)
                            Text(message)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                        }
                        Button(L("Проверить снова")) {
                            Task { await service.probeHostKey(for: host, force: true) }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("connect.retryHostKey")
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent {
                            HStack(spacing: 6) {
                                switch status {
                                case .verified:
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                case .differs:
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                                case .needsApproval:
                                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange)
                                default:
                                    Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                                }
                                Text(pinnedFingerprint ?? L("Не сохранён (новое устройство)"))
                                    .font(.system(.subheadline, design: .monospaced))
                                    .foregroundStyle(pinnedFingerprint != nil ? .primary : .secondary)
                                    .textSelection(.enabled)
                            }
                        } label: {
                            Text(L("Сохранённый ключ:"))
                                .font(.subheadline.weight(.medium))
                        }

                        Divider()

                        LabeledContent {
                            HStack(spacing: 6) {
                                switch status {
                                case .verified:
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                case .differs:
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                                case .needsRegistration, .needsApproval:
                                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange)
                                case .awaitingResponse, .unavailable:
                                    Image(systemName: "clock").foregroundStyle(.secondary)
                                }
                                Text(presentedFingerprint ?? (status == .verified ? (pinnedFingerprint ?? L("Подтверждён")) : L("Ожидание ответа…")))
                                    .font(.system(.subheadline, design: .monospaced))
                                    .foregroundStyle(presentedFingerprint != nil || status == .verified ? .primary : .secondary)
                                    .textSelection(.enabled)
                                    .privacySensitive()
                                    .accessibilityIdentifier("connect.hostKeyFingerprint")
                            }
                        } label: {
                            Text(L("Ключ Wi‑Fi роутера:"))
                                .font(.subheadline.weight(.medium))
                        }
                    }
                    .padding(4)
                }

                if status == .needsRegistration {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("При первом подключении зарегистрируйте ключ хоста Wi‑Fi роутера. Приложение сохранит его в защищённом хранилище Keychain для защиты от подмены."))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        dropbearCommandBox()

                        Button {
                            passwordField = ""
                            service.trustPresentedHostKey(expectedKey: shownKey, for: host)
                        } label: {
                            Label(L("Зарегистрировать ключ и доверять"), systemImage: "checkmark.shield.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("connect.trustHostKey")
                    }
                } else if status == .needsApproval {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Ключ совпадает с сохранённым. Подтвердите доверие к этому Wi‑Fi роутеру для безопасного подключения."))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Button {
                            passwordField = ""
                            service.trustPresentedHostKey(expectedKey: shownKey, for: host)
                        } label: {
                            Label(L("Подтвердить ключ Wi‑Fi роутера"), systemImage: "checkmark.shield.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("connect.trustHostKey")
                    }
                } else if status == .differs {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Почему это могло произойти:"))
                            .font(.subheadline.weight(.semibold))
                        Text(L("• Wi‑Fi Роутер был перепрошит, обновлён или сброшен до заводских настроек.\n• Wi‑Fi Роутер был заменён на другое устройство с тем же IP-адресом.\n• Вы подключены к чужой сети (например, в отеле или кафе) — возможна попытка подмены Wi‑Fi роутера (Man-in-the-Middle)."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                    dropbearCommandBox()

                    Button {
                        passwordField = ""
                        service.trustPresentedHostKey(expectedKey: shownKey, for: host)
                    } label: {
                        Label(L("Я доверяю новому ключу (обновить ключ)"), systemImage: "checkmark.shield.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .accessibilityIdentifier("connect.trustHostKey")
                }

                if pinnedFingerprint != nil {
                    Button(role: .destructive) {
                        confirmForget = true
                    } label: {
                        Label(L("Забыть сохранённый ключ"), systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .accessibilityIdentifier("connect.forgetHostKey")
                }
            }
        }
        .confirmationDialog(
            L("Забыть сохранённый ключ?"),
            isPresented: $confirmForget,
            titleVisibility: .visible
        ) {
            Button(L("Забыть ключ"), role: .destructive) {
                service.forgetHostKey(for: host)
                passwordField = ""
                service.password = nil
                Task {
                    await service.probeHostKey(for: host, force: true)
                }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(L("При следующем подключении к \(host) потребуется проверить и зарегистрировать ключ заново."))
        }
    }

    private func dropbearCommandBox() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Команда проверки ключа на Wi‑Fi роутере (dropbear):"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            HStack {
                Text("dropbearkey -y -f /etc/dropbear/dropbear_ed25519_host_key")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Spacer()
                Button {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("dropbearkey -y -f /etc/dropbear/dropbear_ed25519_host_key", forType: .string)
                    #else
                    UIPasteboard.general.string = "dropbearkey -y -f /etc/dropbear/dropbear_ed25519_host_key"
                    #endif
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help(L("Скопировать команду"))
            }
            .padding(8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            Text(L("Или выполните dropbearkey -y для просмотра отпечатка активного ключа."))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
