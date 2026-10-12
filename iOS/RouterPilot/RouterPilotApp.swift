import SwiftUI
import RouterPilotKit

@main
struct RouterPilotApp: App {
    @State private var service = RouterService()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(service)
                .task { await service.start() }
        }
    }
}
