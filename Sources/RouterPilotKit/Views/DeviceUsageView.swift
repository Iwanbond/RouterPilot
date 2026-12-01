import SwiftUI
import Charts

/// Usage periods matching `UsageChart` in `ChartsView.swift`.
private enum DeviceUsagePeriod: Int, CaseIterable, Identifiable {
    case sevenDays = 0
    case thirtyDays = 1
    case monthly = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .sevenDays: return L("7 дней")
        case .thirtyDays: return L("30 дней")
        case .monthly: return L("По месяцам")
        }
    }

    var windowDays: Int? {
        switch self {
        case .sevenDays: return 7
        case .thirtyDays: return 30
        case .monthly: return nil
        }
    }

    var isMonthly: Bool { self == .monthly }
}

private enum DeviceUsageSlide {
    static let gap: CGFloat = 20
    static let space = "deviceUsagePages"
}

private struct DeviceUsageScrollEdge: Equatable {
    var canOlder = false
    var canNewer = false
}

private struct DeviceUsageScrollEdgeKey: PreferenceKey {
    static var defaultValue: [Int: DeviceUsageScrollEdge] = [:]
    static func reduce(value: inout [Int: DeviceUsageScrollEdge], nextValue: () -> [Int: DeviceUsageScrollEdge]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct DeviceUsageHeightKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Interactive per-device consumption chart matching `UsageChart` on the Load & Usage screen (#53).
struct DeviceUsageView: View {
    @Environment(RouterService.self) private var service
    let device: LANDevice

    @State private var selectedIndex = 0
    @State private var visualPage: CGFloat = 0
    @State private var dragOffset: CGFloat = 0
    @State private var dragAxis: DragAxis?
    @State private var cardHeights: [Int: CGFloat] = [:]
    @State private var isReloading = false
    @State private var scrollEdges: [Int: DeviceUsageScrollEdge] = [:]
    @State private var loadedAt: Date?
    @State private var barHold = DeviceUsageBarHold()

    private enum DragAxis { case horizontal, vertical }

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

    private var rangeBinding: Binding<Int> {
        Binding(
            get: { selectedIndex },
            set: { newValue in
                let target = min(max(0, newValue), DeviceUsagePeriod.allCases.count - 1)
                guard target != selectedIndex else { return }
                selectedIndex = target
                withAnimation(.interpolatingSpring(stiffness: 320, damping: 36)) {
                    visualPage = CGFloat(target)
                }
            }
        )
    }

    init(device: LANDevice) {
        self.device = device
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("", selection: rangeBinding) {
                    ForEach(DeviceUsagePeriod.allCases) { period in
                        Text(period.label).tag(period.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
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

    private var cardPager: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let bleed = w / 2
            let travel = w + DeviceUsageSlide.gap
            let visual = max(0, min(CGFloat(DeviceUsagePeriod.allCases.count - 1), visualPage - dragOffset / max(1, travel)))
            let heightIndex = min(DeviceUsagePeriod.allCases.count - 1, max(0, Int(visual.rounded())))
            let measuredHeight = interpolatedHeight(visual: visual) ?? cardHeights[heightIndex]

            ZStack(alignment: .topLeading) {
                ForEach(DeviceUsagePeriod.allCases) { period in
                    let index = period.rawValue
                    DeviceUsagePeriodCard(
                        period: period,
                        usage: currentUsage,
                        failureMessage: failureMessage,
                        loadedAt: loadedAt,
                        isRefreshing: isReloading && currentUsage == nil,
                        scrolls: true,
                        hold: barHold,
                        onRetry: { Task { await reloadUsage() } }
                    )
                    .equatable()
                    .background {
                        GeometryReader { cardGeo in
                            Color.clear.preference(key: DeviceUsageHeightKey.self, value: [index: cardGeo.size.height])
                        }
                    }
                    .modifier(DeviceUsageScreenEdgeSlide(
                        pageWidth: w,
                        bleed: bleed,
                        offset: (CGFloat(index) - visualPage) * travel + dragOffset
                    ))
                }
            }
            .frame(width: w, height: measuredHeight, alignment: .topLeading)
            .contentShape(Rectangle())
            .coordinateSpace(name: DeviceUsageSlide.space)
            .gesture(pagerGesture(travel: travel))
            .onPreferenceChange(DeviceUsageHeightKey.self) { cardHeights = $0 }
            .onPreferenceChange(DeviceUsageScrollEdgeKey.self) { scrollEdges = $0 }
        }
        .frame(height: currentHeight)
    }

    private var currentHeight: CGFloat? {
        let lower = Int(visualPage.rounded(.down))
        let upper = min(DeviceUsagePeriod.allCases.count - 1, lower + 1)
        guard let start = cardHeights[lower] else { return nil }
        let end = cardHeights[upper] ?? start
        let frac = visualPage - CGFloat(lower)
        return start + (end - start) * frac
    }

    private func interpolatedHeight(visual: CGFloat) -> CGFloat? {
        let lower = Int(visual.rounded(.down))
        let upper = min(DeviceUsagePeriod.allCases.count - 1, lower + 1)
        guard let start = cardHeights[lower] else { return nil }
        let end = cardHeights[upper] ?? start
        let frac = visual - CGFloat(lower)
        return start + (end - start) * frac
    }

    private func pagerGesture(travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named(DeviceUsageSlide.space))
            .onChanged { value in
                guard !barHold.contains(selectedIndex) else { return }
                if dragAxis == nil {
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    dragAxis = dx > dy ? .horizontal : .vertical
                }
                guard dragAxis == .horizontal else { return }
                let dx = value.translation.width
                let edge = scrollEdges[selectedIndex] ?? DeviceUsageScrollEdge()
                if dx > 0, edge.canOlder { return }
                if dx < 0, edge.canNewer { return }

                let raw = dx
                let lastIndex = DeviceUsagePeriod.allCases.count - 1
                if (selectedIndex == 0 && raw > 0) || (selectedIndex == lastIndex && raw < 0) {
                    dragOffset = raw * 0.25
                } else {
                    dragOffset = raw
                }
            }
            .onEnded { value in
                defer {
                    dragAxis = nil
                }
                guard dragAxis == .horizontal else {
                    withAnimation(.interpolatingSpring(stiffness: 320, damping: 36)) {
                        dragOffset = 0
                    }
                    return
                }
                let raw = dragOffset
                let predicted = value.predictedEndTranslation.width - value.translation.width
                var target = selectedIndex
                if raw < -travel * 0.28 || predicted < -180 {
                    target = min(DeviceUsagePeriod.allCases.count - 1, selectedIndex + 1)
                } else if raw > travel * 0.28 || predicted > 180 {
                    target = max(0, selectedIndex - 1)
                }
                selectedIndex = target
                withAnimation(.interpolatingSpring(stiffness: 320, damping: 36)) {
                    visualPage = CGFloat(target)
                    dragOffset = 0
                }
            }
    }
}

@MainActor
private final class DeviceUsageBarHold {
    private var pages: Set<Int> = []
    func set(_ index: Int, held: Bool) {
        if held { pages.insert(index) } else { pages.remove(index) }
    }
    func contains(_ index: Int) -> Bool { pages.contains(index) }
}

private struct DeviceUsagePeriodCard: View, Equatable {
    let period: DeviceUsagePeriod
    let usage: ClientUsageResponse?
    let failureMessage: String?
    let loadedAt: Date?
    let isRefreshing: Bool
    let scrolls: Bool
    let hold: DeviceUsageBarHold
    let onRetry: () -> Void

    @State private var selectedDate: Date?
    @State private var scrollPosition: Date = Date()

    static func == (lhs: DeviceUsagePeriodCard, rhs: DeviceUsagePeriodCard) -> Bool {
        lhs.period == rhs.period
            && lhs.usage == rhs.usage
            && lhs.failureMessage == rhs.failureMessage
            && lhs.loadedAt == rhs.loadedAt
            && lhs.isRefreshing == rhs.isRefreshing
            && lhs.scrolls == rhs.scrolls
    }

    private struct BarRow: Identifiable {
        let id: String
        let date: Date
        let kind: String
        let bytes: Int
    }

    private struct DayPick: Equatable {
        let date: Date
        let rx: Int
        let tx: Int
        var sum: Int { rx + tx }
        let title: String
    }

    var body: some View {
        Card(
            title: L("Расход трафика"),
            trailing: loadedAt.map { L("обновлено \($0.formatted(date: .omitted, time: .shortened))") }
        ) {
            if let failureMessage, usage == nil {
                VStack(alignment: .leading, spacing: 10) {
                    Label(failureMessage, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button(L("Повторить"), action: onRetry)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .leading)
            } else if !isRefreshing, let u = usage {
                let items = period.isMonthly
                    ? DeviceUsageSeries.monthlyItems(from: u)
                    : DeviceUsageSeries.dailyItems(from: u, limit: period.windowDays == 7 ? 31 : 31)
                let sliceItems = period.isMonthly
                    ? items
                    : Array(items.suffix(period.windowDays ?? items.count))
                let rows = buildRows(items)
                let pick = selectedPick(from: items)
                let periodTotals = totalsPair(sliceItems)
                let shownRx = pick?.rx ?? periodTotals.rx
                let shownTx = pick?.tx ?? periodTotals.tx

                totalsHeader(rx: shownRx, tx: shownTx)
                    .background {
                        if scrolls {
                            Color.clear.preference(
                                key: DeviceUsageScrollEdgeKey.self,
                                value: [period.rawValue: scrollEdge(items: items)]
                            )
                        }
                    }
                    .onAppear {
                        if scrolls { syncScrollPosition(items) }
                    }
                    .onChange(of: items.last?.date) { _, _ in
                        if scrolls { syncScrollPosition(items) }
                    }

                if rows.isEmpty {
                    Text(L("Нет данных расхода за этот период."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 180)
                } else {
                    usageBars(rows, items: items, pick: pick)
                }

                if u.partial == true {
                    Text(u.wired == true
                         ? L("Проводное подключение: учтён трафик текущей сессии на br-lan.")
                         : L("Данные за часть дня ещё собираются роутером."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                skeletonHeader
                UsageBarChartSkeleton(height: 180, immediate: isRefreshing)
                    .accessibilityLabel(L("Загружаю статистику…"))
            }
        }
    }

    private func totalsPair(_ items: [DeviceUsageSeries.PeriodItem]) -> (rx: Int, tx: Int) {
        items.reduce((0, 0)) { ($0.0 + $1.rxBytes, $0.1 + $1.txBytes) }
    }

    private func totalsHeader(rx: Int, tx: Int) -> some View {
        HStack(alignment: .top, spacing: 14) {
            totalColumn(L("Приём"), arrow: "↓", text: Format.bytes(rx), color: .green)
            totalColumn(L("Отдача"), arrow: "↑", text: Format.bytes(tx), color: .blue)
            totalColumn(L("Всего"), arrow: nil, text: Format.bytes(rx + tx), color: .secondary)
            Spacer(minLength: 0)
        }
    }

    private func totalColumn(_ title: String, arrow: String?, text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let arrow {
                    Text(arrow)
                        .foregroundStyle(color)
                }
                Text(text)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.numericText())
            }
            .font(.callout)
            .animation(.easeInOut(duration: 0.25), value: text)
        }
    }

    private var skeletonHeader: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(Color.green).frame(width: 8, height: 8)
                    Text(L("Приём")).font(.callout)
                }
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)).frame(width: 64, height: 12)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(Color.blue).frame(width: 8, height: 8)
                    Text(L("Отдача")).font(.callout)
                }
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)).frame(width: 64, height: 12)
            }
            Spacer()
        }
        .accessibilityHidden(true)
    }

    private func buildRows(_ items: [DeviceUsageSeries.PeriodItem]) -> [BarRow] {
        var rows: [BarRow] = []
        rows.reserveCapacity(items.count * 2)
        for item in items {
            let stamp = item.date.timeIntervalSince1970
            rows.append(BarRow(id: "\(stamp)-rx", date: item.date, kind: L("Приём"), bytes: item.rxBytes))
            rows.append(BarRow(id: "\(stamp)-tx", date: item.date, kind: L("Отдача"), bytes: item.txBytes))
        }
        return rows
    }

    private func selectedPick(from items: [DeviceUsageSeries.PeriodItem]) -> DayPick? {
        guard let selectedDate, !items.isEmpty else { return nil }
        let nearest = items.min {
            abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate))
        }
        guard let nearest else { return nil }
        let title = period.isMonthly
            ? nearest.date.formatted(.dateTime.month(.abbreviated).year())
            : nearest.date.formatted(.dateTime.day().month(.abbreviated))
        return DayPick(date: nearest.date, rx: nearest.rxBytes, tx: nearest.txBytes, title: title)
    }

    private func syncScrollPosition(_ items: [DeviceUsageSeries.PeriodItem]) {
        guard let days = period.windowDays, let last = items.last?.date, let first = items.first?.date else { return }
        let target = Calendar.current.date(byAdding: .day, value: -(days - 1), to: last) ?? first
        scrollPosition = max(first, target)
    }

    private func scrollEdge(items: [DeviceUsageSeries.PeriodItem]) -> DeviceUsageScrollEdge {
        guard let days = period.windowDays, items.count > days,
              let first = items.first?.date, let last = items.last?.date else {
            return DeviceUsageScrollEdge()
        }
        let maxStart = Calendar.current.date(byAdding: .day, value: -(days - 1), to: last) ?? last
        return DeviceUsageScrollEdge(
            canOlder: scrollPosition > first.addingTimeInterval(43_200),
            canNewer: scrollPosition < maxStart.addingTimeInterval(-43_200)
        )
    }

    private func usageBars(_ rows: [BarRow], items: [DeviceUsageSeries.PeriodItem], pick: DayPick?) -> some View {
        let spanDays = max(1, (period.windowDays ?? items.count))
        let axisDesired = spanDays <= 7 ? 7 : 6

        return Chart(rows) { row in
            BarMark(
                x: .value(L("Дата"), row.date, unit: period.isMonthly ? .month : .day),
                y: .value(L("Байты"), row.bytes)
            )
            .position(by: .value(L("Направление"), row.kind))
            .foregroundStyle(by: .value(L("Направление"), row.kind))
            .cornerRadius(4)
            .opacity(pick == nil || pick?.date == row.date ? 1 : 0.28)
        }
        .chartForegroundStyleScale([
            L("Приём"): Color.green,
            L("Отдача"): Color.blue,
        ])
        .chartLegend(.hidden)
        .modifier(DeviceUsageScroll(days: items.count > (period.windowDays ?? Int.max) ? period.windowDays : nil, position: $scrollPosition))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: axisDesired)) { value in
                AxisValueLabel {
                    if let d = value.as(Date.self) {
                        if period.isMonthly {
                            Text(d.formatted(.dateTime.month(.abbreviated)))
                                .font(.caption2)
                        } else if period.windowDays == 7 {
                            Text(d.formatted(.dateTime.day().month(.abbreviated)))
                                .font(.caption2)
                        } else {
                            Text(d.formatted(.dateTime.day()))
                                .font(.caption2)
                        }
                    }
                }
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.06))
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisValueLabel {
                    if let v = value.as(Int.self) {
                        Text(Format.bytes(v)).font(.caption2)
                    }
                }
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.06))
            }
        }
        .chartXSelection(value: $selectedDate)
        .sensoryFeedback(.selection, trigger: pick?.date)
        .onChange(of: selectedDate) { _, newValue in
            hold.set(period.rawValue, held: newValue != nil)
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let pick {
                    selectionBadge(pick, proxy: proxy, geometry: geometry)
                }
            }
        }
        .frame(height: 180)
    }

    @ViewBuilder
    private func selectionBadge(_ pick: DayPick, proxy: ChartProxy, geometry: GeometryProxy) -> some View {
        if let plotAnchor = proxy.plotFrame {
            let plot = geometry[plotAnchor]
            if let xInPlot = proxy.position(forX: pick.date) {
                let top = max(pick.rx, pick.tx)
                let yInPlot = proxy.position(forY: top) ?? plot.height
                let x = min(max(plot.minX + 48, plot.origin.x + xInPlot), plot.maxX - 48)
                let y = max(20, plot.origin.y + yInPlot - 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pick.title)
                        .font(.caption2.weight(.semibold))
                    HStack(spacing: 6) {
                        Text("↓ \(Format.bytes(pick.rx))").foregroundStyle(.green)
                        Text("↑ \(Format.bytes(pick.tx))").foregroundStyle(.blue)
                    }
                    .font(.caption2.monospacedDigit())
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
                .position(x: x, y: y)
                .allowsHitTesting(false)
            }
        }
    }
}

private struct DeviceUsageScroll: ViewModifier {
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

private struct DeviceUsageScreenEdgeSlide: ViewModifier {
    var pageWidth: CGFloat
    var bleed: CGFloat
    var offset: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .frame(width: pageWidth, alignment: .topLeading)
            .padding(.horizontal, bleed)
            .clipShape(DeviceUsageHorizontalClipShape())
            .padding(.horizontal, -bleed)
    }
}

private struct DeviceUsageHorizontalClipShape: Shape {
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
