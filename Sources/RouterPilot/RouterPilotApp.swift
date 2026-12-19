import SwiftUI
import AppKit
import ServiceManagement
import RouterPilotKit
import RouterPilotSSH

@main
struct RouterPilotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var service = RouterService.shared

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environment(service)
                .frame(minWidth: 980, minHeight: 560)
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    Task { await service.didWake() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await service.didBecomeActive() }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu(L("Вид")) {
                Picker(L("Оформление"), selection: $themeRaw) {
                    ForEach(AppDesignTheme.allCases) { theme in
                        Label {
                            Text(theme.title)
                        } icon: {
                            theme.menuSwatch
                        }
                        .tag(theme.rawValue)
                    }
                }
                Picker(L("Прозрачность"), selection: $glassRaw) {
                    ForEach(GlassLevel.allCases) { l in
                        Text(l.title).tag(l.rawValue)
                    }
                }
                .disabled(AppDesignTheme.resolve(themeRaw).isAmbientGlass)
                Picker(L("Единицы скорости"), selection: $speedUnitRaw) {
                    ForEach(SpeedDisplayUnit.allCases) { unit in
                        Text(unit.title).tag(unit.rawValue)
                    }
                }
                Toggle(L("Скрывать адреса"), isOn: $hideAddresses)
            }
        }

        MenuBarExtra("RouterPilot", systemImage: "wifi.router") {
            MenuBarStatus(loginNote: LoginItem.note)
                .environment(service)
        }
        .menuBarExtraStyle(.window)
    }

    @AppStorage(AppDesignTheme.storageKey) private var themeRaw = AppDesignTheme.standard.rawValue
    @AppStorage(GlassLevel.key) private var glassRaw = GlassLevel.clear.rawValue
    @AppStorage(SpeedDisplayUnit.storageKey) private var speedUnitRaw = SpeedDisplayUnit.mbps.rawValue
    @AppStorage(AddressPrivacy.storageKey) private var hideAddresses = false
}

@MainActor
enum LoginItem {
    static var note: String?
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Keychain.migrateAndPurgeLegacyFiles()
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
        Task { @MainActor in
            await RouterService.shared.start()
        }
        let path = Bundle.main.bundleURL.path
        guard path.hasPrefix("/Applications/") else {
            LoginItem.note = L("Автозапуск доступен, когда приложение лежит в /Applications.")
            return
        }
        do {
            if SMAppService.mainApp.status == .notRegistered {
                try SMAppService.mainApp.register()
            }
        } catch {
            LoginItem.note = L("Автозапуск не включился. Положите приложение в /Applications.")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
