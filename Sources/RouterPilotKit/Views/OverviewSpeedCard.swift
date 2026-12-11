import SwiftUI
import Charts

/// Standalone live speed card with a smooth sparkline chart for the Overview screen.
///
/// Keeps its own `@Environment(RouterService.self)` observation isolated to `service.rates`
/// so high-frequency rate updates do not invalidate parent overview views or the hero card.
struct OverviewSpeedCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.appDesignTheme) private var theme
    @AppStorage(SpeedDisplayUnit.storageKey) private var speedUnitRaw = SpeedDisplayUnit.mbps.rawValue
    var openTraffic: (() -> Void)? = nil

    private var speedUnit: SpeedDisplayUnit {
        SpeedDisplayUnit.resolve(rawValue: speedUnitRaw)
    }

    #if os(macOS)
    @State private var isHovering = false
    #endif

    init(openTraffic: (() -> Void)? = nil) {
        self.openTraffic = openTraffic
    }

    var body: some View {
        let points = Array(service.rates.filter(\.speedKnown).suffix(30))
        let lastKnown = service.isStatsDelayed() ? nil : service.rates.last(where: \.speedKnown)
        let segmentCounts = Dictionary(points.map { ($0.segment, 1) }, uniquingKeysWith: +)
        let content = Card(title: L("Скорость")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    speedValues(last: lastKnown)
                    Spacer(minLength: 8)
                    OverviewDelayBadge()
                }
                sparkline(points: points, segmentCounts: segmentCounts)
            }
        }

        if let openTraffic {
            Button(action: openTraffic) {
                content
                    .contentShape(Rectangle())
                    #if os(macOS)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(isHovering ? 0.03 : 0))
                            .allowsHitTesting(false)
                    )
                    #endif
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .onHover { isHovering = $0 }
            .help(L("Нагрузка и потребление"))
            #endif
            .accessibilityIdentifier("overview.speedCard")
        } else {
            content
                .accessibilityIdentifier("overview.speedCard")
        }
    }

    @ViewBuilder
    private func speedValues(last: RatePoint?) -> some View {
        downloadItem(last)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("overview.speed")
        .accessibilityLabel(last.map {
            L("Приём \(Format.speedFromMbit($0.wanDown, unit: speedUnit))")
        } ?? L("Скорость ещё не измерена"))
    }

    private func downloadItem(_ last: RatePoint?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "arrow.down")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 1) {
                Text(last.map { Format.speedFromMbit($0.wanDown, unit: speedUnit) } ?? "—")
                    .font(theme.font(.title2, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText())
                    .animation(.easeInOut(duration: 0.25), value: last?.id)
                Text(L("Приём"))
                    .font(theme.font(.caption))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func sparkline(points: [RatePoint], segmentCounts: [Int: Int]) -> some View {
        let peak = points.map(\.wanDown).max() ?? 0
        if points.count >= 2 {
            let yMax = max(0.5, peak * 1.15)
            Chart(points) { p in
                let y = max(0, p.wanDown)
                AreaMark(
                    x: .value(L("Время"), p.time),
                    y: .value(L("Скорость"), y),
                    series: .value(L("Сегмент"), "area-\(p.segment)")
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    LinearGradient(
                        colors: [
                            theme.chartPrimaryColor.opacity(0.28),
                            theme.chartPrimaryColor.opacity(0.02)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value(L("Время"), p.time),
                    y: .value(L("Скорость"), y),
                    series: .value(L("Сегмент"), "line-\(p.segment)")
                )
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(theme.chartPrimaryColor)

                if segmentCounts[p.segment] == 1 {
                    PointMark(
                        x: .value(L("Время"), p.time),
                        y: .value(L("Скорость"), y)
                    )
                    .symbolSize(24)
                    .foregroundStyle(Color.green)
                }
            }
            .chartYScale(domain: 0...yMax)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
            .chartPlotStyle { $0.background(.clear) }
            .frame(height: 32)
            .accessibilityHidden(true)
        } else {
            baseline
        }
    }

    private var baseline: some View {
        VStack {
            Spacer()
            Capsule()
                .fill(Color.secondary.opacity(0.18))
                .frame(height: 1.5)
        }
        .frame(height: 32)
        .accessibilityHidden(true)
    }
}

/// Isolated periodic timer subview so `OverviewSpeedCard` rate updates do not reset the timer anchor.
private struct OverviewDelayBadge: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        if service.connection == .connected {
            TimelineView(.periodic(from: .now, by: 2)) { context in
                let delayed = service.isStatsDelayed(at: context.date)
                Group {
                    if delayed {
                        Label(L("Задержка"), systemImage: "clock.badge.exclamationmark")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: delayed)
            }
        }
    }
}
