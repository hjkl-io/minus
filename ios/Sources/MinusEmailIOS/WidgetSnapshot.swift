import Foundation

// This file is also compiled into the widget and notification extensions,
// which do not link the package: it uses only Foundation.

/// What the widgets show: the newest of the inbox and the coming events,
/// as the app last saw them. The app writes it and the widgets read it;
/// a widget never asks Gmail or a server itself.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public struct Mail: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let sender: String
        public let subject: String
        public let date: Date
        public let unread: Bool

        public init(id: String, sender: String, subject: String, date: Date, unread: Bool) {
            self.id = id
            self.sender = sender
            self.subject = subject
            self.date = date
            self.unread = unread
        }
    }

    public struct Event: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let start: Date
        /// The end, not included.
        public let end: Date
        public let allDay: Bool
        /// The calendar's colour as `#rrggbb`.
        public let colorHex: String?

        public init(id: String, title: String, start: Date, end: Date, allDay: Bool, colorHex: String?) {
            self.id = id
            self.title = title
            self.start = start
            self.end = end
            self.allDay = allDay
            self.colorHex = colorHex
        }
    }

    /// One day's events, as a widget lists them.
    public struct Day: Equatable, Sendable {
        /// The start of the day.
        public let date: Date
        public let isToday: Bool
        public let events: [Event]
    }

    public var savedAt: Date
    /// False when no account is signed in: the widgets then say so.
    public var signedIn: Bool
    public var unread: Int
    /// The newest threads of the inbox, newest first.
    public var mail: [Mail]
    /// The events from today on, in the order they start.
    public var events: [Event]
    /// False until the calendar has been read once for the widgets.
    public var hasCalendar: Bool

    public init(savedAt: Date, signedIn: Bool, unread: Int, mail: [Mail], events: [Event], hasCalendar: Bool) {
        self.savedAt = savedAt
        self.signedIn = signedIn
        self.unread = unread
        self.mail = mail
        self.events = events
        self.hasCalendar = hasCalendar
    }

    /// How many threads and events a snapshot keeps: the largest widget
    /// shows fewer.
    public static let mailLimit = 8
    public static let eventLimit = 24
    /// How far ahead the next day with something on is looked for.
    public static let daysAhead = 7

    /// What is left of today: events that have not ended, earliest first.
    public func today(now: Date, calendar: Calendar) -> [Event] {
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        return events
            .filter { $0.start < end && $0.end > now && $0.end > start }
            .sorted { $0.start < $1.start }
    }

    /// Whether today had events that are over, so a widget can say "no
    /// more" where an empty day says "none".
    public func hadEarlier(now: Date, calendar: Calendar) -> Bool {
        let start = calendar.startOfDay(for: now)
        return events.contains { $0.end > start && $0.end <= now }
    }

    /// The days after today that have something on, nearest first, with
    /// the events that start on each.
    public func comingDays(now: Date, calendar: Calendar, count: Int) -> [Day] {
        let today = calendar.startOfDay(for: now)
        var days: [Day] = []
        for offset in 1...Self.daysAhead {
            guard days.count < count,
                  let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let next = calendar.date(byAdding: .day, value: 1, to: day)
            else { break }
            let onDay = events
                .filter { $0.start >= day && $0.start < next }
                .sorted { $0.start < $1.start }
            if !onDay.isEmpty {
                days.append(Day(date: day, isToday: false, events: onDay))
            }
        }
        return days
    }

    /// When what a widget shows changes without news from the app: as each
    /// of today's events ends, and at midnight.
    public func turningPoints(now: Date, calendar: Calendar) -> [Date] {
        var points = today(now: now, calendar: calendar).map(\.end)
        if let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) {
            points.append(midnight)
        }
        return Array(Set(points.filter { $0 > now })).sorted()
    }

    /// What a widget shows before the app has written anything, and in the
    /// picker where widgets are chosen: invented mail and events.
    public static func sample(now: Date, calendar: Calendar) -> WidgetSnapshot {
        let day = calendar.startOfDay(for: now)
        func at(_ hour: Int, _ minute: Int = 0, day offset: Int = 0) -> Date {
            calendar.date(byAdding: DateComponents(day: offset, hour: hour, minute: minute), to: day) ?? now
        }
        return WidgetSnapshot(
            savedAt: now,
            signedIn: true,
            unread: 4,
            mail: [
                Mail(id: "1", sender: "Grace Hopper", subject: "Compiler notes, section three", date: now, unread: true),
                Mail(id: "2", sender: "Li Wei", subject: "Lunch on Friday?", date: now.addingTimeInterval(-3600), unread: true),
                Mail(id: "3", sender: "Ada Byron", subject: "Proofs attached", date: now.addingTimeInterval(-86_400), unread: false),
                Mail(id: "4", sender: "Mary Gray", subject: "Reading list", date: now.addingTimeInterval(-90_000), unread: true),
                Mail(id: "5", sender: "Grete Hermann", subject: "Seminar room", date: now.addingTimeInterval(-170_000), unread: false),
                Mail(id: "6", sender: "José Ortega", subject: "Travel dates", date: now.addingTimeInterval(-180_000), unread: true),
            ],
            events: [
                Event(id: "a", title: "Design review", start: at(23, 0), end: at(23, 45), allDay: false, colorHex: "#2F5BEA"),
                Event(id: "b", title: "Standup", start: at(9, day: 1), end: at(9, 15, day: 1), allDay: false, colorHex: "#0E9384"),
                Event(id: "c", title: "Lunch with Li", start: at(13, day: 1), end: at(14, day: 1), allDay: false, colorHex: "#C4320A"),
            ],
            hasCalendar: true
        )
    }
}

/// Where a tap on a widget leads. The system hands the link to the app,
/// whatever its scheme, so none of these is declared in the app's list.
public enum WidgetLink {
    public static let scheme = "minus-widget"
    public static let mail = URL(string: "minus-widget://mail")
    public static let calendar = URL(string: "minus-widget://calendar")
    public static let search = URL(string: "minus-widget://search")
    /// A new message: the link every mail program answers.
    public static let compose = URL(string: "mailto:")
}
