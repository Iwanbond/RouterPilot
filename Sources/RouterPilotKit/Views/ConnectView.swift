import SwiftUI

struct ConnectView: View {
    @Environment(RouterService.self) private var service
    @State private var hostField = ""
    @State private var passwordField = ""
    @State private var showPassword = false

    #if os(iOS)
    private let passwordPlace = "Роутер → Пароль"
    #else
    private let passwordPlace = "Система"
    #endif

    var body: some View {
        @Bindable var service = service
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card(title: "Вход на роутер") {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("Адрес").foregroundStyle(.secondary)
                            TextField("192.168.1.1", text: $hostField)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 260)
                                .onSubmit { connect() }
                                #if os(iOS)
                                .keyboardType(.numbersAndPunctuation)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                #endif
                        }
                        GridRow {
                            Text("Пароль").foregroundStyle(.secondary)
                            HStack {
                                Group {
                                    if showPassword {
                                        TextField("нет пароля", text: $passwordField)
                                    } else {
                                        SecureField("нет пароля", text: $passwordField)
                                    }
                                }
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 260)
                                .onSubmit { connect() }
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                #endif
                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                }
                                .buttonStyle(.borderless)
                            }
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
                            .disabled(hostField.isEmpty || service.connection == .connecting)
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
                            Label("Ключ SSH роутера изменился. Если вы перепрошивали или меняли роутер, доверьтесь новому ключу. Если нет — не подключайтесь из этой сети.", systemImage: "exclamationmark.shield")
                                .foregroundStyle(.orange).font(.callout)
                            Button("Доверять новому ключу") {
                                Task { await service.trustNewHostKey() }
                            }
                        }
                    } else if service.needsPassword {
                        Label("Роутер требует пароль. Введите пароль root (тот же, что для веб‑интерфейса) и нажмите «\(Self.submitTitle)».", systemImage: "lock")
                            .foregroundStyle(.orange).font(.callout)
                    } else if case .failed(let why) = service.connection {
                        Label(why, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(.callout)
                    } else {
                        Text(service.connection == .connected
                             ? (service.password == nil ? "Подключено без пароля: на роутере он не установлен. Поставить его можно в разделе «\(passwordPlace)»." : "Подключено по паролю.")
                             : "Если на роутере нет пароля, поле можно оставить пустым — вход будет свободным. Если пароль есть, приложение спросит его само.")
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

    private func connect() {
        let h = hostField.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        if h != service.host { service.password = nil }
        service.host = h
        let pw = passwordField
        Task { await service.connect(with: pw) }
    }
}
