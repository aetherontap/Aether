import Foundation

extension Date {
    /// Returns a human-readable relative time string.
    var relativeString: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: self, relativeTo: Date())
    }

    /// Returns true if the date is today.
    var isToday: Bool {
        Calendar.current.isDateInToday(self)
    }

    /// Returns the start of the day.
    var startOfDay: Date {
        Calendar.current.startOfDay(for: self)
    }
}
