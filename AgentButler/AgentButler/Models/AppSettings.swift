import Foundation

struct AppSettings: Codable, Sendable {
    var morningReviewEnabled: Bool = true
    var morningReviewTime: Date = {
        var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        components.hour = 8
        components.minute = 0
        return Calendar.current.date(from: components) ?? Date()
    }()
    var newNotificationScan: Bool = true
    var autoScanOnOpen: Bool = true
    var hapticFeedback: Bool = true
    var showAgentTrace: Bool = false
}
