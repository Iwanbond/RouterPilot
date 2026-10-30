import Foundation
import UserNotifications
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
        UserDefaults.standard.removeObject(forKey: "localAlertKind")
        UserDefaults.standard.removeObject(forKey: "localAlertTroubleAt")
        UserDefaults.standard.removeObject(forKey: "localAlertsAsked")
    }

    private let center: UNUserNotificationCenter? = {
        let ext = Bundle.main.bundleURL.pathExtension
        guard ext == "app" || ext == "appex" else { return nil }
        return UNUserNotificationCenter.current()
    }()
    private let repeatWindow: TimeInterval = 15 * 60
    private let kindKey = "localAlertKind"
    private let troubleKey = "localAlertTroubleAt"
    private let askedKey = "localAlertsAsked"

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

    func requestOnce() {
        guard let center else { return }
        guard !UserDefaults.standard.bool(forKey: askedKey) else { return }
        UserDefaults.standard.set(true, forKey: askedKey)
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Quiet while the reading is still the on-disk cache or the path is unknown.
    /// Unreachable is announced on the Mac only, and only as «Мак не видит роутер».
    func consider(internetDown: Bool, vpnDown: Bool, unreachable: Bool, fromCache: Bool, pathUnknown: Bool) {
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

        let previous = Kind(rawValue: UserDefaults.standard.string(forKey: kindKey) ?? Kind.ok.rawValue) ?? .ok
        let now = Date().timeIntervalSince1970
        if next == previous {
            guard next != .ok else { return }
            let last = UserDefaults.standard.double(forKey: troubleKey)
            guard now - last >= repeatWindow else { return }
            post(text(for: next, previous: previous))
            UserDefaults.standard.set(now, forKey: troubleKey)
            return
        }
        if next == .ok {
            post(recovery(from: previous))
        } else {
            post(text(for: next, previous: previous))
            UserDefaults.standard.set(now, forKey: troubleKey)
        }
        UserDefaults.standard.set(next.rawValue, forKey: kindKey)
    }

    private func recovery(from previous: Kind) -> String {
        switch previous {
        case .internet: return "Интернет роутера снова есть"
        case .vpn: return "VPN снова отвечает"
        case .unreachable: return "Связь с роутером есть"
        case .ok: return "Связь с роутером есть"
        }
    }

    private func text(for kind: Kind, previous: Kind) -> String {
        switch kind {
        case .internet: return "У роутера нет интернета"
        case .vpn: return "VPN не отвечает"
        case .unreachable: return "Мак не видит роутер"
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
