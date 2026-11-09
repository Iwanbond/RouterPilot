import SwiftUI
import Charts

/// Dynamic time axis stride configuration for charts to avoid overlapping labels.
public struct ChartTimeAxisConfig: Equatable, Sendable {
    public let component: Calendar.Component
    public let count: Int
    public let showsSeconds: Bool

    public var stepSeconds: TimeInterval {
        switch component {
        case .second: return TimeInterval(count)
        case .minute: return TimeInterval(count * 60)
        case .hour: return TimeInterval(count * 3600)
        case .day: return TimeInterval(count * 86400)
        default: return TimeInterval(count)
        }
    }

    public init(component: Calendar.Component, count: Int, showsSeconds: Bool) {
        self.component = component
        self.count = count
        self.showsSeconds = showsSeconds
    }

    /// Approximate number of interval steps across the given time span.
    public func tickCount(for span: TimeInterval) -> Int {
        guard stepSeconds > 0 else { return 0 }
        return max(1, Int((span / stepSeconds).rounded()))
    }

    /// Calculates adaptive stride configuration to produce 3 to 6 readable labels.
    public static func configuration(for span: TimeInterval) -> ChartTimeAxisConfig {
        let s = max(0, span)
        if s < 90 {
            // Short spans (< 90 s): stride by 15 or 30 seconds with mm:ss format.
            if s <= 60 {
                return ChartTimeAxisConfig(component: .second, count: 15, showsSeconds: true)
            } else {
                return ChartTimeAxisConfig(component: .second, count: 30, showsSeconds: true)
            }
        } else if s <= 15 * 60 {
            // Medium spans (2–15 min): stride by 2–3 minutes with HH:mm format.
            if s <= 10 * 60 {
                return ChartTimeAxisConfig(component: .minute, count: 2, showsSeconds: false)
            } else {
                return ChartTimeAxisConfig(component: .minute, count: 3, showsSeconds: false)
            }
        } else if s < 3600 {
            // Longer spans (15–60 min): stride by 5–10 minutes with HH:mm format.
            if s <= 30 * 60 {
                return ChartTimeAxisConfig(component: .minute, count: 5, showsSeconds: false)
            } else {
                return ChartTimeAxisConfig(component: .minute, count: 10, showsSeconds: false)
            }
        } else {
            // Extended spans (>= 1 hour): stride by 15–30 minutes or 1 hour with HH:mm format.
            if s <= 90 * 60 {
                return ChartTimeAxisConfig(component: .minute, count: 15, showsSeconds: false)
            } else if s <= 3 * 3600 {
                return ChartTimeAxisConfig(component: .minute, count: 30, showsSeconds: false)
            } else if s <= 6 * 3600 {
                return ChartTimeAxisConfig(component: .hour, count: 1, showsSeconds: false)
            } else if s <= 12 * 3600 {
                return ChartTimeAxisConfig(component: .hour, count: 2, showsSeconds: false)
            } else {
                return ChartTimeAxisConfig(component: .hour, count: 4, showsSeconds: false)
            }
        }
    }

    static func configuration(for points: [RatePoint]) -> ChartTimeAxisConfig {
        guard let first = points.first?.time, let last = points.last?.time else {
            return configuration(for: 0)
        }
        return configuration(for: max(0, last.timeIntervalSince(first)))
    }

    @AxisContentBuilder
    static func axisMarks(for points: [RatePoint]) -> some AxisContent {
        let config = configuration(for: points)
        AxisMarks(values: .stride(by: config.component, count: config.count)) { _ in
            AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
            AxisValueLabel(
                format: config.showsSeconds ? .dateTime.minute().second() : .dateTime.hour().minute(),
                centered: false
            )
        }
    }
}

/// Live throughput: tunnel traffic vs. direct traffic, Mbit/s, last ~12 min.
struct SpeedChart: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var filter: SpeedFilter = .all

    var body: some View {
        let last = service.rates.last
        Card(title: "Скорость", trailing: "сейчас: \(filter.nowText(last))") {
            SpeedFilterPicker(filter: $filter)
            if let missing = service.missingInterfaceCounter {
                Text("нет счётчика интерфейса \(missing)")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if service.rates.filter(\.speedKnown).count < 2 {
                waiting
            } else {
                VStack(spacing: 8) {
                    switch filter {
                    case .vpn:
                        downloadRow("Приём", points: service.rates, showTunnel: true, showDirect: false)
                    case .direct:
                        downloadRow("Приём (оценка)", points: service.rates, showTunnel: false, showDirect: true)
                    case .upload:
                        uploadRow("Отдача", points: service.rates)
                    case .all:
                        downloadRow("Приём", points: service.rates, showTunnel: true, showDirect: true)
                        uploadRow("Отдача", points: service.rates)
                    }
                }
                let vpn = legend("Туннель", .green, last.map { "↓ \(Format.mbit($0.vpnDown))" } ?? "—")
                let direct = legend("Напрямую", .orange, last.map { "↓ \(Format.mbit($0.directDown))" } ?? "—")
                let upload = legend("Отдача", .blue, last.map { "↑ \(Format.mbit($0.wanUp))" } ?? "—")
                let note = Text("Приём и отдача — вверх. «Напрямую» = весь трафик провайдера минус трафик туннелей (оценка).")
                    .font(.caption).foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        legendItems(vpn: vpn, direct: direct, upload: upload)
                        Spacer(); note
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        legendItems(vpn: vpn, direct: direct, upload: upload)
                        note
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func legendItems(vpn: some View, direct: some View, upload: some View) -> some View {
        switch filter {
        case .vpn:
            vpn
        case .direct:
            direct
        case .upload:
            upload
        case .all:
            vpn
            direct
            upload
        }
    }

    private func downloadRow(_ title: String, points: [RatePoint], showTunnel: Bool, showDirect: Bool) -> some View {
        let known = points.filter(\.speedKnown)
        let peak = known.reduce(0.0) { acc, p in
            var v = acc
            if showTunnel {
                v = max(v, p.vpnDown < 0.0005 ? 0 : p.vpnDown)
            }
            if showDirect {
                v = max(v, p.directDown < 0.0005 ? 0 : p.directDown)
            }
            return v
        }
        let yMax = max(0.05, peak * 1.15)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(known) { p in
                    if showTunnel {
                        let raw = p.vpnDown
                        LineMark(
                            x: .value("Время", p.time),
                            y: .value("Мбит/с", raw < 0.0005 ? 0 : raw),
                            series: .value("Путь", "vpn-\(p.segment)")
                        )
                        .foregroundStyle(Color.green)
                        .interpolationMethod(.linear)
                    }
                    if showDirect {
                        let raw = p.directDown
                        LineMark(
                            x: .value("Время", p.time),
                            y: .value("Мбит/с", raw < 0.0005 ? 0 : raw),
                            series: .value("Путь", "direct-\(p.segment)")
                        )
                        .foregroundStyle(Color.orange)
                        .interpolationMethod(.linear)
                    }
                }
            }
            .chartYScale(domain: 0...yMax)
            .chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel {
                        if let d = v.as(Double.self) { Text(Format.mbit(d)).font(.caption2) }
                    }
                }
            }
            .chartXAxis { ChartTimeAxisConfig.axisMarks(for: points) }
            .chartPlotStyle { $0.background(.clear) }
            .frame(height: compact ? 70 : 80)
        }
    }

    private func uploadRow(_ title: String, points: [RatePoint]) -> some View {
        let known = points.filter(\.speedKnown)
        let peak = known.reduce(0.0) { acc, p in
            max(acc, p.wanUp < 0.0005 ? 0 : p.wanUp)
        }
        let yMax = max(0.05, peak * 1.15)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(known) { p in
                    let raw = p.wanUp
                    LineMark(
                        x: .value("Время", p.time),
                        y: .value("Мбит/с", raw < 0.0005 ? 0 : raw),
                        series: .value("Путь", "upload-\(p.segment)")
                    )
                    .foregroundStyle(Color.blue)
                    .interpolationMethod(.linear)
                }
            }
            .chartYScale(domain: 0...yMax)
            .chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel {
                        if let d = v.as(Double.self) { Text(Format.mbit(d)).font(.caption2) }
                    }
                }
            }
            .chartXAxis { ChartTimeAxisConfig.axisMarks(for: points) }
            .chartPlotStyle { $0.background(.clear) }
            .frame(height: compact ? 70 : 80)
        }
    }

    private var waiting: some View {
        HStack {
            ProgressView().controlSize(.small)
            Text("Собираю первые замеры…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 80)
    }

    private func legend(_ t: String, _ c: Color, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(c).frame(width: 8, height: 8)
            // Very large text puts the numbers under the name.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: 6))
            layout {
                Text(t).font(compact ? .subheadline.weight(.medium) : .callout)
                Text(v).font((compact ? Font.subheadline : .callout).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Icon and title on a Mac, icon only on a phone.
struct AdaptiveLabelStyle: LabelStyle {
    @Environment(\.isCompactWidth) private var compact

    func makeBody(configuration: Configuration) -> some View {
        if compact {
            configuration.icon
        } else {
            HStack(spacing: 4) { configuration.icon; configuration.title }
        }
    }
}

/// CPU, memory, temperature, connection count.
struct LoadChart: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        let last = service.rates.last
        Card(title: "Нагрузка", trailing: last.map { String(format: "CPU %.0f%%  ·  память %.0f%%", $0.cpuPercent, $0.memUsedPercent) }) {
            if service.rates.count < 2 {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Собираю первые замеры…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                Chart {
                    ForEach(service.rates) { p in
                        LineMark(x: .value("Время", p.time), y: .value("%", p.cpuPercent), series: .value("Что", "Процессор \(p.segment)"))
                            .foregroundStyle(by: .value("Что", "Процессор"))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Время", p.time), y: .value("%", p.memUsedPercent), series: .value("Что", "Память \(p.segment)"))
                            .foregroundStyle(by: .value("Что", "Память"))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartForegroundStyleScale(["Процессор": Color.purple, "Память": Color.teal])
                .chartYScale(domain: 0...100)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel {
                            if let d = v.as(Double.self) { Text("\(Int(d))%").font(.caption2) }
                        }
                    }
                }
                .chartXAxis {
                    ChartTimeAxisConfig.axisMarks(for: service.rates)
                }
                .chartLegend(position: .top, alignment: .leading)
                .chartPlotStyle { $0.background(.clear) }
                .frame(height: 140)
                let load = stat("Load avg", last.map { String(format: "%.2f", $0.load1) } ?? "—")
                let temp = stat("Температура", last?.tempC.map { "\($0) °C" } ?? "—")
                let conns = stat("Соединений", last.map { "\($0.conns)" } ?? "—")
                let clients = stat("В сети", service.onlineCountText)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { load; temp; conns; clients; Spacer() }
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                        GridRow { load; temp }
                        GridRow { conns; clients }
                    }
                }
            }
        }
    }

    private func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.caption).foregroundStyle(.secondary)
            Text(v).font(.callout.monospacedDigit())
        }
    }
}

/// Traffic accounting from vnstat: VPN vs. direct per day, plus totals.
struct UsageChart: View {
    @Environment(RouterService.self) private var service
    @State private var range = 0   // 0 = 7-day window over 30 days, 2 = months
    @State private var selected: String?

    var body: some View {
        Card(title: "Потребление", trailing: service.usageLoadedAt.map { "данные vnstat, обновлено " + $0.formatted(date: .omitted, time: .shortened) }) {
            HStack {
                Picker("", selection: $range) {
                    Text("7 дней").tag(0)
                    Text("30 дней").tag(1)
                    Text("По месяцам").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
                Spacer(minLength: 8)
                Button {
                    Task { await service.loadUsage() }
                } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }
                .labelStyle(AdaptiveLabelStyle())
                .disabled(service.connection != .connected)
            }
            if let u = service.usage {
                let rows = series(u)
                if rows.isEmpty {
                    Text("Учёт только начался — данные появятся в течение часа.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 60)
                } else {
                    usageBars(rows, u)
                    if range == 0 {
                        Text("Окно — 7 дней, листать можно по дням за последний месяц.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    dayLine(u)
                }
                totals(u)
                    .onChange(of: range) { _, _ in selected = nil }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Загружаю статистику…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .task {
            if service.usage == nil, service.connection == .connected { await service.loadUsage() }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, service.usage == nil { Task { await service.loadUsage() } }
        }
    }

    private struct Row { let id: String; let label: String; let kind: String; let bytes: Int }

    private var tunnelIDs: Set<String> {
        Set(service.status?.tunnels.map(\.id) ?? [])
    }

    /// vnstat name of the ISP interface. The live default route is a tunnel
    /// while the house is on VPN, and that name has no "direct" remainder.
    private func accountedProvider(_ u: UsageReport) -> String {
        let name = service.providerInterface
        let tunnel = tunnelIDs.contains(name) || u.isTunnelInterface(name)
        if !tunnel, u.daily[name] != nil || u.monthly[name] != nil || u.totals[name] != nil {
            return name
        }
        return "wan"
    }

    @ViewBuilder
    private func usageBars(_ rows: [Row], _ u: UsageReport) -> some View {
        let pick = dayPick(u)
        let peak = rows.map(\.bytes).max() ?? 1
        let chart = Chart(rows, id: \.id) { r in
            BarMark(
                x: .value("Период", r.label),
                y: .value("Байт", r.bytes)
            )
            .position(by: .value("Путь", r.kind))
            .foregroundStyle(by: .value("Путь", r.kind))
            .opacity(selected == nil || selected == r.label ? 1 : 0.35)
            .annotation(position: .top, alignment: .center, spacing: 4) {
                if r.kind == "Напрямую" && selected == r.label, let p = pick {
                    columnBadge(p)
                }
            }
        }
        .chartXSelection(value: $selected)
        .chartYScale(domain: 0 ... max(1, Int(Double(peak) * 1.25)))
        .chartForegroundStyleScale(["Туннель": Color.green.opacity(0.8), "Напрямую": Color.orange.opacity(0.75)])
        .chartYAxis {
            AxisMarks(position: .leading) { v in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let d = v.as(Int.self) { Text(Format.bytes(d)).font(.caption2) }
                }
            }
        }
        .chartLegend(position: .top, alignment: .leading)
        .chartPlotStyle { $0.background(.clear) }
        .frame(height: 180)
        if range == 0, let anchor = rows.last?.label {
            chart
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: 7)
                .chartScrollPosition(initialX: anchor)
        } else {
            chart
        }
    }

    @ViewBuilder
    private func columnBadge(_ p: DayPick) -> some View {
        VStack(spacing: 2) {
            Text(Format.bytes(p.sum))
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.primary)
            if p.tunnelCounted && (p.vpn > 0 || p.direct > 0) {
                HStack(spacing: 4) {
                    if p.vpn > 0 {
                        Text(Format.bytes(p.vpn))
                            .foregroundStyle(Color.green)
                    }
                    if p.vpn > 0 && p.direct > 0 {
                        Text("+")
                            .foregroundStyle(Color.secondary)
                    }
                    if p.direct > 0 {
                        Text(Format.bytes(p.direct))
                            .foregroundStyle(Color.orange)
                    }
                }
                .font(.system(size: 9, weight: .semibold))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                #if os(iOS)
                .fill(Color(UIColor.secondarySystemBackground))
                #else
                .fill(Color(NSColor.controlBackgroundColor))
                #endif
                .shadow(color: Color.black.opacity(0.18), radius: 3, x: 0, y: 1)
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5)
                }
        }
        .fixedSize()
    }

    private static let dailyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d.MM"
        return f
    }()

    private static let monthlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "LLL yy"
        return f
    }()

    private func series(_ u: UsageReport) -> [Row] {
        let monthly = range == 2
        let keep = monthly ? 12 : 30
        let items = u.series(provider: accountedProvider(u), byMonth: monthly, limit: keep, knownTunnels: tunnelIDs)
        let f = monthly ? Self.monthlyFormatter : Self.dailyFormatter
        var out: [Row] = []
        for item in items {
            let label = f.string(from: item.date)
            out.append(Row(id: label + "v", label: label, kind: "Туннель", bytes: item.vpnBytes))
            out.append(Row(id: label + "d", label: label, kind: "Напрямую", bytes: item.directBytes))
        }
        return out
    }

    private struct DayPick {
        let label: String
        let tunnelCounted: Bool
        let vpn: Int
        let direct: Int
        let sum: Int
    }

    /// Date formatting stays outside `@ViewBuilder`: assigning `locale` is `Void`, not a view.
    private func dayPick(_ u: UsageReport) -> DayPick? {
        let monthly = range == 2
        let keep = monthly ? 12 : 30
        let items = u.series(provider: accountedProvider(u), byMonth: monthly, limit: keep, knownTunnels: tunnelIDs)
        let f = monthly ? Self.monthlyFormatter : Self.dailyFormatter
        guard let sel = selected, let item = items.first(where: { f.string(from: $0.date) == sel }) else { return nil }
        return DayPick(label: sel, tunnelCounted: item.vpnBytes > 0 || item.directBytes > 0, vpn: item.vpnBytes, direct: item.directBytes, sum: item.totalBytes)
    }

    @ViewBuilder
    private func dayLine(_ u: UsageReport) -> some View {
        if let day = dayPick(u) {
            VStack(alignment: .leading, spacing: 3) {
                Text(day.label).font(.caption.weight(.bold)).foregroundStyle(Color.primary)
                if day.tunnelCounted {
                    HStack(spacing: 6) {
                        Text("Туннель: \(Format.bytes(day.vpn))")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Color.green)
                        Text("·")
                            .foregroundStyle(Color.secondary)
                        Text("Напрямую: \(Format.bytes(day.direct))")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Color.orange)
                        Text("·")
                            .foregroundStyle(Color.secondary)
                        Text("Сумма: \(Format.bytes(day.sum))")
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(Color.primary)
                    }
                } else {
                    Text("туннель за этот день не посчитан · сумма \(Format.bytes(day.sum))")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Color.primary)
                }
            }
            .padding(.top, 2)
        }
    }

    private func totals(_ u: UsageReport) -> some View {
        let monthly = range == 2
        let limit = range == 0 ? 7 : (range == 1 ? 30 : 12)
        let slice = u.window(provider: accountedProvider(u), byMonth: monthly, limit: limit, knownTunnels: tunnelIDs)
        let columns = HStack(alignment: .top, spacing: 24) {
            total("Через туннель", slice.vpnRx, slice.vpnTx, .green)
            total("Напрямую", slice.directRx, slice.directTx, .orange)
            total("Всего", slice.wanRx, slice.wanTx, .secondary)
        }
        let note = Text("«Напрямую» — провайдер минус туннели за каждый период (оценка).")
            .font(.caption).foregroundStyle(.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) { columns; Spacer(); note.frame(maxWidth: 260) }
            VStack(alignment: .leading, spacing: 8) { columns; note }
        }
    }

    private func total(_ t: String, _ rx: Int, _ tx: Int, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(c).frame(width: 8, height: 8)
                Text(t).font(.callout)
            }
            Text("↓ \(Format.bytes(rx))").font(.callout.monospacedDigit())
            Text("↑ \(Format.bytes(tx))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}
