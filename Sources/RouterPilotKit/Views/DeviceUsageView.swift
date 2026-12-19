import SwiftUI
import Charts

/// Per-device consumption card powered by the shared `UsagePagerChart`, isolated from
/// live `service.devices` polls by depending only on `(deviceID, mac)` and usage state.
struct DeviceUsageView: View, Equatable {
    let deviceID: String
    let mac: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.deviceID == rhs.deviceID && lhs.mac == rhs.mac
    }

    @Environment(RouterService.self) private var service
    @Environment(\.appDesignTheme) private var theme
    @State private var isReloading = false
    @State private var loadedAt: Date?
    @State private var hasExplicitRefresh = false
    @State private var refreshError: String?
    @State private var direction: DeviceUsageDirection = .both

    init(deviceID: String, mac: String) {
        self.deviceID = deviceID
        self.mac = mac
    }

    init(device: LANDevice) {
        self.deviceID = device.id
        self.mac = device.mac
    }

    private var loadState: RouterService.ClientUsageLoadState? {
        service.clientUsageState(deviceID: deviceID, mac: mac)
    }

    private var currentUsage: ClientUsageResponse? {
        if case .loaded(let u) = loadState { return u }
        return service.clientUsage(deviceID: deviceID, mac: mac)
    }

    private var failureMessage: String? {
        if case .failed(let msg) = loadState, currentUsage == nil { return msg }
        return nil
    }

    var body: some View {
        UsagePagerChart(
            pages: (0..<3).map { buildPageData(index: $0) },
            refreshDisabled: service.connection != .connected || isReloading,
            isRefreshing: isReloading,
            onRefresh: { Task { await reloadUsage(forceRefresh: true) } },
            onRetry: { Task { await reloadUsage(forceRefresh: true) } },
            trailingPickerControl: { directionMenu }
        )
        .task(id: "\(deviceID)|\(mac)|\(service.connection == .connected)|\(service.host)") {
            guard service.connection == .connected else { return }
            await reloadUsage(forceRefresh: false)
        }
    }

    private func reloadUsage(forceRefresh: Bool) async {
        guard !isReloading else { return }
        isReloading = true
        defer { isReloading = false }
        await service.loadClientUsage(deviceID: deviceID, mac: mac, forceRefresh: forceRefresh)
        switch service.clientUsageState(deviceID: deviceID, mac: mac) {
        case .loaded(let u):
            loadedAt = u.updated_at.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date()
            if forceRefresh { hasExplicitRefresh = true }
            refreshError = nil
        case .failed(let msg):
            refreshError = msg
        default:
            break
        }
    }

    private var directionMenu: some View {
        Menu {
            LabeledContent(L("Направление"), value: direction.title)
            Picker(L("Направление"), selection: $direction) {
                ForEach(DeviceUsageDirection.allCases) { dir in
                    Text(dir.title).tag(dir)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(direction.shortTitle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                theme.isAmbientGlass ? Color.white.opacity(0.12) : Color.primary.opacity(0.08),
                in: Capsule()
            )
            .overlay {
                if theme.isAmbientGlass {
                    Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5)
                }
            }
        }
        .accessibilityLabel(L("Направление трафика"))
    }

    private func buildPageData(index: Int) -> UsagePagerPageData {
        let selection = UsageRangeSelection(range: index)
        let title = L("Потребление")
        let subtitle = loadedAt.map {
            let formatted = $0.formatted(date: .omitted, time: hasExplicitRefresh ? .standard : .shortened)
            return L("обновлено \(formatted)")
        }

        if let failureMessage {
            return UsagePagerPageData(index: index, cardTitle: title, trailingSubtitle: subtitle, content: .error(message: failureMessage))
        }

        let refreshingEmpty = isReloading && currentUsage == nil
        guard !refreshingEmpty, let u = currentUsage else {
            return UsagePagerPageData(
                index: index,
                cardTitle: title,
                trailingSubtitle: subtitle,
                content: .loading(immediate: refreshingEmpty, skeletonColumns: skeletonColumns)
            )
        }

        let items: [DeviceUsageSeries.PeriodItem] = selection.byMonth
            ? DeviceUsageSeries.monthlyItems(from: u, limit: selection.seriesLimit)
            : DeviceUsageSeries.dailyItems(from: u, limit: selection.seriesLimit)

        if items.isEmpty {
            return UsagePagerPageData(
                index: index,
                cardTitle: title,
                trailingSubtitle: subtitle,
                content: .empty(
                    message: L("Учёт только начался — данные появятся в течение часа."),
                    summaryColumns: summaryColumns(rx: 0, tx: 0)
                )
            )
        }

        let rows = DeviceUsageSeries.columns(from: items, direction: direction, byMonth: selection.byMonth).map {
            UsagePagerBarRow(id: $0.id, date: $0.date, kind: $0.kind, bytes: $0.bytes)
        }
        let slice = Array(items.suffix(selection.totalLimit))
        let rxSum = slice.reduce(0) { $0 + $1.rxBytes }
        let txSum = slice.reduce(0) { $0 + $1.txBytes }
        let periodSummary = summaryColumns(rx: rxSum, tx: txSum)

        let buckets = items.map { item -> UsagePagerBucket in
            let rx = direction.showsDownload ? item.rxBytes : 0
            let tx = direction.showsUpload ? item.txBytes : 0
            let badge = UsagePagerBadge(
                date: item.date,
                sum: item.total(for: direction),
                peakY: max(rx, tx),
                primaryBytes: rx,
                primaryColor: theme.chartPrimaryColor,
                secondaryBytes: tx,
                secondaryColor: theme.chartSecondaryColor,
                showBreakdown: direction == .both && (rx > 0 || tx > 0)
            )
            return UsagePagerBucket(
                date: item.date,
                badge: badge,
                selectionSummary: summaryColumns(rx: rx, tx: tx)
            )
        }

        let xDomain = UsageChartDomain.xDomain(
            first: items.first?.date,
            last: items.last?.date,
            byMonth: selection.byMonth
        )
        let styles = [
            UsagePagerSeriesStyle(label: L("Приём"), color: theme.chartPrimaryBarColor),
            UsagePagerSeriesStyle(label: L("Отдача"), color: theme.chartSecondaryBarColor)
        ]
        let footnote: String?
        if let refreshError {
            footnote = L("Не удалось обновить: \(refreshError)")
        } else if u.partial == true {
            let reasonText = u.accuracyNote ?? ClientTrafficAccuracy.accuracyNote(reason: nil, wired: u.wired)
            let scopeText = u.scopeLabel
            footnote = L("≈ неточно (\(scopeText)): \(reasonText)")
        } else if u.wired == true, (u.rx_total ?? 0) == 0, (u.tx_total ?? 0) == 0 {
            let scopeText = u.scopeLabel
            footnote = L("Проводной порт (\(scopeText)): базовая точка снята, новые данные появятся при передаче трафика.")
        } else if u.scope != nil || u.source != nil {
            footnote = u.scope == "internet" || u.source == "conntrack" || u.source == "CT"
                ? L("Только интернет")
                : L("Весь трафик")
        } else {
            footnote = nil
        }

        return UsagePagerPageData(
            index: index,
            cardTitle: title,
            trailingSubtitle: subtitle,
            content: .loaded(
                rows: rows,
                buckets: buckets,
                xDomain: xDomain,
                seriesStyles: styles,
                periodSummary: periodSummary,
                footnote: footnote
            )
        )
    }

    private var skeletonColumns: [UsagePagerSkeletonColumn] {
        var cols: [UsagePagerSkeletonColumn] = []
        if direction.showsDownload {
            cols.append(UsagePagerSkeletonColumn(id: "rx", title: L("Приём"), color: theme.chartPrimaryColor))
        }
        if direction.showsUpload {
            cols.append(UsagePagerSkeletonColumn(id: "tx", title: L("Отдача"), color: theme.chartSecondaryColor))
        }
        if direction == .both {
            cols.append(UsagePagerSkeletonColumn(id: "total", title: L("Всего"), color: theme.chartTotalColor))
        }
        return cols
    }

    private func summaryColumns(rx: Int, tx: Int) -> [UsagePagerSummaryColumn] {
        var cols: [UsagePagerSummaryColumn] = []
        if direction.showsDownload {
            let col = UsageSummaryFigures.Column(sum: rx)
            cols.append(UsagePagerSummaryColumn(id: "rx", title: L("Приём"), color: theme.chartPrimaryColor, shown: col, held: col))
        }
        if direction.showsUpload {
            let col = UsageSummaryFigures.Column(sum: tx)
            cols.append(UsagePagerSummaryColumn(id: "tx", title: L("Отдача"), color: theme.chartSecondaryColor, shown: col, held: col))
        }
        if direction == .both {
            let col = UsageSummaryFigures.Column(sum: rx + tx)
            cols.append(UsagePagerSummaryColumn(id: "total", title: L("Всего"), color: theme.chartTotalColor, shown: col, held: col))
        }
        return cols
    }
}
