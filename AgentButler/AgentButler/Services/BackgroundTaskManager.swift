import Foundation
import BackgroundTasks
import UserNotifications

/// Manages background tasks for proactive agent scanning.
final class BackgroundTaskManager: Sendable {
    static let shared = BackgroundTaskManager()

    private static let agentScanIdentifier = "com.agentbutler.agentscan"
    private static let dailyReviewIdentifier = "com.agentbutler.dailyreview"

    private init() {}

    // MARK: - Registration

    func registerTasks() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.agentScanIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleAgentScan(task: refreshTask)
        }

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.dailyReviewIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleDailyReview(task: processingTask)
        }
    }

    // MARK: - Scheduling

    func scheduleAgentScan() {
        let request = BGAppRefreshTaskRequest(identifier: Self.agentScanIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60) // 15 minutes
        try? BGTaskScheduler.shared.submit(request)
    }

    func scheduleDailyReview() {
        let request = BGProcessingTaskRequest(identifier: Self.dailyReviewIdentifier)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false

        // Schedule for next morning at 8 AM
        var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        components.hour = 8
        components.minute = 0
        if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) {
            components = Calendar.current.dateComponents([.year, .month, .day], from: tomorrow)
            components.hour = 8
        }
        if let scheduledDate = Calendar.current.date(from: components) {
            request.earliestBeginDate = scheduledDate
        }

        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: - Task Handling

    private func handleAgentScan(task: BGAppRefreshTask) {
        scheduleAgentScan() // Schedule the next one

        let scanTask = Task {
            let orchestrator = AgentOrchestrator()
            let services = loadConnectedServices()
            let cards = await orchestrator.runFullScan(services: services)

            if !cards.isEmpty {
                persistPendingCards(cards)
                await sendNotification(
                    title: "AgentButler",
                    body: "\(cards.count) action\(cards.count == 1 ? "" : "s") ready for your review"
                )
            }
        }

        task.expirationHandler = {
            scanTask.cancel()
        }

        Task {
            _ = await scanTask.result
            task.setTaskCompleted(success: !scanTask.isCancelled)
        }
    }

    private func handleDailyReview(task: BGProcessingTask) {
        scheduleDailyReview() // Schedule next

        let reviewTask = Task {
            let orchestrator = AgentOrchestrator()
            let services = loadConnectedServices()
            let cards = await orchestrator.runFullScan(services: services)

            if !cards.isEmpty {
                persistPendingCards(cards)
                await sendNotification(
                    title: "Morning Review",
                    body: "\(cards.count) item\(cards.count == 1 ? "" : "s") need your attention today"
                )
            }
        }

        task.expirationHandler = {
            reviewTask.cancel()
        }

        Task {
            _ = await reviewTask.result
            task.setTaskCompleted(success: !reviewTask.isCancelled)
        }
    }

    // MARK: - Helpers

    /// Serial queue to ensure atomic read-modify-write of pending cards.
    private static let persistQueue = DispatchQueue(label: "com.agentbutler.pendingcards")

    private func persistPendingCards(_ cards: [ActionCard]) {
        // Serialize access to prevent concurrent background tasks from losing data
        Self.persistQueue.sync {
            var existing = Self.loadPendingCards()
            for card in cards where !existing.contains(where: { $0.id == card.id }) {
                existing.append(card)
            }
            if let data = try? JSONEncoder().encode(existing) {
                UserDefaults.standard.set(data, forKey: "pendingBackgroundCards")
            }
        }
    }

    static func loadPendingCards() -> [ActionCard] {
        guard let data = UserDefaults.standard.data(forKey: "pendingBackgroundCards"),
              let cards = try? JSONDecoder().decode([ActionCard].self, from: data) else {
            return []
        }
        return cards
    }

    static func clearPendingCards() {
        UserDefaults.standard.removeObject(forKey: "pendingBackgroundCards")
    }

    private func loadPendingCards() -> [ActionCard] {
        Self.loadPendingCards()
    }

    private func loadConnectedServices() -> Set<ServiceType> {
        guard let data = UserDefaults.standard.data(forKey: "connectedServices"),
              let services = try? JSONDecoder().decode(Set<ServiceType>.self, from: data) else {
            return []
        }
        return services
    }

    private func sendNotification(title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        try? await UNUserNotificationCenter.current().add(request)
    }
}
