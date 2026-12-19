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
        let sleeper = ControllableSleep()
        let controller = AddressRevealController(revealDuration: .milliseconds(40)) { duration in
            try await sleeper.sleep(duration)
        }
        #expect(controller.isRevealed == false)

        controller.reveal()
        await sleeper.waitUntilPending(1)
        #expect(controller.isRevealed == true)

        sleeper.finishAll()
        await waitUntilHidden(controller)
        #expect(controller.isRevealed == false)
    }

    @Test("Repeated reveal cancels previous timer and extends visibility")
    @MainActor
    func revealTimerExtendsOnRetap() async {
        let sleeper = ControllableSleep()
        let controller = AddressRevealController(revealDuration: .milliseconds(80)) { duration in
            try await sleeper.sleep(duration)
        }

        controller.reveal()
        await sleeper.waitUntilPending(1)
        #expect(controller.isRevealed == true)

        // Second tap cancels the first timer and starts a new window.
        controller.reveal()
        await sleeper.waitUntilPending(1)
        #expect(controller.isRevealed == true)

        sleeper.finishAll()
        await waitUntilHidden(controller)
        #expect(controller.isRevealed == false)
    }

    @MainActor
    private func waitUntilHidden(_ controller: AddressRevealController) async {
        for _ in 0..<200 {
            if !controller.isRevealed { return }
            await Task.yield()
        }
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

    @Test("BlockMigrationBanner summary hides IP and MAC when address hiding is enabled")
    func blockMigrationSummaryRespectsPrivacy() {
        let device = LANDevice(
            ip: "198.51.100.42",
            mac: "aa:bb:cc:dd:ee:ff",
            hostname: "Laptop",
            bypass: false,
            blocked: true,
            online: true
        )
        let hidden = BlockMigrationBanner.summary([device], hideAddresses: true)
        #expect(!hidden.contains("198.51.100.42"))
        #expect(!hidden.contains("aa:bb:cc:dd:ee:ff"))
        #expect(hidden.contains("Laptop"))

        let visible = BlockMigrationBanner.summary([device], hideAddresses: false)
        #expect(visible.contains("198.51.100.42"))
        #expect(visible.contains("aa:bb:cc:dd:ee:ff"))
    }

    @Test("InvisibleInkOverlay uses battery-friendly cadence and bounded particle count")
    func invisibleInkParticleBounds() {
        #expect(abs(InvisibleInkOverlay.frameInterval - (1.0 / 12.0)) < 0.0001)
        #expect(InvisibleInkOverlay.particleCount(for: CGSize(width: 20, height: 12)) == 12)
        #expect(InvisibleInkOverlay.particleCount(for: CGSize(width: 400, height: 80)) == 28)
    }
}

/// Deterministic stand-in for `Task.sleep` so reveal-timer tests do not depend on wall-clock delays.
private final class ControllableSleep: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters[id] = continuation
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let continuation = waiters.removeValue(forKey: id)
            lock.unlock()
            continuation?.resume(throwing: CancellationError())
        }
    }

    func finishAll() {
        lock.lock()
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in pending.values {
            continuation.resume()
        }
    }

    func waitUntilPending(_ count: Int) async {
        for _ in 0..<200 {
            if pendingCount == count { return }
            await Task.yield()
        }
    }

    private var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiters.count
    }
}
