import AppIntents
import Foundation

// MARK: - Informational App Intents

/// Returns the number of devices currently connected to the local network / Wi-Fi.
public struct GetConnectedDevicesCountIntent: AppIntent {
    public static let title: LocalizedStringResource = "Сколько устройств подключено"
    public static let description = IntentDescription("Показывает количество активных устройств, подключённых к сети роутера")

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Int> {
        let snap = WidgetSnapshotStore.load()
        let count = Int(snap.onlineText) ?? 0
        let dialog: LocalizedStringResource
        if count <= 0 {
            dialog = "Данные о подключённых устройствах недоступны или роутер отключён."
        } else {
            dialog = "К сети роутера подключено \(count) устройств."
        }
        return .result(value: count, dialog: IntentDialog(dialog))
    }
}

/// Returns today's total traffic consumed through the router.
public struct GetTodayTrafficIntent: AppIntent {
    public static let title: LocalizedStringResource = "Расход трафика за сегодня"
    public static let description = IntentDescription("Показывает суммарный объём трафика, прошедшего через роутер за сегодня")

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let snap = WidgetSnapshotStore.load()
        let traffic = snap.todayTraffic ?? "—"
        let dialog: LocalizedStringResource
        if let t = snap.todayTraffic, !t.isEmpty, t != "—" {
            dialog = "Сегодня через роутер прошло \(t) трафика."
        } else {
            dialog = "Данные о расходе трафика за сегодня пока недоступны."
        }
        return .result(value: traffic, dialog: IntentDialog(dialog))
    }
}

/// Returns the active VPN tunnel status and exit country.
public struct GetTunnelStatusIntent: AppIntent {
    public static let title: LocalizedStringResource = "Состояние туннеля"
    public static let description = IntentDescription("Показывает текущее состояние VPN-туннеля и страну выхода")

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let snap = WidgetSnapshotStore.load()
        let status = snap.vpnHeadline.isEmpty ? "Нет данных" : snap.vpnHeadline
        let country = (snap.country.isEmpty || snap.country == "страна неизвестна") ? "" : " (страна: \(snap.country))"
        let combined = "\(status)\(country)"
        let dialog: LocalizedStringResource = "Состояние туннеля: \(combined)."
        return .result(value: combined, dialog: IntentDialog(dialog))
    }
}

/// Returns general router status (model, firmware, tunnel state).
public struct GetRouterStatusIntent: AppIntent {
    public static let title: LocalizedStringResource = "Состояние роутера"
    public static let description = IntentDescription("Показывает модель, версию прошивки и статус роутера")

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let snap = WidgetSnapshotStore.load()
        let name = snap.hostname.isEmpty ? (snap.model.isEmpty ? "Роутер" : snap.model) : snap.hostname
        let firmware = snap.firmware.isEmpty ? "" : " (\(snap.firmware))"
        let summary = "\(name)\(firmware) · \(snap.vpnHeadline)"
        let dialog: LocalizedStringResource = "Роутер: \(summary)."
        return .result(value: summary, dialog: IntentDialog(dialog))
    }
}

// MARK: - Guarded Mutating App Intents

enum RouterIntentError: Error, CustomLocalizedStringResourceConvertible, Equatable {
    case rebootFailed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .rebootFailed(let reason):
            return LocalizedStringResource("Не удалось перезагрузить роутер: \(reason)")
        }
    }
}

/// Reboots the router. Explicitly requires user confirmation and cannot be triggered implicitly or silently.
public struct RebootRouterIntent: AppIntent {
    public static let title: LocalizedStringResource = "Перезагрузить роутер"
    public static let description = IntentDescription("Перезагружает домашний роутер с обязательным подтверждением пользователя")
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    public init() {}

    static func performReboot(using serviceProvider: @MainActor @Sendable () -> RouterService = { .shared }) async throws {
        let service = await MainActor.run { serviceProvider() }
        if let failure = await service.triggerRebootFromIntent() {
            throw RouterIntentError.rebootFailed(failure)
        }
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        // Enforce explicit confirmation before executing destructive/disruptive work:
        if #available(macOS 15.0, iOS 18.0, *) {
            try await requestConfirmation(
                dialog: "Вы действительно хотите перезагрузить роутер? Домашний интернет и туннели будут временно недоступны."
            )
        } else {
            try await requestConfirmation()
        }

        try await Self.performReboot()
        return .result(dialog: IntentDialog("Команда перезагрузки отправлена на роутер."))
    }
}

// MARK: - App Shortcuts Provider

public struct RouterPilotShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetConnectedDevicesCountIntent(),
            phrases: [
                "Сколько устройств подключено в \(.applicationName)",
                "Сколько устройств в сети \(.applicationName)",
                "Количество устройств в \(.applicationName)"
            ],
            shortTitle: "Подключённые устройства",
            systemImageName: "laptopcomputer.and.iphone"
        )
        AppShortcut(
            intent: GetTodayTrafficIntent(),
            phrases: [
                "Сколько трафика потрачено сегодня в \(.applicationName)",
                "Расход трафика за сегодня в \(.applicationName)",
                "Трафик сегодня в \(.applicationName)"
            ],
            shortTitle: "Трафик за сегодня",
            systemImageName: "chart.bar.fill"
        )
        AppShortcut(
            intent: GetTunnelStatusIntent(),
            phrases: [
                "Какое состояние туннеля в \(.applicationName)",
                "Статус туннеля в \(.applicationName)",
                "Работает ли туннель в \(.applicationName)"
            ],
            shortTitle: "Статус туннеля",
            systemImageName: "shield.checkerboard"
        )
        AppShortcut(
            intent: GetRouterStatusIntent(),
            phrases: [
                "Какое состояние роутера в \(.applicationName)",
                "Статус роутера в \(.applicationName)"
            ],
            shortTitle: "Статус роутера",
            systemImageName: "network"
        )
    }
}
