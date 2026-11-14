import SwiftUI
import Charts

/// Real-time traffic rate display and mini sparkline for a LAN device.
struct DeviceTrafficView: View {
    @Environment(RouterService.self) private var service
    let device: LANDevice

    private var rate: DeviceRate? { service.rate(for: device) }
    private var history: [DeviceRatePoint] { service.rateHistory(for: device) }

    init(device: LANDevice) {
        self.device = device
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            rateHeader
            if history.count >= 2, history.contains(where: { ($0.rxRate ?? 0) > 0 || ($0.txRate ?? 0) > 0 }) {
                sparklineChart
            }
        }
    }

    @ViewBuilder
    private var rateHeader: some View {
        if !device.online {
            Text("Устройство не в сети — подсчёт трафика остановлен")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if let rate {
            if rate.isUnsupported {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Приём: —").foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.tertiary)
                        Text("Отдача: —").foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    Text(device.isWired
                         ? "Для проводных устройств аппаратный подсчёт трафика не поддерживается"
                         : "Роутер пока не передал счётчики трафика")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 16) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.green)
                            Text(rate.formattedRxRate)
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .contentTransition(.numericText())
                                .animation(.easeInOut(duration: 0.2), value: rate.timestamp)
                            Text("приём")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.blue)
                            Text(rate.formattedTxRate)
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .contentTransition(.numericText())
                                .animation(.easeInOut(duration: 0.2), value: rate.timestamp)
                            Text("отдача")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if rate.isZeroTraffic {
                        Text("Трафик сейчас не передаётся (0 Б/с)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if rate.isStale {
                        Text("Данные обновляются…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            Text("Ожидание данных трафика…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var sparklineChart: some View {
        let segmentCounts = Dictionary(history.map { ($0.segment, 1) }, uniquingKeysWith: +)
        return Chart {
            ForEach(history) { pt in
                let isolated = segmentCounts[pt.segment] == 1
                if let rx = pt.rxRate {
                    LineMark(
                        x: .value("Время", pt.timestamp),
                        y: .value("Приём", rx),
                        series: .value("Направление", "rx-\(pt.segment)")
                    )
                    .foregroundStyle(Color.green)
                    .interpolationMethod(.monotone)
                    if isolated {
                        PointMark(
                            x: .value("Время", pt.timestamp),
                            y: .value("Приём", rx)
                        )
                        .symbolSize(18)
                        .foregroundStyle(Color.green)
                    }
                }
                if let tx = pt.txRate {
                    LineMark(
                        x: .value("Время", pt.timestamp),
                        y: .value("Отдача", tx),
                        series: .value("Направление", "tx-\(pt.segment)")
                    )
                    .foregroundStyle(Color.blue)
                    .interpolationMethod(.monotone)
                    if isolated {
                        PointMark(
                            x: .value("Время", pt.timestamp),
                            y: .value("Отдача", tx)
                        )
                        .symbolSize(18)
                        .foregroundStyle(Color.blue)
                    }
                }
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(Format.rate(v)).font(.caption2)
                    }
                }
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.06))
            }
        }
        .frame(height: 70)
        .padding(.vertical, 4)
        .animation(.easeInOut(duration: 0.25), value: history.last?.id)
    }
}
