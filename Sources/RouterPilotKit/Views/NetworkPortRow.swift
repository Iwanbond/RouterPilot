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
