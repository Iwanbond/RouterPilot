import SwiftUI

struct JournalView: View {
    @Environment(RouterService.self) private var service
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Записи сторожа с роутера. Время роутера — Нью‑Йорк, на 7 часов меньше московского. Переключения и смена состояния туннелей пишутся сразу, «heartbeat» раз в 15 минут.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.top, 14)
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
        .toolbar {
            ToolbarItemGroup {
                Button {
                    Task { await service.loadJournal() }
                } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }
                Button {
                    Task { await service.restartWatchdog() }
                } label: {
                    Label("Перезапустить сторож", systemImage: "arrow.triangle.2.circlepath")
                }
            }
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

    private var lines: [String] {
        service.journal.split(whereSeparator: \.isNewline).map(String.init)
    }

    private func color(for line: String) -> Color {
        if line.contains("switched to wan") || line.contains("both tunnels down") { return .red }
        if line.contains("switched to awg1") || line.contains("lost Russian") { return .orange }
        if line.contains("switched to awg0") || line.contains("reach Russian resources again") { return .green }
        if line.contains("heartbeat") { return .secondary }
        return .primary
    }
}
