import SwiftUI
import Charts

/// Simplified live speed view matching OverviewSpeedCard's clean sparkline aesthetic (#53).
struct DeviceTrafficView: View {
    @Environment(RouterService.self) private var service
    @AppStorage(SpeedDisplayUnit.storageKey) private var speedUnitRaw = SpeedDisplayUnit.mbps.rawValue
    let device: LANDevice

    private var speedUnit: SpeedDisplayUnit {
        SpeedDisplayUnit.resolve(rawValue: speedUnitRaw)
    }

    private var rate: DeviceRate? { service.rate(for: device) }
    private var history: [DeviceRatePoint] { service.rateHistory(for: device) }

    init(device: LANDevice) {
        self.device = device
    }

    var body: some View {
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
            Text(L("Устройство не в сети — подсчёт трафика остановлен"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if let rate {
            if rate.isUnsupported {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L("Приём: —")).foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.tertiary)
                        Text(L("Отдача: —")).foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    if let note = rate.accuracyNote {
                        Label(L("≈ неточно: \(note)"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Text(device.isWired
                             ? L("Для проводных устройств аппаратный подсчёт трафика не поддерживается")
                             : L("Wi‑Fi Роутер пока не передал счётчики трафика"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        rateFigure(
                            arrow: "↓",
                            value: rate.formattedRxRate(unit: speedUnit),
                            label: L("приём"),
                            color: .green,
                            stamp: rate.timestamp
                        )
                        rateFigure(
                            arrow: "↑",
                            value: rate.formattedTxRate(unit: speedUnit),
                            label: L("отдача"),
                            color: .blue,
                            stamp: rate.timestamp
                        )
                    }
                    HStack(spacing: 6) {
                        Text(rate.scopeLabel)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                            .foregroundStyle(.secondary)
                        if rate.isPartial {
                            Text(L("≈ неточно"))
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    if let note = rate.accuracyNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if rate.isZeroTraffic {
                        Text(L("Трафик сейчас не передаётся (\(Format.speed(bytesPerSecond: 0, unit: speedUnit)))"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if rate.isStale {
                        Text(L("Данные обновляются…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            Text(L("Ожидание данных трафика…"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func rateFigure(arrow: String, value: String, label: String, color: Color, stamp: Date) -> some View {
        HStack(spacing: 4) {
            Text(arrow)
                .font(.caption.weight(.bold))
                .foregroundStyle(color)
            Text(value)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .contentTransition(.numericText())
                .animation(.easeInOut(duration: 0.2), value: stamp)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var sparklineChart: some View {
        let segmentCounts = Dictionary(history.map { ($0.segment, 1) }, uniquingKeysWith: +)
        let peak = history.reduce(0.0) { best, pt in
            max(best, max(pt.rxRate ?? 0, pt.txRate ?? 0))
        }
        let yMax = max(peak * 1.15, 1)

        return Chart {
            ForEach(history) { pt in
                let isolated = segmentCounts[pt.segment] == 1
                if let rx = pt.rxRate {
                    AreaMark(
                        x: .value(L("Время"), pt.timestamp),
                        yStart: .value("", 0),
                        yEnd: .value(L("Приём"), rx),
                        series: .value(L("Направление"), "rx-\(pt.segment)")
                    )
                    .foregroundStyle(
                        .linearGradient(
                            colors: [Color.green.opacity(0.28), Color.green.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value(L("Время"), pt.timestamp),
                        y: .value(L("Приём"), rx),
                        series: .value(L("Направление"), "rx-\(pt.segment)")
                    )
                    .foregroundStyle(Color.green)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)

                    if isolated {
                        PointMark(
                            x: .value(L("Время"), pt.timestamp),
                            y: .value(L("Приём"), rx)
                        )
                        .symbolSize(16)
                        .foregroundStyle(Color.green)
                    }
                }
                if let tx = pt.txRate {
                    AreaMark(
                        x: .value(L("Время"), pt.timestamp),
                        yStart: .value("", 0),
                        yEnd: .value(L("Отдача"), tx),
                        series: .value(L("Направление"), "tx-\(pt.segment)")
                    )
                    .foregroundStyle(
                        .linearGradient(
                            colors: [Color.blue.opacity(0.22), Color.blue.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value(L("Время"), pt.timestamp),
                        y: .value(L("Отдача"), tx),
                        series: .value(L("Направление"), "tx-\(pt.segment)")
                    )
                    .foregroundStyle(Color.blue)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)

                    if isolated {
                        PointMark(
                            x: .value(L("Время"), pt.timestamp),
                            y: .value(L("Отдача"), tx)
                        )
                        .symbolSize(16)
                        .foregroundStyle(Color.blue)
                    }
                }
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: 0 ... yMax)
        .frame(height: 54)
        .padding(.top, 2)
    }
}
