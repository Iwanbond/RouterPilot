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

    func nowText(_ p: RatePoint?, tunnelSeriesHidden: Bool = false) -> String {
        guard let p else { return "—" }
        switch self {
        case .vpn: return "↓ \(Format.mbit(p.vpnDown))"
        case .direct: return "↓ \(Format.mbit(p.displayedDirectDown(tunnelSeriesHidden: tunnelSeriesHidden)))"
        case .upload: return "↑ \(Format.mbit(p.wanUp))"
        case .all: return "↓ \(Format.mbit(p.wanDown))  ↑ \(Format.mbit(p.wanUp))"
        }
    }

    /// Picker segments. «Туннель» is omitted while that series is hidden.
    static func pickerCases(tunnelSeriesHidden: Bool) -> [SpeedFilter] {
        tunnelSeriesHidden ? allCases.filter { $0 != .vpn } : allCases
    }

    /// Selection the chart draws. A stored `.vpn` choice reads as `.all` while
    /// the series is hidden and is still `.vpn` when the series returns.
    func displayed(tunnelSeriesHidden: Bool) -> SpeedFilter {
        tunnelSeriesHidden && self == .vpn ? .all : self
    }
}

/// Stored speed filter. «Туннель» is drawn as «Все» while the series is hidden.
/// A tap, including another tap on «Все», replaces the stored choice, so it
/// does not jump back when the series returns.
struct SpeedFilterSelection: Equatable {
    var stored: SpeedFilter = .all

    func shown(tunnelSeriesHidden: Bool) -> SpeedFilter {
        stored.displayed(tunnelSeriesHidden: tunnelSeriesHidden)
    }

    func userPicked(_ choice: SpeedFilter) -> SpeedFilterSelection {
        SpeedFilterSelection(stored: choice)
    }
}

struct SpeedFilterPicker: View {
    @Binding var selection: SpeedFilterSelection
    var tunnelSeriesHidden = false

    var body: some View {
        let shown = selection.shown(tunnelSeriesHidden: tunnelSeriesHidden)
        let cases = SpeedFilter.pickerCases(tunnelSeriesHidden: tunnelSeriesHidden)
        Picker("Поток", selection: Binding(
            get: { shown },
            set: { newValue in
                // An echo of the stand-in «Все» is not a tap. A different segment is.
                guard newValue != shown else { return }
                selection = selection.wrappedValue.userPicked(newValue)
            }
        )) {
            ForEach(cases) { f in
                Text(f.title).tag(f)
            }
        }
        .pickerStyle(.segmented)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay {
            GeometryReader { geo in
                let width = geo.size.width / CGFloat(max(cases.count, 1))
                HStack(spacing: 0) {
                    ForEach(cases) { f in
                        Button {
                            selection = selection.wrappedValue.userPicked(f)
                        } label: {
                            Color.clear
                                .frame(width: width, height: geo.size.height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(f.title)
                        .accessibilityAddTraits(shown == f ? [.isButton, .isSelected] : .isButton)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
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
