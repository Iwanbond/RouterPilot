import WidgetKit
import SwiftUI
import RouterPilotKit

struct RouterPilotStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: StatusTimelineProvider()) { entry in
            StatusWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Статус роутера")
        .description("VPN, скорость трафика и защита.")
        .supportedFamilies([.systemMedium])
    }
}

struct StatusEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct StatusTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        let snap = context.isPreview ? WidgetSnapshot.placeholder : WidgetSnapshotStore.load()
        completion(StatusEntry(date: Date(), snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let snap = WidgetSnapshotStore.load()
        let entry = StatusEntry(date: Date(), snapshot: snap)
        // App reloads timelines on every stats/status write; this is a backstop
        // so a stale glance refreshes even if the app stayed suspended.
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct StatusWidgetView: View {
    var entry: StatusEntry

    var body: some View {
        let s = entry.snapshot
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: vpnIcon)
                    .foregroundStyle(vpnTint)
                Text(s.vpnHeadline)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !s.hostname.isEmpty {
                    Text(s.hostname)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Text(s.vpnPath)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 16) {
                Label(s.downText, systemImage: "arrow.down")
                Label(s.upText, systemImage: "arrow.up")
            }
            .font(.subheadline.monospacedDigit().weight(.medium))
            .labelStyle(.titleAndIcon)

            Text(s.protectionLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if !s.connected, s.hostname.isEmpty == false || s.vpnHeadline != "Нет данных" {
                Text("Нет связи с роутером")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var vpnIcon: String {
        let s = entry.snapshot
        if s.vpnHeadline.contains("выключен") { return "lock.open" }
        if s.vpnHeadline.contains("не отвечает") { return "exclamationmark.shield" }
        if s.connected || s.vpnHeadline != "Нет данных" { return "lock.shield.fill" }
        return "wifi.router"
    }

    private var vpnTint: Color {
        let s = entry.snapshot
        if s.vpnHeadline.contains("не отвечает") { return .orange }
        if s.vpnHeadline.contains("выключен") { return .secondary }
        if s.connected { return .green }
        return .secondary
    }

    private var accessibilityText: String {
        let s = entry.snapshot
        return "\(s.vpnHeadline). \(s.vpnPath). Приём \(s.downText), отдача \(s.upText). \(s.protectionLine)"
    }
}

#if DEBUG
#Preview(as: .systemMedium) {
    RouterPilotStatusWidget()
} timeline: {
    StatusEntry(date: .now, snapshot: .placeholder)
    StatusEntry(date: .now, snapshot: .empty)
}
#endif
