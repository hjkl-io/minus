import MinusEmailCore
import Foundation

/// How often a new event repeats.
public enum MobileCalendarRepeat: String, CaseIterable, Sendable {
    case never
    case daily
    case weekly
    case everyTwoWeeks
    case monthly
    case yearly

    public var title: String {
        switch self {
        case .never: return "Does not repeat"
        case .daily: return "Every day"
        case .weekly: return "Every week"
        case .everyTwoWeeks: return "Every two weeks"
        case .monthly: return "Every month"
        case .yearly: return "Every year"
        }
    }

    var rule: (frequency: CalendarFrequency, interval: Int)? {
        switch self {
        case .never: return nil
        case .daily: return (.daily, 1)
        case .weekly: return (.weekly, 1)
        case .everyTwoWeeks: return (.weekly, 2)
        case .monthly: return (.monthly, 1)
        case .yearly: return (.yearly, 1)
        }
    }
}

/// An event being written: a new one, or an existing one being changed.
///
/// `start` and `end` are instants. For a timed event the form shows and edits
/// them on the clock of `timeZoneID`, and that zone travels with the event:
/// guests see it in their own zone, and a repeating event keeps to that
/// zone's clock when the clocks change. For an all-day event only their
/// dates in the phone's own zone count, and no zone is sent: it is the same
/// days everywhere.
public struct MobileCalendarDraft: Equatable, Sendable {
    public var title = ""
    public var calendarID: String
    public var allDay = false
    public var start: Date
    /// For an all-day event, any moment of its last day.
    public var end: Date
    /// An IANA name, such as `Europe/Lisbon`.
    public var timeZoneID: String
    public var location = ""
    public var notes = ""
    /// Addresses as typed, separated by commas, semicolons, spaces or lines.
    public var guests = ""
    public var addMeet = false
    public var repeats: MobileCalendarRepeat = .never
    /// The last day a repeating event happens; nil for one with no end.
    public var repeatsUntil: Date?
    /// The event being changed; nil for a new one.
    public var editingID: String?
    /// The event already has a call, so there is none to add.
    public var hasCall = false

    public var isEditing: Bool {
        editingID != nil
    }

    public init(calendarID: String, start: Date, end: Date, timeZoneID: String) {
        self.calendarID = calendarID
        self.start = start
        self.end = end
        self.timeZoneID = timeZoneID
    }

    // MARK: - Starting points

    /// A new one-hour event on a day: at the next full hour when the day is
    /// today, at nine otherwise.
    public static func new(
        on day: Date,
        now: Date,
        calendarID: String,
        calendar: Calendar
    ) -> MobileCalendarDraft {
        let dayStart = calendar.startOfDay(for: day)
        var hour = 9
        if calendar.isDate(day, inSameDayAs: now) {
            hour = min(calendar.component(.hour, from: now) + 1, 23)
        }
        let start = calendar.date(byAdding: .hour, value: hour, to: dayStart) ?? dayStart
        return MobileCalendarDraft(
            calendarID: calendarID,
            start: start,
            end: start.addingTimeInterval(3_600),
            timeZoneID: calendar.timeZone.identifier
        )
    }

    /// A new one-hour event where the timeline was tapped: on that day, at
    /// the half hour the tap fell in.
    public static func new(
        on day: Date,
        tappedMinute: Double,
        calendarID: String,
        calendar: Calendar
    ) -> MobileCalendarDraft {
        let slot = slotStart(tappedMinute)
        let dayStart = calendar.startOfDay(for: day)
        // By the clock rather than by counting from midnight, which is an
        // hour out on the day the clocks change.
        let start = calendar.date(bySettingHour: slot / 60, minute: slot % 60, second: 0, of: dayStart)
            ?? dayStart.addingTimeInterval(Double(slot) * 60)
        return MobileCalendarDraft(
            calendarID: calendarID,
            start: start,
            end: start.addingTimeInterval(3_600),
            timeZoneID: calendar.timeZone.identifier
        )
    }

    /// A new event over the stretch of a day that was dragged across, from
    /// either end: it starts and ends on the quarter hours around the drag
    /// and lasts half an hour at least.
    public static func new(
        on day: Date,
        draggedFrom first: Double,
        to second: Double,
        calendarID: String,
        calendar: Calendar
    ) -> MobileCalendarDraft {
        let span = draggedSpan(first, second)
        let dayStart = calendar.startOfDay(for: day)
        let start = calendar.date(bySettingHour: span.start / 60, minute: span.start % 60, second: 0, of: dayStart)
            ?? dayStart.addingTimeInterval(Double(span.start) * 60)
        return MobileCalendarDraft(
            calendarID: calendarID,
            start: start,
            end: start.addingTimeInterval(Double(span.end - span.start) * 60),
            timeZoneID: calendar.timeZone.identifier
        )
    }

    /// The minutes of the day a drag covers, whichever way it went.
    public static func draggedSpan(_ first: Double, _ second: Double) -> (start: Int, end: Int) {
        let day = 24 * 60
        func minute(_ value: Double) -> Double {
            value.isFinite ? min(max(value, 0), Double(day)) : 0
        }
        let low = min(minute(first), minute(second))
        let high = max(minute(first), minute(second))
        var start = Int((low / 15).rounded(.down)) * 15
        var end = Int((high / 15).rounded(.up)) * 15
        end = min(max(end, start + 30), day)
        start = min(start, end - 30)
        return (start, end)
    }

    /// The minute of the day a tapped event starts at: the half hour the
    /// tap fell in, and no later than eleven at night, so the hour it lasts
    /// ends within the day.
    public static func slotStart(_ tappedMinute: Double) -> Int {
        guard tappedMinute.isFinite else { return 0 }
        let minute = min(max(tappedMinute, 0), 24 * 60 - 1)
        let slot = Int((minute / 30).rounded(.down)) * 30
        return min(slot, 23 * 60)
    }

    /// An existing event as the form shows it. A timed event keeps the zone
    /// it was made in. The reader and the organiser are not listed as
    /// guests: they stay on the event whatever the list says.
    public static func editing(
        _ event: MobileCalendarEvent,
        calendar: Calendar
    ) -> MobileCalendarDraft {
        var end = event.end
        if event.allDay {
            // The event ends at the start of the day after its last day.
            end = calendar.date(byAdding: .day, value: -1, to: event.end) ?? event.start
            end = max(end, event.start)
        }
        var draft = MobileCalendarDraft(
            calendarID: event.details.calendarId,
            start: event.start,
            end: end,
            timeZoneID: event.details.timeZone ?? calendar.timeZone.identifier
        )
        draft.title = event.details.title
        draft.allDay = event.allDay
        draft.location = event.details.location ?? ""
        draft.notes = event.details.notes ?? ""
        draft.guests = event.details.attendees
            .filter { !$0.isSelf && !$0.organizer }
            .map(\.email)
            .joined(separator: ", ")
        draft.editingID = event.id
        draft.hasCall = event.details.meetingUrl != nil
        return draft
    }

    // MARK: - Changing

    /// Moves the event to another zone, keeping what the clock says: ten
    /// o'clock stays ten o'clock, now in the new zone.
    public mutating func move(toZone identifier: String) {
        guard identifier != timeZoneID,
              let from = TimeZone(identifier: timeZoneID),
              let to = TimeZone(identifier: identifier)
        else { return }
        start = Self.sameClock(start, from: from, to: to)
        end = Self.sameClock(end, from: from, to: to)
        timeZoneID = identifier
    }

    /// Moving the start moves the end with it, so the event keeps its length.
    public mutating func moveStart(from previous: Date) {
        end = end.addingTimeInterval(start.timeIntervalSince(previous))
    }

    // MARK: - Checking

    public var guestList: [String] {
        guests
            .components(separatedBy: CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// What stops this from being saved, in words for the form; nil when
    /// nothing does.
    public func problem(calendar: Calendar) -> String? {
        if allDay {
            if calendar.startOfDay(for: end) < calendar.startOfDay(for: start) {
                return "The last day is before the first."
            }
        } else if end <= start {
            return "The event ends before it starts."
        }
        if let wrong = guestList.first(where: { !Self.looksLikeAddress($0) }) {
            return "\"\(wrong)\" is not an email address."
        }
        if repeats != .never, let repeatsUntil,
           calendar.startOfDay(for: repeatsUntil) < calendar.startOfDay(for: start) {
            return "The repeat ends before the first event."
        }
        return nil
    }

    // MARK: - Sending

    /// What the server is sent. `calendar` is the phone's own, whose zone
    /// decides the dates of an all-day event.
    public func input(calendar: Calendar) -> CalendarEventInput {
        let zone = TimeZone(identifier: timeZoneID) ?? calendar.timeZone
        let trimmedLocation = location.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return CalendarEventInput(
            calendarId: calendarID,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            allDay: allDay,
            start: allDay ? nil : GraphQLDateTime(start),
            end: allDay ? nil : GraphQLDateTime(end),
            startDate: allDay ? Self.dayString(start, in: calendar.timeZone) : nil,
            endDate: allDay ? Self.dayString(end, in: calendar.timeZone) : nil,
            timeZone: allDay ? nil : zone.identifier,
            location: trimmedLocation.isEmpty ? nil : trimmedLocation,
            notes: trimmedNotes.isEmpty ? nil : trimmedNotes,
            guests: guestList,
            addMeet: addMeet && !hasCall,
            repeat: isEditing ? nil : repeatInput(zone: zone, calendar: calendar)
        )
    }

    private func repeatInput(zone: TimeZone, calendar: Calendar) -> CalendarRepeatInput? {
        guard let rule = repeats.rule else { return nil }
        var until: GraphQLDateTime?
        var untilDate: String?
        if let repeatsUntil {
            if allDay {
                untilDate = Self.dayString(repeatsUntil, in: calendar.timeZone)
            } else {
                // The last moment of that day on the event's own clock.
                var eventCalendar = Calendar(identifier: .gregorian)
                eventCalendar.timeZone = zone
                let dayStart = eventCalendar.startOfDay(for: repeatsUntil)
                let nextDay = eventCalendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
                until = GraphQLDateTime(nextDay.addingTimeInterval(-1))
            }
        }
        return CalendarRepeatInput(
            frequency: rule.frequency,
            interval: rule.interval == 1 ? nil : rule.interval,
            until: until,
            untilDate: untilDate
        )
    }

    // MARK: - Helpers

    /// A date as `YYYY-MM-DD` in a zone, on the Gregorian calendar whatever
    /// calendar the phone is set to.
    static func dayString(_ date: Date, in zone: TimeZone) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = zone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The instant at which `to`'s clock shows what `from`'s shows at `date`.
    static func sameClock(_ date: Date, from: TimeZone, to: TimeZone) -> Date {
        var source = Calendar(identifier: .gregorian)
        source.timeZone = from
        var target = Calendar(identifier: .gregorian)
        target.timeZone = to
        let parts = source.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return target.date(from: parts) ?? date
    }

    static func looksLikeAddress(_ text: String) -> Bool {
        let parts = text.components(separatedBy: "@")
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".")
            && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
    }
}

/// Time zones as the form names them.
public enum MobileCalendarZone {
    /// `Lisbon (GMT+0)`, `Kolkata (GMT+5:30)`: the place, and how far its
    /// clock is from Greenwich at that moment.
    public static func label(_ identifier: String, at date: Date) -> String {
        let place = (identifier.components(separatedBy: "/").last ?? identifier)
            .replacingOccurrences(of: "_", with: " ")
        guard let zone = TimeZone(identifier: identifier) else { return place }
        return "\(place) (\(offset(zone, at: date)))"
    }

    public static func offset(_ zone: TimeZone, at date: Date) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let minutes = abs(seconds) / 60
        let sign = seconds < 0 ? "-" : "+"
        if minutes % 60 == 0 {
            return "GMT\(sign)\(minutes / 60)"
        }
        return "GMT\(sign)\(minutes / 60):" + String(format: "%02d", minutes % 60)
    }
}
