import SwiftUI

struct ConnectView: View {
    @Environment(RouterService.self) private var service
    @State private var hostField = ""
    @State private var passwordField = ""
    @State private var showPassword = false

    #if os(iOS)
    private let fieldWidth: CGFloat = .infinity
    #else
    private let fieldWidth: CGFloat = 260
    #endif

    private var hasPassword: Bool {
        !passwordField.isEmpty || !(service.password ?? "").isEmpty
    }

    var body: some View {
        @Bindable var service = service
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card(title: "Вход на роутер") {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("Адрес").foregroundStyle(.secondary)
                            TextField("192.168.1.1", text: $hostField)
                                .inputField(.address)
                                .frame(maxWidth: fieldWidth)
                                .onSubmit { connect() }
                                .accessibilityIdentifier("connect.host")
                        }
                        GridRow {
                            Text("Пароль").foregroundStyle(.secondary)
                            SecretField(prompt: "пароль администратора", text: $passwordField, revealed: $showPassword, id: "connect.password")
                                .frame(maxWidth: fieldWidth)
                                .onSubmit { connect() }
                        }
                    }
                    #if os(iOS)
                    Toggle("Запомнить пароль", isOn: $service.rememberPassword)
                    if service.connection == .connected {
                        Button("Отключиться", role: .destructive) { service.disconnect() }
                    } else {
                        Button(service.needsPassword ? "Войти" : "Подключиться") { connect() }
                            .buttonStyle(.borderedProminent)
                            .disabled(awaitingTrust || hostField.trimmingCharacters(in: .whitespaces).isEmpty || !hasPassword || service.connection == .connecting)
                    }
                    #else
                    HStack(spacing: 12) {
                        Button(service.needsPassword ? "Войти" : "Подключиться") { connect() }
                            .buttonStyle(.borderedProminent)
                            .disabled(awaitingTrust || hostField.trimmingCharacters(in: .whitespaces).isEmpty || !hasPassword || service.connection == .connecting)
                        if service.connection == .connected {
                            Button("Отключиться") { service.disconnect() }
                        }
                        Toggle("Запомнить пароль", isOn: $service.rememberPassword)
                            .toggleStyle(.checkbox)
                        Spacer()
                    }
                    #endif
                    if service.hostKeyChanged {
                        if service.hostKeyDiffers {
                            Label("Ключ роутера изменился. Сверьте отпечатки в блоке верификации ниже.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red).font(.callout)
                        } else {
                            Label("Ключ роутера не подтверждён. Подтвердите ключ в блоке верификации ниже.", systemImage: "exclamationmark.shield")
                                .foregroundStyle(.orange).font(.callout)
                        }
                    } else if service.needsPassword {
                        Label("Роутер требует пароль. Введите пароль root (тот же, что для веб‑интерфейса) и нажмите «\(Self.submitTitle)».", systemImage: "lock")
                            .foregroundStyle(.orange).font(.callout)
                    } else if case .failed(let why) = service.connection {
                        Label(why, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(.callout)
                    } else {
                        Text(service.connection == .connected
                             ? "Подключено по паролю."
                             : "Введите пароль root (тот же, что для веб‑интерфейса роутера).")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }

                HostKeyVerificationCard(service: service, host: hostField, passwordField: $passwordField)

                Card(title: "Поиск в локальной сети") {
                    HStack {
                        Button {
                            Task { await service.scan() }
                        } label: {
                            Label(service.isScanning ? "Ищу…" : "Найти роутер", systemImage: "magnifyingglass")
                        }
                        .disabled(service.isScanning)
                        if service.isScanning { ProgressView().controlSize(.small) }
                    }
                    if service.discovered.isEmpty, !service.isScanning {
                        Text(Self.scanHint)
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(service.discovered) { r in
                        HStack {
                            Image(systemName: r.isOpenWrt ? "checkmark.circle.fill" : "questionmark.circle")
                                .foregroundStyle(r.isOpenWrt ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.host).font(.body.monospaced())
                                Text(r.label).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Подключиться") {
                                hostField = r.host
                                connect()
                            }
                            .disabled(!r.sshOpen)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Card(title: "Если роутер не находится") {
                    Text(Self.notFoundHint)
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .pagePadding()
        }
        .onAppear {
            hostField = service.host
            passwordField = service.password ?? ""
        }
        .onChange(of: service.password) { _, new in passwordField = new ?? "" }
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if service.connection == .connecting {
                    ProgressView()
                } else {
                    Button("Готово") { submit() }
                        .disabled(awaitingTrust)
                        .accessibilityIdentifier("connect.done")
                }
            }
        }
        #endif
    }

    #if os(iOS)
    @Environment(\.dismiss) private var dismiss

    /// Connects when the fields differ from the live session, otherwise just
    /// closes the sheet. The sheet closes by itself once the login succeeds.
    private func submit() {
        if awaitingTrust { return }
        let h = hostField.trimmingCharacters(in: .whitespaces)
        let unchanged = h == service.host && passwordField == (service.password ?? "")
        if h.isEmpty || (service.connection == .connected && unchanged) {
            dismiss()
        } else {
            connect()
        }
    }
    #endif

    #if os(iOS)
    private static let submitTitle = "Готово"
    private static let scanHint = "Проверяются первый адрес текущей Wi‑Fi-сети и обычные адреса роутеров."
    private static let notFoundHint = "iPhone должен быть подключён к Wi‑Fi роутера: через мобильный интернет роутер недоступен. Если при первом запуске iOS спрашивала про доступ к устройствам в локальной сети, его нужно разрешить: Настройки → Конфиденциальность и безопасность → Локальная сеть → RouterPilot."
    #else
    private static let submitTitle = "Войти"
    private static let scanHint = "Проверяются шлюз этого Mac и обычные адреса роутеров."
    private static let notFoundHint = "Mac должен быть в сети роутера (192.168.1.0/24). Если одновременно подключены кабель и Wi‑Fi к одной и той же сети, macOS путает маршруты и роутер пропадает. Оставьте один интерфейс."
    #endif

    /// True while this address still needs an explicit trust of the key on screen.
    private var awaitingTrust: Bool {
        let h = hostField.trimmingCharacters(in: .whitespaces)
        return service.hostKeyChanged && h == service.host
    }

    private func connect() {
        let h = hostField.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        if h == service.host, service.hostKeyChanged { return }
        if h != service.host { service.password = nil }
        let pw = passwordField.isEmpty ? (service.password ?? "") : passwordField
        guard !pw.isEmpty else {
            service.needsPassword = true
            return
        }
        service.host = h
        Task { await service.connect(with: pw) }
    }
}

private struct HostKeyVerificationCard: View {
    let service: RouterService
    let host: String
    @Binding var passwordField: String

    private var currentHost: String {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? service.host : trimmed
    }

    private var pinnedKey: String? {
        service.pinnedHostKey(for: currentHost)
    }

    private var pinnedFingerprint: String? {
        service.pinnedHostKeyFingerprint(for: currentHost)
    }

    private var presentedKey: String? {
        service.presentedHostKey(for: currentHost)
    }

    private var presentedFingerprint: String? {
        service.presentedHostKeyFingerprint(for: currentHost)
    }

    private var verdict: SSHHostKeyVerdict {
        service.hostKeyVerdict(for: currentHost)
    }

    private var isConnected: Bool {
        service.connection == .connected && currentHost == service.host
    }

    private var keysMatch: Bool {
        if isConnected { return true }
        if verdict == .matches { return true }
        if let p = pinnedKey, let pr = presentedKey, p == pr, SSHSessionPool.isHostKeyApproved(host: currentHost) {
            return true
        }
        return false
    }

    private var keysDiffer: Bool {
        if isConnected { return false }
        if verdict == .differs || (currentHost == service.host && service.hostKeyDiffers) { return true }
        if let p = pinnedKey, let pr = presentedKey, p != pr { return true }
        return false
    }

    private var isFirstConnection: Bool {
        if keysMatch || keysDiffer { return false }
        return pinnedKey == nil && (presentedKey != nil || (currentHost == service.host && service.hostKeyChanged))
    }

    private var shouldShow: Bool {
        (currentHost == service.host && service.hostKeyChanged) ||
        presentedKey != nil ||
        pinnedKey != nil ||
        isConnected
    }

    var body: some View {
        if shouldShow {
            Card(title: "Верификация SSH-ключа хоста") {
                VStack(alignment: .leading, spacing: 12) {
                    if keysMatch {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.title3)
                            Text("Ключи совпадают. Подлинность роутера подтверждена.")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    } else if keysDiffer {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .font(.title3)
                            Text("Внимание! Ключ хоста отличается от сохранённого.")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.red)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    } else if isFirstConnection {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundStyle(.orange)
                                .font(.title3)
                            Text("Новый роутер: подтвердите отпечаток ключа")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            LabeledContent {
                                HStack(spacing: 6) {
                                    if keysMatch {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                    } else if keysDiffer {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.red)
                                    } else {
                                        Image(systemName: "questionmark.circle")
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(pinnedFingerprint ?? (pinnedKey != nil ? "Ключ сохранён" : "Не сохранён (первое подключение)"))
                                        .font(.system(.subheadline, design: .monospaced))
                                        .foregroundStyle(pinnedKey != nil ? .primary : .secondary)
                                        .textSelection(.enabled)
                                }
                            } label: {
                                Text("Ключ в приложении:")
                                    .font(.subheadline.weight(.medium))
                            }

                            Divider()

                            LabeledContent {
                                HStack(spacing: 6) {
                                    if keysMatch {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                    } else if keysDiffer {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.red)
                                    } else {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .foregroundStyle(.orange)
                                    }
                                    Text(presentedFingerprint ?? (presentedKey ?? (keysMatch ? (pinnedFingerprint ?? "Подтверждён") : "Ожидание ответа…")))
                                        .font(.system(.subheadline, design: .monospaced))
                                        .foregroundStyle((presentedKey != nil || keysMatch) ? .primary : .secondary)
                                        .textSelection(.enabled)
                                        .accessibilityIdentifier("connect.hostKeyFingerprint")
                                }
                            } label: {
                                Text("Ключ роутера:")
                                    .font(.subheadline.weight(.medium))
                            }
                        }
                        .padding(4)
                    }

                    if keysDiffer {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Почему это могло произойти:")
                                .font(.subheadline.weight(.semibold))
                            Text("• Роутер был перепрошит, обновлён или сброшен до заводских настроек.\n• Роутер был заменён на другое устройство с тем же IP-адресом.\n• Вы подключены к чужой сети (например, 192.168.1.1 в отеле или кафе) — возможна попытка подмены роутера (Man-in-the-Middle).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Команда проверки ключа на роутере (dropbear):")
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
                                .help("Скопировать команду")
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                            Text("Или выполните dropbearkey -y для просмотра отпечатка активного ключа.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            passwordField = ""
                            service.trustPresentedHostKey()
                        } label: {
                            Label("Я доверяю этому роутеру (обновить ключ)", systemImage: "checkmark.shield.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .accessibilityIdentifier("connect.trustHostKey")
                    } else if isFirstConnection {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Команда проверки ключа на роутере (dropbear):")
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
                                .help("Скопировать команду")
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                            Text("Сверьте отпечаток с выводом команды dropbearkey -y на роутере.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            passwordField = ""
                            service.trustPresentedHostKey()
                        } label: {
                            Label("Я доверяю этому роутеру (сохранить ключ)", systemImage: "checkmark.shield.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("connect.trustHostKey")
                    }
                }
            }
        }
    }
}
