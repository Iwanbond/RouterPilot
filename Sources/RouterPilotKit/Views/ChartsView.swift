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
            if service.rates.count < 2 {
                waiting
            } else {
                Chart {
                    ForEach(service.rates) { p in
                        switch filter {
                        case .all:
                            AreaMark(x: .value("Время", p.time), y: .value("Мбит/с", p.vpnDown), series: .value("Поток", "VPN ↓"))
                                .foregroundStyle(by: .value("Поток", "VPN ↓"))
                                .interpolationMethod(.monotone)
                            AreaMark(x: .value("Время", p.time), y: .value("Мбит/с", p.directDown), series: .value("Поток", "Напрямую ↓"))
                                .foregroundStyle(by: .value("Поток", "Напрямую ↓"))
                                .interpolationMethod(.monotone)
                            LineMark(x: .value("Время", p.time), y: .value("Мбит/с", -(p.vpnUp + p.directUp)), series: .value("Поток", "Отдача ↑"))
                                .foregroundStyle(by: .value("Поток", "Отдача ↑"))
                                .interpolationMethod(.monotone)
                                .lineStyle(StrokeStyle(lineWidth: 1.2))
                        case .vpn:
                            AreaMark(x: .value("Время", p.time), y: .value("Мбит/с", p.vpnDown), series: .value("Поток", "VPN ↓"))
                                .foregroundStyle(by: .value("Поток", "VPN ↓"))
                                .interpolationMethod(.monotone)
                            LineMark(x: .value("Время", p.time), y: .value("Мбит/с", -p.vpnUp), series: .value("Поток", "Отдача ↑"))
                                .foregroundStyle(by: .value("Поток", "Отдача ↑"))
                                .interpolationMethod(.monotone)
                                .lineStyle(StrokeStyle(lineWidth: 1.2))
                        case .direct:
                            AreaMark(x: .value("Время", p.time), y: .value("Мбит/с", p.directDown), series: .value("Поток", "Напрямую ↓"))
                                .foregroundStyle(by: .value("Поток", "Напрямую ↓"))
                                .interpolationMethod(.monotone)
                            LineMark(x: .value("Время", p.time), y: .value("Мбит/с", -p.directUp), series: .value("Поток", "Отдача ↑"))
                                .foregroundStyle(by: .value("Поток", "Отдача ↑"))
                                .interpolationMethod(.monotone)
                                .lineStyle(StrokeStyle(lineWidth: 1.2))
                        case .upload:
                            LineMark(x: .value("Время", p.time), y: .value("Мбит/с", p.vpnUp + p.directUp), series: .value("Поток", "Отдача ↑"))
                                .foregroundStyle(by: .value("Поток", "Отдача ↑"))
                                .interpolationMethod(.monotone)
                                .lineStyle(StrokeStyle(lineWidth: 1.5))
                        }
                    }
                }
                .chartForegroundStyleScale([
                    "VPN ↓": Color.green.opacity(0.75),
                    "Напрямую ↓": Color.orange.opacity(0.7),
                    "Отдача ↑": Color.blue,
                ])
                .chartYAxis {
                    AxisMarks(position: .leading) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel {
                            if let d = v.as(Double.self) { Text(Format.mbit(abs(d))).font(.caption2) }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .minute, count: 2)) { _ in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel(format: .dateTime.hour().minute(), centered: false)
                    }
                }
                .chartLegend(compact ? .hidden : .automatic)
                .chartLegend(position: .top, alignment: .leading)
                .chartPlotStyle { $0.background(.clear) }
                .frame(height: compact ? 150 : 170)
                let vpn = legend("VPN", .green, last.map { "↓ \(Format.mbit($0.vpnDown))  ↑ \(Format.mbit($0.vpnUp))" } ?? "—")
                let direct = legend("Напрямую", .orange, last.map { "↓ \(Format.mbit($0.directDown))  ↑ \(Format.mbit($0.directUp))" } ?? "—")
                let note = Text(compact ? "Приём — вверх, отдача — вниз. Раз в 3 с." : "Приём — вверх, отдача — вниз. Обновляется каждые 3 с.")
                    .font(.caption).foregroundStyle(.secondary)
                if filter == .all || filter == .vpn || filter == .direct {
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
                } else {
                    note
                }
            }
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
                        LineMark(x: .value("Время", p.time), y: .value("%", p.cpuPercent), series: .value("Что", "Процессор"))
                            .foregroundStyle(by: .value("Что", "Процессор"))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Время", p.time), y: .value("%", p.memUsedPercent), series: .value("Что", "Память"))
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
                    AxisMarks(values: .stride(by: .minute, count: 2)) { _ in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel(format: .dateTime.hour().minute())
                    }
                }
                .chartLegend(position: .top, alignment: .leading)
                .chartPlotStyle { $0.background(.clear) }
                .frame(height: 140)
                let load = stat("Load avg", last.map { String(format: "%.2f", $0.load1) } ?? "—")
                let temp = stat("Температура", last?.tempC.map { "\($0) °C" } ?? "—")
                let conns = stat("Соединений", last.map { "\($0.conns)" } ?? "—")
                let clients = stat("Устройств", service.onlineDeviceCount.map { "\($0), по Wi‑Fi \(service.onlineWiFiCount ?? 0)" } ?? "—")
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
    @State private var range = 0   // 0 = 7 days, 1 = 30 days, 2 = months
    @State private var selectedPeriod: String?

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
                    Chart(rows, id: \.id) { r in
                        BarMark(
                            x: .value("Период", r.label),
                            y: .value("Байт", r.bytes)
                        )
                        .foregroundStyle(by: .value("Путь", r.kind))
                    }
                    .chartForegroundStyleScale(["VPN": Color.green.opacity(0.8), "Напрямую": Color.orange.opacity(0.75)])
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
                    .chartXSelection(value: $selectedPeriod)
                    .frame(height: 170)
                    if let selectedPeriod, rows.contains(where: { $0.label == selectedPeriod }) {
                        let vpn = rows.first { $0.label == selectedPeriod && $0.kind == "VPN" }?.bytes ?? 0
                        let direct = rows.first { $0.label == selectedPeriod && $0.kind == "Напрямую" }?.bytes ?? 0
                        Text("\(selectedPeriod): VPN \(Format.bytes(vpn)), напрямую \(Format.bytes(direct)), всего \(Format.bytes(vpn + direct))")
                            .font(.callout.monospacedDigit())
                            .accessibilityIdentifier("usage.selectedPeriod")
                    } else {
                        Text("Нажмите на столбец, чтобы увидеть расход за период")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                totals(u)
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
        .onChange(of: range) { _, _ in selectedPeriod = nil }
    }

    private struct Row { let id: String; let label: String; let kind: String; let bytes: Int }

    private func series(_ u: UsageReport) -> [Row] {
        let monthly = range == 2
        let wan = (monthly ? u.monthly["wan"] : u.daily["wan"]) ?? []
        let a0 = (monthly ? u.monthly["awg0"] : u.daily["awg0"]) ?? []
        let a1 = (monthly ? u.monthly["awg1"] : u.daily["awg1"]) ?? []
        let keep = range == 0 ? 7 : (range == 1 ? 30 : 12)
        let periods = wan.suffix(keep)
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = monthly ? "LLL yy" : "d.MM"
        var out: [Row] = []
        for p in periods {
            let vpn = (a0.first { $0.date == p.date }?.total ?? 0) + (a1.first { $0.date == p.date }?.total ?? 0)
            let direct = max(0, p.total - vpn)
            let label = f.string(from: p.date)
            out.append(Row(id: label + "v", label: label, kind: "VPN", bytes: vpn))
            out.append(Row(id: label + "d", label: label, kind: "Напрямую", bytes: direct))
        }
        return out
    }

    private func totals(_ u: UsageReport) -> some View {
        let wan = u.totals["wan"] ?? (0, 0)
        let a0 = u.totals["awg0"] ?? (0, 0)
        let a1 = u.totals["awg1"] ?? (0, 0)
        let vpn = (rx: a0.rx + a1.rx, tx: a0.tx + a1.tx)
        let direct = (rx: max(0, wan.rx - vpn.rx), tx: max(0, wan.tx - vpn.tx))
        let columns = HStack(alignment: .top, spacing: 24) {
            total("Через VPN", vpn.rx, vpn.tx, .green)
            total("Напрямую", direct.rx, direct.tx, .orange)
            total("Всего", wan.rx, wan.tx, .secondary)
        }
        let note = Text("С начала учёта. «Напрямую» = весь трафик провайдера минус трафик туннелей.")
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
