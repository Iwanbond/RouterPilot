import SwiftUI

/// Live charts and long-term traffic accounting.
struct TrafficView: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        ScrollView {
            if service.connection == .connected || !service.rates.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    #if os(macOS)
                    SpeedChart()
                    #endif
                    LoadChart()
                    UsageChart()
                }
                .pagePadding()
            } else {
                PagePlaceholder(icon: "chart.xyaxis.line")
            }
        }
    }
}
