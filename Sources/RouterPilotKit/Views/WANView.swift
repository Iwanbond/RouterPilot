import SwiftUI

/// Internet-facing interfaces are separate from VPN routing and the LAN.
struct WANView: View {
    @Environment(RouterService.self) private var service
    @State private var showingEditor = false

    var body: some View {
        Form {
            if service.wanConnections.isEmpty {
                ContentUnavailableView("Нет сведений о WAN", systemImage: "globe",
                                       description: Text("Проверьте подключение к роутеру и обновите страницу."))
            }
            ForEach(service.wanConnections, id: \.name) { connection in
                Section(connection.name == "wan" ? "Интернет (WAN)" : "IPv6 (WAN6)") {
                    LabeledContent("Состояние", value: connection.online.map { $0 ? "Подключено" : "Нет соединения" } ?? "Неизвестно")
                    LabeledContent("Протокол", value: protocolTitle(connection.proto))
                    if !connection.device.isEmpty { LabeledContent("Интерфейс", value: connection.device) }
                    if !connection.linkDevice.isEmpty { LabeledContent("Порт", value: connection.linkDevice) }
                    if let speed = connection.linkSpeedMbps { LabeledContent("Скорость порта", value: "\(speed) Мбит/с") }
                    if let reason = connection.failureReason { LabeledContent("Причина", value: reason) }
                    if !connection.currentAddress.isEmpty { LabeledContent("Текущий адрес", value: connection.currentAddress) }
                    if !connection.currentGateway.isEmpty { LabeledContent("Шлюз", value: connection.currentGateway) }
                    if !connection.configuredDNS.isEmpty { LabeledContent("DNS", value: connection.configuredDNS) }
                    if !connection.mtu.isEmpty { LabeledContent("MTU", value: connection.mtu) }
                    if connection.name == "wan" {
                        if connection.editable, service.helperReady {
                            Button("Изменить настройки…") { showingEditor = true }
                        } else if !connection.editable {
                            Text("Этот протокол доступен для просмотра. Настройка через приложение пока не поддерживается.")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Для безопасного изменения WAN установите помощник RouterPilot на странице подключения.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingEditor) {
            if let connection = service.wanConnections.first(where: { $0.name == "wan" }) {
                WANEditor(connection: connection)
            }
        }
        .loadWhenConnected { await service.loadWAN() }
    }

    private func protocolTitle(_ proto: String) -> String {
        switch proto {
        case "dhcp": "Автоматически (DHCP)"
        case "static": "Статический IPv4"
        case "pppoe": "PPPoE"
        case "dhcpv6": "Автоматически (DHCPv6)"
        default: proto.isEmpty ? "Не задан" : proto.uppercased()
        }
    }
}

extension WANConnection {
    /// A short explanation of a down WAN. Hidden while the link is up.
    var failureReason: String? {
        guard online != true, !errorCode.isEmpty else { return nil }
        let known: [String: String] = [
            "NO_DEVICE": "Интерфейс не найден",
            "NO_IFACE": "Интерфейс не найден",
            "USER_REQUEST": "Подключение выключено",
            "AUTH_TOPEER_FAILED": "Провайдер не принял логин или пароль",
            "NEGOTIATION_FAILED": "Не удалось согласовать соединение",
            "PEER_DEAD": "Провайдер не отвечает",
            "OPTION_DENIED": "Провайдер отклонил параметр",
        ]
        let text = known[errorCode] ?? errorCode
        return errorSubsystem.isEmpty ? text : "\(text) (\(errorSubsystem))"
    }
}

private struct WANEditor: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    @State private var change: WANChange
    @State private var confirmApply = false

    init(connection: WANConnection) { _change = State(initialValue: WANChange(connection)) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Тип подключения") {
                    Picker("Протокол", selection: $change.proto) {
                        Text("Автоматически (DHCP)").tag("dhcp")
                        Text("Статический IPv4").tag("static")
                        if service.capabilities?.pppoe == .available || change.proto == "pppoe" {
                            Text("PPPoE").tag("pppoe")
                        }
                    }
                }
                if change.proto == "static" {
                    Section("Адрес") {
                        TextField("IPv4 адрес", text: $change.ip)
                        TextField("Маска подсети", text: $change.mask)
                        TextField("Шлюз", text: $change.gateway)
                    }
                }
                if change.proto == "pppoe" {
                    Section("Учётная запись провайдера") {
                        TextField("Имя пользователя", text: $change.username)
                        SecureField(change.previousProto == "pppoe" ? "Новый пароль (оставьте пустым для сохранения)" : "Пароль", text: $change.password)
                    }
                }
                Section("Дополнительно") {
                    Toggle("Получать DNS от провайдера", isOn: $change.peerDNS)
                    TextField("Свои DNS: IPv4 через пробел", text: $change.dns)
                    TextField("MTU (необязательно)", text: $change.mtu)
                }
                Section {
                    Text("После применения соединение может кратко прерваться. Если не подтвердить результат в течение 90 секунд, роутер восстановит прежние настройки.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Настройки WAN")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Применить") { confirmApply = true }
                        .disabled(!change.isValid || service.isBusy)
                }
            }
        }
        .confirmationDialog("Изменить интернет-подключение?", isPresented: $confirmApply, titleVisibility: .visible) {
            Button("Применить настройки") {
                Task {
                    await service.setWAN(change)
                    if service.pendingConfirm != nil { dismiss() }
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Роутер автоматически вернёт прежнюю конфигурацию, если связь не восстановится и вы не подтвердите изменение.")
        }
    }
}
