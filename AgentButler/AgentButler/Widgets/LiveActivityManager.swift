import ActivityKit
import Foundation

/// Manages Live Activities for showing pending action count in Dynamic Island and Lock Screen.
@MainActor
final class LiveActivityManager: ObservableObject {
    static let shared = LiveActivityManager()

    @Published var currentActivity: Activity<AgentButlerWidgetAttributes>?

    private init() {}

    // MARK: - Start

    func startActivity(pendingCount: Int, topAction: String, service: String) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let attributes = AgentButlerWidgetAttributes(teamName: "AgentButler")
        let state = AgentButlerWidgetAttributes.ContentState(
            pendingCount: pendingCount,
            topActionTitle: topAction,
            topActionService: service,
            lastUpdated: Date()
        )

        let content = ActivityContent(state: state, staleDate: Date(timeIntervalSinceNow: 30 * 60))

        do {
            currentActivity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
        } catch {
            // Live Activities not available
        }
    }

    // MARK: - Update

    func updateActivity(pendingCount: Int, topAction: String, service: String) async {
        guard let activity = currentActivity else {
            startActivity(pendingCount: pendingCount, topAction: topAction, service: service)
            return
        }

        let state = AgentButlerWidgetAttributes.ContentState(
            pendingCount: pendingCount,
            topActionTitle: topAction,
            topActionService: service,
            lastUpdated: Date()
        )

        let content = ActivityContent(state: state, staleDate: Date(timeIntervalSinceNow: 30 * 60))
        await activity.update(content)
    }

    // MARK: - End

    func endActivity() async {
        guard let activity = currentActivity else { return }

        let finalState = AgentButlerWidgetAttributes.ContentState(
            pendingCount: 0,
            topActionTitle: "All caught up!",
            topActionService: "",
            lastUpdated: Date()
        )

        let content = ActivityContent(state: finalState, staleDate: nil)
        await activity.end(content, dismissalPolicy: .default)
        currentActivity = nil
    }
}
