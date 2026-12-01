import SwiftUI
import Charts

/// Per-device consumption card copied 1:1 from `UsageChart` / `UsagePeriodCard` in `ChartsView.swift`
/// (layout, green/orange series colors, swipe/scroll physics, spring transitions, scrub badge, and skeleton),
/// with an interactive direction dropdown menu (Download & Upload / Download / Upload) (#53).
struct DeviceUsageView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    let device: LANDevice

    @State private var pickerPage = 0
    @State private var page: CGFloat = 0
    @State private var drag: CGFloat = 0
    @State private var heightIndex = 0
    @State private var pageWidth: CGFloat = 0
    @State private var settleID = 0
    @State private var dragOrigin = 0
    @State private var dragDecided = false
    @State private var dragPages = false
    @State private var dragScrubbing = false
    @State private var scrollEdges: [Int: UsageScrollEdge] = [:]
    @State private var chartTops: [Int: CGFloat] = [:]
    @State private var barHold = UsageBarHold()
    @State private var isReloading = false
    @State private var loadedAt: Date?
    @State private var direction: DeviceUsageDirection = .both

    private var loadState: RouterService.ClientUsageLoadState? {
        service.clientUsageState(for: device)
    }

    private var currentUsage: ClientUsageResponse? {
        if case .loaded(let u) = loadState { return u }
        return service.clientUsage(for: device)
    }

    private var failureMessage: String? {
        if case .failed(let msg) = loadState, currentUsage == nil { return msg }
        return nil
    }

    private var cardRevision: DeviceUsageCardRevision {
        DeviceUsageCardRevision(
            usage: currentUsage,
            failureMessage: failureMessage,
            loadedAt: loadedAt,
            direction: direction,
            isRefreshing: isReloading && currentUsage == nil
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

    init(device: LANDevice) {
        self.device = device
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
                Spacer(minLength: 8)
                Button {
                    Task { await reloadUsage() }
                } label: {
                    Label(L("Обновить"), systemImage: "arrow.clockwise")
                }
                .labelStyle(AdaptiveLabelStyle())
                .disabled(service.connection != .connected || isReloading)
            }
            cardPager
        }
        .task(id: "\(device.id)|\(service.connection == .connected)|\(service.host)") {
            guard service.connection == .connected else { return }
            await reloadUsage()
        }
    }

    private func reloadUsage() async {
        guard !isReloading else { return }
        isReloading = true
        defer { isReloading = false }
        await service.loadClientUsage(for: device)
        if case .loaded = service.clientUsageState(for: device) {
            loadedAt = Date()
        }
    }

    /// Mirrors `UsageChart.cardPager` in `ChartsView.swift`.
    private var cardPager: some View {
        DeviceUsagePeriodCard(
            index: heightIndex,
            scrolls: false,
            revision: cardRevision,
            hold: barHold,
            direction: $direction,
            onRetry: { Task { await reloadUsage() } }
        )
        .equatable()
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay(alignment: .topLeading) {
            if pageWidth > 1 {
                let travel = pageWidth + UsageCardSlide.gap
                HStack(alignment: .top, spacing: UsageCardSlide.gap) {
                    ForEach(0..<3, id: \.self) { index in
                        DeviceUsagePeriodCard(
                            index: index,
                            scrolls: true,
                            revision: cardRevision,
                            hold: barHold,
                            direction: $direction,
                            onRetry: { Task { await reloadUsage() } }
                        )
                        .equatable()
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
                    drag = resisted(dx)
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

private struct DeviceUsageCardRevision: Equatable {
    var usage: ClientUsageResponse?
    var failureMessage: String?
    var loadedAt: Date?
    var direction: DeviceUsageDirection
    var isRefreshing: Bool
}

private struct DeviceUsagePeriodCard: View, Equatable {
    let index: Int
    let scrolls: Bool
    let revision: DeviceUsageCardRevision
    let hold: UsageBarHold
    @Binding var direction: DeviceUsageDirection
    let onRetry: () -> Void

    static func == (lhs: DeviceUsagePeriodCard, rhs: DeviceUsagePeriodCard) -> Bool {
        lhs.index == rhs.index && lhs.scrolls == rhs.scrolls && lhs.revision == rhs.revision
    }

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
        Card(
            title: L("Потребление"),
            trailing: revision.loadedAt.map { L("обновлено \($0.formatted(date: .omitted, time: .shortened))") }
        ) {
            if let failureMessage = revision.failureMessage, revision.usage == nil {
                VStack(alignment: .leading, spacing: 10) {
                    Label(failureMessage, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button(L("Повторить"), action: onRetry)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, minHeight: 180, alignment: .leading)
            } else if !revision.isRefreshing, let u = revision.usage {
                let items = selection.byMonth
                    ? Array(DeviceUsageSeries.monthlyItems(from: u).suffix(selection.seriesLimit))
                    : DeviceUsageSeries.dailyItems(from: u, limit: selection.seriesLimit)
                let summarySlice = Array(items.suffix(selection.totalLimit))
                let rows = DeviceUsageSeries.columns(from: items, direction: revision.direction)
                let pick = rows.isEmpty ? nil : selectedPick(from: items, monthly: selection.byMonth)

                HStack(alignment: .top, spacing: 8) {
                    totals(summarySlice, pick: pick)
                    Spacer(minLength: 4)
                    directionMenu
                }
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
                    Text(L("Учёт только начался — данные появятся в течение часа."))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 180)
                } else {
                    usageBars(rows, pick: pick, scrolls: scrolls)
                }

                if u.partial == true {
                    Text(u.wired == true
                         ? L("Проводное подключение: учтён трафик текущей сессии на br-lan.")
                         : L("Данные за часть дня ещё собираются роутером."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    placeholderTotals(immediate: revision.isRefreshing)
                    Spacer(minLength: 4)
                    directionMenu
                }
                UsageBarChartSkeleton(height: 180, immediate: revision.isRefreshing)
                    .accessibilityLabel(L("Загружаю статистику…"))
            }
        }
    }

    private var directionMenu: some View {
        Menu {
            Picker(L("Направление"), selection: $direction) {
                ForEach(DeviceUsageDirection.allCases) { dir in
                    Text(dir.title).tag(dir)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(direction.shortTitle)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.08), in: Capsule())
        }
    }

    private func syncScrollPosition(_ items: [DeviceUsageSeries.PeriodItem]) {
        guard let visibleDays = period.visibleDays, let first = items.first?.date, let last = items.last?.date else { return }
        let target = Calendar.current.date(byAdding: .day, value: 1 - visibleDays, to: last) ?? last
        scrollDate = max(first, target)
    }

    private func scrollEdge(items: [DeviceUsageSeries.PeriodItem]) -> UsageScrollEdge {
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
    private func usageBars(_ rows: [DeviceUsageSeries.BarColumn], pick: DayPick?, scrolls: Bool) -> some View {
        let selection = period
        let monthly = selection.byMonth
        let unit: Calendar.Component = monthly ? .month : .day
        let peak = rows.map(\.bytes).max() ?? 1
        let chart = Chart(rows, id: \.id) { r in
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
        .chartForegroundStyleScale([
            L("Приём"): Color.green.opacity(0.8),
            L("Отдача"): Color.orange.opacity(0.75),
        ])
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
            if revision.direction == .both && (p.rx > 0 || p.tx > 0) {
                HStack(spacing: 4) {
                    if p.rx > 0 {
                        Text(Format.bytes(p.rx))
                            .foregroundStyle(Color.green)
                    }
                    if p.rx > 0 && p.tx > 0 {
                        Text("+")
                            .foregroundStyle(Color.secondary)
                    }
                    if p.tx > 0 {
                        Text(Format.bytes(p.tx))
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

    @ViewBuilder
    private func selectionBadge(_ pick: DayPick, proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        if let plotAnchor = proxy.plotFrame {
            let plot = geometry[plotAnchor]
            if let xInPlot = proxy.position(forX: pick.date) {
                let top: Int = {
                    switch revision.direction {
                    case .both: return max(pick.rx, pick.tx)
                    case .download: return pick.rx
                    case .upload: return pick.tx
                    }
                }()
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

    private struct DayPick {
        let date: Date
        let rx: Int
        let tx: Int
        let sum: Int
    }

    private func selectedPick(from items: [DeviceUsageSeries.PeriodItem], monthly: Bool) -> DayPick? {
        guard let sel = selectedDate else { return nil }
        let unit: Calendar.Component = monthly ? .month : .day
        guard let item = items.first(where: { Calendar.current.isDate($0.date, equalTo: sel, toGranularity: unit) }) else {
            return nil
        }
        let dir = revision.direction
        let rx = dir.showsDownload ? item.rxBytes : 0
        let tx = dir.showsUpload ? item.txBytes : 0
        return DayPick(date: item.date, rx: rx, tx: tx, sum: rx + tx)
    }

    private func placeholderTotals(immediate: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if revision.direction.showsDownload {
                skeletonColumn(L("Приём"), .green, immediate: immediate)
            }
            if revision.direction.showsUpload {
                skeletonColumn(L("Отдача"), .orange, immediate: immediate)
            }
            if revision.direction == .both {
                skeletonColumn(L("Всего"), .secondary, immediate: immediate)
            }
        }
    }

    private func skeletonColumn(_ title: String, _ color: Color, immediate: Bool = false) -> some View {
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
        }
    }

    private func totals(_ slice: [DeviceUsageSeries.PeriodItem], pick: DayPick? = nil) -> some View {
        let periodRx = slice.reduce(0) { $0 + $1.rxBytes }
        let periodTx = slice.reduce(0) { $0 + $1.txBytes }
        let shownRx = pick?.rx ?? periodRx
        let shownTx = pick?.tx ?? periodTx
        let shownTotal = pick?.sum ?? (periodRx + periodTx)
        let dir = revision.direction

        return HStack(alignment: .top, spacing: 12) {
            if dir.showsDownload {
                total(L("Приём"), bytes: shownRx, .green)
            }
            if dir.showsUpload {
                total(L("Отдача"), bytes: shownTx, .orange)
            }
            if dir == .both {
                total(L("Всего"), bytes: shownTotal, .secondary)
            }
        }
    }

    private func total(_ title: String, bytes: Int, _ color: Color) -> some View {
        let formatted = Format.bytes(bytes)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text(formatted)
                .font(.callout)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(Color.primary)
                .contentTransition(.numericText())
                .animation(.easeInOut(duration: 0.25), value: formatted)
        }
    }
}
