import SwiftUI

struct JournalView: View {
    @Environment(RouterService.self) private var service
    @State private var tab = 0
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text("Команды на роутере").tag(0)
                    Text("Команды приложения").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)
                Spacer(minLength: 8)
                if tab == 0 {
                    Button {
                        Task {
                            await service.clearJournal()
                        }
                    } label: {
                        Label("Очистить", systemImage: "trash")
                    }
                    .labelStyle(AdaptiveLabelStyle())
                    .disabled(service.connection != .connected || service.isBusy || service.journal.isEmpty)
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

            if tab == 0 { cmdlogJournal } else { activityLog }
        }
        .task {
            if service.connection == .connected {
                await service.loadJournal()
                loaded = true
            }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, !loaded { Task { await service.loadJournal(); loaded = true } }
        }
    }

    // MARK: Router command log (from the router)

    private struct LogEntry: Identifiable {
        let id: Int
        let text: String
    }

    private var entries: [LogEntry] {
        lines.enumerated().map { LogEntry(id: $0.offset, text: $0.element) }
    }

    private var cmdlogJournal: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Журнал выполненных команд на роутере (/tmp/pilot-cmdlog). Секретные параметры замаскированы.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 20)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(entries) { entry in
                            Text(entry.text)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(color(for: entry.text))
                                .textSelection(.enabled)
                                .id(entry.id)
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
        if line.contains("failed") || line.contains("error") { return .red }
        if line.contains("warning") { return .orange }
        if line.contains("ok") { return .green }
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
