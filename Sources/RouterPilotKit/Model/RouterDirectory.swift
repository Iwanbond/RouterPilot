import Foundation
import Observation

/// Lightweight profile handle until Z2 lands `DeviceManager` + Keychain-by-UUID.
struct RouterProfileRef: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var endpoint: String
}

/// Multi-router selection seam for Z2. Today wraps the single live `RouterService` host.
@MainActor
protocol RouterSelecting: AnyObject {
    var profiles: [RouterProfileRef] { get }
    var selectedID: UUID { get }
    var selectedDisplayName: String { get }
    var selectedEndpoint: String { get }
    func select(_ id: UUID)
    func syncFromService()
}

@MainActor
@Observable
public final class RouterDirectory: RouterSelecting {
    /// Stable id for the current single-router profile until Z2 persists UUIDs.
    static let legacyProfileID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!

    private(set) var profiles: [RouterProfileRef] = []
    var selectedID: UUID = RouterDirectory.legacyProfileID

    private weak var service: RouterService?

    public init() {}

    public func attach(_ service: RouterService) {
        self.service = service
        syncFromService()
    }

    public func syncFromService() {
        let host = service?.host ?? "192.168.1.1"
        let name = nonEmpty(service?.settings?.hostname)
            ?? nonEmpty(service?.status?.hostname)
            ?? "Роутер"
        profiles = [RouterProfileRef(id: Self.legacyProfileID, name: name, endpoint: host)]
        if profiles.contains(where: { $0.id == selectedID }) == false {
            selectedID = Self.legacyProfileID
        }
    }

    /// Z2 will reconnect transport here; for now selection is a no-op UI seam.
    func select(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }

    var selectedDisplayName: String {
        profiles.first { $0.id == selectedID }?.name ?? "Роутер"
    }

    var selectedEndpoint: String {
        profiles.first { $0.id == selectedID }?.endpoint ?? (service?.host ?? "")
    }

    private func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }
}
