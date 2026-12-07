import WidgetKit
import SwiftUI
import RouterPilotKit

struct RouterPilotStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: StatusTimelineProvider()) { entry in
            StatusWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName(L("Статус Wi‑Fi роутера"))
        .description(L("Модель, VPN и страна, устройства в сети."))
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
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct StatusWidgetView: View {
    var entry: StatusEntry

    var body: some View {
        let s = entry.snapshot
        HStack(alignment: .center, spacing: 12) {
            art
                .frame(width: 84, height: 72)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(s.model.isEmpty ? L("Wi‑Fi Роутер") : s.model)
                    .font(.headline)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .privacySensitive()
                }
                Text("\(s.vpnHeadline) · \(s.country)")
                    .font(.subheadline)
                    .lineLimit(2)
                    .privacySensitive()
                Text(onlineLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .privacySensitive()
                if let busy = s.busyWiFi, !busy.isEmpty {
                    Text(busy)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .privacySensitive()
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder private var art: some View {
        if showsRouterPhoto {
            Image("RouterAX6000")
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "wifi.router")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var showsRouterPhoto: Bool {
        let model = entry.snapshot.model.lowercased()
        return model.contains("ax6000") && !model.contains("redmi")
    }

    private var subtitle: String {
        let s = entry.snapshot
        let host = s.firmware.hasPrefix(s.hostname) || s.hostname.isEmpty ? "" : s.hostname
        return [host, s.firmware].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var onlineLine: String {
        var line = L("в сети \(entry.snapshot.onlineText)")
        if entry.snapshot.fromCache { line += " · " + L("из кэша") }
        if entry.snapshot.updatedAt > .distantPast {
            line += " · " + entry.snapshot.updatedAt.formatted(date: .omitted, time: .shortened)
        }
        return line
    }

    private var accessibilityText: String {
        let s = entry.snapshot
        var parts = [s.model, subtitle, s.vpnHeadline, s.country, onlineLine]
        if let busy = s.busyWiFi, !busy.isEmpty { parts.append(busy) }
        return parts.filter { !$0.isEmpty }.joined(separator: ". ")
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
