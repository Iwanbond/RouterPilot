import SwiftUI
import AppKit
import RouterPilotKit

@main
struct RouterPilotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var service = RouterService()
    @State private var directory = RouterDirectory()

    var body: some Scene {
        WindowGroup("RouterPilot") {
            ContentView()
                .environment(service)
                .environment(directory)
                .frame(minWidth: 980, minHeight: 560)
                .task {
                    directory.attach(service)
                    await service.start()
                }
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
    }

    @AppStorage(GlassLevel.key) private var glassRaw = GlassLevel.clear.rawValue
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
