import SwiftUI

/// Useful read-only overview before the optional RouterPilot helper is installed.
struct BasicRouterOverview: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        Form {
            Section("Роутер") {
                LabeledContent("Подключение", value: service.connection.title)
                if let c = service.capabilities {
                    if !c.model.isEmpty { LabeledContent("Модель", value: c.model) }
                    if !c.firmware.isEmpty { LabeledContent("Прошивка", value: c.firmware) }
                    if !c.board.isEmpty { LabeledContent("Плата", value: c.board) }
                }
            }
            Section("Интернет") {
                if let wan = service.wanConnections.first(where: { $0.name == "wan" }) {
                    LabeledContent("Протокол", value: wan.proto.uppercased())
                    LabeledContent("Соединение", value: wan.online.map { $0 ? "Подключено" : "Отключено" } ?? "Неизвестно")
                    if !wan.currentAddress.isEmpty { LabeledContent("Адрес", value: wan.currentAddress) }
                } else {
                    Text("Состояние WAN пока неизвестно").foregroundStyle(.secondary)
                }
            }
            Section("Физические порты") {
                let physical = service.ports.filter { $0.role == .lan || $0.role == .wan }
                if physical.isEmpty {
                    Text("Роутер не сообщил список физических портов").foregroundStyle(.secondary)
                }
                ForEach(physical) { NetworkPortRow(port: $0, clients: 0) }
            }
            if let c = service.capabilities {
                Section("Возможности") {
                    ForEach(RouterFeature.allCases) { feature in
                        LabeledContent(feature.title, value: title(c.availability(of: feature)))
                    }
                }
            }
            Section {
                Text("Расширенные данные и управление доступны после установки помощника RouterPilot на странице подключения.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .loadWhenConnected {
            await service.loadWAN()
            if service.ports.isEmpty { await service.loadPorts() }
        }
    }

    private func title(_ availability: FeatureAvailability) -> String {
        switch availability {
        case .available: "Доступно"
        case .unavailable: "Нет"
        case .unknown: "Не проверено"
        }
    }
}
