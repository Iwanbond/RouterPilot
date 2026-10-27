import SwiftUI
import AppKit
import ServiceManagement
import RouterPilotKit

@main
struct RouterPilotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var service = RouterService.shared

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environment(service)
                .frame(minWidth: 980, minHeight: 560)
                .task { await service.start() }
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
            CommandMenu("Вид") {
                Picker("Прозрачность", selection: $glassRaw) {
                    ForEach(GlassLevel.allCases) { l in
                        Text(l.title).tag(l.rawValue)
                    }
                }
            }
        }

        MenuBarExtra("RouterPilot", systemImage: "wifi.router") {
            MenuBarStatus(loginNote: LoginItem.note)
                .environment(service)
                .task { await service.start() }
        }
        .menuBarExtraStyle(.window)
    }

    @AppStorage(GlassLevel.key) private var glassRaw = GlassLevel.clear.rawValue
}

extension RouterService {
    @MainActor static let shared = RouterService()
}

enum LoginItem {
    static var note: String?
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        Task { @MainActor in
            await RouterService.shared.start()
        }
        let path = Bundle.main.bundleURL.path
        guard path.hasPrefix("/Applications/") else {
            LoginItem.note = "Автозапуск доступен, когда приложение лежит в /Applications."
            return
        }
        do {
            if SMAppService.mainApp.status == .notRegistered {
                try SMAppService.mainApp.register()
            }
        } catch {
            LoginItem.note = "Автозапуск не включился. Положите приложение в /Applications."
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
