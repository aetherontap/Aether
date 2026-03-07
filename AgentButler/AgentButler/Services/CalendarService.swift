import EventKit
import Foundation

/// Manages calendar access for checking availability and creating events.
/// Uses @MainActor to avoid Sendable issues with EKEventStore and EKEvent.
@MainActor
final class CalendarService {
    private let eventStore = EKEventStore()

    struct CalendarEvent: Sendable {
        let title: String
        let startDate: Date
        let endDate: Date
        let location: String?
        let isAllDay: Bool
    }

    // MARK: - Authorization

    func requestAccess() async -> Bool {
        do {
            return try await eventStore.requestFullAccessToEvents()
        } catch {
            return false
        }
    }

    // MARK: - Check Availability

    func isSlotAvailable(start: Date, end: Date) -> Bool {
        let predicate = eventStore.predicateForEvents(
            withStart: start,
            end: end,
            calendars: nil
        )
        let events = eventStore.events(matching: predicate)
        return events.isEmpty
    }

    func eventsForDay(_ date: Date) -> [CalendarEvent] {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
            return []
        }

        let predicate = eventStore.predicateForEvents(
            withStart: startOfDay,
            end: endOfDay,
            calendars: nil
        )
        return eventStore.events(matching: predicate).map { event in
            CalendarEvent(
                title: event.title ?? "",
                startDate: event.startDate,
                endDate: event.endDate,
                location: event.location,
                isAllDay: event.isAllDay
            )
        }
    }

    // MARK: - Create Event

    func createEvent(
        title: String,
        startDate: Date,
        endDate: Date,
        location: String? = nil,
        notes: String? = nil
    ) throws -> String {
        let event = EKEvent(eventStore: eventStore)
        event.title = title
        event.startDate = startDate
        event.endDate = endDate
        event.location = location
        event.notes = notes
        event.calendar = eventStore.defaultCalendarForNewEvents

        try eventStore.save(event, span: .thisEvent)
        return event.eventIdentifier ?? ""
    }
}
