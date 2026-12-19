import SwiftUI
import Charts

// MARK: - Pure Pager & Scroll-Edge Math

/// Pure math for the 3-page usage pager (rebase, resistance, settle, and cancel recovery).
struct UsagePagerMath {
    static func rebase(page: CGFloat, drag: CGFloat, travel: CGFloat) -> (page: CGFloat, drag: CGFloat) {
        let safeTravel = max(travel, 1)
        let visual = page - drag / safeTravel
        return (visual, 0)
    }

    static func rubber(_ dx: CGFloat, limit: CGFloat = 72) -> CGFloat {
        let sign: CGFloat = dx < 0 ? -1 : 1
        let mag = abs(dx)
        return sign * (1 - 1 / (mag / limit + 1)) * limit
    }

    static func resisted(_ dx: CGFloat, origin: Int, pageCount: Int = 3, travel: CGFloat) -> CGFloat {
        let last = max(0, pageCount - 1)
        if origin == 0 && dx > 0 { return rubber(dx) }
        if origin == last && dx < 0 { return rubber(dx) }
        guard travel > 0 else { return dx }
        return min(max(dx, -travel), travel)
    }

    static func targetPage(
        origin: Int,
        dx: CGFloat,
        predicted: CGFloat,
        width: CGFloat,
        pageCount: Int = 3
    ) -> Int {
        let last = max(0, pageCount - 1)
        let safeWidth = max(width, 1)
        var next = min(last, max(0, origin))
        if dx < -safeWidth * 0.22 || predicted < -safeWidth * 0.5 {
            next = min(last, origin + 1)
        } else if dx > safeWidth * 0.22 || predicted > safeWidth * 0.5 {
            next = max(0, origin - 1)
        }
        return next
    }

    static func settleTarget(page: CGFloat, next: Int, travel: CGFloat) -> CGFloat {
        (page - CGFloat(next)) * max(travel, 1)
    }

    static func initialVelocity(velocity: CGFloat, delta: CGFloat) -> Double {
        guard abs(delta) > 1 else { return 0 }
        return min(6, max(0, Double(velocity / delta)))
    }

    static func cancelledTargetPage(
        page: CGFloat,
        drag: CGFloat,
        travel: CGFloat,
        pageCount: Int = 3
    ) -> Int {
        let last = max(0, pageCount - 1)
        let visual = rebase(page: page, drag: drag, travel: travel).page
        return min(last, max(0, Int(visual.rounded())))
    }

    /// Label stride for the non-scrolling monthly bar chart so every month is labeled unless
    /// adjacent abbreviated month+year labels would overlap.
    static func monthAxisStride(bucketCount: Int, compact: Bool, plotWidth: CGFloat? = nil) -> Int {
        guard bucketCount > 1 else { return 1 }
        if let plotWidth, plotWidth > 0 {
            let maxLabels = max(4, Int(plotWidth / 50))
            guard bucketCount > maxLabels else { return 1 }
            return max(2, Int(ceil(Double(bucketCount) / Double(maxLabels))))
        }
        if compact {
            if bucketCount <= 6 { return 1 }
            return bucketCount > 10 ? 3 : 2
        }
        return bucketCount > 12 ? 2 : 1
    }

    /// Strided monthly axis dates anchored on the latest month so the current month is always labeled.
    static func monthAxisDates(from dates: [Date], compact: Bool, plotWidth: CGFloat? = nil) -> [Date] {
        let stride = monthAxisStride(bucketCount: dates.count, compact: compact, plotWidth: plotWidth)
        guard stride > 1, !dates.isEmpty else { return dates }
        let lastIndex = dates.count - 1
        return dates.enumerated().compactMap { idx, date in
            (lastIndex - idx) % stride == 0 ? date : nil
        }
    }
}

extension UsageScrollEdge {
    /// Computes whether the horizontal day window can still scroll toward older or newer days.
    /// Short series (`totalDays <= visibleDays`) and monthly charts (`visibleDays == nil`) return
    /// `(canOlder: false, canNewer: false)` so horizontal drags turn the pager cleanly.
    static func compute(
        first: Date?,
        last: Date?,
        current: Date,
        visibleDays: Int?,
        calendar: Calendar = .current
    ) -> UsageScrollEdge {
        guard let days = visibleDays, let first, let last else {
            return UsageScrollEdge()
        }
        let newest = max(first, calendar.date(byAdding: .day, value: 1 - days, to: last) ?? last)
        guard newest > first else {
            return UsageScrollEdge(canOlder: false, canNewer: false)
        }
        let slack: TimeInterval = 12 * 60 * 60
        return UsageScrollEdge(
            canOlder: current.timeIntervalSince(first) > slack,
            canNewer: newest.timeIntervalSince(current) > slack
        )
    }
}

// MARK: - Shared Page Data Model

struct UsagePagerBarRow: Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    let kind: String
    let bytes: Int
}

struct UsagePagerSeriesStyle: Equatable, Sendable {
    let label: String
    let color: Color
}

struct UsagePagerSummaryColumn: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let color: Color
    let shown: UsageSummaryFigures.Column
    let held: UsageSummaryFigures.Column
}

struct UsagePagerSkeletonColumn: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let color: Color
}

struct UsagePagerBadge: Equatable, Sendable {
    let date: Date
    let sum: Int
    let peakY: Int
    let primaryBytes: Int
    let primaryColor: Color
    let secondaryBytes: Int
    let secondaryColor: Color
    let showBreakdown: Bool
}

struct UsagePagerBucket: Equatable, Sendable {
    let date: Date
    let badge: UsagePagerBadge
    let selectionSummary: [UsagePagerSummaryColumn]
}

struct UsagePagerPageData: Equatable, Sendable {
    enum ContentState: Equatable, Sendable {
        case loading(immediate: Bool, skeletonColumns: [UsagePagerSkeletonColumn])
        case empty(message: String, summaryColumns: [UsagePagerSummaryColumn])
        case error(message: String)
        case loaded(
            rows: [UsagePagerBarRow],
            buckets: [UsagePagerBucket],
            xDomain: ClosedRange<Date>?,
            seriesStyles: [UsagePagerSeriesStyle],
            periodSummary: [UsagePagerSummaryColumn],
            footnote: String? = nil
        )
    }

    let index: Int
    let cardTitle: String
    let trailingSubtitle: String?
    let content: ContentState
}

// MARK: - Shared 3-Page Usage Pager Chart

/// Shared 3-page usage chart (`7 дней` / `30 дней` / `По месяцам`) used by both
/// the Traffic screen (`UsageChart`) and the per-device screen (`DeviceUsageView`).
struct UsagePagerChart<TrailingPickerControl: View>: View {
    let pages: [UsagePagerPageData]
    let refreshDisabled: Bool
    let isRefreshing: Bool
    let onRefresh: () -> Void
    let onRetry: (() -> Void)?
    let trailingPickerControl: () -> TrailingPickerControl

    @Environment(\.isCompactWidth) private var compact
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
    /// Automatically flips back to `false` if the system cancels the drag without calling `onEnded`.
    @GestureState private var isDragging = false

    init(
        pages: [UsagePagerPageData],
        refreshDisabled: Bool,
        isRefreshing: Bool = false,
        onRefresh: @escaping () -> Void,
        onRetry: (() -> Void)? = nil,
        @ViewBuilder trailingPickerControl: @escaping () -> TrailingPickerControl
    ) {
        self.pages = pages
        self.refreshDisabled = refreshDisabled
        self.isRefreshing = isRefreshing
        self.onRefresh = onRefresh
        self.onRetry = onRetry
        self.trailingPickerControl = trailingPickerControl
    }

    private var rangeBinding: Binding<Int> {
        Binding {
            pickerPage
        } set: { newValue in
            guard newValue != pickerPage || drag != 0 else { return }
            settle(to: newValue, velocity: 0)
        }
    }

    private func pageData(for index: Int) -> UsagePagerPageData {
        if pages.indices.contains(index) { return pages[index] }
        return UsagePagerPageData(
            index: index,
            cardTitle: L("Потребление"),
            trailingSubtitle: nil,
            content: .loading(immediate: false, skeletonColumns: [])
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("", selection: rangeBinding) {
                    Text(L("7 дней")).tag(0)
                    Text(L("30 дней")).tag(1)
                    Text(L("По месяцам")).tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 280)
                if TrailingPickerControl.self != EmptyView.self {
                    Spacer(minLength: 4)
                    trailingPickerControl()
                }
            }
            cardPager
        }
        .onChange(of: isDragging) { wasDragging, nowDragging in
            if wasDragging && !nowDragging && dragDecided {
                handleCancelledDrag()
            }
        }
    }

    private var estimatedPlotWidth: CGFloat? {
        guard pageWidth > 0 else { return nil }
        return max(120, pageWidth - 72)
    }

    private var cardPager: some View {
        UsagePagerPeriodCard(
            data: pageData(for: heightIndex),
            scrolls: false,
            plotWidth: estimatedPlotWidth,
            hold: barHold,
            refreshDisabled: refreshDisabled,
            isRefreshing: isRefreshing,
            onRefresh: onRefresh,
            onRetry: onRetry
        )
        .equatable()
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay(alignment: .topLeading) {
            if pageWidth > 1 {
                let travel = pageWidth + UsageCardSlide.gap
                // Do NOT wrap this HStack in `ThemedGlassContainer` (`GlassEffectContainer`):
                // `GlassEffectContainer` alters child sizing/alignment and composites sibling
                // Liquid Glass plates across `ScreenEdgeSlide`'s offset and clip bounds (#77).
                HStack(alignment: .top, spacing: UsageCardSlide.gap) {
                    ForEach(0..<3, id: \.self) { index in
                        let isOffscreen = drag == 0 && abs(CGFloat(index) - page) >= 0.99
                        UsagePagerPeriodCard(
                            data: pageData(for: index),
                            scrolls: true,
                            showsGlassChrome: !isOffscreen,
                            plotWidth: estimatedPlotWidth,
                            hold: barHold,
                            refreshDisabled: refreshDisabled,
                            isRefreshing: isRefreshing,
                            onRefresh: onRefresh,
                            onRetry: onRetry
                        )
                        .equatable()
                        .opacity(isOffscreen ? 0 : 1)
                        .frame(width: pageWidth, alignment: .topLeading)
                        .geometryGroup()
                    }
                }
                .modifier(ScreenEdgeSlide(
                    pageWidth: pageWidth,
                    bleed: PageMetrics.inset(compact: compact),
                    offset: -page * travel + drag
                ))
            }
        }
        .contentShape(Rectangle())
        .coordinateSpace(name: UsageCardSlide.space)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .onPreferenceChange(UsageScrollEdgeKey.self) { scrollEdges = $0 }
        .onPreferenceChange(UsageChartTopKey.self) { chartTops = $0 }
        .simultaneousGesture(cardSwipe)
    }

    private var cardSwipe: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .updating($isDragging) { _, state, _ in
                state = true
            }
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
                    drag = UsagePagerMath.resisted(
                        dx,
                        origin: dragOrigin,
                        pageCount: 3,
                        travel: pageWidth + UsageCardSlide.gap
                    )
                }
            }
            .onEnded { value in
                let paging = dragPages && !dragScrubbing
                let origin = dragOrigin
                dragDecided = false
                dragPages = false
                dragScrubbing = false
                DispatchQueue.main.async {
                    barHold.set(origin, held: false)
                }
                guard paging else {
                    if drag != 0 { settle(to: origin, velocity: value.velocity.width) }
                    return
                }
                let next = UsagePagerMath.targetPage(
                    origin: origin,
                    dx: value.translation.width,
                    predicted: value.predictedEndTranslation.width,
                    width: pageWidth,
                    pageCount: 3
                )
                settle(to: next, velocity: value.velocity.width)
            }
    }

    private func handleCancelledDrag() {
        let origin = dragOrigin
        dragDecided = false
        dragPages = false
        dragScrubbing = false
        DispatchQueue.main.async {
            barHold.set(origin, held: false)
        }
        let target = UsagePagerMath.cancelledTargetPage(
            page: page,
            drag: drag,
            travel: pageWidth + UsageCardSlide.gap,
            pageCount: 3
        )
        settle(to: target, velocity: 0)
    }

    private func rebaseToRest() {
        let travel = max(pageWidth + UsageCardSlide.gap, 1)
        let rebased = UsagePagerMath.rebase(page: page, drag: drag, travel: travel)
        guard drag != 0 || rebased.page != page else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            page = rebased.page
            drag = rebased.drag
        }
    }

    private func settle(to next: Int, velocity: CGFloat) {
        let next = min(2, max(0, next))
        let travel = max(pageWidth + UsageCardSlide.gap, 1)
        let target = UsagePagerMath.settleTarget(page: page, next: next, travel: travel)
        pickerPage = next
        settleID += 1
        let token = settleID
        let initial = UsagePagerMath.initialVelocity(velocity: velocity, delta: target - drag)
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

    private func chartScrolls(along dx: CGFloat) -> Bool {
        let edge = scrollEdges[dragOrigin] ?? UsageScrollEdge()
        if dx < 0 { return edge.canNewer }
        if dx > 0 { return edge.canOlder }
        return false
    }
}

extension UsagePagerChart where TrailingPickerControl == EmptyView {
    init(
        pages: [UsagePagerPageData],
        refreshDisabled: Bool,
        onRefresh: @escaping () -> Void,
        onRetry: (() -> Void)? = nil
    ) {
        self.init(
            pages: pages,
            refreshDisabled: refreshDisabled,
            onRefresh: onRefresh,
            onRetry: onRetry,
            trailingPickerControl: { EmptyView() }
        )
    }
}

// MARK: - Shared Period Card

private struct UsagePagerPeriodCard: View, Equatable {
    let data: UsagePagerPageData
    let scrolls: Bool
    var showsGlassChrome: Bool = false
    let plotWidth: CGFloat?
    let hold: UsageBarHold
    let refreshDisabled: Bool
    let isRefreshing: Bool
    let onRefresh: () -> Void
    let onRetry: (() -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.data == rhs.data
            && lhs.scrolls == rhs.scrolls
            && lhs.showsGlassChrome == rhs.showsGlassChrome
            && lhs.plotWidth == rhs.plotWidth
            && lhs.refreshDisabled == rhs.refreshDisabled
            && lhs.isRefreshing == rhs.isRefreshing
    }

    @Environment(\.isCompactWidth) private var compact
    @Environment(\.appDesignTheme) private var theme
    @State private var selectedDate: Date?
    @State private var scrollDate: Date = .now

    private var period: UsageRangeSelection { UsageRangeSelection(range: data.index) }

    private var selectionBinding: Binding<Date?> {
        Binding {
            selectedDate
        } set: { newValue in
            selectedDate = newValue
            hold.set(data.index, held: newValue != nil)
        }
    }

    private var scrollBinding: Binding<Date> {
        Binding {
            scrollDate
        } set: { scrollDate = $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            cardHeader
            switch data.content {
            case .loading(let immediate, let skeletonColumns):
                placeholderTotals(skeletonColumns, immediate: immediate)
                UsageBarChartSkeleton(height: 180, immediate: immediate)
                    .accessibilityLabel(L("Загружаю статистику…"))

            case .error(let message):
                VStack(alignment: .leading, spacing: 10) {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let onRetry {
                        Button(L("Повторить"), action: onRetry)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 180, alignment: .leading)

            case .empty(let message, let summaryColumns):
                if !summaryColumns.isEmpty {
                    summaryRow(summaryColumns)
                }
                Text(message)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 180)

            case .loaded(let rows, let buckets, let xDomain, let seriesStyles, let periodSummary, let footnote):
                let unit: Calendar.Component = period.byMonth ? .month : .day
                let pickedBucket = selectedDate.flatMap { sel in
                    buckets.first { Calendar.current.isDate($0.date, equalTo: sel, toGranularity: unit) }
                }
                let activeSummary = pickedBucket?.selectionSummary ?? periodSummary
                summaryRow(activeSummary)
                    .background {
                        if scrolls {
                            Color.clear.preference(
                                key: UsageScrollEdgeKey.self,
                                value: [data.index: UsageScrollEdge.compute(
                                    first: buckets.first?.date,
                                    last: buckets.last?.date,
                                    current: scrollDate,
                                    visibleDays: period.visibleDays
                                )]
                            )
                        }
                    }
                    .onAppear {
                        guard scrolls else { return }
                        syncScrollPosition(buckets)
                    }
                    .onChange(of: buckets.last?.date) { _, _ in
                        guard scrolls else { return }
                        syncScrollPosition(buckets)
                    }
                usageBars(
                    rows: rows,
                    bucketDates: buckets.map(\.date),
                    xDomain: xDomain,
                    seriesStyles: seriesStyles,
                    pick: pickedBucket?.badge,
                    scrolls: scrolls
                )
                if let footnote {
                    Text(footnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .cardPadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(PagerCardGlassChrome(isSizingProxy: !scrolls, isEnabled: showsGlassChrome))
    }

    private var cardHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                titleText.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                if let trailingSubtitle = data.trailingSubtitle, !trailingSubtitle.isEmpty {
                    subtitleText(trailingSubtitle).fixedSize(horizontal: true, vertical: false)
                }
                refreshButton
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 8) {
                    titleText
                    Spacer(minLength: 4)
                    refreshButton
                }
                if let trailingSubtitle = data.trailingSubtitle, !trailingSubtitle.isEmpty {
                    subtitleText(trailingSubtitle)
                }
            }
        }
    }

    private var titleText: some View {
        Text(data.cardTitle.uppercased())
            #if os(iOS)
            .font(theme.font(.footnote, weight: .semibold))
            #else
            .font(theme.font(.caption, weight: .semibold))
            #endif
            .tracking(0.5)
            .foregroundStyle(.secondary)
    }

    private func subtitleText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.tertiary)
    }

    private var refreshButton: some View {
        Button(action: onRefresh) {
            Group {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.medium))
                }
            }
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(refreshDisabled ? Color.secondary.opacity(0.5) : (theme.accentTint ?? Color.accentColor))
        .disabled(refreshDisabled)
        .accessibilityLabel(L("Обновить"))
    }

    private func syncScrollPosition(_ buckets: [UsagePagerBucket]) {
        guard let visibleDays = period.visibleDays,
              let first = buckets.first?.date,
              let last = buckets.last?.date else { return }
        let target = Calendar.current.date(byAdding: .day, value: 1 - visibleDays, to: last) ?? last
        scrollDate = max(first, target)
    }

    @ViewBuilder
    private func usageBars(
        rows: [UsagePagerBarRow],
        bucketDates: [Date],
        xDomain: ClosedRange<Date>?,
        seriesStyles: [UsagePagerSeriesStyle],
        pick: UsagePagerBadge?,
        scrolls: Bool
    ) -> some View {
        let monthly = period.byMonth
        let unit: Calendar.Component = monthly ? .month : .day
        let peak = rows.map(\.bytes).max() ?? 1
        let monthLabels = monthly ? UsagePagerMath.monthAxisDates(from: bucketDates, compact: compact, plotWidth: plotWidth) : []
        let baseChart = Chart(rows, id: \.id) { r in
            let isSelected = pick.map { Calendar.current.isDate(r.date, equalTo: $0.date, toGranularity: unit) } ?? false
            BarMark(
                x: .value(L("Период"), r.date, unit: unit),
                y: .value(L("Байт"), r.bytes)
            )
            .position(by: .value(L("Путь"), r.kind))
            .foregroundStyle(by: .value(L("Путь"), r.kind))
            .opacity(pick == nil || isSelected ? 1 : 0.35)
        }
        .chartYScale(domain: 0 ... max(1, Int(Double(peak) * 1.25)))
        .chartForegroundStyleScale(
            domain: seriesStyles.map(\.label),
            range: seriesStyles.map(\.color)
        )
        .chartXAxis {
            if monthly && monthLabels.count < bucketDates.count {
                AxisMarks(values: .stride(by: .month, count: 1)) { _ in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                }
                AxisMarks(values: monthLabels) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits), centered: true)
                }
            } else {
                AxisMarks(values: .stride(by: unit, count: 1)) { _ in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    if monthly {
                        AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits), centered: true)
                    } else {
                        AxisValueLabel(format: .dateTime.day().month(.twoDigits), centered: true)
                    }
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
        .animation(nil, value: pick?.date)

        let domainChart = baseChart.modifier(UsageChartXDomainModifier(domain: xDomain))
        if scrolls {
            domainChart
                .chartXSelection(value: selectionBinding)
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: UsageChartTopKey.self,
                            value: [data.index: geo.frame(in: .named(UsageCardSlide.space)).minY.rounded()]
                        )
                    }
                }
                .modifier(UsageChartScroll(days: period.visibleDays, position: scrollBinding))
        } else {
            domainChart
        }
    }

    @ViewBuilder
    private func selectionBadge(_ pick: UsagePagerBadge, proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        if let plotAnchor = proxy.plotFrame {
            let plot = geometry[plotAnchor]
            if let xInPlot = proxy.position(forX: pick.date) {
                let yInPlot = proxy.position(forY: pick.peakY) ?? plot.height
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

    @ViewBuilder
    private func columnBadge(_ p: UsagePagerBadge) -> some View {
        VStack(spacing: 2) {
            Text(Format.bytes(p.sum))
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.primary)
            if p.showBreakdown && (p.primaryBytes > 0 || p.secondaryBytes > 0) {
                HStack(spacing: 4) {
                    if p.primaryBytes > 0 {
                        Text(Format.bytes(p.primaryBytes))
                            .foregroundStyle(p.primaryColor)
                    }
                    if p.primaryBytes > 0 && p.secondaryBytes > 0 {
                        Text("+")
                            .foregroundStyle(Color.secondary)
                    }
                    if p.secondaryBytes > 0 {
                        Text(Format.bytes(p.secondaryBytes))
                            .foregroundStyle(p.secondaryColor)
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

    private func placeholderTotals(_ columns: [UsagePagerSkeletonColumn], immediate: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(columns) { col in
                skeletonColumn(col.title, col.color, immediate: immediate)
            }
            Spacer(minLength: 0)
        }
    }

    private func skeletonColumn(_ title: String, _ color: Color, immediate: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text("—")
                .font(.callout)
                .hidden()
                .overlay(alignment: .leading) { SkeletonLine(width: 72, immediate: immediate) }
            Text("—")
                .font(.callout)
                .hidden()
                .overlay(alignment: .leading) { SkeletonLine(width: 56, immediate: immediate) }
        }
    }

    private func summaryRow(_ columns: [UsagePagerSummaryColumn]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(columns) { col in
                total(col.title, shown: col.shown, held: col.held, col.color)
            }
            Spacer(minLength: 0)
        }
    }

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
            amountLine(arrow: split ? "↓" : nil, reserveArrowSlot: held.showsDirection, text: primary, dimmed: false)
            if held.showsDirection {
                amountLine(arrow: split ? "↑" : nil, reserveArrowSlot: true, text: secondary, dimmed: true)
                    .opacity(split ? 1 : 0)
                    .accessibilityHidden(!split)
                    .animation(.easeInOut(duration: 0.25), value: split)
            }
        }
    }

    private func amountLine(arrow: String?, reserveArrowSlot: Bool, text: String, dimmed: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if reserveArrowSlot {
                ZStack(alignment: .leading) {
                    Text("↓").opacity(0)
                    Text(arrow ?? "↓").opacity(arrow == nil ? 0 : 1)
                }
                .accessibilityHidden(true)
            }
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

/// Omits `.glassCard` completely on the static hidden sizing proxy (`isSizingProxy == true`,
/// which never changes) while keeping live pager slides on a single stable `.glassCard(isEnabled:)`
/// branch so `Chart` and `@State var scrollDate` identity never reset on swipe or picker switch.
private struct PagerCardGlassChrome: ViewModifier {
    let isSizingProxy: Bool
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isSizingProxy {
            content
        } else {
            content.glassCard(isEnabled: isEnabled)
        }
    }
}

private struct UsageChartXDomainModifier: ViewModifier {
    let domain: ClosedRange<Date>?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let domain {
            content.chartXScale(domain: domain)
        } else {
            content
        }
    }
}
