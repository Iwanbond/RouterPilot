import Charts
import SwiftUI

/// Read-only per-device accounting, shown only when the router has nlbwmon.
/// A daily chart requires daily databases; monthly counters are not renamed
/// to "today" when that history does not exist.
struct DeviceTrafficContent: View {
    @Environment(RouterService.self) private var service
    let mac: String
    @State private var selectedDay: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if service.capabilities?.deviceUsage == .unavailable {
                Text("На роутере нет учёта трафика по устройствам (nlbwmon).")
                    .foregroundStyle(.secondary)
            } else if let report = service.deviceTraffic {
                if let volume = report.volume(for: mac) {
                    LabeledContent("Текущий расчётный период", value: "↓ \(Format.bytes(volume.received)) · ↑ \(Format.bytes(volume.sent))")
                } else {
                    Text("Для этого устройства пока нет данных за текущий расчётный период.")
                        .foregroundStyle(.secondary)
                }
                if report.hasDailyPeriods {
                    let days = report.days(for: mac)
                    if days.isEmpty {
                        Text("Дневная история пока не накоплена.").foregroundStyle(.secondary)
                    } else {
                        Chart {
                            ForEach(days, id: \.date) { day in
                                BarMark(x: .value("День", day.date), y: .value("Байт", day.volume.received))
                                    .foregroundStyle(by: .value("Направление", "Получено"))
                                BarMark(x: .value("День", day.date), y: .value("Байт", day.volume.sent))
                                    .foregroundStyle(by: .value("Направление", "Отправлено"))
                            }
                        }
                        .chartForegroundStyleScale(["Получено": Color.blue, "Отправлено": Color.teal])
                        .chartXSelection(value: $selectedDay)
                        .chartYAxis {
                            AxisMarks(position: .leading) { value in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let bytes = value.as(Int.self) { Text(Format.bytes(bytes)) }
                                }
                            }
                        }
                        .frame(height: 170)
                        if let selectedDay, let volume = days.first(where: { $0.date == selectedDay })?.volume {
                            Text("\(selectedDay): ↓ \(Format.bytes(volume.received)) · ↑ \(Format.bytes(volume.sent))")
                                .font(.callout.monospacedDigit())
                                .accessibilityIdentifier("deviceTraffic.selectedDay")
                        }
                    }
                } else {
                    Text("Роутер хранит трафик по устройствам за расчётный период, а не по дням. Дневной график появится только при наличии дневных записей nlbwmon.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if service.deviceTrafficLoadedAt != nil {
                Text("Учёт трафика по устройствам сейчас недоступен.").foregroundStyle(.secondary)
            } else if service.connection == .connected {
                ProgressView("Загружаю учёт трафика…")
            }
            Button {
                Task { await service.loadDeviceTraffic(force: true) }
            } label: {
                Label("Обновить", systemImage: "arrow.clockwise")
            }
            .disabled(service.connection != .connected || service.capabilities?.deviceUsage != .available)
        }
        .task(id: mac) { await service.loadDeviceTraffic() }
    }
}
