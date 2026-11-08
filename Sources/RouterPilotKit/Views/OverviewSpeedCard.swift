import SwiftUI
import Charts

/// Standalone live speed card with a smooth sparkline chart for the Overview screen.
///
/// Keeps its own `@Environment(RouterService.self)` observation isolated to `service.rates`
/// so high-frequency rate updates do not invalidate parent overview views or the hero card.
struct OverviewSpeedCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dynamicTypeSize) private var typeSize
    var openTraffic: (() -> Void)? = nil

    #if os(macOS)
    @State private var isHovering = false
    #endif

    init(openTraffic: (() -> Void)? = nil) {
        self.openTraffic = openTraffic
    }

    var body: some View {
        let last = service.rates.last
        let content = Card(title: "Скорость") {
            VStack(alignment: .leading, spacing: 10) {
                speedValues(last: last)
                sparkline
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
            .help("Нагрузка и потребление")
            #endif
            .accessibilityIdentifier("overview.speedCard")
        } else {
            content
                .accessibilityIdentifier("overview.speedCard")
        }
    }

    @ViewBuilder
    private func speedValues(last: RatePoint?) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    downloadItem(last)
                    uploadItem(last)
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    downloadItem(last)
                    Spacer(minLength: 16)
                    uploadItem(last)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("overview.speed")
        .accessibilityLabel(last.map {
            "Приём \(Format.mbit($0.wanDown)), отдача \(Format.mbit($0.wanUp))"
        } ?? "Скорость ещё не измерена")
    }

    private func downloadItem(_ last: RatePoint?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "arrow.down")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 1) {
                Text(last.map { Format.mbit($0.wanDown) } ?? "—")
                    .font(.callout.monospacedDigit().weight(.semibold))
                Text("Приём")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func uploadItem(_ last: RatePoint?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "arrow.up")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 1) {
                Text(last.map { Format.mbit($0.wanUp) } ?? "—")
                    .font(.callout.monospacedDigit().weight(.semibold))
                Text("Отдача")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var sparkline: some View {
        let points = Array(service.rates.filter(\.speedKnown).suffix(30))
        let peak = points.map(\.wanDown).max() ?? 0
        if points.count >= 2, peak >= 0.005 {
            let yMax = max(0.5, peak * 1.15)
            Chart(points) { p in
                AreaMark(
                    x: .value("Время", p.time),
                    y: .value("Скорость", max(0, p.wanDown))
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    LinearGradient(
                        colors: [
                            Color.green.opacity(0.24),
                            Color.green.opacity(0.02)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value("Время", p.time),
                    y: .value("Скорость", max(0, p.wanDown))
                )
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(Color.green)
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
