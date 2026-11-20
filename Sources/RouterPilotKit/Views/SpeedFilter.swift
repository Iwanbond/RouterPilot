import SwiftUI

/// Which throughput series to show on the traffic SpeedChart.
enum SpeedFilter: String, CaseIterable, Identifiable {
    case vpn, direct, upload, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vpn: return "Туннель"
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
        case .all: return p.wanDown
        }
    }

    func up(_ p: RatePoint) -> Double {
        switch self {
        case .vpn: return 0
        case .direct: return 0
        case .upload: return p.wanUp
        case .all: return p.wanUp
        }
    }

    func nowText(_ p: RatePoint?) -> String {
        guard let p else { return "—" }
        switch self {
        case .vpn: return "↓ \(Format.mbit(p.vpnDown))"
        case .direct: return "↓ \(Format.mbit(p.directDown))"
        case .upload: return "↑ \(Format.mbit(p.wanUp))"
        case .all: return "↓ \(Format.mbit(p.wanDown))  ↑ \(Format.mbit(p.wanUp))"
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

/// Mini live totals for the overview card: ↓ / ↑ only (VPN + direct), no chart.
struct OverviewSpeedMini: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        let last = service.isStatsDelayed() ? nil : service.rates.last(where: \.speedKnown)
        HStack(spacing: 20) {
            Label {
                Text(last.map { Format.mbit($0.wanDown) } ?? "—")
                    .font(.callout.monospacedDigit().weight(.semibold))
            } icon: {
                Image(systemName: "arrow.down")
                    .foregroundStyle(.secondary)
            }
            Label {
                Text(last.map { Format.mbit($0.wanUp) } ?? "—")
                    .font(.callout.monospacedDigit().weight(.semibold))
            } icon: {
                Image(systemName: "arrow.up")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .labelStyle(.titleAndIcon)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("overview.speed")
        .accessibilityLabel(last.map {
            "Приём \(Format.mbit($0.wanDown)), отдача \(Format.mbit($0.wanUp))"
        } ?? "Скорость ещё не измерена")
    }
}
