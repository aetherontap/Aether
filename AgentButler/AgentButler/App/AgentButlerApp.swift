import SwiftUI
import BackgroundTasks

@main
struct AgentButlerApp: App {
    @StateObject private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundTaskManager.shared.registerTasks()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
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
