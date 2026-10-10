import SwiftUI
import AppKit

@main
struct RouterPilotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var service = RouterService()

    var body: some Scene {
        WindowGroup("RouterPilot") {
            ContentView()
                .environment(service)
                .frame(minWidth: 860, minHeight: 560)
                .task { await service.start() }
        }
        .windowResizability(.contentMinSize)
    }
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
