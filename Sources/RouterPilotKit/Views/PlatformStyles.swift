import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Detects whether the current display hardware supports Extended Dynamic Range (HDR),
/// e.g. Super Retina XDR on iPhone 12 through iPhone 18 Pro (`potentialEDRHeadroom > 1.0`).
/// iOS automatically scales or clamps EDR headroom on older displays, Low Power Mode,
/// thermal throttling, or Accessibility settings.
enum HDRDisplaySupport {
    static func supportsHDR(potentialEDRHeadroom: CGFloat) -> Bool {
        potentialEDRHeadroom > 1.01
    }

    @MainActor
    static var isSupported: Bool {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScreen = scenes.first(where: { $0.activationState == .foregroundActive })?.screen
            ?? scenes.first?.screen
        guard let screen = activeScreen else { return false }
        return supportsHDR(potentialEDRHeadroom: screen.potentialEDRHeadroom)
        #elseif os(macOS)
        let headroom = NSScreen.main?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
        return supportsHDR(potentialEDRHeadroom: headroom)
        #else
        return false
        #endif
    }
}

#if os(iOS)
/// iOS has no link button style; a borderless button reads the same way.
extension PrimitiveButtonStyle where Self == BorderlessButtonStyle {
    static var link: BorderlessButtonStyle { .borderless }
}

/// iOS has no checkbox; a checkmark circle in front of the label keeps the
/// "pick several" look and fits in narrow grid columns, unlike a switch.
struct CheckmarkToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(configuration.isOn ? Color.accentColor : .secondary)
                configuration.label
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension ToggleStyle where Self == CheckmarkToggleStyle {
    static var checkbox: CheckmarkToggleStyle { CheckmarkToggleStyle() }
}

/// Presents `UIDocumentPickerViewController(forOpeningContentTypes:asCopy: true)` on iOS.
/// SwiftUI's `.fileImporter` opens in-place (`asCopy: false`), which can silently fail to
/// accept taps on enterprise-resigned IPAs or File Provider items when `fileproviderd`
/// cannot issue an in-place sandbox token. Copying to the app's temp inbox avoids that
/// and provides a deterministic `.sheet` `onDismiss` handoff.
private struct DocumentCopyPicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        var onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onCancel()
                return
            }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
#endif

enum FileImportContentTypes {
    /// Content types for AmneziaWG / WireGuard `.conf` files.
    /// Excludes generic `.item` (folders/bundles/arbitrary media) while keeping
    /// `.conf`, `.plainText`, and `.data` so iOS Files/iCloud/Telegram `.conf` files remain selectable.
    static var awgConfig: [UTType] {
        var types: [UTType] = [.plainText, .data]
        if let conf = UTType(filenameExtension: "conf") {
            types.insert(conf, at: 0)
        }
        return types
    }

    /// Content types for RouterPilot `.rpbackup` / `.tar.gz` backup archives.
    static var backupArchive: [UTType] {
        var types: [UTType] = [.gzip, .data]
        if let rpbackup = UTType(filenameExtension: "rpbackup") {
            types.insert(rpbackup, at: 0)
        }
        return types
    }
}

/// Bounded off-main-actor file reader for imported configs and backup archives.
/// Always releases security-scoped access and deletes iOS `asCopy` temporary copies.
enum ImportedFileReader {
    /// Maximum accepted size for a WireGuard / AmneziaWG `.conf` file (256 KiB).
    static let maxConfigBytes = 256 * 1024
    /// Maximum accepted size for an OpenWrt / `.rpbackup` archive (32 MiB).
    static let maxBackupBytes = 32 * 1024 * 1024

    enum ReadError: LocalizedError, Equatable, Sendable {
        case tooLarge(maxBytes: Int)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .tooLarge(let maxBytes):
                let limit = ByteCountFormatter.string(fromByteCount: Int64(maxBytes), countStyle: .binary)
                return L("Файл слишком большой (максимум \(limit)).")
            case .unreadable:
                return L("Не удалось прочитать файл.")
            }
        }
    }

    static func readData(from url: URL, maxBytes: Int) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                ImportedFileCleanup.removeTemporaryCopy(at: url)
            }
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let fileSize = values.fileSize,
               fileSize > maxBytes {
                throw ReadError.tooLarge(maxBytes: maxBytes)
            }
            let handle: FileHandle
            do {
                handle = try FileHandle(forReadingFrom: url)
            } catch {
                throw ReadError.unreadable
            }
            defer { try? handle.close() }
            let data: Data
            do {
                data = try handle.read(upToCount: maxBytes + 1) ?? Data()
            } catch {
                throw ReadError.unreadable
            }
            if data.count > maxBytes {
                throw ReadError.tooLarge(maxBytes: maxBytes)
            }
            return data
        }.value
    }
}

/// Deterministic handoff between a file-picker sheet and a follow-up confirmation sheet.
/// Ensures the confirmation sheet never races picker dismissal, never overwrites another
/// active sheet, and never lingers after cancellation.
struct ImportSheetHandoff<Item> {
    private(set) var pickerOpen = false
    private(set) var staged: Item?

    mutating func beginPick() {
        pickerOpen = true
        staged = nil
    }

    /// Delivers a parsed import. Returns it immediately when the picker has already
    /// dismissed and no other sheet is open; otherwise stages it for `pickerDidDismiss`
    /// (or drops it when another sheet is already presented).
    mutating func deliver(_ item: Item, hasActiveSheet: Bool) -> Item? {
        if hasActiveSheet {
            staged = nil
            return nil
        }
        if pickerOpen {
            staged = item
            return nil
        }
        staged = nil
        return item
    }

    /// Called from `fileCopyImporter`'s `onDismiss`. Returns any staged item only when
    /// no other sheet is active, and always clears `staged`.
    mutating func pickerDidDismiss(hasActiveSheet: Bool) -> Item? {
        pickerOpen = false
        defer { staged = nil }
        guard !hasActiveSheet else { return nil }
        return staged
    }

    mutating func cancel() {
        pickerOpen = false
        staged = nil
    }
}

/// Deletes a document-picker copy that lives in the process temporary directory
/// or the app-owned iOS Inbox. On macOS `fileImporter` opens the original file,
/// so cleanup is a no-op and user-selected files stay untouched.
enum ImportedFileCleanup {
    static func removeTemporaryCopy(at url: URL) {
        #if os(iOS)
        guard isTemporaryCopy(url) else { return }
        try? FileManager.default.removeItem(at: url)
        #endif
    }

    static func isTemporaryCopy(_ url: URL) -> Bool {
        #if os(iOS)
        let fm = FileManager.default
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        var roots = [
            fm.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path,
            URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .resolvingSymlinksInPath().standardizedFileURL.path,
        ]
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots.append(
                docs.appendingPathComponent("Inbox", isDirectory: true)
                    .resolvingSymlinksInPath().standardizedFileURL.path
            )
        }
        for root in roots {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if path == root || path.hasPrefix(prefix) { return true }
        }
        return false
        #else
        _ = url
        return false
        #endif
    }
}

extension View {
    /// Liquid Glass prominent capsule style matching the login sheet's "Войти" button on iOS,
    /// and `.borderedProminent` on macOS.
    @ViewBuilder
    func primaryActionButtonStyle(controlSize: ControlSize = .regular) -> some View {
        #if os(iOS)
        self
            .font(controlSize == .large ? .headline : .subheadline.weight(.semibold))
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(controlSize)
        #else
        self
            .buttonStyle(.borderedProminent)
            .controlSize(controlSize)
        #endif
    }

    /// Red cancel action style matching `primaryActionButtonStyle` dimensions at the same `controlSize`.
    @ViewBuilder
    func cancelActionButtonStyle(controlSize: ControlSize = .regular) -> some View {
        #if os(iOS)
        self
            .font(controlSize == .large ? .headline : .subheadline.weight(.semibold))
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(controlSize)
            .tint(.red)
        #else
        self
            .buttonStyle(.bordered)
            .controlSize(controlSize)
            .tint(.red)
        #endif
    }

    /// Aligns inline navigation bar titles with system style on iOS 27.2+.
    @ViewBuilder
    func inlineToolbarTitleAlignment() -> some View {
        #if os(iOS)
        if #available(iOS 27.2, *) {
            self.toolbarTitleAlignment(.center)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Reserves consistent icon width for `Label` rows in lists/forms on iOS 26+ / macOS 26+.
    @ViewBuilder
    func reservedIconWidth(_ width: CGFloat = 24) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.labelReservedIconWidth(width)
        } else {
            self
        }
    }

    /// Enables Apple's recommended UI HDR dynamic range (`.constrainedHigh`) on HDR-capable
    /// displays (iPhone 12–18 Pro XDR), falling back cleanly to `.standard` SDR otherwise.
    @MainActor
    @ViewBuilder
    func hdrDynamicRange() -> some View {
        #if os(iOS)
        self.allowedDynamicRange(HDRDisplaySupport.isSupported ? .constrainedHigh : .standard)
        #else
        if #available(macOS 26.0, *) {
            self.allowedDynamicRange(HDRDisplaySupport.isSupported ? .constrainedHigh : .standard)
        } else {
            self
        }
        #endif
    }

    /// Cross-platform file importer using `UIDocumentPickerViewController(..., asCopy: true)`
    /// inside an isolated background `.sheet` on iOS (preventing open-in-place `fileproviderd`
    /// failures and sibling `.sheet` collisions), and standard `.fileImporter` on macOS.
    @ViewBuilder
    func fileCopyImporter(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType],
        onDismiss: (() -> Void)? = nil,
        onCompletion: @escaping (Result<URL, Error>) -> Void
    ) -> some View {
        #if os(iOS)
        self.background {
            Color.clear
                .sheet(isPresented: isPresented, onDismiss: onDismiss) {
                    DocumentCopyPicker(
                        contentTypes: allowedContentTypes,
                        onPick: { url in
                            onCompletion(.success(url))
                            isPresented.wrappedValue = false
                        },
                        onCancel: {
                            isPresented.wrappedValue = false
                        }
                    )
                    .ignoresSafeArea()
                }
        }
        #else
        self.fileImporter(
            isPresented: isPresented,
            allowedContentTypes: allowedContentTypes
        ) { result in
            onCompletion(result)
            onDismiss?()
        }
        .onChange(of: isPresented.wrappedValue) { wasPresented, nowPresented in
            if wasPresented && !nowPresented {
                onDismiss?()
            }
        }
        #endif
    }
}

extension Color {
    /// Applies a subtle HDR exposure boost (in stops) when HDR is enabled on an EDR-capable display.
    func hdrBoost(_ stops: Double, enabled: Bool) -> Color {
        guard enabled, stops > 0 else { return self }
        #if os(iOS)
        return self.exposureAdjust(stops)
        #else
        if #available(macOS 26.0, *) {
            return self.exposureAdjust(stops)
        } else {
            return self
        }
        #endif
    }

    /// Applies a subtle HDR exposure boost on HDR-capable displays (main-actor convenience).
    @MainActor
    func hdrBoost(_ stops: Double) -> Color {
        hdrBoost(stops, enabled: HDRDisplaySupport.isSupported)
    }
}
