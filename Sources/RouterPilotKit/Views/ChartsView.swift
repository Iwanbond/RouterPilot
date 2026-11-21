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
        if s < 180 {
            // Short spans (< 3 min): stride by 15 or 30 seconds with mm:ss format.
            if s <= 60 {
                return ChartTimeAxisConfig(component: .second, count: 15, showsSeconds: true)
            } else {
                return ChartTimeAxisConfig(component: .second, count: 30, showsSeconds: true)
            }
        } else if s <= 15 * 60 {
            // Medium spans (3–15 min): stride by 2–3 minutes with HH:mm format.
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
    @State private var filterSelection = SpeedFilterSelection()

    /// Confirmed down (every tunnel stopped, or none configured). Unknown stays split.
    private var tunnelSeriesHidden: Bool {
        service.status?.tunnelCardMode.hidesTunnelSeries == true
    }

    var body: some View {
        let known = service.rates.filter(\.speedKnown)
        let lastKnown = service.isStatsDelayed() ? nil : known.last
        let shown = filterSelection.shown(tunnelSeriesHidden: tunnelSeriesHidden)
        Card(title: "Скорость", trailing: "сейчас: \(shown.nowText(lastKnown, tunnelSeriesHidden: tunnelSeriesHidden))") {
            HStack(spacing: 8) {
                SpeedFilterPicker(selection: $filterSelection, tunnelSeriesHidden: tunnelSeriesHidden)
                Spacer(minLength: 4)
                ChartDelayBadge()
            }
            if let missing = service.missingInterfaceCounter {
                Text("нет счётчика интерфейса \(missing)")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if known.count < 2 {
                waiting
            } else {
                let segmentCounts = Dictionary(known.map { ($0.segment, 1) }, uniquingKeysWith: +)
                VStack(spacing: 8) {
                    switch shown {
                    case .vpn:
                        downloadRow("Приём", known: known, segmentCounts: segmentCounts, showTunnel: true, showDirect: false, foldTunnelIntoDirect: false)
                    case .direct:
                        downloadRow("Приём (оценка)", known: known, segmentCounts: segmentCounts, showTunnel: false, showDirect: true, foldTunnelIntoDirect: tunnelSeriesHidden)
                    case .upload:
                        uploadRow("Отдача", known: known, segmentCounts: segmentCounts)
                    case .all:
                        downloadRow("Приём", known: known, segmentCounts: segmentCounts, showTunnel: !tunnelSeriesHidden, showDirect: true, foldTunnelIntoDirect: tunnelSeriesHidden)
                        uploadRow("Отдача", known: known, segmentCounts: segmentCounts)
                    }
                }
                let vpn = legend("Туннель", .green, lastKnown.map { "↓ \(Format.mbit($0.vpnDown))" } ?? "—")
                let directRate = lastKnown.map { $0.displayedDirectDown(tunnelSeriesHidden: tunnelSeriesHidden) }
                let direct = legend((tunnelSeriesHidden ? TunnelCardMode.hidden : .visible).directSpeedTitle, .orange, directRate.map { "↓ \(Format.mbit($0))" } ?? "—")
                let upload = legend("Отдача", .blue, lastKnown.map { "↑ \(Format.mbit($0.wanUp))" } ?? "—")
                let note = Text("Приём и отдача — вверх. «Напрямую» = весь трафик провайдера минус трафик туннелей (оценка).")
                    .font(.caption).foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        legendItems(vpn: vpn, direct: direct, upload: upload, shown: shown, tunnelSeriesHidden: tunnelSeriesHidden)
                        Spacer()
                        if !tunnelSeriesHidden {
                            note
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        legendItems(vpn: vpn, direct: direct, upload: upload, shown: shown, tunnelSeriesHidden: tunnelSeriesHidden)
                        if !tunnelSeriesHidden {
                            note
                        }
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: lastKnown?.id)
            }
        }
    }

    @ViewBuilder
    private func legendItems(vpn: some View, direct: some View, upload: some View, shown: SpeedFilter, tunnelSeriesHidden: Bool) -> some View {
        switch shown {
        case .vpn:
            vpn
        case .direct:
            direct
        case .upload:
            upload
        case .all:
            if tunnelSeriesHidden {
                direct
                upload
            } else {
                vpn
                direct
                upload
            }
        }
    }

    private func downloadRow(_ title: String, known: [RatePoint], segmentCounts: [Int: Int], showTunnel: Bool, showDirect: Bool, foldTunnelIntoDirect: Bool) -> some View {
        let peak = known.reduce(0.0) { acc, p in
            var v = acc
            if showTunnel {
                v = max(v, p.vpnDown < 0.0005 ? 0 : p.vpnDown)
            }
            if showDirect {
                let direct = p.displayedDirectDown(tunnelSeriesHidden: foldTunnelIntoDirect)
                v = max(v, direct < 0.0005 ? 0 : direct)
            }
            return v
        }
        let yMax = max(0.05, peak * 1.15)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(known) { p in
                    let isolated = segmentCounts[p.segment] == 1
                    if showTunnel {
                        let y = p.vpnDown < 0.0005 ? 0 : p.vpnDown
                        LineMark(
                            x: .value("Время", p.time),
                            y: .value("Мбит/с", y),
                            series: .value("Путь", "vpn-\(p.segment)")
                        )
                        .foregroundStyle(Color.green)
                        .interpolationMethod(.linear)
                        if isolated {
                            PointMark(x: .value("Время", p.time), y: .value("Мбит/с", y))
                                .symbolSize(24)
                                .foregroundStyle(Color.green)
                        }
                    }
                    if showDirect {
                        let direct = p.displayedDirectDown(tunnelSeriesHidden: foldTunnelIntoDirect)
                        let y = direct < 0.0005 ? 0 : direct
                        LineMark(
                            x: .value("Время", p.time),
                            y: .value("Мбит/с", y),
                            series: .value("Путь", "direct-\(p.segment)")
                        )
                        .foregroundStyle(Color.orange)
                        .interpolationMethod(.linear)
                        .accessibilityLabel((foldTunnelIntoDirect ? TunnelCardMode.hidden : .visible).directSpeedTitle)
                        if isolated {
                            PointMark(x: .value("Время", p.time), y: .value("Мбит/с", y))
                                .symbolSize(24)
                                .foregroundStyle(Color.orange)
                                .accessibilityLabel((foldTunnelIntoDirect ? TunnelCardMode.hidden : .visible).directSpeedTitle)
                        }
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
            .chartXAxis { ChartTimeAxisConfig.axisMarks(for: known) }
            .chartPlotStyle { $0.background(.clear) }
            .frame(height: compact ? 70 : 80)
        }
    }

    private func uploadRow(_ title: String, known: [RatePoint], segmentCounts: [Int: Int]) -> some View {
        let peak = known.reduce(0.0) { acc, p in
            max(acc, p.wanUp < 0.0005 ? 0 : p.wanUp)
        }
        let yMax = max(0.05, peak * 1.15)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(known) { p in
                    let y = p.wanUp < 0.0005 ? 0 : p.wanUp
                    LineMark(
                        x: .value("Время", p.time),
                        y: .value("Мбит/с", y),
                        series: .value("Путь", "upload-\(p.segment)")
                    )
                    .foregroundStyle(Color.blue)
                    .interpolationMethod(.linear)
                    if segmentCounts[p.segment] == 1 {
                        PointMark(x: .value("Время", p.time), y: .value("Мбит/с", y))
                            .symbolSize(24)
                            .foregroundStyle(Color.blue)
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
            .chartXAxis { ChartTimeAxisConfig.axisMarks(for: known) }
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
                Text(v).font((compact ? Font.subheadline : .callout).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Subtle badge rendered on charts when live telemetry samples arrive with >10 s delay.
private struct ChartDelayBadge: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        if service.connection == .connected {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                let delayed = service.isStatsDelayed(at: context.date)
                Group {
                    if delayed {
                        Label("Задержка данных", systemImage: "clock.badge.exclamationmark")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: delayed)
            }
        }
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
                let rates = service.rates
                let loadSeries = contiguousLoadPoints(rates)
                let segmentCounts = Dictionary(loadSeries.map { ($0.gapSegment, 1) }, uniquingKeysWith: +)
                Chart {
                    ForEach(loadSeries, id: \.point.id) { entry in
                        let p = entry.point
                        let seg = entry.gapSegment
                        let isolated = segmentCounts[seg] == 1
                        LineMark(x: .value("Время", p.time), y: .value("%", p.cpuPercent), series: .value("Что", "Процессор \(seg)"))
                            .foregroundStyle(by: .value("Что", "Процессор"))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Время", p.time), y: .value("%", p.memUsedPercent), series: .value("Что", "Память \(seg)"))
                            .foregroundStyle(by: .value("Что", "Память"))
                            .interpolationMethod(.monotone)
                        if isolated {
                            PointMark(x: .value("Время", p.time), y: .value("%", p.cpuPercent))
                                .symbolSize(24)
                                .foregroundStyle(by: .value("Что", "Процессор"))
                            PointMark(x: .value("Время", p.time), y: .value("%", p.memUsedPercent))
                                .symbolSize(24)
                                .foregroundStyle(by: .value("Что", "Память"))
                        }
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
                    ChartTimeAxisConfig.axisMarks(for: rates)
                }
                .chartLegend(position: .top, alignment: .leading)
                .chartPlotStyle { $0.background(.clear) }
                .frame(height: 140)
                let load = stat("Load avg", last.map { String(format: "%.2f", $0.load1) } ?? "—")
                let temp = stat("Температура", last?.tempC.map { "\($0) °C" } ?? "—")
                let conns = stat("Соединений", last.map { "\($0.conns)" } ?? "—")
                let clients = stat("В сети", service.onlineCountText)
                HStack(alignment: .bottom, spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) { load; temp; conns; clients; Spacer(minLength: 0) }
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                            GridRow { load; temp }
                            GridRow { conns; clients }
                        }
                    }
                    ChartDelayBadge()
                }
                .animation(.easeInOut(duration: 0.25), value: last?.id)
            }
        }
    }

    /// Groups CPU/memory samples solely by time gaps (>15 s), ignoring WAN counter resets.
    private func contiguousLoadPoints(_ rates: [RatePoint]) -> [(point: RatePoint, gapSegment: Int)] {
        var result: [(point: RatePoint, gapSegment: Int)] = []
        result.reserveCapacity(rates.count)
        var seg = 0
        var prevTime: Date?
        for r in rates {
            if let prev = prevTime, r.time.timeIntervalSince(prev) > 15 {
                seg += 1
            }
            result.append((r, seg))
            prevTime = r.time
        }
        return result
    }

    private func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.caption).foregroundStyle(.secondary)
            Text(v).font(.callout.monospacedDigit()).contentTransition(.numericText())
        }
    }
}

/// Traffic accounting from vnstat: VPN vs. direct per day, plus totals.
struct UsageChart: View {
    @Environment(RouterService.self) private var service
    /// Page position in pages. Whole while resting, fractional if a swipe was interrupted.
    @State private var page: CGFloat = 0
    /// Finger offset while a swipe is in progress, in points.
    @State private var drag: CGFloat = 0
    /// Page shown in the filter. Updates when a swipe commits, not halfway through.
    @State private var pickerPage = 0
    /// Page whose height sizes the window. Changes after the slide, not during it.
    @State private var heightIndex = 0
    @State private var pageWidth: CGFloat = 0
    @State private var scrollEdges: [Int: UsageScrollEdge] = [:]
    @State private var chartTops: [Int: CGFloat] = [:]
    @State private var dragDecided = false
    @State private var dragPages = false
    @State private var dragScrubbing = false
    @State private var dragOrigin = 0
    @State private var settleID = 0
    @State private var barHold = UsageBarHold()

    private var cardRevision: UsageCardRevision {
        UsageCardRevision(
            hasUsage: service.usage != nil,
            loadedAt: service.usageLoadedAt,
            provider: service.providerInterface,
            tunnels: service.status?.tunnels.map(\.id).sorted() ?? [],
            tunnelSeriesHidden: service.status?.tunnelCardMode.hidesTunnelSeries == true
        )
    }

    private var rangeBinding: Binding<Int> {
        Binding {
            pickerPage
        } set: { newValue in
            guard newValue != pickerPage || drag != 0 else { return }
            settle(to: newValue, velocity: 0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("", selection: rangeBinding) {
                    Text("7 дней").tag(0)
                    Text("30 дней").tag(1)
                    Text("По месяцам").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 280)
                Spacer(minLength: 8)
                Button {
                    Task { await service.loadUsage() }
                } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }
                .labelStyle(AdaptiveLabelStyle())
                .disabled(service.connection != .connected)
            }
            cardPager
        }
        .task {
            if service.usage == nil, service.connection == .connected { await service.loadUsage() }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, service.usage == nil { Task { await service.loadUsage() } }
        }
    }

    /// Fixed window. A swipe moves the card with the finger; the black band
    /// stays between this card and the next one.
    private var cardPager: some View {
        UsagePeriodCard(index: heightIndex, scrolls: false, revision: cardRevision, hold: barHold)
            .equatable()
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay(alignment: .topLeading) {
                GeometryReader { geo in
                    let width = geo.size.width
                    let travel = width + UsageCardSlide.gap
                    HStack(alignment: .top, spacing: UsageCardSlide.gap) {
                        ForEach(0..<3, id: \.self) { index in
                            UsagePeriodCard(index: index, scrolls: true, revision: cardRevision, hold: barHold)
                                .equatable()
                                .frame(width: width, alignment: .topLeading)
                                .geometryGroup()
                                .background(alignment: .leading) {
                                    UsageCardSlide.band
                                        .frame(width: UsageCardSlide.gap)
                                        .frame(maxHeight: .infinity)
                                        .offset(x: -UsageCardSlide.gap)
                                }
                                .background(alignment: .trailing) {
                                    UsageCardSlide.band
                                        .frame(width: UsageCardSlide.gap)
                                        .frame(maxHeight: .infinity)
                                        .offset(x: UsageCardSlide.gap)
                                }
                        }
                    }
                    .offset(x: -page * travel + drag)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .coordinateSpace(name: UsageCardSlide.space)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
            .onPreferenceChange(UsageScrollEdgeKey.self) { scrollEdges = $0 }
            .onPreferenceChange(UsageChartTopKey.self) { chartTops = $0 }
            .simultaneousGesture(cardSwipe)
    }

    private var cardSwipe: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if !dragDecided {
                    guard hypot(dx, dy) > 8 else { return }
                    dragDecided = true
                    settleID += 1
                    rebaseToRest()
                    dragOrigin = min(2, max(0, Int(page.rounded())))
                    let horizontal = abs(dx) > abs(dy)
                    let onChart = value.startLocation.y >= (chartTops[dragOrigin] ?? .greatestFiniteMagnitude) - 4
                    let chartTakesIt = onChart && chartScrolls(along: dx)
                    dragPages = horizontal && !chartTakesIt
                }
                // A held bar shows the figures above it. While that hold lasts,
                // the finger may move to the next bar, but the card stays put.
                if barHold.contains(dragOrigin) {
                    dragScrubbing = true
                }
                if dragScrubbing {
                    dragPages = false
                    guard drag != 0 else { return }
                    var quiet = Transaction()
                    quiet.disablesAnimations = true
                    withTransaction(quiet) { drag = 0 }
                    return
                }
                guard dragPages else { return }
                var quiet = Transaction()
                quiet.disablesAnimations = true
                withTransaction(quiet) {
                    drag = resisted(dx)
                }
            }
            .onEnded { value in
                let paging = dragPages && !dragScrubbing
                let origin = dragOrigin
                dragDecided = false
                dragPages = false
                dragScrubbing = false
                // Charts may set the selection again while this gesture ends.
                // Drop the hold after that, so the next swipe can move the card.
                DispatchQueue.main.async {
                    barHold.set(origin, held: false)
                }
                guard paging else {
                    if drag != 0 { settle(to: origin, velocity: value.velocity.width) }
                    return
                }
                let width = max(pageWidth, 1)
                var next = origin
                let dx = value.translation.width
                let predicted = value.predictedEndTranslation.width
                if dx < -width * 0.22 || predicted < -width * 0.5 {
                    next = min(2, origin + 1)
                } else if dx > width * 0.22 || predicted > width * 0.5 {
                    next = max(0, origin - 1)
                }
                settle(to: next, velocity: value.velocity.width)
            }
    }

    /// Folds an in-flight slide into `page` so the next finger movement starts
    /// from the card's current position.
    private func rebaseToRest() {
        let travel = max(pageWidth + UsageCardSlide.gap, 1)
        let visual = page - drag / travel
        guard drag != 0 || visual != page else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            page = visual
            drag = 0
        }
    }

    /// Animates one offset, carrying the finger's speed, then snaps the page
    /// counter to the card that is now on screen.
    private func settle(to next: Int, velocity: CGFloat) {
        let next = min(2, max(0, next))
        let travel = max(pageWidth + UsageCardSlide.gap, 1)
        let target = (page - CGFloat(next)) * travel
        pickerPage = next
        settleID += 1
        let token = settleID
        let delta = target - drag
        let initial: Double
        if abs(delta) > 1 {
            initial = min(6, max(0, Double(velocity / delta)))
        } else {
            initial = 0
        }
        withAnimation(.interpolatingSpring(duration: 0.38, bounce: 0, initialVelocity: initial)) {
            drag = target
        } completion: {
            guard token == settleID else { return }
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) {
                page = CGFloat(next)
                drag = 0
                heightIndex = next
            }
        }
    }

    /// The day chart still owns a horizontal drag when older or newer days
    /// remain in that direction. At the end of the series, the same drag
    /// turns the page.
    private func chartScrolls(along dx: CGFloat) -> Bool {
        let edge = scrollEdges[dragOrigin] ?? UsageScrollEdge()
        if dx < 0 { return edge.canNewer }
        if dx > 0 { return edge.canOlder }
        return false
    }

    private func resisted(_ dx: CGFloat) -> CGFloat {
        let origin = dragOrigin
        let travel = pageWidth + UsageCardSlide.gap
        if origin == 0 && dx > 0 { return rubber(dx) }
        if origin == 2 && dx < 0 { return rubber(dx) }
        guard travel > 0 else { return dx }
        return min(max(dx, -travel), travel)
    }

    private func rubber(_ dx: CGFloat) -> CGFloat {
        let limit: CGFloat = 72
        let sign: CGFloat = dx < 0 ? -1 : 1
        let mag = abs(dx)
        return sign * (1 - 1 / (mag / limit + 1)) * limit
    }

}

/// One usage period. Kept out of the pager's body so a slide does not redraw the chart.
private struct UsagePeriodCard: View, Equatable {
    let index: Int
    let scrolls: Bool
    let revision: UsageCardRevision
    let hold: UsageBarHold

    static func == (lhs: UsagePeriodCard, rhs: UsagePeriodCard) -> Bool {
        lhs.index == rhs.index && lhs.scrolls == rhs.scrolls && lhs.revision == rhs.revision
    }

    @Environment(RouterService.self) private var service
    @State private var selectedDate: Date?
    @State private var scrollDate: Date = .now

    private var period: UsageRangeSelection { UsageRangeSelection(range: index) }

    private var selectionBinding: Binding<Date?> {
        Binding {
            selectedDate
        } set: { newValue in
            selectedDate = newValue
            hold.set(index, held: newValue != nil)
        }
    }

    private var scrollBinding: Binding<Date> {
        Binding {
            scrollDate
        } set: { scrollDate = $0 }
    }

    var body: some View {
        let selection = period
        Card(title: "Потребление", trailing: service.usageLoadedAt.map { "данные vnstat, обновлено " + $0.formatted(date: .omitted, time: .shortened) }) {
            if let u = service.usage {
                let items = u.series(
                    provider: accountedProvider(u),
                    byMonth: selection.byMonth,
                    limit: selection.seriesLimit,
                    knownTunnels: tunnelIDs
                )
                let rows = buildRows(items)
                let pick = rows.isEmpty ? nil : selectedPick(from: items, monthly: selection.byMonth)
                totals(u, pick: pick)
                    .background {
                        if scrolls {
                            Color.clear.preference(
                                key: UsageScrollEdgeKey.self,
                                value: [index: scrollEdge(items: items)]
                            )
                        }
                    }
                    .onAppear {
                        guard scrolls else { return }
                        syncScrollPosition(items)
                    }
                    .onChange(of: items.last?.date) { _, _ in
                        guard scrolls else { return }
                        syncScrollPosition(items)
                    }
                if rows.isEmpty {
                    Text("Учёт только начался — данные появятся в течение часа.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 60)
                } else {
                    usageBars(rows, items: items, pick: pick, index: index, scrolls: scrolls)
                }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Загружаю статистику…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
    }

    private struct Row { let id: String; let date: Date; let kind: String; let bytes: Int }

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

    private func syncScrollPosition(_ items: [UsageReport.SeriesItem]) {
        guard let visibleDays = period.visibleDays, let first = items.first?.date, let last = items.last?.date else { return }
        let target = Calendar.current.date(byAdding: .day, value: 1 - visibleDays, to: last) ?? last
        scrollDate = max(first, target)
    }

    /// Whether the day window can still move toward older or newer days.
    private func scrollEdge(items: [UsageReport.SeriesItem]) -> UsageScrollEdge {
        guard let days = period.visibleDays,
              let first = items.first?.date,
              let last = items.last?.date else {
            return UsageScrollEdge()
        }
        let newest = max(first, Calendar.current.date(byAdding: .day, value: 1 - days, to: last) ?? last)
        let current = scrollDate
        let slack: TimeInterval = 12 * 60 * 60
        return UsageScrollEdge(
            canOlder: current.timeIntervalSince(first) > slack,
            canNewer: newest.timeIntervalSince(current) > slack
        )
    }

    @ViewBuilder
    private func usageBars(_ rows: [Row], items: [UsageReport.SeriesItem], pick: DayPick?, index: Int, scrolls: Bool) -> some View {
        let selection = period
        let monthly = selection.byMonth
        let unit: Calendar.Component = monthly ? .month : .day
        let peak = rows.map(\.bytes).max() ?? 1
        let chart = Chart(rows, id: \.id) { r in
            let isSelected = pick.map { Calendar.current.isDate(r.date, equalTo: $0.date, toGranularity: unit) } ?? false
            BarMark(
                x: .value("Период", r.date, unit: unit),
                y: .value("Байт", r.bytes)
            )
            .position(by: .value("Путь", r.kind))
            .foregroundStyle(by: .value("Путь", r.kind))
            .opacity(pick == nil || isSelected ? 1 : 0.35)
        }
        .chartYScale(domain: 0 ... max(1, Int(Double(peak) * 1.25)))
        .chartForegroundStyleScale(["Туннель": Color.green.opacity(0.8), "Напрямую": Color.orange.opacity(0.75), "Трафик": Color.orange.opacity(0.75)])
        .chartXAxis {
            AxisMarks(values: .stride(by: unit, count: 1)) { _ in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                if monthly {
                    AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits), centered: true)
                } else {
                    AxisValueLabel(format: .dateTime.day().month(.twoDigits), centered: true)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { v in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let d = v.as(Int.self) { Text(Format.bytes(d)).font(.caption2) }
                }
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { $0.background(.clear) }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let pick {
                    selectionBadge(pick, proxy: proxy, geometry: geometry)
                }
            }
        }
        .frame(height: 180)
        // Selecting a bar must not animate the scrollable plot.
        .animation(nil, value: pick?.date)
        if scrolls {
            chart
                .chartXSelection(value: selectionBinding)
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: UsageChartTopKey.self,
                            value: [index: geo.frame(in: .named(UsageCardSlide.space)).minY.rounded()]
                        )
                    }
                }
                .modifier(UsageChartScroll(days: selection.visibleDays, position: scrollBinding))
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

    private func buildRows(_ items: [UsageReport.SeriesItem]) -> [Row] {
        var out: [Row] = []
        let hidden = revision.tunnelSeriesHidden
        out.reserveCapacity(items.count * (hidden ? 1 : 2))
        for item in items {
            let stamp = Int(item.date.timeIntervalSince1970)
            for column in item.barColumns(tunnelSeriesHidden: hidden) {
                let suffix = column.kind == .tunnel ? "v" : "d"
                out.append(Row(id: "\(stamp)-\(suffix)", date: item.date, kind: column.kind.label(tunnelSeriesHidden: hidden), bytes: column.bytes))
            }
        }
        return out
    }

    private struct DayPick {
        let date: Date
        let tunnelCounted: Bool
        let vpn: Int
        let direct: Int
        let sum: Int
    }

    private func selectedPick(from items: [UsageReport.SeriesItem], monthly: Bool) -> DayPick? {
        guard let sel = selectedDate else { return nil }
        let unit: Calendar.Component = monthly ? .month : .day
        guard let item = items.first(where: { Calendar.current.isDate($0.date, equalTo: sel, toGranularity: unit) }) else { return nil }
        let shown = item.displayed(tunnelSeriesHidden: revision.tunnelSeriesHidden)
        return DayPick(
            date: shown.date,
            tunnelCounted: shown.vpnBytes > 0 || shown.directBytes > 0,
            vpn: shown.vpnBytes,
            direct: shown.directBytes,
            sum: shown.totalBytes
        )
    }

    private func totals(_ u: UsageReport, pick: DayPick? = nil) -> some View {
        let selection = period
        let slice = u.window(
            provider: accountedProvider(u),
            byMonth: selection.byMonth,
            limit: selection.totalLimit,
            knownTunnels: tunnelIDs
        ).displayed(tunnelSeriesHidden: revision.tunnelSeriesHidden)
        let period = UsageSummaryFigures.period(slice)
        let shown = pick.map {
            UsageSummaryFigures.selection(vpnBytes: $0.vpn, directBytes: $0.direct, totalBytes: $0.sum)
        } ?? period
        return HStack(alignment: .top, spacing: 12) {
            if !revision.tunnelSeriesHidden {
                total("Через туннель", shown: shown.tunnel, held: period.tunnel, .green)
            }
            total((revision.tunnelSeriesHidden ? TunnelCardMode.hidden : .visible).directUsageTitle, shown: shown.direct, held: period.direct, .orange)
            total("Всего", shown: shown.total, held: period.total, .secondary)
            Spacer(minLength: 0)
        }
    }

    /// Draws the selected-bar caption in the overlay, so it does not change
    /// the scrollable plot's size.
    @ViewBuilder
    private func selectionBadge(_ pick: DayPick, proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        if let plotAnchor = proxy.plotFrame {
            let plot = geometry[plotAnchor]
            if let xInPlot = proxy.position(forX: pick.date) {
                let top = max(pick.vpn, pick.direct)
                let yInPlot = proxy.position(forY: top) ?? plot.height
                let x = plot.origin.x + xInPlot
                let y = max(18, plot.origin.y + yInPlot - 22)
                if x >= plot.minX, x <= plot.maxX {
                    columnBadge(pick)
                        .position(x: x, y: y)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// One column of the usage summary. The arrow slot keeps a fixed width so
    /// the unit does not jump when a bar is pressed or released, matching the
    /// processor and memory figures on the router screen.
    private func total(_ title: String, shown: UsageSummaryFigures.Column, held: UsageSummaryFigures.Column, _ color: Color) -> some View {
        let split = shown.showsDirection
        let primary: String = {
            if split, let rx = shown.rx { return Format.bytes(rx) }
            if let sum = shown.sum { return Format.bytes(sum) }
            return "—"
        }()
        let secondary = Format.bytes(held.tx ?? 0)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            amountLine(arrow: split ? "↓" : nil, text: primary, dimmed: false)
            amountLine(arrow: split ? "↑" : nil, text: secondary, dimmed: true)
                .opacity(split ? 1 : 0)
                .accessibilityHidden(!split)
                .animation(.easeInOut(duration: 0.25), value: split)
        }
    }

    private func amountLine(arrow: String?, text: String, dimmed: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            ZStack(alignment: .leading) {
                Text("↓").opacity(0)
                Text(arrow ?? "↓").opacity(arrow == nil ? 0 : 1)
            }
            .accessibilityHidden(true)
            Text(text)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(dimmed ? Color.secondary : Color.primary)
                .contentTransition(.numericText())
        }
        .font(.callout)
        .animation(.easeInOut(duration: 0.25), value: text)
        .animation(.easeInOut(duration: 0.25), value: arrow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(arrow.map { "\($0) \(text)" } ?? text)
    }
}

/// Slide used when the usage period changes, by the filter or by a swipe.
private enum UsageCardSlide {
    /// Gap between the two cards, as in the Photos pager.
    static let gap: CGFloat = 20
    static let space = "usagePages"

    /// Page color. Dark mode is black, so the gap stays black there.
    /// Light mode uses the same grouped background as the screen.
    static var band: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}

/// Data the period card must redraw for. A swipe does not change it, so the
/// chart is not rebuilt on every frame.
private struct UsageCardRevision: Equatable {
    var hasUsage: Bool
    var loadedAt: Date?
    var provider: String
    var tunnels: [String]
    /// `.hidden` must redraw the card even when the tunnel names stay the same.
    var tunnelSeriesHidden: Bool
}

/// Set while a bar is held and the figures above it are visible.
@MainActor
private final class UsageBarHold {
    private var pages: Set<Int> = []

    func set(_ index: Int, held: Bool) {
        if held { pages.insert(index) } else { pages.remove(index) }
    }

    func contains(_ index: Int) -> Bool { pages.contains(index) }
}

/// Whether the visible day window can still move toward older or newer days.
private struct UsageScrollEdge: Equatable {
    var canOlder = false
    var canNewer = false
}

private struct UsageScrollEdgeKey: PreferenceKey {
    static var defaultValue: [Int: UsageScrollEdge] = [:]
    static func reduce(value: inout [Int: UsageScrollEdge], nextValue: () -> [Int: UsageScrollEdge]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct UsageChartTopKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Horizontal scrolling for a day window. Months have no `days` and stay put.
private struct UsageChartScroll: ViewModifier {
    let days: Int?
    let position: Binding<Date>

    @ViewBuilder
    func body(content: Content) -> some View {
        if let days {
            content
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: days * 86_400)
                .chartScrollPosition(x: position)
        } else {
            content
        }
    }
}
