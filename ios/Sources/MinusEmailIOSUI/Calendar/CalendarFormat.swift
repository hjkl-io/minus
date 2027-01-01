import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

extension Color {
    /// A colour Google gives as `#rrggbb`; nil for anything else.
    init?(calendarHex: String?) {
        guard let text = calendarHex?.trimmingCharacters(in: .whitespaces),
              text.hasPrefix("#"), text.count == 7,
              let value = UInt32(text.dropFirst(), radix: 16)
        else { return nil }
        self = MinusEmailRGB(hex: value).color
    }
}

/// The words the calendar uses for dates and times, in the phone's own
/// language and clock.
enum CalendarFormat {
    static func period(_ mode: MobileCalendarMode, focus: Date) -> String {
        let calendar = Calendar.current
        switch mode {
        case .day:
            return dayTitle(focus)
        case .week:
            let days = MobileCalendar.week(around: focus, calendar: calendar)
            guard let first = days.first, let last = days.last, first < last else {
                return dayTitle(focus)
            }
            return (first..<last).formatted(date: .abbreviated, time: .omitted)
        case .month:
            return focus.formatted(.dateTime.month(.wide).year())
        }
    }

    static func dayTitle(_ day: Date) -> String {
        day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    static func weekday(_ day: Date) -> String {
        day.formatted(.dateTime.weekday(.abbreviated))
    }

    static func dayNumber(_ day: Date) -> String {
        day.formatted(.dateTime.day())
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func hour(_ hour: Int, on day: Date, calendar: Calendar) -> String {
        guard let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) else {
            return "\(hour)"
        }
        return date.formatted(.dateTime.hour())
    }

    static func timeRange(_ event: MobileCalendarEvent) -> String {
        guard event.end > event.start else { return time(event.start) }
        return "\(time(event.start)) – \(time(event.end))"
    }

    /// The whole of when an event is, for its details.
    static func when(_ event: MobileCalendarEvent) -> String {
        let calendar = Calendar.current
        if event.allDay {
            // The end is the day after the last day.
            let last = calendar.date(byAdding: .day, value: -1, to: event.end) ?? event.start
            if last <= event.start {
                return "\(dayTitle(event.start)) · All day"
            }
            return "\(dayTitle(event.start)) – \(dayTitle(last))"
        }
        if calendar.isDate(event.start, inSameDayAs: event.end) || event.end <= event.start {
            return "\(dayTitle(event.start)) · \(timeRange(event))"
        }
        let start = event.start.formatted(date: .abbreviated, time: .shortened)
        let end = event.end.formatted(date: .abbreviated, time: .shortened)
        return "\(start) – \(end)"
    }

    /// For an event made in another time zone, what its own clock says:
    /// the times above are the phone's.
    static func otherZone(_ event: MobileCalendarEvent) -> String? {
        guard !event.allDay,
              let identifier = event.details.timeZone,
              let zone = TimeZone(identifier: identifier),
              zone.secondsFromGMT(for: event.start) != TimeZone.current.secondsFromGMT(for: event.start)
        else { return nil }
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = zone
        let place = MobileCalendarZone.label(identifier, at: event.start)
        return "\(event.start.formatted(style)) in \(place)"
    }

    static func guest(_ guest: CalendarAttendee) -> String {
        let name = guest.isSelf ? "You" : (guest.name ?? guest.email)
        let answer: String
        switch guest.response {
        case .accepted: answer = "going"
        case .declined: answer = "not going"
        case .tentative: answer = "maybe"
        case .needsAction: answer = "no answer yet"
        }
        return guest.organizer ? "\(name) · organiser, \(answer)" : "\(name) · \(answer)"
    }

    /// Google lets a description hold HTML; the reader gets its text.
    static func notes(_ notes: String?) -> String? {
        guard let notes else { return nil }
        let text = notes.contains("<") ? MessageText.plainText(fromHTML: notes) : notes
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
