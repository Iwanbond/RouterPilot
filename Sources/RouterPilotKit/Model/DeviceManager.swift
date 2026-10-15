import Foundation
import Observation

/// Persists router profiles and which one is selected. Passwords stay in
/// Keychain keyed by profile UUID; this store only holds non-secret fields.
@MainActor
@Observable
final class DeviceManager {
    private static let storeKey = "routerProfiles.v1"
    private static let selectedKey = "selectedRouterProfileID"
    private static let legacyHostKey = "routerHost"

    private(set) var profiles: [RouterProfile] = []
    private(set) var selectedID: UUID

    var selected: RouterProfile {
        profiles.first { $0.id == selectedID } ?? profiles[0]
    }

    init() {
        if let stored = Self.loadStore() {
            profiles = stored.profiles
            selectedID = stored.profiles.contains(where: { $0.id == stored.selectedID })
                ? stored.selectedID
                : stored.profiles[0].id
        } else {
            let migrated = Self.migrateFromLegacyHost()
            profiles = [migrated.profile]
            selectedID = migrated.profile.id
            save()
            if let host = migrated.legacyHost {
                Keychain.migratePassword(fromHost: host, toProfile: migrated.profile.id)
            }
        }
        // Keep legacy key in sync for any leftover readers during the 2.0 cutover.
        UserDefaults.standard.set(selected.endpoint.host, forKey: Self.legacyHostKey)
    }

    // MARK: - Z6 selector API surface (also used by RouterService)

    @discardableResult
    func addProfile(
        name: String? = nil,
        host: String,
        port: Int = 22,
        username: String = "root",
        kind: RouterTransportKind = .ssh
    ) -> RouterProfile {
        let endpoint: RouterEndpoint = kind == .https
            ? .https(host: host, port: port == 22 ? 443 : port)
            : .ssh(host: host, port: port, username: username)
        let profile = RouterProfile(
            name: (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? RouterProfile.defaultName(forHost: host),
            endpoint: endpoint
        )
        profiles.append(profile)
        save()
        return profile
    }

    func select(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        selectedID = id
        UserDefaults.standard.set(selected.endpoint.host, forKey: Self.legacyHostKey)
        save()
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].name = trimmed
        save()
    }

    /// Removes a profile and its Keychain password. Keeps at least one profile.
    @discardableResult
    func remove(_ id: UUID) -> Bool {
        guard profiles.count > 1, let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        let gone = profiles.remove(at: i)
        Keychain.delete(forProfile: gone.id)
        if selectedID == id {
            selectedID = profiles[0].id
            UserDefaults.standard.set(selected.endpoint.host, forKey: Self.legacyHostKey)
        }
        save()
        return true
    }

    func updateSelectedHost(_ host: String) {
        updateSelectedEndpoint(host: host)
    }

    func updateSelectedEndpoint(
        host: String? = nil,
        port: Int? = nil,
        username: String? = nil,
        kind: RouterTransportKind? = nil
    ) {
        guard let i = indexOfSelected() else { return }
        if let host {
            let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !h.isEmpty else { return }
            let oldHost = profiles[i].endpoint.host
            profiles[i].endpoint.host = h
            if profiles[i].name == oldHost {
                profiles[i].name = RouterProfile.defaultName(forHost: h)
            }
            UserDefaults.standard.set(h, forKey: Self.legacyHostKey)
        }
        if let port { profiles[i].endpoint.port = port }
        if let username {
            let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !u.isEmpty { profiles[i].endpoint.username = u }
        }
        if let kind { profiles[i].endpoint.kind = kind }
        save()
    }

    func setLastCaps(_ text: String, for id: UUID? = nil) {
        let target = id ?? selectedID
        guard let i = profiles.firstIndex(where: { $0.id == target }) else { return }
        profiles[i].lastCaps = text
        save()
    }

    // MARK: - Persistence

    private struct Store: Codable {
        var profiles: [RouterProfile]
        var selectedID: UUID
    }

    private func indexOfSelected() -> Int? {
        profiles.firstIndex(where: { $0.id == selectedID })
    }

    private func save() {
        let store = Store(profiles: profiles, selectedID: selectedID)
        if let data = try? JSONEncoder().encode(store) {
            UserDefaults.standard.set(data, forKey: Self.storeKey)
        }
        UserDefaults.standard.set(selectedID.uuidString, forKey: Self.selectedKey)
    }

    private static func loadStore() -> Store? {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let store = try? JSONDecoder().decode(Store.self, from: data),
              !store.profiles.isEmpty
        else { return nil }
        return store
    }

    private static func migrateFromLegacyHost() -> (profile: RouterProfile, legacyHost: String?) {
        let host = UserDefaults.standard.string(forKey: legacyHostKey) ?? "192.168.1.1"
        let profile = RouterProfile(
            name: RouterProfile.defaultName(forHost: host),
            endpoint: .ssh(host: host)
        )
        // Always attempt Keychain host→UUID migrate for the resolved host.
        return (profile, host)
    }
}
