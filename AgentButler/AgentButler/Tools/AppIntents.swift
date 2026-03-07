import AppIntents
import Foundation

// MARK: - Daily Review Intent

/// "Hey Siri, run daily review" — triggers a full agent scan and returns a summary.
struct RunDailyReviewIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Daily Review"
    static let description: IntentDescription = "Ask your AgentButler team to scan all connected services and surface actions."
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let orchestrator = AgentOrchestrator()
        let services = loadConnectedServices()
        let cards = await orchestrator.runFullScan(services: services)

        if cards.isEmpty {
            return .result(dialog: "All caught up! No actions needed right now.")
        } else {
            let summary = cards.prefix(3).map(\.title).joined(separator: ", ")
            return .result(dialog: "\(cards.count) actions ready: \(summary)")
        }
    }

    private func loadConnectedServices() -> Set<ServiceType> {
        guard let data = UserDefaults.standard.data(forKey: "connectedServices"),
              let services = try? JSONDecoder().decode(Set<ServiceType>.self, from: data) else {
            return []
        }
        return services
    }
}

// MARK: - Check Pending Actions Intent

struct CheckPendingActionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Pending Actions"
    static let description: IntentDescription = "See how many actions are waiting for your approval."

    func perform() async throws -> some IntentResult & ProvidesDialog {
        // In production, read from persisted card store
        return .result(dialog: "You have actions waiting for review. Open AgentButler to see them.")
    }
}

// MARK: - Scan Receipts Intent

struct ScanReceiptsIntent: AppIntent {
    static let title: LocalizedStringResource = "Scan Recent Receipts"
    static let description: IntentDescription = "Scan your recent photos for receipts and auto-categorize expenses."
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        return .result(dialog: "Opening AgentButler to scan your recent photos for receipts.")
    }
}

// MARK: - Shortcuts Provider

struct AgentButlerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunDailyReviewIntent(),
            phrases: [
                "Run daily review in \(.applicationName)",
                "Run \(.applicationName) review",
                "Check my \(.applicationName)",
                "What does \(.applicationName) have for me"
            ],
            shortTitle: "Daily Review",
            systemImageName: "person.3.fill"
        )
        AppShortcut(
            intent: CheckPendingActionsIntent(),
            phrases: [
                "Check pending actions in \(.applicationName)",
                "How many \(.applicationName) actions"
            ],
            shortTitle: "Pending Actions",
            systemImageName: "list.bullet.clipboard"
        )
        AppShortcut(
            intent: ScanReceiptsIntent(),
            phrases: [
                "Scan receipts with \(.applicationName)",
                "File expenses with \(.applicationName)"
            ],
            shortTitle: "Scan Receipts",
            systemImageName: "doc.text.viewfinder"
        )
    }
}
