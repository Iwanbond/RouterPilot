import SwiftUI

/// Which throughput series to show on the traffic SpeedChart.
enum SpeedFilter: String, CaseIterable, Identifiable {
    case vpn, direct, upload, all

    var id: String { rawValue }

    func title(for mode: ChartSeriesMode) -> String {
        switch self {
        case .vpn: return L("Туннель")
        case .direct: return mode == .noTunnel ? L("Приём") : L("Напрямую")
        case .upload: return L("Отдача")
        case .all: return L("Все")
        }
    }

    /// Caption above the reception graph. The estimate mark stays only while
    /// direct traffic is still a remainder beside the tunnel.
    func receptionTitle(for mode: ChartSeriesMode) -> String {
        if self == .direct && mode == .split { return L("Приём (оценка)") }
        return L("Приём")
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

    /// Reception beside the «Все» legend and in «сейчас». «Только туннель»
    /// is the tunnel download. Direct traffic is not added.
    func allReception(_ p: RatePoint, mode: ChartSeriesMode) -> Double {
        mode == .tunnelOnly ? p.vpnDown : p.wanDown
    }

    func nowText(_ p: RatePoint?, mode: ChartSeriesMode = .split, unit: SpeedDisplayUnit = SpeedDisplayUnit.current) -> String {
        guard let p else { return "—" }
        switch self {
        case .vpn: return "↓ \(Format.speedFromMbit(p.vpnDown, unit: unit))"
        case .direct: return "↓ \(Format.speedFromMbit(p.displayedDirectDown(for: mode), unit: unit))"
        case .upload: return "↑ \(Format.speedFromMbit(p.displayedUpload(for: mode), unit: unit))"
        case .all: return "↓ \(Format.speedFromMbit(allReception(p, mode: mode), unit: unit))  ↑ \(Format.speedFromMbit(p.displayedUpload(for: mode), unit: unit))"
        }
    }

    /// Segments for one chart state, in picker order.
    static func segments(for mode: ChartSeriesMode) -> [SpeedFilter] {
        switch mode {
        case .noTunnel: return [.direct, .upload, .all]
        case .tunnelOnly: return [.vpn, .upload, .all]
        case .split: return [.vpn, .direct, .upload, .all]
        }
    }

    /// Closest segment that is still on screen. A tie prefers the other reception series.
    static func nearest(to target: SpeedFilter, in allowed: [SpeedFilter]) -> SpeedFilter {
        let order: [SpeedFilter] = [.vpn, .direct, .upload, .all]
        guard let origin = order.firstIndex(of: target), let fallback = allowed.first else {
            return allowed.first ?? .all
        }
        var best = fallback
        var bestDistance = Int.max
        for candidate in allowed {
            guard let index = order.firstIndex(of: candidate) else { continue }
            let distance = abs(index - origin)
            let closer = distance < bestDistance
            let candidateReception = candidate == .vpn || candidate == .direct
            let bestReception = best == .vpn || best == .direct
            let tiedReception = distance == bestDistance && candidateReception && !bestReception
            if closer || tiedReception {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }
}

/// User's speed-filter choice and the segment the picker is showing.
/// A missing segment is replaced by the nearest one and comes back with the state.
struct SpeedFilterSelection: Equatable {
    var chosen: SpeedFilter = .all
    var displayed: SpeedFilter = .all
    /// The next displayed write puts the stored choice back, or the fallback on screen.
    var applyingProgrammatic = false

    func visible(for mode: ChartSeriesMode) -> SpeedFilter {
        let allowed = SpeedFilter.segments(for: mode)
        if allowed.contains(chosen) { return chosen }
        return SpeedFilter.nearest(to: chosen, in: allowed)
    }

    func aligned(to mode: ChartSeriesMode) -> SpeedFilterSelection {
        let next = visible(for: mode)
        var copy = self
        if copy.displayed != next {
            copy.applyingProgrammatic = true
            copy.displayed = next
        }
        return copy
    }

    func userPicked(_ choice: SpeedFilter) -> SpeedFilterSelection {
        SpeedFilterSelection(chosen: choice, displayed: choice)
    }

    /// Picker `set`. Repeating the value already on screen is not a new choice.
    /// Landing on the fallback while the user's segment is hidden is programmatic.
    func controlReported(_ choice: SpeedFilter, mode: ChartSeriesMode) -> SpeedFilterSelection {
        let allowed = SpeedFilter.segments(for: mode)
        let onScreen = allowed.contains(displayed) ? displayed : visible(for: mode)
        if choice == onScreen { return self }
        let fallback = visible(for: mode)
        if choice == fallback && !allowed.contains(chosen) {
            var copy = self
            copy.displayed = choice
            copy.applyingProgrammatic = true
            return copy
        }
        var copy = self
        copy.displayed = choice
        return copy
    }

    func displayedChanged(_ choice: SpeedFilter) -> SpeedFilterSelection {
        if applyingProgrammatic {
            var copy = self
            copy.displayed = choice
            copy.applyingProgrammatic = false
            return copy
        }
        return userPicked(choice)
    }
}

struct SpeedFilterPicker: View {
    @Binding var selection: SpeedFilterSelection
    var mode: ChartSeriesMode

    var body: some View {
        Picker(L("Поток"), selection: Binding(
            get: {
                let allowed = SpeedFilter.segments(for: mode)
                if allowed.contains(selection.displayed) { return selection.displayed }
                return selection.visible(for: mode)
            },
            set: { newValue in
                selection = selection.controlReported(newValue, mode: mode)
            }
        )) {
            ForEach(SpeedFilter.segments(for: mode)) { f in
                Text(f.title(for: mode)).tag(f)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("speed.filter")
        .onChange(of: mode) { _, mode in
            selection = selection.aligned(to: mode)
        }
        .onChange(of: selection.displayed) { _, newValue in
            selection = selection.displayedChanged(newValue)
        }
    }
}

/// Mini live totals for the overview card: ↓ / ↑ only (VPN + direct), no chart.
struct OverviewSpeedMini: View {
    @Environment(RouterService.self) private var service
    @AppStorage(SpeedDisplayUnit.storageKey) private var speedUnitRaw = SpeedDisplayUnit.mbps.rawValue

    private var speedUnit: SpeedDisplayUnit {
        SpeedDisplayUnit.resolve(rawValue: speedUnitRaw)
    }

    var body: some View {
        let last = service.isStatsDelayed() ? nil : service.rates.last(where: \.speedKnown)
        HStack(spacing: 20) {
            Label {
                Text(last.map { Format.speedFromMbit($0.wanDown, unit: speedUnit) } ?? "—")
                    .font(.callout.monospacedDigit().weight(.semibold))
            } icon: {
                Image(systemName: "arrow.down")
                    .foregroundStyle(.secondary)
            }
            Label {
                Text(last.map { Format.speedFromMbit($0.wanUp, unit: speedUnit) } ?? "—")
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
            L("Приём \(Format.speedFromMbit($0.wanDown, unit: speedUnit)), отдача \(Format.speedFromMbit($0.wanUp, unit: speedUnit))")
        } ?? L("Скорость ещё не измерена"))
    }
}
