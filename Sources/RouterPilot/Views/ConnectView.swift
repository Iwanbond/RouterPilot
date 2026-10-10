import SwiftUI

struct ConnectView: View {
    @Environment(RouterService.self) private var service
    @State private var hostField = ""
    @State private var passwordField = ""
    @State private var showPassword = false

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
                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        Button(service.needsPassword ? "Войти" : "Подключиться") { connect() }
                            .buttonStyle(.borderedProminent)
                            .disabled(hostField.isEmpty || service.connection == .connecting)
                        if service.connection == .connected {
                            Button("Отключиться") { service.disconnect() }
                        }
                        Toggle("Запомнить пароль в Связке ключей", isOn: $service.rememberPassword)
                            .toggleStyle(.checkbox)
                        Spacer()
                    }
                    if service.needsPassword {
                        Label("Роутер требует пароль. Введите пароль root (тот же, что для веб‑интерфейса) и нажмите «Войти».", systemImage: "lock")
                            .foregroundStyle(.orange).font(.callout)
                    } else if case .failed(let why) = service.connection {
                        Label(why, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(.callout)
                    } else {
                        Text(service.connection == .connected
                             ? (service.password == nil ? "Подключено без пароля: на роутере он не установлен. Поставить его можно в «Настройках роутера»." : "Подключено по паролю.")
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
                        Text("Проверяются шлюз этого Mac и обычные адреса роутеров.")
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
                    Text("Mac должен быть в сети роутера (192.168.1.0/24). Если одновременно подключены кабель и Wi‑Fi к одной и той же сети, macOS путает маршруты и роутер пропадает. Оставьте один интерфейс.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .onAppear {
            hostField = service.host
            passwordField = service.password ?? ""
        }
        .onChange(of: service.password) { _, new in passwordField = new ?? "" }
    }

    private func connect() {
        let h = hostField.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        if h != service.host { service.password = nil }
        service.host = h
        let pw = passwordField
        Task { await service.connect(with: pw) }
    }
}
