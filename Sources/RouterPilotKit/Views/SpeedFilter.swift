import SwiftUI

/// Which throughput series to show on the traffic SpeedChart.
enum SpeedFilter: String, CaseIterable, Identifiable {
    case vpn, direct, upload, all

    var id: String { rawValue }

    func title(tunnelSeriesHidden: Bool = false) -> String {
        switch self {
        case .vpn: return "Туннель"
        case .direct: return (tunnelSeriesHidden ? TunnelCardMode.hidden : TunnelCardMode.visible).directSpeedTitle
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

/// Stored speed filter and the segmented control's value.
/// Hiding the series moves the control to «Все» with `applyingStandIn` set,
/// so that write is not stored. A later control change, including «Все», is.
struct SpeedFilterSelection: Equatable {
    var stored: SpeedFilter = .all
    var displayed: SpeedFilter = .all
    var restoreTunnel = false
    var applyingStandIn = false

    func shown(tunnelSeriesHidden: Bool) -> SpeedFilter {
        stored.displayed(tunnelSeriesHidden: tunnelSeriesHidden)
    }

    /// Segment actually offered to the picker. A stored «Туннель» is not a tag while hidden.
    func pickerValue(tunnelSeriesHidden: Bool) -> SpeedFilter {
        let allowed = SpeedFilter.pickerCases(tunnelSeriesHidden: tunnelSeriesHidden)
        if allowed.contains(displayed) { return displayed }
        return shown(tunnelSeriesHidden: tunnelSeriesHidden)
    }

    /// Programmatic. Keeps `stored`. Moves `displayed` onto «Все» or back to «Туннель».
    func seriesHiddenChanged(_ hidden: Bool) -> SpeedFilterSelection {
        var copy = self
        if hidden {
            copy.restoreTunnel = stored == .vpn
            if copy.restoreTunnel && copy.displayed != .all {
                copy.applyingStandIn = true
                copy.displayed = .all
            }
        } else if copy.restoreTunnel {
            copy.restoreTunnel = false
            if copy.displayed != stored {
                copy.applyingStandIn = true
                copy.displayed = stored
            }
        } else {
            copy.restoreTunnel = false
        }
        return copy
    }

    func userPicked(_ choice: SpeedFilter) -> SpeedFilterSelection {
        SpeedFilterSelection(stored: choice, displayed: choice)
    }

    /// Picker `set`. The same value is not a new choice. Moving off «Туннель»
    /// onto the stand-in «Все» is marked so `displayedChanged` does not store it.
    func controlReported(_ choice: SpeedFilter, tunnelSeriesHidden: Bool) -> SpeedFilterSelection {
        if choice == displayed { return self }
        if tunnelSeriesHidden && stored == .vpn && displayed == .vpn && choice == .all {
            var copy = self
            copy.displayed = .all
            copy.restoreTunnel = true
            copy.applyingStandIn = true
            return copy
        }
        var copy = self
        copy.displayed = choice
        return copy
    }

    /// Follows `displayed`. The stand-in write is dropped; any other change is stored.
    func displayedChanged(_ choice: SpeedFilter) -> SpeedFilterSelection {
        if applyingStandIn {
            var copy = self
            copy.displayed = choice
            copy.applyingStandIn = false
            return copy
        }
        return userPicked(choice)
    }
}

struct SpeedFilterPicker: View {
    @Binding var selection: SpeedFilterSelection
    var tunnelSeriesHidden = false

    var body: some View {
        Picker("Поток", selection: Binding(
            get: { selection.pickerValue(tunnelSeriesHidden: tunnelSeriesHidden) },
            set: { newValue in
                selection = selection.controlReported(newValue, tunnelSeriesHidden: tunnelSeriesHidden)
            }
        )) {
            ForEach(SpeedFilter.pickerCases(tunnelSeriesHidden: tunnelSeriesHidden)) { f in
                Text(f.title(tunnelSeriesHidden: tunnelSeriesHidden)).tag(f)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("speed.filter")
        .onChange(of: tunnelSeriesHidden) { _, hidden in
            selection = selection.seriesHiddenChanged(hidden)
        }
        .onChange(of: selection.displayed) { _, newValue in
            selection = selection.displayedChanged(newValue)
        }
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
