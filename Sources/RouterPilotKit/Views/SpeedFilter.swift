import SwiftUI
import Charts

/// Which throughput series to show on overview / traffic charts.
enum SpeedFilter: String, CaseIterable, Identifiable {
    case vpn, direct, upload, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vpn: return "VPN"
        case .direct: return "Напрямую"
        case .upload: return "Отдача"
        case .all: return "Все"
        }
    }

    func down(_ p: RatePoint) -> Double {
        switch self {
        case .vpn: return p.vpnDown
        case .direct: return p.directDown
        case .upload: return 0
        case .all: return p.vpnDown + p.directDown
        }
    }

    func up(_ p: RatePoint) -> Double {
        switch self {
        case .vpn: return p.vpnUp
        case .direct: return p.directUp
        case .upload: return p.vpnUp + p.directUp
        case .all: return p.vpnUp + p.directUp
        }
    }

    func nowText(_ p: RatePoint?) -> String {
        guard let p else { return "—" }
        switch self {
        case .vpn: return "↓ \(Format.mbit(p.vpnDown))  ↑ \(Format.mbit(p.vpnUp))"
        case .direct: return "↓ \(Format.mbit(p.directDown))  ↑ \(Format.mbit(p.directUp))"
        case .upload: return "↑ \(Format.mbit(p.vpnUp + p.directUp))"
        case .all: return "↓ \(Format.mbit(p.vpnDown + p.directDown))  ↑ \(Format.mbit(p.vpnUp + p.directUp))"
        }
    }
}

struct SpeedFilterPicker: View {
    @Binding var filter: SpeedFilter

    var body: some View {
        Picker("Поток", selection: $filter) {
            ForEach(SpeedFilter.allCases) { f in
                Text(f.title).tag(f)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("speed.filter")
    }
}

/// Compact live speed for the overview: numbers + tiny sparkline, not a full chart.
struct CompactSpeedWidget: View {
    @Environment(RouterService.self) private var service
    @State private var filter: SpeedFilter = .all

    var body: some View {
        let last = service.rates.last
        Card(title: "Скорость", trailing: filter.nowText(last)) {
            SpeedFilterPicker(filter: $filter)
            if service.rates.count < 2 {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Собираю первые замеры…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Chart {
                    ForEach(service.rates) { p in
                        if filter != .upload {
                            AreaMark(
                                x: .value("Время", p.time),
                                y: .value("Мбит/с", filter.down(p)),
                                series: .value("Поток", "↓")
                            )
                            .foregroundStyle(Color.accentColor.opacity(0.35))
                            .interpolationMethod(.monotone)
                        }
                        LineMark(
                            x: .value("Время", p.time),
                            y: .value("Мбит/с", filter == .upload ? filter.up(p) : -filter.up(p)),
                            series: .value("Поток", "↑")
                        )
                        .foregroundStyle(Color.blue.opacity(0.9))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.2))
                    }
                }
                .chartLegend(.hidden)
                .chartYAxis(.hidden)
                .chartXAxis(.hidden)
                .chartPlotStyle { $0.background(.clear) }
                .frame(height: 56)
                Text("Раз в 3 с · приём вверх, отдача вниз")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .accessibilityIdentifier("overview.speed")
    }
}
