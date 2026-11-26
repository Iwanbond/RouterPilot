import SwiftUI

struct JournalView: View {
    @Environment(RouterService.self) private var service
    @State private var tab = 0
    @State private var loaded = false
    @State private var selectedReport: DiagnosticReport?
    @State private var showReportSheet = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text(L("Ошибки")).tag(0)
                    Text(L("Команды на Wi‑Fi роутере")).tag(1)
                    Text(L("Команды приложения")).tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)

                Spacer(minLength: 8)

                Button {
                    selectedReport = service.generateDiagnosticReport()
                    showReportSheet = true
                } label: {
                    Label(L("Создать отчёт"), systemImage: "doc.text.magnifyingglass")
                }
                .labelStyle(AdaptiveLabelStyle())
                .buttonStyle(.borderedProminent)

                if tab == 0 {
                    Button {
                        service.clearErrorJournal()
                    } label: {
                        Label(L("Очистить"), systemImage: "trash")
                    }
                    .labelStyle(AdaptiveLabelStyle())
                    .disabled(service.errorJournal.isEmpty)
                } else if tab == 1 {
                    Button {
                        Task {
                            await service.clearJournal()
                        }
                    } label: {
                        Label(L("Очистить"), systemImage: "trash")
                    }
                    .labelStyle(AdaptiveLabelStyle())
                    .disabled(service.connection != .connected || service.isBusy || service.journal.isEmpty)
                } else {
                    Button {
                        service.activity.removeAll()
                    } label: {
                        Label(L("Очистить"), systemImage: "trash")
                    }
                    .labelStyle(AdaptiveLabelStyle())
                    .disabled(service.activity.isEmpty)
                }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)

            if tab == 0 {
                errorJournalView
            } else if tab == 1 {
                cmdlogJournal
            } else {
                activityLog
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
        .sheet(isPresented: $showReportSheet) {
            if let report = selectedReport {
                DiagnosticReportSheet(report: report)
            }
        }
    }

    // MARK: Error Journal

    private var errorJournalView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Журнал зафиксированных ошибок операций. Все пароли, токены и приватные ключи автоматически замаскированы."))
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 20)

            if service.errorJournal.isEmpty {
                ScrollView {
                    ContentUnavailableView(L("Ошибок не зафиксировано"), systemImage: "checkmark.shield", description: Text(L("Все операции Wi‑Fi роутера завершились успешно")))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
                .screenRefreshable()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(service.errorJournal) { err in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(err.category.localizedTitle)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.15), in: Capsule())
                                    Text(err.outcome.localizedDescription)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(err.iso8601Timestamp)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Text(err.functionName)
                                    .font(.headline)
                                Text(err.errorMessage)
                                    .font(.callout)
                                    .foregroundStyle(.red)
                                    .textSelection(.enabled)

                                if !err.diagnosticContext.isEmpty {
                                    HStack(spacing: 8) {
                                        ForEach(err.diagnosticContext.keys.sorted(), id: \.self) { k in
                                            Text("\(k): \(err.diagnosticContext[k] ?? "")")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }

                                HStack {
                                    Spacer()
                                    Button {
                                        selectedReport = service.generateDiagnosticReport(for: err)
                                        showReportSheet = true
                                    } label: {
                                        Label(L("Создать отчёт по ошибке"), systemImage: "doc.text")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                            .padding(12)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 20)
                }
                .screenRefreshable()
            }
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
            Text(L("Журнал выполненных команд на Wi‑Fi роутере (/tmp/pilot-cmdlog). Секретные параметры замаскированы."))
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
                .screenRefreshable()
                .onChange(of: lines.count) { _, n in
                    if n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
                }
            }
        }
        .overlay {
            if service.journal.isEmpty, loaded {
                ContentUnavailableView(L("Журнал пуст"), systemImage: "list.bullet.rectangle")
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
            Text(L("Что приложение отправляло на Wi‑Fi роутер и чем это закончилось. Если кнопка «не сработала» — здесь видно, дошла ли команда и что ответил Wi‑Fi роутер."))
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
                .screenRefreshable()
                .onChange(of: service.activity.count) { _, _ in
                    if let last = service.activity.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .overlay {
            if service.activity.isEmpty {
                ContentUnavailableView(L("Пока ничего не отправлялось"), systemImage: "paperplane")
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
