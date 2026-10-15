import SwiftUI
import RouterPilotKit

@main
struct RouterPilotApp: App {
    @State private var service = RouterService()
    @State private var directory = RouterDirectory()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(service)
                .environment(directory)
                .task {
                    directory.attach(service)
                    await service.start()
                }
        }
    }
}
