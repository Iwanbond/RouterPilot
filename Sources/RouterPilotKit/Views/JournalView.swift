import SwiftUI

struct JournalView: View {
    @Environment(RouterService.self) private var service
    @State private var tab = 0
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if service.capabilities?.watchdog == .available {
                    Picker("", selection: $tab) {
                        Text("Сторож на роутере").tag(0)
                        Text("Команды приложения").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 360)
                } else {
                    Text("Команды приложения").font(.headline)
                }
                Spacer(minLength: 8)
                if tab == 0, service.capabilities?.watchdog == .available {
                    Button {
                        Task { await service.restartWatchdog() }
                    } label: {
                        Label("Перезапустить сторож", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .labelStyle(AdaptiveLabelStyle())
                    .disabled(service.connection != .connected || service.isBusy)
                } else {
                    Button {
                        service.activity.removeAll()
                    } label: {
                        Label("Очистить", systemImage: "trash")
                    }
                    .labelStyle(AdaptiveLabelStyle())
                    .disabled(service.activity.isEmpty)
                }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)

            if tab == 0, service.capabilities?.watchdog == .available { watchdogJournal } else { activityLog }
        }
        .task {
            if service.connection == .connected, service.capabilities?.watchdog == .available {
                await service.loadJournal()
                loaded = true
            }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, !loaded, service.capabilities?.watchdog == .available {
                Task { await service.loadJournal(); loaded = true }
            }
        }
    }

    #if os(iOS)
    private static let systemPlace = "Роутер → Система"
    #else
    private static let systemPlace = "Система"
    #endif

    // MARK: Watchdog journal (from the router)

    private var watchdogJournal: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Журнал программы-сторожа на роутере (не режим «Автоматически»). Время по часам роутера (пояс — в «\(Self.systemPlace)»). Переключения туннелей пишутся сразу, «heartbeat» раз в 15 минут.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 20)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            Text(line)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(color(for: line))
                                .textSelection(.enabled)
                                .id(i)
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 20)
                }
                .onChange(of: lines.count) { _, n in
                    if n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
                }
            }
        }
        .overlay {
            if service.journal.isEmpty, loaded {
                ContentUnavailableView("Журнал пуст", systemImage: "list.bullet.rectangle")
            }
        }
    }

    private var lines: [String] {
        service.journal.split(whereSeparator: \.isNewline).map(String.init)
    }

    private func color(for line: String) -> Color {
        if line.contains("switched to wan") || line.contains("both tunnels down") { return .red }
        if line.contains("switched to awg1") || line.contains("lost Russian") || line.contains("manual mode") { return .orange }
        if line.contains("switched to awg0") || line.contains("reach Russian resources again") { return .green }
        if line.contains("heartbeat") { return .secondary }
        return .primary
    }

    // MARK: Activity log (this app)

    private var activityLog: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Что приложение отправляло на роутер и чем это закончилось. Если кнопка «не сработала» — здесь видно, дошла ли команда и что ответил роутер.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 20)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(service.activity) { e in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(e.time.formatted(date: .omitted, time: .standard))
                                    .font(.system(.callout, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Image(systemName: icon(e.kind))
                                    .foregroundStyle(tint(e.kind))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(e.title)
                                    if !e.detail.isEmpty {
                                        Text(e.detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                            .id(e.id)
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 20)
                }
                .onChange(of: service.activity.count) { _, _ in
                    if let last = service.activity.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .overlay {
            if service.activity.isEmpty {
                ContentUnavailableView("Пока ничего не отправлялось", systemImage: "paperplane")
            }
        }
    }

    private func icon(_ k: ActivityEntry.Kind) -> String {
        switch k {
        case .ok: return "checkmark.circle.fill"
        case .fail: return "xmark.octagon.fill"
        case .info: return "info.circle"
        }
    }

    private func tint(_ k: ActivityEntry.Kind) -> Color {
        switch k {
        case .ok: return .green
        case .fail: return .red
        case .info: return .secondary
        }
    }
}
