import SwiftUI
import BackgroundTasks
import RouterPilotKit

@main
struct RouterPilotApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var service = RouterService.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(service)
                .task {
                    await service.start()
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background:
                        service.didEnterBackground()
                    case .active:
                        Task { await service.didBecomeActive() }
                    default:
                        break
                    }
                }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: HealthRefresh.taskID, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task { @MainActor in
                let reached = await RouterService.shared.runBackgroundHealth()
                // The system consumes this request. The next one has to be submitted here,
                // or background health runs only once until the app is opened again.
                LocalAlerts.schedule()
                refresh.setTaskCompleted(success: reached)
            }
            refresh.expirationHandler = {
                work.cancel()
                Task { @MainActor in LocalAlerts.schedule() }
            }
        }
        return true
    }
}
