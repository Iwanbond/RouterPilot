import Foundation
import UserNotifications
import RouterPilotSSH
#if os(iOS)
import BackgroundTasks
#endif

public enum HealthRefresh {
    public static let taskID = "local.vanya.routerpilot.health"
}

/// Local notifications for internet and VPN loss and recovery.
/// No push. The same trouble is not repeated more than once in 15 minutes.
@MainActor
public final class LocalAlerts: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = LocalAlerts()

    public static var onPost: ((String) -> Void)?

    public static func resetTestingState() {
        onPost = nil
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "localAlertKind")
        defaults.removeObject(forKey: "localAlertTroubleAt")
        defaults.removeObject(forKey: "localAlertsAsked")
        defaults.removeObject(forKey: shared.devicePresenceKey)
        defaults.removeObject(forKey: shared.mutedMACsKey)
        shared.presenceTracker.reset()
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("localAlertKind.") || key.hasPrefix("localAlertTroubleAt.") {
            defaults.removeObject(forKey: key)
        }
    }

    public static func scopeKey(for host: String, hostKey: String? = nil) -> String {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedKey: String?
        if let hk = hostKey?.trimmingCharacters(in: .whitespacesAndNewlines), !hk.isEmpty {
            resolvedKey = hk
        } else if !trimmedHost.isEmpty,
                  let pinned = Keychain.pinnedHostKey(for: trimmedHost)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !pinned.isEmpty {
            resolvedKey = pinned
        } else {
            resolvedKey = nil
        }

        if let key = resolvedKey {
            let fp = SSHSessionPool.dropbearFingerprint(openSSHPublicKey: key) ?? key
            return "key:\(fp)"
        }
        return "host:\(trimmedHost.isEmpty ? "default" : trimmedHost)"
    }

    public static func currentKind(for host: String, hostKey: String? = nil) -> String {
        let scope = scopeKey(for: host, hostKey: hostKey)
        shared.migrateLegacyKeysIfNeeded(to: scope)
        return UserDefaults.standard.string(forKey: shared.kindKey(for: scope)) ?? Kind.ok.rawValue
    }

    private let center: UNUserNotificationCenter? = {
        let ext = Bundle.main.bundleURL.pathExtension
        guard ext == "app" || ext == "appex" else { return nil }
        return UNUserNotificationCenter.current()
    }()
    private let repeatWindow: TimeInterval = 15 * 60
    private let legacyKindKey = "localAlertKind"
    private let legacyTroubleKey = "localAlertTroubleAt"
    private let askedKey = "localAlertsAsked"
    private let devicePresenceKey = "localAlertsDevicePresence"
    private let mutedMACsKey = "localAlertsMutedMACs"
    private let presenceTracker = DevicePresenceTracker()

    private func kindKey(for scope: String) -> String {
        "localAlertKind.\(scope)"
    }

    private func troubleKey(for scope: String) -> String {
        "localAlertTroubleAt.\(scope)"
    }

    private func migrateLegacyKeysIfNeeded(to scope: String, defaults: UserDefaults = .standard) {
        let hasLegacyKind = defaults.object(forKey: legacyKindKey) != nil
        let hasLegacyTrouble = defaults.object(forKey: legacyTroubleKey) != nil
        guard hasLegacyKind || hasLegacyTrouble else { return }

        let scopedKindKey = kindKey(for: scope)
        let scopedTroubleKey = troubleKey(for: scope)
        if defaults.object(forKey: scopedKindKey) == nil {
            if let oldKind = defaults.string(forKey: legacyKindKey) {
                defaults.set(oldKind, forKey: scopedKindKey)
            }
            if hasLegacyTrouble {
                defaults.set(defaults.double(forKey: legacyTroubleKey), forKey: scopedTroubleKey)
            }
        }
        defaults.removeObject(forKey: legacyKindKey)
        defaults.removeObject(forKey: legacyTroubleKey)
    }

    private enum Kind: String {
        case ok, internet, vpn, unreachable
    }

    private override init() {
        super.init()
        center?.delegate = self
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "localAlerts") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "localAlerts") }
    }

    public var devicePresenceEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: devicePresenceKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: devicePresenceKey)
            if !newValue {
                presenceTracker.reset()
            }
        }
    }

    public var mutedDeviceMACs: Set<String> {
        get {
            let stored = UserDefaults.standard.stringArray(forKey: mutedMACsKey) ?? []
            return Set(stored.compactMap(DevicePresenceTracker.normalizeMAC))
        }
        set {
            let normalized = Array(Set(newValue.compactMap(DevicePresenceTracker.normalizeMAC))).sorted()
            UserDefaults.standard.set(normalized, forKey: mutedMACsKey)
        }
    }

    public func isDeviceMuted(_ mac: String) -> Bool {
        guard let normalized = DevicePresenceTracker.normalizeMAC(mac) else { return false }
        return mutedDeviceMACs.contains(normalized)
    }

    public func setDeviceMuted(_ mac: String, muted: Bool) {
        guard let normalized = DevicePresenceTracker.normalizeMAC(mac) else { return }
        var updated = mutedDeviceMACs
        if muted {
            updated.insert(normalized)
        } else {
            updated.remove(normalized)
        }
        mutedDeviceMACs = updated
    }

    public func clearMutedDevices() {
        mutedDeviceMACs = []
    }

    func requestOnce() {
        guard let center else { return }
        guard !UserDefaults.standard.bool(forKey: askedKey) else { return }
        UserDefaults.standard.set(true, forKey: askedKey)
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Quiet while the reading is still the on-disk cache or the path is unknown.
    /// Unreachable is announced on the Mac only, and only as «Мак не видит роутер».
    public func consider(
        host: String = "",
        hostKey: String? = nil,
        internetDown: Bool,
        vpnDown: Bool,
        unreachable: Bool,
        fromCache: Bool,
        pathUnknown: Bool
    ) {
        guard enabled, !fromCache, !pathUnknown else { return }
        #if os(iOS)
        let unreachableSignal = false
        #else
        let unreachableSignal = unreachable
        #endif
        let next: Kind
        if unreachableSignal { next = .unreachable }
        else if internetDown { next = .internet }
        else if vpnDown { next = .vpn }
        else { next = .ok }

        let scope = Self.scopeKey(for: host, hostKey: hostKey)
        migrateLegacyKeysIfNeeded(to: scope)
        let scopedKindKey = kindKey(for: scope)
        let scopedTroubleKey = troubleKey(for: scope)

        let previous = Kind(rawValue: UserDefaults.standard.string(forKey: scopedKindKey) ?? Kind.ok.rawValue) ?? .ok
        if next == .ok {
            guard previous != .ok else { return }
            UserDefaults.standard.removeObject(forKey: scopedTroubleKey)
            UserDefaults.standard.set(Kind.ok.rawValue, forKey: scopedKindKey)
            post(recovery(from: previous))
            return
        }

        let now = Date().timeIntervalSince1970
        if next == previous {
            let last = UserDefaults.standard.double(forKey: scopedTroubleKey)
            guard now - last >= repeatWindow else { return }
            post(text(for: next, previous: previous))
            UserDefaults.standard.set(now, forKey: scopedTroubleKey)
            return
        }
        post(text(for: next, previous: previous))
        UserDefaults.standard.set(now, forKey: scopedTroubleKey)
        UserDefaults.standard.set(next.rawValue, forKey: scopedKindKey)
    }

    func considerDevices(
        host: String = "",
        hostKey: String? = nil,
        devices: [LANDevice],
        fromCache: Bool,
        confirmed: Bool
    ) {
        guard devicePresenceEnabled, confirmed, !fromCache else { return }
        let scope = Self.scopeKey(for: host, hostKey: hostKey)
        let events = presenceTracker.process(scope: scope, devices: devices, mutedMACs: mutedDeviceMACs)
        for event in events {
            postDeviceEvent(event)
        }
    }

    public func postDeviceEvent(_ event: DevicePresenceEvent) {
        let body: String
        switch event {
        case .joined(_, let name, let ip):
            body = ip.isEmpty
                ? L("Подключилось устройство: \(name)")
                : L("Подключилось устройство: \(name) (\(ip))")
        case .left(_, let name, let ip):
            body = ip.isEmpty
                ? L("Отключилось устройство: \(name)")
                : L("Отключилось устройство: \(name) (\(ip))")
        }
        post(body)
    }

    private func recovery(from previous: Kind) -> String {
        switch previous {
        case .internet: return L("Интернет Wi‑Fi роутера снова есть")
        case .vpn: return L("Туннель снова отвечает")
        case .unreachable: return L("Связь с Wi‑Fi роутером есть")
        case .ok: return L("Связь с Wi‑Fi роутером есть")
        }
    }

    private func text(for kind: Kind, previous: Kind) -> String {
        switch kind {
        case .internet: return L("У Wi‑Fi роутера нет интернета")
        case .vpn: return L("Туннель не отвечает")
        case .unreachable: return L("Мак не видит Wi‑Fi роутер")
        case .ok: return recovery(from: previous)
        }
    }

    private func post(_ body: String) {
        Self.onPost?(body)
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = "RouterPilot"
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request)
    }

    #if os(iOS)
    public static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: HealthRefresh.taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
    #endif
}
