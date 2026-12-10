import Foundation
import Testing
@testable import RouterPilotKit

@Suite("Address privacy")
struct AddressPrivacyTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "AddressPrivacyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("Toggle defaults to false and persists across reads")
    func toggleDefaultsAndPersists() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AddressPrivacy.isEnabled(in: defaults) == false)

        AddressPrivacy.setEnabled(true, in: defaults)
        #expect(AddressPrivacy.isEnabled(in: defaults) == true)

        AddressPrivacy.setEnabled(false, in: defaults)
        #expect(AddressPrivacy.isEnabled(in: defaults) == false)
    }

    @Test("Obscuring logic respects toggle, reveal state, and placeholders")
    func obscureLogic() {
        #expect(AddressPrivacy.shouldObscure(hideEnabled: false, isRevealed: false, value: "198.51.100.10") == false)
        #expect(AddressPrivacy.shouldObscure(hideEnabled: true, isRevealed: false, value: "198.51.100.10") == true)
        #expect(AddressPrivacy.shouldObscure(hideEnabled: true, isRevealed: true, value: "198.51.100.10") == false)

        // Placeholders and empty values are not obscured.
        #expect(AddressPrivacy.shouldObscure(hideEnabled: true, isRevealed: false, value: "") == false)
        #expect(AddressPrivacy.shouldObscure(hideEnabled: true, isRevealed: false, value: "   ") == false)
        #expect(AddressPrivacy.shouldObscure(hideEnabled: true, isRevealed: false, value: "—") == false)
        #expect(AddressPrivacy.shouldObscure(hideEnabled: true, isRevealed: false, value: "-") == false)
    }

    @Test("Copying is blocked whenever hide toggle is enabled")
    @MainActor
    func copyBlocking() {
        #expect(AddressPrivacy.allowsCopying(hideEnabled: false) == true)
        #expect(AddressPrivacy.allowsCopying(hideEnabled: true) == false)

        #expect(AddressPrivacy.copyableString("203.0.113.42", hideEnabled: false) == "203.0.113.42")
        #expect(AddressPrivacy.copyableString("203.0.113.42", hideEnabled: true) == nil)
        #expect(AddressPrivacy.copyableString("—", hideEnabled: false) == nil)
        #expect(AddressPrivacy.copyableString("   ", hideEnabled: false) == nil)

        var copied: [String] = []
        let blocked = AddressPrivacy.copyToClipboard("203.0.113.42", hideEnabled: true) { copied.append($0) }
        #expect(blocked == false)
        #expect(copied.isEmpty)

        let allowed = AddressPrivacy.copyToClipboard(" 203.0.113.42 ", hideEnabled: false) { copied.append($0) }
        #expect(allowed == true)
        #expect(copied == ["203.0.113.42"])
    }

    @Test("Reveal controller shows value temporarily and hides after timeout")
    @MainActor
    func revealTimerAutoHides() async {
        let controller = AddressRevealController(revealDuration: .milliseconds(40))
        #expect(controller.isRevealed == false)

        controller.reveal()
        #expect(controller.isRevealed == true)

        try? await Task.sleep(for: .milliseconds(120))
        #expect(controller.isRevealed == false)
    }

    @Test("Repeated reveal cancels previous timer and extends visibility")
    @MainActor
    func revealTimerExtendsOnRetap() async {
        let controller = AddressRevealController(revealDuration: .milliseconds(80))

        controller.reveal()
        #expect(controller.isRevealed == true)

        try? await Task.sleep(for: .milliseconds(45))
        #expect(controller.isRevealed == true)

        // Second tap extends the window by another 80ms.
        controller.reveal()
        try? await Task.sleep(for: .milliseconds(55))
        #expect(controller.isRevealed == true)

        try? await Task.sleep(for: .milliseconds(70))
        #expect(controller.isRevealed == false)
    }

    @Test("Manual hide cancels pending auto-hide timer immediately")
    @MainActor
    func manualHideCancelsTimer() async {
        let controller = AddressRevealController(revealDuration: .seconds(5))

        controller.reveal()
        #expect(controller.isRevealed == true)

        controller.hide()
        #expect(controller.isRevealed == false)
    }
}
