import SwiftUI
import UniformTypeIdentifiers

/// Native sheet displaying a preview of a diagnostic report, with Share and File Export actions.
public struct DiagnosticReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    public let report: DiagnosticReport

    @State private var isExporting = false
    @State private var copied = false

    public init(report: DiagnosticReport) {
        self.report = report
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 1. Environment & router summary
                    Card(title: L("Окружение и Wi‑Fi роутер")) {
                        VStack(spacing: 8) {
                            LabeledContent(L("Приложение"), value: "\(report.appVersion) (\(report.appBuild))")
                            LabeledContent(L("Операционная система"), value: report.osVersion)
                            LabeledContent(L("Адрес Wi‑Fi роутера"), value: report.routerHost.isEmpty ? L("Не указан") : report.routerHost)
                            LabeledContent(L("Модель"), value: report.routerModel)
                            LabeledContent(L("Прошивка"), value: report.routerFirmware)
                            LabeledContent(L("Статус связи"), value: report.connectionState)
                        }
                    }

                    // 2. Target error (if triggered from an explicit failure)
                    if let target = report.targetError {
                        Card(title: L("Сбой операции")) {
                            VStack(alignment: .leading, spacing: 8) {
                                LabeledContent(L("Действие"), value: target.functionName)
                                LabeledContent(L("Категория"), value: target.category.localizedTitle)
                                LabeledContent(L("Результат"), value: target.outcome.localizedDescription)
                                LabeledContent(L("Время"), value: target.iso8601Timestamp)

                                Divider()

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(L("Сообщение об ошибке:"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(target.errorMessage)
                                        .font(.subheadline)
                                        .foregroundStyle(.red)
                                        .textSelection(.enabled)
                                }

                                if !target.diagnosticContext.isEmpty {
                                    Divider()
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(L("Диагностический контекст:"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        ForEach(target.diagnosticContext.keys.sorted(), id: \.self) { k in
                                            Text("\(k): \(target.diagnosticContext[k] ?? "")")
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 3. Error history
                    Card(title: L("Недавние ошибки (\(report.recentErrors.count))")) {
                        if report.recentErrors.isEmpty {
                            Text(L("Ошибок не зафиксировано"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(report.recentErrors) { err in
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(err.category.localizedTitle)
                                                .font(.caption.weight(.semibold))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(.orange.opacity(0.15), in: Capsule())
                                            Text(err.outcome.localizedDescription)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            Spacer()
                                            Text(err.iso8601Timestamp)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(err.functionName)
                                            .font(.subheadline.weight(.medium))
                                        Text(err.errorMessage)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if err.id != report.recentErrors.last?.id {
                                        Divider()
                                    }
                                }
                            }
                        }
                    }

                    // 4. Report Text Preview
                    Card(title: L("Полный текст отчёта (все пароли и ключи замаскированы)")) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Button {
                                    copyReport()
                                } label: {
                                    Label(copied ? L("Скопировано") : L("Копировать текст"), systemImage: copied ? "checkmark" : "doc.on.doc")
                                }
                                .buttonStyle(.bordered)

                                Button {
                                    isExporting = true
                                } label: {
                                    Label(L("Экспортировать в файл"), systemImage: "arrow.down.doc")
                                }
                                .buttonStyle(.bordered)

                                Spacer()

                                ShareLink(
                                    item: report.exportableText,
                                    preview: SharePreview(L("Диагностический отчёт RouterPilot"), image: Image(systemName: "doc.text"))
                                ) {
                                    Label(L("Поделиться"), systemImage: "square.and.arrow.up")
                                }
                                .buttonStyle(.borderedProminent)
                            }

                            ScrollView(.horizontal) {
                                Text(report.exportableText)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(8)
                                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle(L("Диагностический отчёт"))
            #if os(macOS)
            .frame(minWidth: 540, minHeight: 480)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Закрыть")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(
                        item: report.exportableText,
                        preview: SharePreview(L("Диагностический отчёт RouterPilot"), image: Image(systemName: "doc.text"))
                    ) {
                        Label(L("Поделиться"), systemImage: "square.and.arrow.up")
                    }
                }
            }
            .fileExporter(
                isPresented: $isExporting,
                document: DiagnosticReportDocument(text: report.exportableText),
                contentType: .plainText,
                defaultFilename: "RouterPilot-Report-\(report.formattedDate).txt"
            ) { _ in }
        }
    }

    private func copyReport() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.exportableText, forType: .string)
        #else
        UIPasteboard.general.string = report.exportableText
        #endif
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copied = false
        }
    }
}
