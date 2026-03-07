import UserNotifications
import Foundation

/// Manages notification permissions and delivery for proactive agent alerts.
final class NotificationService: Sendable {
    static let shared = NotificationService()

    private init() {}

    // MARK: - Authorization

    func requestAuthorization() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .badge, .sound]
            )
            if granted {
                registerCategories()
            }
            return granted
        } catch {
            return false
        }
    }

    // MARK: - Category Registration (called once)

    func registerCategories() {
        let approveAction = UNNotificationAction(
            identifier: "APPROVE",
            title: "Approve",
            options: [.foreground]
        )
        let rejectAction = UNNotificationAction(
            identifier: "REJECT",
            title: "Reject",
            options: [.destructive]
        )
        let category = UNNotificationCategory(
            identifier: "ACTION_CARD",
            actions: [approveAction, rejectAction],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    // MARK: - Send Notification

    func sendActionReady(title: String, body: String, cardId: UUID) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.badge = 1
        content.categoryIdentifier = "ACTION_CARD"
        content.userInfo = ["cardId": cardId.uuidString]

        let request = UNNotificationRequest(
            identifier: cardId.uuidString,
            content: content,
            trigger: nil
        )

        try? await UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Clear Badge

    func clearBadge() async {
        try? await UNUserNotificationCenter.current().setBadgeCount(0)
    }
}
