import ActivityKit
import Foundation

/// Live Activity attributes for showing pending actions in Dynamic Island and Lock Screen.
struct AgentButlerWidgetAttributes: ActivityAttributes {
    /// Static context that doesn't change during the activity.
    struct ContentState: Codable, Hashable {
        let pendingCount: Int
        let topActionTitle: String
        let topActionService: String
        let lastUpdated: Date
    }

    let teamName: String
}
