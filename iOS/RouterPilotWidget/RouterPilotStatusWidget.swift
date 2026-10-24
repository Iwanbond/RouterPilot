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
        .description("Роутер, VPN, устройства и скорость трафика.")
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                RouterPicture(model: s.routerModel)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.routerModel?.isEmpty == false ? s.routerModel! : (s.hostname.isEmpty ? "Роутер" : s.hostname))
                        .font(.headline).lineLimit(1)
                    Text(s.firmware?.isEmpty == false ? s.firmware! : s.hostname)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 5) {
                Image(systemName: vpnIcon).foregroundStyle(vpnTint)
                Text(s.vpnHeadline).fontWeight(.medium)
                if let country = s.exitCountry { Text("· \(country)") }
            }
            .font(.subheadline)
            .lineLimit(1)
            Text(s.vpnPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 12) {
                Label(s.downText, systemImage: "arrow.down")
                Label(s.upText, systemImage: "arrow.up")
                if let count = s.connectedDevices {
                    Label("\(count)", systemImage: "laptopcomputer.and.iphone")
                }
            }
            .font(.caption.monospacedDigit().weight(.medium))
            .labelStyle(.titleAndIcon)

            Text(s.protectionLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let busiest = s.busiestDevice, !busiest.isEmpty {
                Text("Активнее всех: \(busiest)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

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
        let devices = s.connectedDevices.map { " Устройств в сети: \($0)." } ?? ""
        let busiest = s.busiestDevice.map { " Активнее всех: \($0)." } ?? ""
        return "\(s.vpnHeadline). \(s.vpnPath). Приём \(s.downText), отдача \(s.upText).\(devices)\(busiest) \(s.protectionLine)"
    }
}

/// Product photo when this model has one, otherwise a small router drawing.
private struct RouterPicture: View {
    let model: String?

    var body: some View {
        Group {
            if let model, let image = RouterArt.image(for: model) {
                image.resizable().scaledToFit()
            } else {
                RouterOutline()
            }
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }
}

private struct RouterOutline: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(0.16))
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.accentColor, lineWidth: 1.4)
            VStack(spacing: 4) {
                HStack(spacing: 10) {
                    Capsule().frame(width: 2, height: 7)
                    Capsule().frame(width: 2, height: 7)
                }
                .offset(y: -4)
                HStack(spacing: 3) {
                    Circle().frame(width: 3.5, height: 3.5)
                    Circle().frame(width: 3.5, height: 3.5)
                    Circle().frame(width: 3.5, height: 3.5)
                }
            }
            .foregroundStyle(Color.accentColor)
        }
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
