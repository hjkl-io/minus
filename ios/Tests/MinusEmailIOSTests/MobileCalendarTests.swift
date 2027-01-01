import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileCalendarTests: XCTestCase {
    private func calendar(_ zone: String = "UTC", firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int = 0,
        _ minute: Int = 0,
        in calendar: Calendar
    ) -> Date {
        calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        )!
    }

    private func served(
        _ id: String,
        start: String,
        end: String,
        allDay: Bool = false,
        title: String = "Event",
        calendarId: String = "primary",
        myResponse: CalendarResponse? = nil
    ) -> CalendarEvent {
        CalendarEvent(
            id: id,
            calendarId: calendarId,
            recurringEventId: nil,
            title: title,
            start: GraphQLDateTime(rawValue: start),
            end: GraphQLDateTime(rawValue: end),
            allDay: allDay,
            timeZone: nil,
            isOrganizer: true,
            canEdit: true,
            location: nil,
            notes: nil,
            attendees: [],
            myResponse: myResponse,
            webUrl: nil,
            meetingUrl: nil
        )
    }

    private func event(
        _ id: String,
        _ start: Date,
        _ end: Date,
        allDay: Bool = false
    ) -> MobileCalendarEvent {
        MobileCalendarEvent(
            id: id,
            title: id,
            start: start,
            end: end,
            allDay: allDay,
            calendarName: nil,
            colorHex: nil,
            declined: false,
            details: served(id, start: "2026-12-21T00:00:00Z", end: "2026-12-21T01:00:00Z")
        )
    }

    // MARK: - Events

    func testAnAllDayEventKeepsItsDatesWestOfGreenwich() {
        let newYork = calendar("America/New_York")
        let response = CalendarEvents(
            hasAccess: true,
            canWrite: true,
            calendars: [EventCalendar(id: "primary", name: "Me", color: "#16a765", primary: true, canEdit: true)],
            events: [
                served("holiday", start: "2026-12-25T00:00:00+00:00", end: "2026-12-26T00:00:00+00:00", allDay: true),
                served("call", start: "2026-12-25T15:00:00Z", end: "2026-12-25T15:30:00Z", title: "  "),
            ]
        )
        let events = MobileCalendar.events(from: response, calendar: newYork)

        XCTAssertEqual(events.map(\.id), ["holiday", "call"])
        XCTAssertEqual(events[0].start, date(2026, 12, 25, in: newYork))
        XCTAssertEqual(events[0].end, date(2026, 12, 26, in: newYork))
        XCTAssertEqual(events[0].colorHex, "#16a765")
        XCTAssertEqual(events[0].calendarName, "Me")
        // A timed event is an instant: ten in the morning in New York.
        XCTAssertEqual(events[1].start, date(2026, 12, 25, 10, 0, in: newYork))
        XCTAssertEqual(events[1].title, MobileCalendar.untitled)

        let christmas = MobileCalendar.events(on: date(2026, 12, 25, 12, in: newYork), from: events, calendar: newYork)
        XCTAssertEqual(christmas.map(\.id), ["holiday", "call"])
        let eve = MobileCalendar.events(on: date(2026, 12, 24, 12, in: newYork), from: events, calendar: newYork)
        XCTAssertEqual(eve.map(\.id), [])
    }

    func testADeclinedEventIsMarkedAndAnUnreadableOneDropped() {
        let utc = calendar()
        let response = CalendarEvents(
            hasAccess: true,
            canWrite: true,
            calendars: [],
            events: [
                served("no", start: "2026-12-21T09:00:00Z", end: "2026-12-21T10:00:00Z", myResponse: .declined),
                served("broken", start: "soon", end: "later"),
            ]
        )
        let events = MobileCalendar.events(from: response, calendar: utc)
        XCTAssertEqual(events.map(\.id), ["no"])
        XCTAssertTrue(events[0].declined)
        XCTAssertNil(events[0].colorHex)
    }

    // MARK: - Days

    func testADayListsWhatTouchesItWithWholeDayEventsFirst() {
        let utc = calendar()
        let events = [
            event("lunch", date(2026, 12, 21, 12, in: utc), date(2026, 12, 21, 13, in: utc)),
            event("trip", date(2026, 12, 20, 18, in: utc), date(2026, 12, 23, 9, in: utc)),
            event("offsite", date(2026, 12, 21, in: utc), date(2026, 12, 22, in: utc), allDay: true),
            event("late", date(2026, 12, 21, 23, in: utc), date(2026, 12, 22, 1, in: utc)),
            event("tomorrow", date(2026, 12, 22, 9, in: utc), date(2026, 12, 22, 10, in: utc)),
            event("ping", date(2026, 12, 21, 8, in: utc), date(2026, 12, 21, 8, in: utc)),
        ]
        let monday = date(2026, 12, 21, 15, in: utc)

        XCTAssertEqual(
            MobileCalendar.events(on: monday, from: events, calendar: utc).map(\.id),
            ["trip", "offsite", "ping", "lunch", "late"]
        )
        XCTAssertEqual(
            MobileCalendar.banners(on: monday, from: events, calendar: utc).map(\.id),
            ["trip", "offsite"]
        )
        // The trip ends at nine on the 23rd, so it is on that day's timeline.
        XCTAssertEqual(
            MobileCalendar.banners(on: date(2026, 12, 23, in: utc), from: events, calendar: utc).map(\.id),
            []
        )
    }

    func testOverlappingEventsShareTheWidth() {
        let utc = calendar()
        let day = date(2026, 12, 21, in: utc)
        let events = [
            event("a", date(2026, 12, 21, 9, in: utc), date(2026, 12, 21, 11, in: utc)),
            event("b", date(2026, 12, 21, 9, 30, in: utc), date(2026, 12, 21, 10, 30, in: utc)),
            event("c", date(2026, 12, 21, 10, 30, in: utc), date(2026, 12, 21, 11, 30, in: utc)),
            event("d", date(2026, 12, 21, 14, in: utc), date(2026, 12, 21, 15, in: utc)),
        ]
        let blocks = MobileCalendar.blocks(on: day, from: events, calendar: utc)

        XCTAssertEqual(blocks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(blocks.map(\.column), [0, 1, 1, 0])
        XCTAssertEqual(blocks.map(\.columns), [2, 2, 2, 1])
        XCTAssertEqual(blocks[0].startMinute, 9 * 60)
        XCTAssertEqual(blocks[0].endMinute, 11 * 60)
    }

    func testBlocksAreCutToTheDayAndNeverTooShortToRead() {
        let utc = calendar()
        let day = date(2026, 12, 21, in: utc)
        let events = [
            event("overnight", date(2026, 12, 20, 22, in: utc), date(2026, 12, 21, 2, in: utc)),
            event("ping", date(2026, 12, 21, 8, in: utc), date(2026, 12, 21, 8, 5, in: utc)),
            event("midnight", date(2026, 12, 21, 23, 50, in: utc), date(2026, 12, 22, 0, 30, in: utc)),
            event("offsite", date(2026, 12, 21, in: utc), date(2026, 12, 22, in: utc), allDay: true),
        ]
        let blocks = MobileCalendar.blocks(on: day, from: events, calendar: utc)

        XCTAssertEqual(blocks.map(\.id), ["overnight", "ping", "midnight"])
        XCTAssertEqual(blocks[0].startMinute, 0)
        XCTAssertEqual(blocks[0].endMinute, 120)
        XCTAssertEqual(blocks[1].endMinute - blocks[1].startMinute, MobileCalendar.minimumBlockMinutes)
        XCTAssertEqual(blocks[2].startMinute, 24 * 60 - MobileCalendar.minimumBlockMinutes)
        XCTAssertEqual(blocks[2].endMinute, 24 * 60)
        XCTAssertEqual(blocks.map(\.columns), [1, 1, 1])
    }

    // MARK: - Weeks and months

    func testTheWeekHasTheFocusInTheMiddle() {
        let utc = calendar()
        let week = MobileCalendar.week(around: date(2026, 12, 21, 16, 45, in: utc), calendar: utc)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.first, date(2026, 12, 18, in: utc))
        XCTAssertEqual(week[3], date(2026, 12, 21, in: utc))
        XCTAssertEqual(week.last, date(2026, 12, 24, in: utc))
    }

    func testTheMonthGridIsWholeWeeksFromTheFirstWeekday() {
        // December 2026 begins on a Tuesday.
        let monday = calendar(firstWeekday: 2)
        let december = MobileCalendar.monthGrid(containing: date(2026, 12, 21, in: monday), calendar: monday)
        XCTAssertEqual(december.count, 5)
        XCTAssertTrue(december.allSatisfy { $0.count == 7 })
        XCTAssertEqual(december.first?.first, date(2026, 11, 30, in: monday))
        XCTAssertEqual(december.last?.last, date(2027, 1, 3, in: monday))

        // February 2026 begins on a Sunday and has four weeks exactly.
        let sunday = calendar(firstWeekday: 1)
        let february = MobileCalendar.monthGrid(containing: date(2026, 2, 10, in: sunday), calendar: sunday)
        XCTAssertEqual(february.count, 4)
        XCTAssertEqual(february.first?.first, date(2026, 2, 1, in: sunday))
        XCTAssertEqual(february.last?.last, date(2026, 2, 28, in: sunday))

        // The same February with weeks from Monday needs five.
        let februaryFromMonday = MobileCalendar.monthGrid(containing: date(2026, 2, 10, in: monday), calendar: monday)
        XCTAssertEqual(februaryFromMonday.count, 5)
        XCTAssertEqual(februaryFromMonday.first?.first, date(2026, 1, 26, in: monday))
    }

    func testMovingStepsADayAWeekOrAMonth() {
        let utc = calendar()
        let focus = date(2026, 1, 31, 9, in: utc)
        XCTAssertEqual(MobileCalendar.moved(focus, by: 1, mode: .day, calendar: utc), date(2026, 2, 1, in: utc))
        XCTAssertEqual(MobileCalendar.moved(focus, by: -1, mode: .week, calendar: utc), date(2026, 1, 24, in: utc))
        // There is no 31 February; the last day of the month stands in.
        XCTAssertEqual(MobileCalendar.moved(focus, by: 1, mode: .month, calendar: utc), date(2026, 2, 28, in: utc))
    }

    // MARK: - Fetching

    func testOneWindowCoversTheDayItsWeekAndItsMonth() throws {
        let utc = calendar()
        let focus = date(2026, 12, 21, in: utc)
        let window = try XCTUnwrap(MobileCalendar.window(around: focus, calendar: utc))
        // The grid runs 30 November to 3 January; a week is added either side.
        XCTAssertEqual(window.start, date(2026, 11, 23, in: utc))
        XCTAssertEqual(window.end, date(2027, 1, 11, in: utc))

        XCTAssertTrue(MobileCalendar.covers(window, focus: focus, calendar: utc))
        XCTAssertTrue(MobileCalendar.covers(window, focus: date(2026, 12, 31, in: utc), calendar: utc))
        // January has its own grid, which this window does not reach the end of.
        XCTAssertFalse(MobileCalendar.covers(window, focus: date(2027, 1, 4, in: utc), calendar: utc))
        XCTAssertFalse(MobileCalendar.covers(window, focus: date(2026, 11, 20, in: utc), calendar: utc))
    }

    func testWhatWasFetchedSurvivesBeingSaved() throws {
        let utc = calendar()
        let snapshot = MobileCalendarSnapshot(
            start: date(2026, 11, 23, in: utc),
            end: date(2027, 1, 11, in: utc),
            response: CalendarEvents(
                hasAccess: true,
                canWrite: true,
                calendars: [EventCalendar(id: "primary", name: "Me", color: nil, primary: true, canEdit: true)],
                events: [served("call", start: "2026-12-25T15:00:00Z", end: "2026-12-25T15:30:00Z")]
            )
        )
        let saved = try JSONEncoder().encode(snapshot)
        let restored = try JSONDecoder().decode(MobileCalendarSnapshot.self, from: saved)
        XCTAssertEqual(restored, snapshot)
        XCTAssertEqual(restored.window.start, snapshot.start)
    }
}
