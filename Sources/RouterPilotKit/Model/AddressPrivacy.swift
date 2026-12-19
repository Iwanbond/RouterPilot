import Foundation
import Observation

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// User-facing privacy setting and pure logic for hiding sensitive network
/// addresses (IP, MAC, WAN IP, gateway, DNS, VPN endpoints) across the UI.
public enum AddressPrivacy {
    /// `UserDefaults` key shared by `@AppStorage` on iOS and macOS.
    public static let storageKey = "hideSensitiveAddresses"

    /// Default duration a tapped hidden address stays temporarily visible.
    public static let defaultRevealDuration: Duration = .seconds(5)

    /// Reads the persisted toggle value (defaults to `false`).
    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: storageKey)
    }

    /// Persists the toggle value.
    public static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: storageKey)
    }

    /// Whether an address value should currently be obscured.
    public static func shouldObscure(hideEnabled: Bool, isRevealed: Bool, value: String? = nil) -> Bool {
        guard hideEnabled, !isRevealed else { return false }
        if let value {
            return isMaskable(value)
        }
        return true
    }

    /// Whether copying (text selection and "Copy" context menu) is permitted.
    /// While "Hide addresses" is enabled, copying stays blocked even during a
    /// temporary tap-to-reveal window.
    public static func allowsCopying(hideEnabled: Bool) -> Bool {
        !hideEnabled
    }

    /// Returns `true` when `value` contains a real value worth hiding rather
    /// than an empty string or placeholder dash.
    public static func isMaskable(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "—", trimmed != "-" else { return false }
        return true
    }

    /// Returns the string eligible for copying, or `nil` when copying is
    /// blocked or the value is empty/placeholder.
    public static func copyableString(_ value: String?, hideEnabled: Bool) -> String? {
        guard allowsCopying(hideEnabled: hideEnabled), let value, isMaskable(value) else {
            return nil
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Copies a sensitive address to the system clipboard only when copying is
    /// allowed by the current privacy setting.
    @MainActor
    @discardableResult
    public static func copyToClipboard(
        _ value: String?,
        hideEnabled: Bool,
        writer: ((String) -> Void)? = nil
    ) -> Bool {
        guard let text = copyableString(value, hideEnabled: hideEnabled) else {
            return false
        }
        if let writer {
            writer(text)
            return true
        }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
        return true
    }
}

/// Manages temporary tap-to-reveal state for a single sensitive address view.
@MainActor
@Observable
public final class AddressRevealController {
    public private(set) var isRevealed = false

    @ObservationIgnored
    private var revealTask: Task<Void, Never>?

    @ObservationIgnored
    private let revealDuration: Duration

    @ObservationIgnored
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(
        revealDuration: Duration = AddressPrivacy.defaultRevealDuration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
            try await Task.sleep(for: duration)
        }
    ) {
        self.revealDuration = revealDuration
        self.sleep = sleep
    }

    deinit {
        revealTask?.cancel()
    }

    /// Reveals the value for `revealDuration` and schedules automatic re-hiding.
    /// Calling `reveal()` again cancels the previous timer and extends the window.
    public func reveal() {
        revealTask?.cancel()
        isRevealed = true
        let duration = revealDuration
        let sleepFn = sleep
        revealTask = Task { [weak self] in
            do {
                try await sleepFn(duration)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.isRevealed = false
            self?.revealTask = nil
        }
    }

    /// Immediately hides the value and cancels any pending auto-hide timer.
    public func hide() {
        revealTask?.cancel()
        revealTask = nil
        isRevealed = false
    }
}
