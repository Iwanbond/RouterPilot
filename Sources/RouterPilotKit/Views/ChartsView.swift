import SwiftUI
import Charts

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
                    if filter != .upload {
                        speedRow("Приём", points: service.rates, up: false)
                    }
                    speedRow("Отдача", points: service.rates, up: true)
                }
                let vpn = legend("Туннель", .green, last.map { "↓ \(Format.mbit($0.vpnDown))  ↑ \(Format.mbit($0.vpnUp))" } ?? "—")
                let direct = legend("Напрямую", .orange, last.map { "↓ \(Format.mbit($0.directDown))  ↑ \(Format.mbit($0.directUp))" } ?? "—")
                let note = Text("Приём и отдача — вверх. «Напрямую» = весь трафик провайдера минус трафик туннелей.")
                    .font(.caption).foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        if filter != .direct { vpn }
                        if filter != .vpn { direct }
                        Spacer(); note
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if filter != .direct { vpn }
                        if filter != .vpn { direct }
                        note
                    }
                }
            }
        }
    }

    private func speedRow(_ title: String, points: [RatePoint], up: Bool) -> some View {
        let known = points.filter(\.speedKnown)
        let peak = known.reduce(0.0) { acc, p in
            var v = acc
            if filter != .direct {
                let raw = up ? p.vpnUp : p.vpnDown
                v = max(v, raw < 0.0005 ? 0 : raw)
            }
            if filter != .vpn {
                let raw = up ? p.directUp : p.directDown
                v = max(v, raw < 0.0005 ? 0 : raw)
            }
            return v
        }
        let yMax = max(0.05, peak * 1.15)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(known) { p in
                    if filter != .direct {
                        let raw = up ? p.vpnUp : p.vpnDown
                        LineMark(
                            x: .value("Время", p.time),
                            y: .value("Мбит/с", raw < 0.0005 ? 0 : raw),
                            series: .value("Путь", "vpn-\(p.segment)")
                        )
                        .foregroundStyle(Color.green)
                        .interpolationMethod(.linear)
                    }
                    if filter != .vpn {
                        let raw = up ? p.directUp : p.directDown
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
            .chartXAxis { timeAxis(points) }
            .chartPlotStyle { $0.background(.clear) }
            .frame(height: compact ? 70 : 80)
        }
    }

    private func timeAxis(_ points: [RatePoint]) -> some AxisContent {
        let span = points.last.map { $0.time.timeIntervalSince(points.first?.time ?? $0.time) } ?? 0
        let short = span < 120
        return AxisMarks(values: .stride(by: short ? .second : .minute, count: short ? 30 : 2)) { _ in
            AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
            AxisValueLabel(format: short ? .dateTime.minute().second() : .dateTime.hour().minute(), centered: false)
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
                    let span = service.rates.last.map { $0.time.timeIntervalSince(service.rates.first?.time ?? $0.time) } ?? 0
                    let short = span < 120
                    AxisMarks(values: .stride(by: short ? .second : .minute, count: short ? 30 : 2)) { _ in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel(format: short ? .dateTime.minute().second() : .dateTime.hour().minute())
                    }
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
                    Text("По месяцам").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 220)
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
                    if range != 2 {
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
        let peak = rows.reduce(into: [String: Int]()) { $0[$1.label, default: 0] += $1.bytes }.values.max() ?? 1
        let chart = Chart(rows, id: \.id) { r in
            BarMark(
                x: .value("Период", r.label),
                y: .value("Байт", r.bytes)
            )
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
        if range == 2 {
            chart
        } else if let anchor = rows.last?.label {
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
        let wanName = accountedProvider(u)
        let wan = (monthly ? u.monthly[wanName] : u.daily[wanName]) ?? []
        let tunnels = u.tunnelSeries(provider: wanName, byMonth: monthly, knownTunnels: tunnelIDs)
        let keep = monthly ? 12 : 30
        let periods = wan.suffix(keep)
        let f = monthly ? Self.monthlyFormatter : Self.dailyFormatter
        var out: [Row] = []
        for p in periods {
            var counted = false
            var vpn = 0
            for t in tunnels {
                if let match = t.first(where: { $0.date == p.date }) {
                    counted = true
                    vpn += match.total
                }
            }
            let direct = counted ? max(0, p.total - vpn) : 0
            let label = f.string(from: p.date)
            out.append(Row(id: label + "v", label: label, kind: "Туннель", bytes: counted ? vpn : 0))
            out.append(Row(id: label + "d", label: label, kind: "Напрямую", bytes: direct))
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
        let wanName = accountedProvider(u)
        let wan = (monthly ? u.monthly[wanName] : u.daily[wanName]) ?? []
        let tunnels = u.tunnelSeries(provider: wanName, byMonth: monthly, knownTunnels: tunnelIDs)
        let keep = monthly ? 12 : 30
        let periods = Array(wan.suffix(keep))
        let f = monthly ? Self.monthlyFormatter : Self.dailyFormatter
        guard let sel = selected, let p = periods.first(where: { f.string(from: $0.date) == sel }) else { return nil }
        var tunnelCounted = false
        var vpn = 0
        for t in tunnels {
            if let match = t.first(where: { $0.date == p.date }) {
                tunnelCounted = true
                vpn += match.total
            }
        }
        return DayPick(label: sel, tunnelCounted: tunnelCounted, vpn: vpn, direct: max(0, p.total - vpn), sum: p.total)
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
        let slice = u.window(provider: accountedProvider(u), byMonth: monthly, knownTunnels: tunnelIDs)
        let columns = HStack(alignment: .top, spacing: 24) {
            total("Через туннель", slice.vpnRx, slice.vpnTx, .green)
            total("Напрямую", slice.directRx, slice.directTx, .orange)
            total("Всего", slice.wanRx, slice.wanTx, .secondary)
        }
        let scope = monthly ? "За месяцы на графике." : "За дни на графике: окно 7 суток, в сумме до 30."
        let upload = slice.directTx == 0 && slice.vpnTx > slice.wanTx
            ? " Отдача туннеля за эти периоды больше отдачи провайдера, поэтому остаток «напрямую» по отдаче пуст."
            : ""
        let note = Text("\(scope) «Напрямую» — провайдер минус туннели за каждый период.\(upload)")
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
