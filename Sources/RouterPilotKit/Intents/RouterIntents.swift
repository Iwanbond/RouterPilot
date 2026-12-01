import AppIntents
import Foundation

// MARK: - Informational App Intents

/// Returns the number of devices currently connected to the local network / Wi-Fi.
public struct GetConnectedDevicesCountIntent: AppIntent {
    public static let title: LocalizedStringResource = "Сколько устройств подключено"
    public static let description = IntentDescription("Показывает количество активных устройств, подключённых к сети Wi‑Fi роутера")

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Int?> {
        let snap = WidgetSnapshotStore.load()
        let raw = snap.onlineText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let count = Int(raw), count >= 0 else {
            let dialog = LocalizedStringResource("Данные о подключённых устройствах недоступны или Wi‑Fi роутер отключён.", bundle: .atURL(Bundle.module.bundleURL))
            return .result(value: nil, dialog: IntentDialog(dialog))
        }
        let dialog = LocalizedStringResource("К сети Wi‑Fi роутера подключено \(count) устройств.", bundle: .atURL(Bundle.module.bundleURL))
        return .result(value: count, dialog: IntentDialog(dialog))
    }
}

/// Returns today's total traffic consumed through the router.
public struct GetTodayTrafficIntent: AppIntent {
    public static let title: LocalizedStringResource = "Расход трафика за сегодня"
    public static let description = IntentDescription("Показывает суммарный объём трафика, прошедшего через Wi‑Fi роутер за сегодня")

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let snap = WidgetSnapshotStore.load()
        let traffic = snap.todayTraffic ?? "—"
        let dialog: LocalizedStringResource
        if let t = snap.todayTraffic, !t.isEmpty, t != "—" {
            dialog = LocalizedStringResource("Сегодня через Wi‑Fi роутер прошло \(t) трафика.", bundle: .atURL(Bundle.module.bundleURL))
        } else {
            dialog = LocalizedStringResource("Данные о расходе трафика за сегодня пока недоступны.", bundle: .atURL(Bundle.module.bundleURL))
        }
        return .result(value: traffic, dialog: IntentDialog(dialog))
    }
}

/// Returns the active VPN tunnel status and exit country.
public struct GetTunnelStatusIntent: AppIntent {
    public static let title: LocalizedStringResource = "Состояние туннеля"
    public static let description = IntentDescription("Показывает текущее состояние туннеля и страну выхода")

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let snap = WidgetSnapshotStore.load()
        let status = snap.vpnHeadline.isEmpty ? L("Нет данных") : snap.vpnHeadline
        let unknownCountry = snap.country.isEmpty || snap.country == "страна неизвестна" || snap.country == L("страна неизвестна")
        let country = unknownCountry ? "" : " (\(L("страна: \(snap.country)")))"
        let combined = "\(status)\(country)"
        let dialog = LocalizedStringResource("Состояние туннеля: \(combined).", bundle: .atURL(Bundle.module.bundleURL))
        return .result(value: combined, dialog: IntentDialog(dialog))
    }
}

/// Returns general router status (model, firmware, tunnel state).
public struct GetRouterStatusIntent: AppIntent {
    public static let title: LocalizedStringResource = "Состояние Wi‑Fi роутера"
    public static let description = IntentDescription("Показывает модель, версию прошивки и статус Wi‑Fi роутера")

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let snap = WidgetSnapshotStore.load()
        let name = snap.hostname.isEmpty ? (snap.model.isEmpty ? L("Wi‑Fi Роутер") : snap.model) : snap.hostname
        let firmware = snap.firmware.isEmpty ? "" : " (\(snap.firmware))"
        let summary = "\(name)\(firmware) · \(snap.vpnHeadline)"
        let dialog = LocalizedStringResource("Wi‑Fi Роутер: \(summary).", bundle: .atURL(Bundle.module.bundleURL))
        return .result(value: summary, dialog: IntentDialog(dialog))
    }
}

// MARK: - Guarded Mutating App Intents

enum RouterIntentError: Error, CustomLocalizedStringResourceConvertible, Equatable {
    case rebootFailed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .rebootFailed(let reason):
            return LocalizedStringResource("Не удалось перезагрузить Wi‑Fi роутер: \(reason)", bundle: .atURL(Bundle.module.bundleURL))
        }
    }
}

/// Reboots the router. Explicitly requires user confirmation and cannot be triggered implicitly or silently.
public struct RebootRouterIntent: AppIntent {
    public static let title: LocalizedStringResource = "Перезагрузить Wi‑Fi роутер"
    public static let description = IntentDescription("Перезагружает домашний Wi‑Fi роутер с обязательным подтверждением пользователя")
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    public init() {}

    static func performReboot(using serviceProvider: @MainActor @Sendable () -> RouterService = { .shared }) async throws {
        let service = await MainActor.run { serviceProvider() }
        if let failure = await service.triggerRebootFromIntent() {
            throw RouterIntentError.rebootFailed(failure)
        }
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        // Enforce explicit confirmation before executing destructive/disruptive work.
        try await requestConfirmation(
            dialog: IntentDialog(LocalizedStringResource("Вы действительно хотите перезагрузить Wi‑Fi роутер? Домашний интернет и туннели будут временно недоступны.", bundle: .atURL(Bundle.module.bundleURL)))
        )

        try await Self.performReboot()
        return .result(dialog: IntentDialog(LocalizedStringResource("Команда перезагрузки отправлена на Wi‑Fi роутер.", bundle: .atURL(Bundle.module.bundleURL))))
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
                "Какое состояние Wi‑Fi роутера в \(.applicationName)",
                "Статус Wi‑Fi роутера в \(.applicationName)"
            ],
            shortTitle: "Статус Wi‑Fi роутера",
            systemImageName: "network"
        )
    }
}
