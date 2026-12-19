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

    /// Sliding time span rendered on live speed and load charts so 10s HH:mm:ss ticks fit cleanly.
    public static let liveWindowSeconds: TimeInterval = 60

    /// Calculates adaptive stride configuration to produce 3 to 6 readable labels.
    public static func configuration(for span: TimeInterval) -> ChartTimeAxisConfig {
        let s = max(0, span)
        if s < 180 {
            // Short spans (< 3 min): stride by 10, 15, or 30 seconds with HH:mm:ss format.
            if s <= 60 {
                return ChartTimeAxisConfig(component: .second, count: 10, showsSeconds: true)
            } else if s <= 90 {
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

    static func window(_ points: [RatePoint], duration: TimeInterval = liveWindowSeconds) -> [RatePoint] {
        guard duration > 0, let last = points.last else { return points }
        let cutoff = last.time.addingTimeInterval(-duration)
        return points.filter { $0.time >= cutoff }
    }

    static func configuration(for points: [RatePoint]) -> ChartTimeAxisConfig {
        guard let first = points.first?.time, let last = points.last?.time else {
            return configuration(for: 0)
        }
        return configuration(for: max(0, last.timeIntervalSince(first)))
    }

    var axisDateFormat: Date.FormatStyle {
        showsSeconds ? .dateTime.hour().minute().second() : .dateTime.hour().minute()
    }

    func formatLabel(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        var style = axisDateFormat
        style.locale = locale
        style.timeZone = timeZone
        return date.formatted(style)
    }

    @AxisContentBuilder
    static func axisMarks(for points: [RatePoint]) -> some AxisContent {
        let config = configuration(for: points)
        AxisMarks(values: .stride(by: config.component, count: config.count)) { _ in
            AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
            AxisValueLabel(
                format: config.axisDateFormat,
                centered: false,
                collisionResolution: .greedy(minimumSpacing: 8)
            )
        }
    }
}


/// Live throughput: vpn traffic vs. direct traffic, Mbit/s, last ~12 min.
struct SpeedChart: View {
    var isRefreshing: Bool = false

    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var filterSelection = SpeedFilterSelection()
    @State private var page: CGFloat = 0
    @State private var drag: CGFloat = 0
    @State private var pickerPage = 0
    @State private var heightIndex = 0
    @State private var pageWidth: CGFloat = 0
    @State private var dragDecided = false
    @State private var dragPages = false
    @State private var dragOrigin = 0
    @State private var settleID = 0
    @State private var aligned = false
    @State private var cardHeights: [SpeedFilter: CGFloat] = [:]

    private var chartMode: ChartSeriesMode {
        ChartSeriesMode.current(status: service.status)
    }

    private var filters: [SpeedFilter] {
        SpeedFilter.segments(for: chartMode)
    }

    private var shownFilter: SpeedFilter {
        filterSelection.visible(for: chartMode)
    }

    private var shownIndex: Int {
        filters.firstIndex(of: shownFilter) ?? 0
    }

    private var visualPage: CGFloat {
        aligned ? page : CGFloat(shownIndex)
    }

    private var sizerIndex: Int {
        let index = aligned ? heightIndex : shownIndex
        return min(max(0, index), max(0, filters.count - 1))
    }

    private var cardRevision: SpeedCardRevision {
        let known = service.rates.filter(\.speedKnown)
        return SpeedCardRevision(
            seriesMode: chartMode,
            compact: compact,
            typeSize: typeSize,
            knownCount: known.count,
            lastTime: known.last?.time,
            missing: service.missingInterfaceCounter,
            isRefreshing: isRefreshing
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SpeedFilterPicker(selection: $filterSelection, mode: chartMode)
                    .frame(maxWidth: 440)
                Spacer(minLength: 8)
                ChartDelayBadge()
            }
            cardPager
        }
        .onAppear { snapToShown() }
        .onChange(of: SpeedPageAnchor(filters: filters, shown: shownFilter)) { old, new in
            let index = new.filters.firstIndex(of: new.shown) ?? 0
            if old.filters != new.filters {
                snap(to: index)
            } else if aligned, index != pickerPage {
                settle(to: index, velocity: 0)
            }
        }
    }

    /// Page position while a slide is in flight. `page` stays put until the spring ends.
    private var visualIndex: CGFloat {
        SpeedChartHeightInterpolator.visualIndex(
            visualPage: visualPage,
            drag: drag,
            travel: pageWidth + UsageCardSlide.gap,
            count: filters.count
        )
    }

    /// Height follows the slide, so the taller «Все» card opens with the same spring.
    private var interpolatedHeight: CGFloat? {
        SpeedChartHeightInterpolator.interpolatedHeight(
            visualIndex: visualIndex,
            filters: filters,
            cardHeights: cardHeights
        )
    }

    private var cardPager: some View {
        cardSizer
            .overlay(alignment: .topLeading) {
                if pageWidth > 1 {
                    let travel = pageWidth + UsageCardSlide.gap
                    HStack(alignment: .top, spacing: UsageCardSlide.gap) {
                        ForEach(filters) { filter in
                            let fullHeight = cardHeights[filter]
                            let displayedHeight = SpeedChartHeightInterpolator.displayedCardHeight(
                                fullHeight: fullHeight,
                                slotHeight: interpolatedHeight
                            )
                            SpeedFilterCard(
                                filter: filter,
                                revision: cardRevision,
                                displayedHeight: displayedHeight
                            )
                            .equatable()
                            .frame(width: pageWidth, alignment: .top)
                            .geometryGroup()
                        }
                    }
                    .modifier(ScreenEdgeSlide(
                        pageWidth: pageWidth,
                        bleed: PageMetrics.inset(compact: compact),
                        offset: -visualPage * travel + drag
                    ))
                }
            }
            .background(alignment: .topLeading) {
                if pageWidth > 1 {
                    HStack(alignment: .top, spacing: UsageCardSlide.gap) {
                        ForEach(filters) { filter in
                            SpeedFilterCardContent(filter: filter, revision: cardRevision)
                                .frame(width: pageWidth, alignment: .top)
                                .fixedSize(horizontal: false, vertical: true)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                    rememberCardHeight(filter, height)
                                }
                        }
                    }
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
            .simultaneousGesture(cardSwipe)
    }

    private var cardSizer: some View {
        let fallbackHeight: CGFloat = {
            if !filters.isEmpty, sizerIndex < filters.count, let h = cardHeights[filters[sizerIndex]] {
                return h
            }
            return 185
        }()
        return Color.clear
            .frame(height: interpolatedHeight ?? fallbackHeight, alignment: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The clipped slot reports one height for every filter. Remember the card's own height instead.
    private func rememberCardHeight(_ filter: SpeedFilter, _ height: CGFloat) {
        guard height > 1, abs((cardHeights[filter] ?? 0) - height) > 0.5 else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { cardHeights[filter] = height }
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
                    dragOrigin = min(max(0, filters.count - 1), Int(visualPage.rounded()))
                    dragPages = abs(dx) > abs(dy)
                }
                guard dragPages else { return }
                var quiet = Transaction()
                quiet.disablesAnimations = true
                withTransaction(quiet) { drag = resisted(dx) }
            }
            .onEnded { value in
                let paging = dragPages
                let origin = dragOrigin
                dragDecided = false
                dragPages = false
                guard paging else {
                    if drag != 0 { settle(to: origin, velocity: value.velocity.width) }
                    return
                }
                let width = max(pageWidth, 1)
                var next = origin
                let dx = value.translation.width
                let predicted = value.predictedEndTranslation.width
                if dx < -width * 0.22 || predicted < -width * 0.5 {
                    next = min(filters.count - 1, origin + 1)
                } else if dx > width * 0.22 || predicted > width * 0.5 {
                    next = max(0, origin - 1)
                }
                settle(to: next, velocity: value.velocity.width)
            }
    }

    private func snapToShown() {
        snap(to: shownIndex)
    }

    private func snap(to index: Int) {
        let index = min(max(0, index), max(0, filters.count - 1))
        settleID += 1
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            page = CGFloat(index)
            drag = 0
            pickerPage = index
            heightIndex = index
            aligned = true
        }
    }

    private func rebaseToRest() {
        let travel = max(pageWidth + UsageCardSlide.gap, 1)
        let visual = visualPage - drag / travel
        guard drag != 0 || visual != page else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            page = visual
            drag = 0
            aligned = true
        }
    }

    private func settle(to next: Int, velocity: CGFloat) {
        let last = max(0, filters.count - 1)
        let next = min(last, max(0, next))
        let travel = max(pageWidth + UsageCardSlide.gap, 1)
        let target = (visualPage - CGFloat(next)) * travel
        pickerPage = next
        if filters.indices.contains(next) {
            let choice = filters[next]
            if filterSelection.visible(for: chartMode) != choice {
                filterSelection = filterSelection.userPicked(choice)
            }
        }
        settleID += 1
        let token = settleID
        let delta = target - drag
        let initial: Double
        if abs(delta) > 1 {
            initial = min(6, max(0, Double(velocity / delta)))
        } else {
            initial = 0
        }
        aligned = true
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

    private func resisted(_ dx: CGFloat) -> CGFloat {
        let origin = dragOrigin
        let last = max(0, filters.count - 1)
        let travel = pageWidth + UsageCardSlide.gap
        if origin == 0 && dx > 0 { return rubber(dx) }
        if origin == last && dx < 0 { return rubber(dx) }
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

private struct SpeedPageAnchor: Equatable {
    var filters: [SpeedFilter]
    var shown: SpeedFilter
}

private struct SpeedCardRevision: Equatable {
    var seriesMode: ChartSeriesMode
    var compact: Bool
    var typeSize: DynamicTypeSize
    var knownCount: Int
    var lastTime: Date?
    var missing: String?
    var isRefreshing: Bool = false
}

#if os(iOS)
private let speedCardCornerRadius: CGFloat = 18
#else
private let speedCardCornerRadius: CGFloat = 12
#endif

/// Chrome for speed cards without glassCard, so the height frame and rounded clipping
/// can be applied before the glass background.
private struct SpeedCardShell<Content: View>: View {
    let title: String
    var trailing: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    titleText.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    trailingText.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                    trailingText
                }
            }
            content
        }
        .cardPadding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleText: some View {
        Text(title.uppercased())
            #if os(iOS)
            .font(.footnote.weight(.semibold))
            #else
            .font(.caption.weight(.semibold))
            #endif
            .tracking(0.5)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var trailingText: some View {
        if let trailing {
            Text(trailing).font(.caption).foregroundStyle(.tertiary)
        }
    }
}


/// One speed filter card with dynamic folded height, continuous corner radius,
/// and glass background applied outside the height constraint.
private struct SpeedFilterCard: View, Equatable {
    let filter: SpeedFilter
    let revision: SpeedCardRevision
    var displayedHeight: CGFloat? = nil

    static func == (lhs: SpeedFilterCard, rhs: SpeedFilterCard) -> Bool {
        lhs.filter == rhs.filter &&
        lhs.revision == rhs.revision &&
        lhs.displayedHeight == rhs.displayedHeight
    }

    var body: some View {
        SpeedFilterCardContent(filter: filter, revision: revision)
            .frame(height: displayedHeight, alignment: .top)
            .clipShape(RoundedRectangle(cornerRadius: speedCardCornerRadius, style: .continuous))
            .glassCard()
    }
}

/// Inner contents and charts of a speed filter card without height restriction or glass chrome.
private struct SpeedFilterCardContent: View {
    let filter: SpeedFilter
    let revision: SpeedCardRevision

    @Environment(RouterService.self) private var service
    @AppStorage(SpeedDisplayUnit.storageKey) private var speedUnitRaw = SpeedDisplayUnit.mbps.rawValue

    private var speedUnit: SpeedDisplayUnit {
        SpeedDisplayUnit.resolve(rawValue: speedUnitRaw)
    }

    private var plotHeight: CGFloat { revision.compact ? 70 : 80 }

    var body: some View {
        let allKnown = service.rates.filter(\.speedKnown)
        let known = ChartTimeAxisConfig.window(allKnown)
        let lastKnown = service.isStatsDelayed() ? nil : allKnown.last
        let ready = !revision.isRefreshing && revision.missing == nil && allKnown.count >= 2
        SpeedCardShell(title: L("Скорость")) {
            ZStack(alignment: .topLeading) {
                if ready {
                    chartBody(known: known, lastKnown: lastKnown)
                        .transition(.opacity)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        speedSkeleton
                            .overlay {
                                if !revision.isRefreshing, let missing = revision.missing {
                                    Text(L("нет счётчика интерфейса \(missing)"))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity)
                                }
                            }
                        legendBlock(lastKnown: nil, placeholder: true, immediate: revision.isRefreshing)
                    }
                    .transition(.opacity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L("Собираю первые замеры…"))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: ready)
        }
    }

    private func chartBody(known: [RatePoint], lastKnown: RatePoint?) -> some View {
        let segmentCounts = Dictionary(known.map { ($0.segment, 1) }, uniquingKeysWith: +)
        let mode = revision.seriesMode
        let fold = mode.foldsVPNIntoDirect
        return VStack(alignment: .leading, spacing: 8) {
            switch filter {
            case .vpn:
                downloadRow(filter.receptionTitle(for: mode), known: known, segmentCounts: segmentCounts, showVPN: true, showDirect: false, foldVPNIntoDirect: false)
            case .direct:
                downloadRow(filter.receptionTitle(for: mode), known: known, segmentCounts: segmentCounts, showVPN: false, showDirect: true, foldVPNIntoDirect: fold)
            case .upload:
                uploadRow(L("Отдача"), known: known, segmentCounts: segmentCounts)
            case .all:
                downloadRow(L("Приём"), known: known, segmentCounts: segmentCounts, showVPN: mode.showsVPNSeries, showDirect: mode.showsDirectSeries, foldVPNIntoDirect: fold)
                uploadRow(L("Отдача"), known: known, segmentCounts: segmentCounts)
            }
            legendBlock(lastKnown: lastKnown)
        }
    }

    /// Same stack as the live rows: a caption and a plot of fixed height.
    private var speedSkeleton: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch filter {
            case .vpn:
                skeletonPlot(L("Приём"), phase: 0.4)
            case .direct:
                skeletonPlot(filter.receptionTitle(for: revision.seriesMode), phase: 1.1)
            case .upload:
                skeletonPlot(L("Отдача"), phase: 2.0)
            case .all:
                skeletonPlot(L("Приём"), phase: 0.4)
                skeletonPlot(L("Отдача"), phase: 2.2)
            }
        }
    }

    private func skeletonPlot(_ title: String, phase: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ChartSkeleton(height: plotHeight, phase: phase, immediate: revision.isRefreshing)
        }
    }

    private func legendBlock(lastKnown: RatePoint?, placeholder: Bool = false, immediate: Bool = false) -> some View {
        let mode = revision.seriesMode
        let reception = lastKnown.map { point -> Double in
            if filter == .all && mode == .vpnOnly { return filter.allReception(point, mode: mode) }
            return point.vpnDown
        }
        let vpn = legend(L("VPN"), .green, placeholder ? nil : reception.map { "↓ \(Format.speedFromMbit($0, unit: speedUnit))" } ?? "—", immediate: immediate)
        let directRate = lastKnown.map { $0.displayedDirectDown(for: mode) }
        let direct = legend(SpeedFilter.direct.title(for: mode), .orange, placeholder ? nil : directRate.map { "↓ \(Format.speedFromMbit($0, unit: speedUnit))" } ?? "—", immediate: immediate)
        let uploadRate = lastKnown.map { $0.displayedUpload(for: mode) }
        let upload = legend(L("Отдача"), .blue, placeholder ? nil : uploadRate.map { "↑ \(Format.speedFromMbit($0, unit: speedUnit))" } ?? "—", immediate: immediate)
        let note = Text(L("Приём и отдача — вверх. «Напрямую» = весь трафик провайдера минус трафик VPN (оценка)."))
            .font(.caption).foregroundStyle(.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                legendItems(vpn: vpn, direct: direct, upload: upload)
                if mode.showsDirectEstimateNote { note.lineLimit(1).fixedSize(horizontal: true, vertical: false) }
            }
            VStack(alignment: .leading, spacing: 6) {
                legendItems(vpn: vpn, direct: direct, upload: upload)
                if mode.showsDirectEstimateNote { note }
            }
        }
    }

    @ViewBuilder
    private func legendItems(vpn: some View, direct: some View, upload: some View) -> some View {
        let mode = revision.seriesMode
        switch filter {
        case .vpn:
            vpn
        case .direct:
            direct
        case .upload:
            upload
        case .all:
            if mode.showsVPNSeries {
                vpn
            }
            if mode.showsDirectSeries {
                direct
            }
            upload
        }
    }

    private func downloadRow(_ title: String, known: [RatePoint], segmentCounts: [Int: Int], showVPN: Bool, showDirect: Bool, foldVPNIntoDirect: Bool) -> some View {
        let peak = known.reduce(0.0) { acc, p in
            var v = acc
            if showVPN {
                v = max(v, p.vpnDown < 0.0005 ? 0 : p.vpnDown)
            }
            if showDirect {
                let direct = p.displayedDirectDown(for: foldVPNIntoDirect ? .noVPN : .split)
                v = max(v, direct < 0.0005 ? 0 : direct)
            }
            return v
        }
        let yMax = max(0.05, peak * 1.15)
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(known) { p in
                    let isolated = segmentCounts[p.segment] == 1
                    if showVPN {
                        let y = p.vpnDown < 0.0005 ? 0 : p.vpnDown
                        LineMark(
                            x: .value(L("Время"), p.time),
                            y: .value(L("Мбит/с"), y),
                            series: .value(L("Путь"), "vpn-\(p.segment)")
                        )
                        .foregroundStyle(Color.green.hdrBoost(0.35))
                        .interpolationMethod(.linear)
                        if isolated {
                            PointMark(x: .value(L("Время"), p.time), y: .value(L("Мбит/с"), y))
                                .symbolSize(24)
                                .foregroundStyle(Color.green.hdrBoost(0.35))
                        }
                    }
                    if showDirect {
                        let direct = p.displayedDirectDown(for: foldVPNIntoDirect ? .noVPN : .split)
                        let y = direct < 0.0005 ? 0 : direct
                        LineMark(
                            x: .value(L("Время"), p.time),
                            y: .value(L("Мбит/с"), y),
                            series: .value(L("Путь"), "direct-\(p.segment)")
                        )
                        .foregroundStyle(Color.orange.hdrBoost(0.35))
                        .interpolationMethod(.linear)
                        .accessibilityLabel(foldVPNIntoDirect ? L("Приём") : L("Напрямую"))
                        if isolated {
                            PointMark(x: .value(L("Время"), p.time), y: .value(L("Мбит/с"), y))
                                .symbolSize(24)
                                .foregroundStyle(Color.orange.hdrBoost(0.35))
                                .accessibilityLabel(foldVPNIntoDirect ? L("Приём") : L("Напрямую"))
                        }
                    }
                }
            }
            .chartYScale(domain: 0...yMax)
            .chartYAxis { speedYAxis(max: yMax) }
            .chartXAxis { ChartTimeAxisConfig.axisMarks(for: known) }
            .chartPlotStyle { $0.background(.clear) }
            .frame(height: plotHeight)
        }
    }

    private func uploadRow(_ title: String, known: [RatePoint], segmentCounts: [Int: Int]) -> some View {
        let mode = revision.seriesMode
        let peak = known.reduce(0.0) { acc, p in
            let rate = p.displayedUpload(for: mode)
            return max(acc, rate < 0.0005 ? 0 : rate)
        }
        let yMax = max(0.05, peak * 1.15)
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(known) { p in
                    let rate = p.displayedUpload(for: mode)
                    let y = rate < 0.0005 ? 0 : rate
                    LineMark(
                        x: .value(L("Время"), p.time),
                        y: .value(L("Мбит/с"), y),
                        series: .value(L("Путь"), "upload-\(p.segment)")
                    )
                    .foregroundStyle(Color.blue.hdrBoost(0.35))
                    .interpolationMethod(.linear)
                    if segmentCounts[p.segment] == 1 {
                        PointMark(x: .value(L("Время"), p.time), y: .value(L("Мбит/с"), y))
                            .symbolSize(24)
                            .foregroundStyle(Color.blue.hdrBoost(0.35))
                    }
                }
            }
            .chartYScale(domain: 0...yMax)
            .chartYAxis { speedYAxis(max: yMax) }
            .chartXAxis { ChartTimeAxisConfig.axisMarks(for: known) }
            .chartPlotStyle { $0.background(.clear) }
            .frame(height: plotHeight)
        }
    }

    /// Two ticks only. A short plot cannot hold a full automatic scale without
    /// the unit text landing on the next number.
    @AxisContentBuilder
    private func speedYAxis(max yMax: Double) -> some AxisContent {
        AxisMarks(position: .leading, values: [0, yMax]) { v in
            AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
            AxisValueLabel(
                anchor: v.index == 0 ? .bottomTrailing : .topTrailing,
                horizontalSpacing: 4
            ) {
                if let d = v.as(Double.self) {
                    Text(Format.speedFromMbit(d, unit: speedUnit)).font(.caption2).lineLimit(1)
                }
            }
        }
    }

    private func legend(_ t: String, _ c: Color, _ v: String?, immediate: Bool = false) -> some View {
        let compact = revision.compact
        let name = Text(t)
            .font(compact ? .subheadline.weight(.medium) : .callout)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(c).frame(width: 8, height: 8)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    name
                    legendValue(v, compact: compact, immediate: immediate)
                }
                VStack(alignment: .leading, spacing: 0) {
                    name
                    legendValue(v, compact: compact, immediate: immediate)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func legendValue(_ v: String?, compact: Bool, immediate: Bool = false) -> some View {
        if let v {
            Text(v)
                .font((compact ? Font.subheadline : .callout).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .contentTransition(.numericText())
        } else {
            SkeletonLine(width: 52, immediate: immediate)
        }
    }
}

/// Pulsing line and grid that stand in for a line chart. The frame stays fixed
/// so the traffic list does not jump when the real plot arrives.
private struct ChartSkeleton: View {
    var height: CGFloat
    var phase: CGFloat = 0
    var immediate: Bool = false

    var body: some View {
        ZStack {
            ChartSkeletonGrid()
            ChartSkeletonWave(phase: phase)
                .stroke(
                    Color.primary.opacity(0.22),
                    style: StrokeStyle(lineWidth: 2, lineCap: .butt, lineJoin: .miter)
                )
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .modifier(SkeletonPulse(immediate: immediate))
        .accessibilityHidden(true)
    }
}

/// Pulsing vertical bar skeleton for the Usage bar chart (#45).
struct UsageBarChartSkeleton: View {
    var height: CGFloat
    var immediate: Bool = false

    static let barFractions: [CGFloat] = [
        0.34, 0.58, 0.44, 0.76, 0.52, 0.88, 0.64, 0.42, 0.80, 0.48, 0.68, 0.38,
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            ChartSkeletonGrid()
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(Self.barFractions.enumerated()), id: \.offset) { _, fraction in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.14))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(8, (height - 12) * fraction))
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .modifier(SkeletonPulse(immediate: immediate))
        .accessibilityHidden(true)
    }
}

private struct ChartSkeletonGrid: View {
    var body: some View {
        Canvas { context, size in
            for step in 1...3 {
                let y = size.height * CGFloat(step) / 4
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(Color.primary.opacity(0.08)), lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
    }
}

struct ChartSkeletonWave: Shape {
    var phase: CGFloat

    private static let baseProfile: [CGFloat] = [
        0.28, 0.54, 0.36, 0.74, 0.46, 0.86, 0.56, 0.32, 0.68, 0.42, 0.78, 0.48,
    ]

    static func polylinePoints(in rect: CGRect, phase: CGFloat) -> [CGPoint] {
        guard rect.width > 0, rect.height > 0 else { return [] }
        let count = baseProfile.count
        let shift = Int((abs(phase) * 3).rounded()) % count
        let insetY = min(4, rect.height * 0.1)
        let usableHeight = max(0, rect.height - insetY * 2)
        return (0..<count).map { index in
            let t = CGFloat(index) / CGFloat(count - 1)
            let x = rect.minX + t * rect.width
            let sample = baseProfile[(index + shift) % count]
            let y = min(rect.maxY - insetY, max(rect.minY + insetY, rect.maxY - insetY - sample * usableHeight))
            return CGPoint(x: x, y: y)
        }
    }

    func path(in rect: CGRect) -> Path {
        let points = Self.polylinePoints(in: rect, phase: phase)
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        return path
    }
}

/// A short rounded bar that stands in for a number.
struct SkeletonLine: View {
    var width: CGFloat
    var immediate: Bool = false

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Color.primary.opacity(0.12))
            .frame(width: width, height: 12)
            .modifier(SkeletonPulse(immediate: immediate))
    }
}

/// Smooth delayed fade-in + opacity pulse so fast transitions never flash a skeleton.
struct SkeletonPulse: ViewModifier {
    var immediate: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed: Bool

    init(immediate: Bool = false) {
        self.immediate = immediate
        _revealed = State(initialValue: immediate)
    }

    func body(content: Content) -> some View {
        content
            .opacity(revealed ? 1 : 0)
            .phaseAnimator([false, true]) { view, dim in
                view.opacity(dim && !reduceMotion ? 0.45 : 1)
            } animation: { _ in
                .easeInOut(duration: 0.9)
            }
            .task {
                guard !immediate else { return }
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    revealed = true
                }
            }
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
                        Label(L("Задержка данных"), systemImage: "clock.badge.exclamationmark")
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
    var isRefreshing: Bool = false

    @Environment(RouterService.self) private var service

    var body: some View {
        let last = service.rates.last
        let ready = !isRefreshing && service.rates.count >= 2
        Card(title: L("Нагрузка")) {
            LoadChartLegend()
            ZStack {
                if ready {
                    loadPlot
                        .transition(.opacity)
                } else {
                    ChartSkeleton(height: 140, phase: 0.8, immediate: isRefreshing)
                        .transition(.opacity)
                        .accessibilityLabel(L("Собираю первые замеры…"))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 140)
            .animation(.easeInOut(duration: 0.25), value: ready)
            let load = stat(L("Load avg"), last.map { String(format: "%.2f", $0.load1) } ?? "—", placeholder: !ready, immediate: isRefreshing)
            let temp = stat(L("Температура"), last?.tempC.map { "\($0) °C" } ?? "—", placeholder: !ready, immediate: isRefreshing)
            let conns = stat(L("Соединений"), last.map { "\($0.conns)" } ?? "—", placeholder: !ready, immediate: isRefreshing)
            let clients = stat(L("В сети"), service.onlineCountText, placeholder: !ready, immediate: isRefreshing)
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

    private var loadPlot: some View {
        let rates = ChartTimeAxisConfig.window(service.rates)
        let loadSeries = contiguousLoadPoints(rates)
        let segmentCounts = Dictionary(loadSeries.map { ($0.gapSegment, 1) }, uniquingKeysWith: +)
        return Chart {
                    ForEach(loadSeries, id: \.point.id) { entry in
                        let p = entry.point
                        let seg = entry.gapSegment
                        let isolated = segmentCounts[seg] == 1
                        LineMark(x: .value(L("Время"), p.time), y: .value("%", p.cpuPercent), series: .value(L("Что"), L("Процессор \(seg)")))
                            .foregroundStyle(by: .value(L("Что"), L("Процессор")))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value(L("Время"), p.time), y: .value("%", p.memUsedPercent), series: .value(L("Что"), L("Память \(seg)")))
                            .foregroundStyle(by: .value(L("Что"), L("Память")))
                            .interpolationMethod(.monotone)
                        if isolated {
                            PointMark(x: .value(L("Время"), p.time), y: .value("%", p.cpuPercent))
                                .symbolSize(24)
                                .foregroundStyle(by: .value(L("Что"), L("Процессор")))
                            PointMark(x: .value(L("Время"), p.time), y: .value("%", p.memUsedPercent))
                                .symbolSize(24)
                                .foregroundStyle(by: .value(L("Что"), L("Память")))
                        }
                    }
                }
                .chartForegroundStyleScale([L("Процессор"): Color.purple, L("Память"): Color.teal])
                .chartYScale(domain: 0...100)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { v in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        let anchor: UnitPoint = switch v.index {
                        case 0: .bottomTrailing
                        case 4: .topTrailing
                        default: .trailing
                        }
                        AxisValueLabel(anchor: anchor) {
                            if let d = v.as(Double.self) { Text("\(Int(d))%").font(.caption2) }
                        }
                    }
                }
                .chartXAxis {
                    ChartTimeAxisConfig.axisMarks(for: rates)
                }
                .chartLegend(.hidden)
                .chartPlotStyle { $0.background(.clear) }
                .frame(height: 140)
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

    private func stat(_ k: String, _ v: String, placeholder: Bool = false, immediate: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.caption).foregroundStyle(.secondary)
            if placeholder {
                Text("—")
                    .font(.callout.monospacedDigit())
                    .hidden()
                    .overlay(alignment: .leading) { SkeletonLine(width: 48, immediate: immediate) }
            } else {
                Text(v).font(.callout.monospacedDigit()).contentTransition(.numericText())
            }
        }
    }
}


/// Separate legend row above the Load chart so series labels never overlap the 100% Y-axis tick.
private struct LoadChartLegend: View {
    var body: some View {
        HStack(spacing: 14) {
            item(title: L("Процессор"), color: .purple)
            item(title: L("Память"), color: .teal)
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private func item(title: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title)
        }
    }
}

/// Traffic accounting from vnstat: VPN vs. direct per day, plus totals.
struct UsageChart: View {
    var isRefreshing: Bool = false

    @Environment(RouterService.self) private var service
    @Environment(\.appDesignTheme) private var theme
    @State private var isReloading = false

    private var vpnIDs: Set<String> {
        Set(service.status?.vpns.map(\.id) ?? [])
    }

    private var seriesMode: ChartSeriesMode {
        ChartSeriesMode.current(status: service.status)
    }

    /// vnstat name of the ISP interface. The live default route is a vpn
    /// while the house is on VPN, and that name has no "direct" remainder.
    private func accountedProvider(_ u: UsageReport) -> String {
        let name = service.providerInterface
        let vpn = vpnIDs.contains(name) || u.isVPNInterface(name)
        if !vpn, u.daily[name] != nil || u.monthly[name] != nil || u.totals[name] != nil {
            return name
        }
        return "wan"
    }

    var body: some View {
        UsagePagerChart(
            pages: (0..<3).map { buildPageData(index: $0) },
            refreshDisabled: service.connection != .connected || isReloading,
            onRefresh: {
                Task {
                    isReloading = true
                    defer { isReloading = false }
                    await service.loadUsage()
                }
            }
        )
        .task {
            if service.usage == nil, service.connection == .connected { await service.loadUsage() }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, service.usage == nil { Task { await service.loadUsage() } }
        }
    }

    private func buildPageData(index: Int) -> UsagePagerPageData {
        let selection = UsageRangeSelection(range: index)
        let title = L("Потребление")
        let trailing = service.usageLoadedAt.map { L("данные vnstat, обновлено \($0.formatted(date: .omitted, time: .shortened))") }
        let mode = seriesMode
        let refreshing = isRefreshing || isReloading

        guard !refreshing, let u = service.usage else {
            return UsagePagerPageData(
                index: index,
                cardTitle: title,
                trailingSubtitle: trailing,
                content: .loading(immediate: refreshing, skeletonColumns: skeletonColumns(for: mode))
            )
        }

        let provider = accountedProvider(u)
        let items = u.series(
            provider: provider,
            byMonth: selection.byMonth,
            limit: selection.seriesLimit,
            knownVPNs: vpnIDs
        )
        let slice = u.window(
            provider: provider,
            byMonth: selection.byMonth,
            limit: selection.totalLimit,
            knownVPNs: vpnIDs
        ).displayed(for: mode)
        let periodFigures = UsageSummaryFigures.period(slice)
        let periodSummary = summaryColumns(shown: periodFigures, held: periodFigures, mode: mode)

        var rows: [UsagePagerBarRow] = []
        rows.reserveCapacity(items.count * (mode == .split ? 2 : 1))
        for item in items {
            for column in item.barColumns(for: mode) {
                let suffix = column.kind == .vpn ? "v" : "d"
                rows.append(UsagePagerBarRow(
                    id: DeviceUsageSeries.stableRowID(for: item.date, suffix: suffix, byMonth: selection.byMonth),
                    date: item.date,
                    kind: column.kind.label(for: mode),
                    bytes: column.bytes
                ))
            }
        }

        if rows.isEmpty {
            return UsagePagerPageData(
                index: index,
                cardTitle: title,
                trailingSubtitle: trailing,
                content: .empty(
                    message: L("Учёт только начался — данные появятся в течение часа."),
                    summaryColumns: periodSummary
                )
            )
        }

        let buckets = items.map { item -> UsagePagerBucket in
            let shown = item.displayed(for: mode)
            let vpn = mode.showsVPNSeries ? shown.vpnBytes : 0
            let direct = mode.showsDirectSeries ? shown.directBytes : 0
            let selFigures = UsageSummaryFigures.selection(vpnBytes: vpn, directBytes: direct, totalBytes: shown.totalBytes)
            let badge = UsagePagerBadge(
                date: shown.date,
                sum: shown.totalBytes,
                peakY: max(vpn, direct),
                primaryBytes: vpn,
                primaryColor: theme.chartPrimaryColor,
                secondaryBytes: direct,
                secondaryColor: theme.chartSecondaryColor,
                showBreakdown: vpn > 0 || direct > 0
            )
            return UsagePagerBucket(
                date: shown.date,
                badge: badge,
                selectionSummary: summaryColumns(shown: selFigures, held: periodFigures, mode: mode)
            )
        }

        let xDomain = UsageChartDomain.xDomain(
            first: items.first?.date,
            last: items.last?.date,
            byMonth: selection.byMonth
        )
        let styles = [
            UsagePagerSeriesStyle(label: L("VPN"), color: theme.chartPrimaryBarColor),
            UsagePagerSeriesStyle(label: L("Напрямую"), color: theme.chartSecondaryBarColor),
            UsagePagerSeriesStyle(label: L("Трафик"), color: theme.chartSecondaryBarColor)
        ]

        return UsagePagerPageData(
            index: index,
            cardTitle: title,
            trailingSubtitle: trailing,
            content: .loaded(
                rows: rows,
                buckets: buckets,
                xDomain: xDomain,
                seriesStyles: styles,
                periodSummary: periodSummary
            )
        )
    }

    private func skeletonColumns(for mode: ChartSeriesMode) -> [UsagePagerSkeletonColumn] {
        var cols: [UsagePagerSkeletonColumn] = []
        if mode.showsVPNSeries {
            cols.append(UsagePagerSkeletonColumn(id: "vpn", title: L("Через VPN"), color: theme.chartPrimaryColor))
        }
        if mode.showsDirectSeries {
            cols.append(UsagePagerSkeletonColumn(id: "direct", title: UsageReport.UsageBarColumn.Kind.direct.label(for: mode), color: theme.chartSecondaryColor))
        }
        cols.append(UsagePagerSkeletonColumn(id: "total", title: L("Всего"), color: theme.chartTotalColor))
        return cols
    }

    private func summaryColumns(
        shown: UsageSummaryFigures,
        held: UsageSummaryFigures,
        mode: ChartSeriesMode
    ) -> [UsagePagerSummaryColumn] {
        var cols: [UsagePagerSummaryColumn] = []
        if mode.showsVPNSeries {
            cols.append(UsagePagerSummaryColumn(id: "vpn", title: L("Через VPN"), color: theme.chartPrimaryColor, shown: shown.vpn, held: held.vpn))
        }
        if mode.showsDirectSeries {
            cols.append(UsagePagerSummaryColumn(id: "direct", title: UsageReport.UsageBarColumn.Kind.direct.label(for: mode), color: theme.chartSecondaryColor, shown: shown.direct, held: held.direct))
        }
        cols.append(UsagePagerSummaryColumn(id: "total", title: L("Всего"), color: theme.chartTotalColor, shown: shown.total, held: held.total))
        return cols
    }
}

/// Slide used when a chart card changes, by the filter or by a swipe.
enum UsageCardSlide {
    /// Gap between the two cards, as in the Photos pager.
    static let gap: CGFloat = 20
    static let space = "usagePages"
}

/// Pure math for height and index interpolation of the speed chart pages.
struct SpeedChartHeightInterpolator {
    static func visualIndex(visualPage: CGFloat, drag: CGFloat, travel: CGFloat, count: Int) -> CGFloat {
        let travel = max(travel, 1)
        let visual = visualPage - drag / travel
        let last = CGFloat(max(0, count - 1))
        return min(max(0, visual), last)
    }

    static func interpolatedHeight(
        visualIndex: CGFloat,
        filters: [SpeedFilter],
        cardHeights: [SpeedFilter: CGFloat]
    ) -> CGFloat? {
        guard !filters.isEmpty else { return nil }
        let lower = Int(visualIndex.rounded(.down))
        let upper = min(filters.count - 1, lower + 1)
        guard let start = cardHeights[filters[lower]] else { return nil }
        let end = cardHeights[filters[upper]] ?? start
        let fraction = visualIndex - CGFloat(lower)
        return start + (end - start) * fraction
    }

    static func displayedCardHeight(fullHeight: CGFloat?, slotHeight: CGFloat?) -> CGFloat? {
        guard let fullHeight else { return slotHeight }
        guard let slotHeight else { return fullHeight }
        return min(fullHeight, slotHeight)
    }
}

/// The clip rectangle reaches both screen edges horizontally.
/// Vertical clipping is omitted so individual card frames and rounded backgrounds control vertical bounds.
struct ScreenEdgeSlide: ViewModifier {
    var pageWidth: CGFloat
    var bleed: CGFloat
    var offset: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .frame(width: pageWidth, alignment: .topLeading)
            .padding(.horizontal, bleed)
            .clipShape(HorizontalClipShape())
            .padding(.horizontal, -bleed)
    }
}

struct HorizontalClipShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let verticalBleed: CGFloat = 2000
        path.addRect(CGRect(
            x: rect.minX,
            y: rect.minY - verticalBleed,
            width: rect.width,
            height: rect.height + verticalBleed * 2
        ))
        return path
    }
}

/// Set while a bar is held and the figures above it are visible.
@MainActor
final class UsageBarHold {
    private var pages: Set<Int> = []

    func set(_ index: Int, held: Bool) {
        if held { pages.insert(index) } else { pages.remove(index) }
    }

    func contains(_ index: Int) -> Bool { pages.contains(index) }
}

/// Whether the visible day window can still move toward older or newer days.
struct UsageScrollEdge: Equatable {
    var canOlder = false
    var canNewer = false
}

struct UsageScrollEdgeKey: PreferenceKey {
    static var defaultValue: [Int: UsageScrollEdge] = [:]
    static func reduce(value: inout [Int: UsageScrollEdge], nextValue: () -> [Int: UsageScrollEdge]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

struct UsageChartTopKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Horizontal scrolling for a day window. Months have no `days` and stay put.
struct UsageChartScroll: ViewModifier {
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
