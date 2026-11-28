import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Structured diagnostic report aggregating system info, router state, recent errors, and sanitized logs.
public struct DiagnosticReport: Identifiable, Sendable {
    public let id: UUID
    public let generatedAt: Date
    public let appVersion: String
    public let appBuild: String
    public let osVersion: String
    public let routerHost: String
    public let routerModel: String
    public let routerFirmware: String
    public let connectionState: String
    public let targetError: ErrorJournalEvent?
    public let recentErrors: [ErrorJournalEvent]
    public let sanitizedCmdlogSnippet: String
    public let sanitizedActivitySnippet: String

    public init(
        id: UUID = UUID(),
        generatedAt: Date = Date(),
        appVersion: String,
        appBuild: String,
        osVersion: String,
        routerHost: String,
        routerModel: String,
        routerFirmware: String,
        connectionState: String,
        targetError: ErrorJournalEvent? = nil,
        recentErrors: [ErrorJournalEvent] = [],
        sanitizedCmdlogSnippet: String = "",
        sanitizedActivitySnippet: String = "",
        knownSecrets: [String] = []
    ) {
        self.id = id
        self.generatedAt = generatedAt
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.osVersion = osVersion
        self.routerHost = routerHost
        self.routerModel = routerModel
        self.routerFirmware = routerFirmware
        self.connectionState = ErrorSanitizer.sanitize(connectionState, knownSecrets: knownSecrets)
        self.targetError = targetError
        self.recentErrors = recentErrors
        self.sanitizedCmdlogSnippet = ErrorSanitizer.sanitize(sanitizedCmdlogSnippet, knownSecrets: knownSecrets)
        self.sanitizedActivitySnippet = ErrorSanitizer.sanitize(sanitizedActivitySnippet, knownSecrets: knownSecrets)
    }

    public var formattedDate: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: generatedAt)
    }

    public var exportableText: String {
        var lines: [String] = []
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withTimeZone]

        lines.append("=== RouterPilot Diagnostic Report ===")
        lines.append("Report ID: \(id.uuidString)")
        lines.append("Generated: \(isoFormatter.string(from: generatedAt))")
        lines.append("")
        lines.append("--- Environment ---")
        lines.append("App Version: \(appVersion) (\(appBuild))")
        lines.append("OS Version: \(osVersion)")
        lines.append("Router Address: \(routerHost.isEmpty ? "unknown" : routerHost)")
        lines.append("Router Connection: \(connectionState)")
        lines.append("Router Model: \(routerModel)")
        lines.append("Router Firmware: \(routerFirmware)")
        lines.append("")

        if let target = targetError {
            lines.append("--- Target Failure Event ---")
            lines.append("Event ID: \(target.id.uuidString)")
            lines.append("Timestamp: \(target.iso8601Timestamp)")
            lines.append("Category: \(target.category.rawValue)")
            lines.append("Function: \(target.functionName)")
            lines.append("Stage: \(target.operationStage)")
            lines.append("Outcome: \(target.outcome.rawValue) (\(target.outcome.localizedDescription))")
            lines.append("Error Message: \(target.errorMessage)")
            if !target.diagnosticContext.isEmpty {
                lines.append("Context:")
                for (k, v) in target.diagnosticContext.sorted(by: { $0.key < $1.key }) {
                    lines.append("  \(k): \(v)")
                }
            }
            lines.append("")
        }

        lines.append("--- Recent Error History (\(recentErrors.count)) ---")
        if recentErrors.isEmpty {
            lines.append("No recorded error events.")
        } else {
            for err in recentErrors {
                lines.append("[\(err.iso8601Timestamp)] [\(err.category.rawValue)] [\(err.outcome.rawValue)] \(err.functionName) (\(err.operationStage)): \(err.errorMessage)")
            }
        }
        lines.append("")

        lines.append("--- Sanitized Activity Log ---")
        if sanitizedActivitySnippet.isEmpty {
            lines.append("No recent activity.")
        } else {
            lines.append(sanitizedActivitySnippet)
        }
        lines.append("")

        lines.append("--- Sanitized Router Command Log ---")
        if sanitizedCmdlogSnippet.isEmpty {
            lines.append("No router commands recorded or router unreachable.")
        } else {
            lines.append(sanitizedCmdlogSnippet)
        }
        lines.append("")
        lines.append("=== End of Report ===")

        return lines.joined(separator: "\n")
    }
}

/// FileDocument wrapper enabling native SwiftUI export of diagnostic reports.
public struct DiagnosticReportDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.plainText] }
    public var text: String

    public init(text: String) {
        self.text = text
    }

    public init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents, let s = String(data: data, encoding: .utf8) {
            self.text = s
        } else {
            self.text = ""
        }
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = Data(text.utf8)
        return FileWrapper(regularFileWithContents: data)
    }
}
