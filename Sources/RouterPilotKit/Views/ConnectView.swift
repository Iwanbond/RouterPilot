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
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Ключ не подтверждён.", systemImage: "exclamationmark.shield")
                                .foregroundStyle(.orange).font(.callout)
                            if service.hostKeyDiffers {
                                Text("Ключ другой. Это может быть не ваш роутер.")
                                    .font(.callout)
                            }
                            if let fp = service.presentedHostKeyFingerprint {
                                Text(fp)
                                    .font(.body.monospaced())
                                    .textSelection(.enabled)
                                    .accessibilityIdentifier("connect.hostKeyFingerprint")
                                Text("Сверьте с dropbearkey -y на роутере.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Button("Доверять ключу роутера") {
                                passwordField = ""
                                service.trustPresentedHostKey()
                            }
                            .accessibilityIdentifier("connect.trustHostKey")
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
