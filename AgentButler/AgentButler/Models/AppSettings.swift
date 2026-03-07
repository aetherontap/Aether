import Foundation

struct AppSettings: Codable, Sendable {
    var morningReviewEnabled: Bool = true
    var morningReviewTime: Date = Calendar.current.date(from: DateComponents(hour: 8, minute: 0)) ?? Date()
    var newNotificationScan: Bool = true
    var autoScanOnOpen: Bool = true
    var hapticFeedback: Bool = true
    var showAgentTrace: Bool = false
}
