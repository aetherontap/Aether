import SwiftUI
import BackgroundTasks

@main
struct AgentButlerApp: App {
    @StateObject private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase
    @State private var hasRequestedNotifications = false

    init() {
        BackgroundTaskManager.shared.registerTasks()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .task {
                    if !hasRequestedNotifications {
                        hasRequestedNotifications = true
                        await NotificationService.shared.requestAuthorization()
                    }
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                BackgroundTaskManager.shared.scheduleAgentScan()
                BackgroundTaskManager.shared.scheduleDailyReview()
            case .active:
                Task {
                    await appState.refreshIfNeeded()
                }
            default:
                break
            }
        }
    }
}
