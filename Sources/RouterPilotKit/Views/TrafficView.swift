import SwiftUI

/// Live charts and long-term traffic accounting.
struct TrafficView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.screenRefresh) private var screenRefresh
    @State private var isRefreshing = false
    @State private var isPullingToRefresh = false

    var body: some View {
        let refreshing = isRefreshing || isPullingToRefresh
        ScrollView {
            if service.connection == .connected || !service.rates.isEmpty {
                // Keep `UsageChart` outside `ThemedGlassContainer` (`GlassEffectContainer`):
                // `GlassEffectContainer` breaks `ScreenEdgeSlide` clipping/offset on the pager (#77).
                VStack(alignment: .leading, spacing: 16) {
                    ThemedGlassContainer(spacing: 16) {
                        VStack(alignment: .leading, spacing: 16) {
                            SpeedChart(isRefreshing: refreshing)
                            LoadChart(isRefreshing: refreshing)
                        }
                    }
                    UsageChart(isRefreshing: refreshing)
                }
                .pagePadding()
            } else {
                PagePlaceholder(icon: "chart.xyaxis.line")
            }
        }
        .onScrollGeometryChange(for: Bool.self) { geo in
            geo.contentOffset.y < -geo.contentInsets.top - 24
        } action: { _, pulling in
            isPullingToRefresh = pulling
        }
        .refreshable {
            await performRefresh()
        }
    }

    @MainActor
    private func performRefresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        if let screenRefresh {
            await screenRefresh()
        } else {
            await service.manualRefresh {
                await Page.traffic.reload(service)
            }
        }
    }
}
