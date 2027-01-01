import MinusEmailCore
import Foundation

/// What the calendar tab shows: one day, seven days around it, or its month.
public enum MobileCalendarMode: String, CaseIterable, Sendable {
    case day = "Day"
    case week = "Week"
    case month = "Month"
}

/// The server's calendar answers and changes; a protocol so the tests need
/// no server.
public protocol MobileCalendarSource: Sendable {
    func calendarEvents(from: Date, to: Date) async throws -> CalendarEvents
    func createCalendarEvent(_ input: CalendarEventInput) async throws -> CalendarEvent
    func updateCalendarEvent(id: String, input: CalendarEventInput) async throws -> CalendarEvent
    func deleteCalendarEvent(id: String) async throws
    func respondToCalendarEvent(id: String, response: CalendarResponse) async throws -> CalendarEvent
}

extension GraphQLClient: MobileCalendarSource {
    public func calendarEvents(from: Date, to: Date) async throws -> CalendarEvents {
        try await execute(
            CalendarEventsQuery.self,
            variables: .init(from: GraphQLDateTime(from), to: GraphQLDateTime(to))
        ).calendarEvents
    }

    public func createCalendarEvent(_ input: CalendarEventInput) async throws -> CalendarEvent {
        try await execute(CreateCalendarEventMutation.self, variables: .init(input: input))
            .createCalendarEvent
    }

    public func updateCalendarEvent(
        id: String,
        input: CalendarEventInput
    ) async throws -> CalendarEvent {
        try await execute(UpdateCalendarEventMutation.self, variables: .init(id: id, input: input))
            .updateCalendarEvent
    }

    public func deleteCalendarEvent(id: String) async throws {
        _ = try await execute(DeleteCalendarEventMutation.self, variables: .init(id: id))
    }

    public func respondToCalendarEvent(
        id: String,
        response: CalendarResponse
    ) async throws -> CalendarEvent {
        try await execute(
            RespondToCalendarEventMutation.self,
            variables: .init(id: id, response: response)
        ).respondToCalendarEvent
    }
}

/// An event placed in the reader's own time. An all-day event is whole days
/// here, whatever time zone it was made in.
public struct MobileCalendarEvent: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let start: Date
    /// The end, not included. For an all-day event, the start of the day
    /// after its last day.
    public let end: Date
    public let allDay: Bool
    public let calendarName: String?
    /// The calendar's colour as `#rrggbb`.
    public let colorHex: String?
    /// The reader said no to this one.
    public let declined: Bool
    /// Everything the server said about it, for the details screen.
    public let details: CalendarEvent

    public init(
        id: String,
        title: String,
        start: Date,
        end: Date,
        allDay: Bool,
        calendarName: String?,
        colorHex: String?,
        declined: Bool,
        details: CalendarEvent
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.calendarName = calendarName
        self.colorHex = colorHex
        self.declined = declined
        self.details = details
    }
}

public extension MobileCalendarEvent {
    /// One occurrence of an event that repeats.
    var isRepeating: Bool {
        details.recurringEventId != nil
    }

    /// The reader was invited by someone else, so there is an answer to give.
    var canRespond: Bool {
        details.myResponse != nil && !details.isOrganizer
    }

    var canEdit: Bool {
        details.canEdit
    }
}

/// A timed event on a day's timeline. Events that overlap share the width:
/// each takes one of `columns` equal columns.
public struct MobileCalendarBlock: Equatable, Sendable, Identifiable {
    public let event: MobileCalendarEvent
    /// Minutes from midnight by the clock, 0 for an event that began earlier.
    public let startMinute: Int
    public let endMinute: Int
    public let column: Int
    public let columns: Int

    public var id: String { event.id }
}

/// What was last fetched, kept so the tab opens with something to show.
public struct MobileCalendarSnapshot: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date
    public let response: CalendarEvents

    public init(start: Date, end: Date, response: CalendarEvents) {
        self.start = start
        self.end = end
        self.response = response
    }

    public var window: DateInterval {
        DateInterval(start: start, end: max(start, end))
    }
}

public enum MobileCalendar {
    public static let untitled = "(No title)"
    /// A block is never drawn shorter than this, so its title can be read.
    public static let minimumBlockMinutes = 30
    private static let minutesInDay = 24 * 60

    // MARK: - Events

    /// The server's events in the reader's time, earliest first.
    public static func events(
        from response: CalendarEvents,
        calendar: Calendar
    ) -> [MobileCalendarEvent] {
        let calendars = Dictionary(
            response.calendars.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return response.events
            .compactMap { event -> MobileCalendarEvent? in
                guard let start = moment(event.start, allDay: event.allDay, calendar: calendar),
                      let end = moment(event.end, allDay: event.allDay, calendar: calendar)
                else { return nil }
                let source = calendars[event.calendarId]
                let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return MobileCalendarEvent(
                    id: event.id,
                    title: title.isEmpty ? untitled : title,
                    start: start,
                    end: max(start, end),
                    allDay: event.allDay,
                    calendarName: source?.name,
                    colorHex: source?.color,
                    declined: event.myResponse == .declined,
                    details: event
                )
            }
            .sorted(by: precedes)
    }

    /// An all-day event's days arrive as midnight UTC. Here they become the
    /// same dates in the reader's time zone, so a holiday is not a day early
    /// west of Greenwich.
    static func moment(_ stamp: GraphQLDateTime, allDay: Bool, calendar: Calendar) -> Date? {
        guard let date = stamp.date else { return nil }
        guard allDay else { return date }
        guard let utcZone = TimeZone(secondsFromGMT: 0) else { return date }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = utcZone
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        let parts = utc.dateComponents([.year, .month, .day], from: date)
        return local.date(from: parts)
    }

    /// All-day events before timed ones that start at the same moment, then
    /// the longer event first, so a list reads from the top down.
    static func precedes(_ first: MobileCalendarEvent, _ second: MobileCalendarEvent) -> Bool {
        if first.start != second.start {
            return first.start < second.start
        }
        if first.allDay != second.allDay {
            return first.allDay
        }
        if first.end != second.end {
            return first.end > second.end
        }
        return first.title.localizedCaseInsensitiveCompare(second.title) == .orderedAscending
    }

    // MARK: - Days

    /// The events that touch a day: those that fill it first, then by start.
    public static func events(
        on day: Date,
        from events: [MobileCalendarEvent],
        calendar: Calendar
    ) -> [MobileCalendarEvent] {
        guard let bounds = bounds(of: day, calendar: calendar) else { return [] }
        return events
            .filter { touches($0, bounds) }
            .sorted { first, second in
                let firstFills = fills(first, bounds)
                let secondFills = fills(second, bounds)
                if firstFills != secondFills {
                    return firstFills
                }
                return precedes(first, second)
            }
    }

    /// The events shown across the top of a day rather than on its timeline:
    /// all-day ones, and timed ones that run through the whole day.
    public static func banners(
        on day: Date,
        from events: [MobileCalendarEvent],
        calendar: Calendar
    ) -> [MobileCalendarEvent] {
        guard let bounds = bounds(of: day, calendar: calendar) else { return [] }
        return self.events(on: day, from: events, calendar: calendar).filter { fills($0, bounds) }
    }

    /// A day's timed events laid out on its timeline. Overlapping events sit
    /// side by side; a run of events that overlap one another shares one set
    /// of columns.
    public static func blocks(
        on day: Date,
        from events: [MobileCalendarEvent],
        calendar: Calendar
    ) -> [MobileCalendarBlock] {
        guard let bounds = bounds(of: day, calendar: calendar) else { return [] }
        let spans = self.events(on: day, from: events, calendar: calendar)
            .filter { !fills($0, bounds) }
            .map { event -> (event: MobileCalendarEvent, start: Int, end: Int) in
                var start = event.start <= bounds.start ? 0 : minute(of: event.start, calendar: calendar)
                let rawEnd = event.end >= bounds.end ? minutesInDay : minute(of: event.end, calendar: calendar)
                start = min(start, minutesInDay - minimumBlockMinutes)
                let end = min(minutesInDay, max(rawEnd, start + minimumBlockMinutes))
                return (event, start, end)
            }
            .sorted { first, second in
                first.start != second.start ? first.start < second.start : first.end > second.end
            }

        var blocks: [MobileCalendarBlock] = []
        var run: [(span: (event: MobileCalendarEvent, start: Int, end: Int), column: Int)] = []
        var columnEnds: [Int] = []
        var runEnd = 0

        func closeRun() {
            for placed in run {
                blocks.append(
                    MobileCalendarBlock(
                        event: placed.span.event,
                        startMinute: placed.span.start,
                        endMinute: placed.span.end,
                        column: placed.column,
                        columns: columnEnds.count
                    )
                )
            }
            run = []
            columnEnds = []
        }

        for span in spans {
            if !run.isEmpty, span.start >= runEnd {
                closeRun()
            }
            let column = columnEnds.firstIndex { $0 <= span.start } ?? columnEnds.count
            if column == columnEnds.count {
                columnEnds.append(span.end)
            } else {
                columnEnds[column] = span.end
            }
            run.append((span, column))
            runEnd = run.count == 1 ? span.end : max(runEnd, span.end)
        }
        closeRun()
        return blocks
    }

    // MARK: - Weeks and months

    /// Seven days with the focus in the middle: three before it, three after.
    public static func week(around focus: Date, calendar: Calendar) -> [Date] {
        let middle = calendar.startOfDay(for: focus)
        return (-3...3).compactMap { calendar.date(byAdding: .day, value: $0, to: middle) }
    }

    /// The weeks a month's grid shows: whole weeks from the calendar's first
    /// weekday, so days of the months either side fill the ends.
    public static func monthGrid(containing focus: Date, calendar: Calendar) -> [[Date]] {
        guard let month = calendar.dateInterval(of: .month, for: focus) else { return [] }
        let first = calendar.startOfDay(for: month.start)
        let weekday = calendar.component(.weekday, from: first)
        let lead = (weekday - calendar.firstWeekday + 7) % 7
        let days = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
        let weeks = (lead + days + 6) / 7
        guard let gridStart = calendar.date(byAdding: .day, value: -lead, to: first) else {
            return []
        }
        return (0..<weeks).map { week in
            (0..<7).compactMap { calendar.date(byAdding: .day, value: week * 7 + $0, to: gridStart) }
        }
    }

    /// The focus one step on or back: a day, seven days, or a month.
    public static func moved(
        _ focus: Date,
        by steps: Int,
        mode: MobileCalendarMode,
        calendar: Calendar
    ) -> Date {
        let day = calendar.startOfDay(for: focus)
        let result: Date?
        switch mode {
        case .day: result = calendar.date(byAdding: .day, value: steps, to: day)
        case .week: result = calendar.date(byAdding: .day, value: steps * 7, to: day)
        case .month: result = calendar.date(byAdding: .month, value: steps, to: day)
        }
        return result ?? day
    }

    // MARK: - Fetching

    /// The stretch of time fetched for a focus: its month's grid and a week
    /// either side. The day, the week around it and the month then all come
    /// from one answer.
    public static func window(around focus: Date, calendar: Calendar) -> DateInterval? {
        guard let shown = shown(around: focus, calendar: calendar),
              let start = calendar.date(byAdding: .day, value: -7, to: shown.start),
              let end = calendar.date(byAdding: .day, value: 7, to: shown.end)
        else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// Whether what was fetched still covers everything a focus can show.
    public static func covers(_ window: DateInterval, focus: Date, calendar: Calendar) -> Bool {
        guard let shown = shown(around: focus, calendar: calendar) else { return false }
        return window.start <= shown.start && window.end >= shown.end
    }

    /// From the first day to the end of the last day that any mode shows for
    /// a focus: the month grid, widened by the week around the focus.
    private static func shown(around focus: Date, calendar: Calendar) -> DateInterval? {
        let grid = monthGrid(containing: focus, calendar: calendar)
        let days = week(around: focus, calendar: calendar)
        guard let gridFirst = grid.first?.first, let gridLast = grid.last?.last,
              let weekFirst = days.first, let weekLast = days.last,
              let end = calendar.date(byAdding: .day, value: 1, to: max(gridLast, weekLast))
        else { return nil }
        return DateInterval(start: min(gridFirst, weekFirst), end: end)
    }

    // MARK: - Helpers

    private static func bounds(of day: Date, calendar: Calendar) -> DateInterval? {
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return DateInterval(start: start, end: end)
    }

    private static func touches(_ event: MobileCalendarEvent, _ bounds: DateInterval) -> Bool {
        if event.end > event.start {
            return event.start < bounds.end && event.end > bounds.start
        }
        // An event with no length still belongs to the day it is in.
        return event.start >= bounds.start && event.start < bounds.end
    }

    private static func fills(_ event: MobileCalendarEvent, _ bounds: DateInterval) -> Bool {
        event.allDay || (event.start <= bounds.start && event.end >= bounds.end)
    }

    private static func minute(of date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}
