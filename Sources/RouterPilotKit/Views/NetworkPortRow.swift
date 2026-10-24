import SwiftUI

/// Shared, passive port status for iPhone and Mac device screens.
struct NetworkPortRow: View {
    let port: NetworkPort
    let clients: Int

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cable.connector")
                .foregroundStyle(port.link == .up ? Color.green : Color.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(port.title).font(.headline)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if clients > 0 {
                Text("\(clients)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(clients) устройств")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        switch port.link {
        case .up:
            let speed = port.speedMbps.map { " · \($0) Мбит/с" } ?? ""
            return "Кабель подключён\(speed)"
        case .down: return "Кабель не подключён"
        case .unknown: return "Состояние соединения неизвестно"
        }
    }
}

/// Speed cap for every device on one LAN port. Per-device limits stay on the device page.
struct PortLimitEditor: View {
    @Environment(RouterService.self) private var service
    let portName: String
    @State private var down = ""
    @State private var up = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ограничение скорости порта").font(.subheadline.weight(.medium))
            if service.helperReady {
                HStack(spacing: 8) {
                    field("Приём", text: $down)
                    field("Отдача", text: $up)
                    Button("Сохранить") {
                        Task { await service.setPortLimit(portName, downKbit: DeviceLimits.parseMbit(down), upKbit: DeviceLimits.parseMbit(up)) }
                    }
                    .disabled(service.isBusy)
                }
                Text("Мбит/с. Пусто или 0 — без ограничения порта. Ограничение одного устройства задаётся на его странице и тоже действует на кабеле.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Чтобы ограничить порт, установите помощник RouterPilot на странице подключения.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { sync() }
        .onChange(of: service.portLimits[portName]) { _, _ in sync() }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textFieldStyle(.roundedBorder)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .frame(maxWidth: 90)
            .accessibilityIdentifier("port.limit.\(portName).\(title)")
    }

    private func sync() {
        let limit = service.portLimits[portName]
        down = limit.map { Self.text($0.downKbit) } ?? ""
        up = limit.map { Self.text($0.upKbit) } ?? ""
    }

    private static func text(_ kbit: Int) -> String {
        guard kbit > 0 else { return "" }
        let m = Double(kbit) / 1000
        return m.rounded() == m ? String(Int(m)) : String(format: "%.1f", m).replacingOccurrences(of: ".", with: ",")
    }
}
