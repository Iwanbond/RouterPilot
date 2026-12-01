import SwiftUI
import Charts

/// Daily consumption bars for one LAN device (`client-usage` on the router).
struct DeviceUsageView: View {
    @Environment(RouterService.self) private var service
    let device: LANDevice

    private var loadState: RouterService.ClientUsageLoadState? { service.clientUsageState(for: device) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch loadState {
            case .loaded(let usage):
                todaySummary(usage)
                if !usage.history.isEmpty {
                    usageChart(usage.history)
                } else if usage.rx_total == nil && usage.tx_total == nil {
                    Text(L("Расход за сегодня пока неизвестен — счётчики ещё не накопились."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if usage.partial == true {
                    let isWired = usage.wired ?? device.isWired
                    Text(isWired
                         ? L("Для проводного устройства Wi‑Fi роутер только начал вести учёт через pilot_usage — данные появятся после трафика.")
                         : L("Часть данных недоступна: счётчики Wi‑Fi или netdev ещё не переданы."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(L("Повторить")) {
                        Task { await service.loadClientUsage(for: device) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            case .loading, nil:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L("Загрузка расхода…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: device.id) {
            await service.loadClientUsage(for: device)
        }
    }

    private func todaySummary(_ usage: ClientUsageResponse) -> some View {
        let rx = usage.rx_total.map { Format.bytes($0) } ?? "—"
        let tx = usage.tx_total.map { Format.bytes($0) } ?? "—"
        return VStack(alignment: .leading, spacing: 4) {
            Text(L("Расход за сегодня"))
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 16) {
                Label(L("Приём: \(rx)"), systemImage: "arrow.down")
                    .font(.callout)
                    .foregroundStyle(.green)
                Label(L("Отдача: \(tx)"), systemImage: "arrow.up")
                    .font(.callout)
                    .foregroundStyle(.blue)
            }
        }
    }

    private func usageChart(_ history: [ClientUsageResponse.DayPoint]) -> some View {
        let sorted = history.sorted { $0.day < $1.day }
        let points = sorted.map { point in
            (id: point.day, total: Double(point.rx_total + point.tx_total))
        }
        return Chart(points, id: \.id) { pt in
            BarMark(
                x: .value(L("День"), String(pt.id.suffix(2))),
                y: .value(L("Объём"), pt.total)
            )
            .foregroundStyle(Color.accentColor.gradient)
        }
        .chartYAxis {
            AxisMarks(position: .leading) { v in
                if let b = v.as(Double.self) {
                    AxisValueLabel { Text(Format.bytes(UInt64(b))).font(.caption2) }
                }
            }
        }
        .frame(height: 88)
    }
}