import Foundation

/// A notification the device sets itself for an event that is coming up.
public struct MobileCalendarReminder: Equatable, Sendable {
    /// One per event and time before it: an event may ask for several.
    public let id: String
    public let eventID: String
    public let title: String
    public let body: String
    public let at: Date
}

/// Which events the device reminds of, and when: as long before each as
/// its reminders in Google Calendar say. Nothing tells a device that is
/// asleep about the calendar, so the reminders are set ahead, each time the
/// calendar is read, for the days that follow.
public enum MobileCalendarReminders {
    /// How long before an event that says nothing of reminders, in minutes.
    public static let usualMinutes = 10
    /// How far ahead reminders are set.
    public static let horizon: TimeInterval = 7 * 24 * 60 * 60
    /// The system keeps a limited number of notifications waiting for an
    /// app, and snoozed threads use the same room.
    public static let limit = 24

    /// The soonest reminders first. Not for a whole-day event, one the
    /// reader said no to, or a reminder whose time has passed.
    public static func plan(
        events: [MobileCalendarEvent],
        now: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> [MobileCalendarReminder] {
        let times = DateFormatter()
        times.locale = locale
        times.timeZone = timeZone
        times.dateStyle = .none
        times.timeStyle = .short

        var seen = Set<String>()
        var plan: [MobileCalendarReminder] = []
        for event in events where !event.allDay && !event.declined
            && event.start > now && event.start.timeIntervalSince(now) <= horizon {
            let asked = event.details.reminderMinutes ?? []
            for minutes in Set(asked.isEmpty ? [usualMinutes] : asked) where minutes >= 0 {
                let at = event.start.addingTimeInterval(-Double(minutes) * 60)
                let id = "\(event.id):\(minutes)"
                guard at > now, seen.insert(id).inserted else { continue }
                var body = "\(times.string(from: event.start)) – \(times.string(from: event.end))"
                if let place = event.details.location?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !place.isEmpty {
                    body += " · \(place)"
                }
                plan.append(
                    MobileCalendarReminder(
                        id: id,
                        eventID: event.id,
                        title: event.title.isEmpty ? "(No title)" : event.title,
                        body: body,
                        at: at
                    )
                )
            }
        }
        return Array(plan.sorted { ($0.at, $0.id) < ($1.at, $1.id) }.prefix(limit))
    }
}
