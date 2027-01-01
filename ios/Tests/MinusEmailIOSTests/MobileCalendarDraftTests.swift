import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileCalendarDraftTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int = 0,
        _ minute: Int = 0,
        _ second: Int = 0,
        in calendar: Calendar
    ) -> Date {
        calendar.date(
            from: DateComponents(
                year: year, month: month, day: day, hour: hour, minute: minute, second: second
            )
        )!
    }

    private func event(
        start: Date,
        end: Date,
        allDay: Bool,
        timeZone: String?,
        attendees: [CalendarAttendee] = [],
        meetingUrl: String? = nil
    ) -> MobileCalendarEvent {
        let details = CalendarEvent(
            id: "primary:e1",
            calendarId: "primary",
            recurringEventId: nil,
            title: "Offsite",
            start: GraphQLDateTime(start),
            end: GraphQLDateTime(end),
            allDay: allDay,
            timeZone: timeZone,
            isOrganizer: true,
            canEdit: true,
            location: "Room 4",
            notes: nil,
            attendees: attendees,
            myResponse: nil,
            webUrl: nil,
            meetingUrl: meetingUrl
        )
        return MobileCalendarEvent(
            id: details.id,
            title: details.title,
            start: start,
            end: end,
            allDay: allDay,
            calendarName: nil,
            colorHex: nil,
            declined: false,
            details: details
        )
    }

    // MARK: - New events

    func testANewEventIsAnHourAtNineOrTheNextHourToday() {
        let berlin = calendar("Europe/Berlin")
        let now = date(2026, 12, 21, 14, 20, in: berlin)

        let later = MobileCalendarDraft.new(
            on: date(2026, 12, 24, 18, in: berlin), now: now, calendarID: "primary", calendar: berlin
        )
        XCTAssertEqual(later.start, date(2026, 12, 24, 9, in: berlin))
        XCTAssertEqual(later.end, date(2026, 12, 24, 10, in: berlin))
        XCTAssertEqual(later.timeZoneID, "Europe/Berlin")
        XCTAssertFalse(later.isEditing)

        let today = MobileCalendarDraft.new(on: now, now: now, calendarID: "primary", calendar: berlin)
        XCTAssertEqual(today.start, date(2026, 12, 21, 15, in: berlin))
    }

    func testATimedEventIsSentAsInstantsWithItsZone() {
        let berlin = calendar("Europe/Berlin")
        var draft = MobileCalendarDraft.new(
            on: date(2026, 12, 21, in: berlin),
            now: date(2026, 12, 19, in: berlin),
            calendarID: "me@example.com",
            calendar: berlin
        )
        draft.title = "  Design review "
        draft.guests = "ada@example.com"
        draft.addMeet = true
        let input = draft.input(calendar: berlin)

        // Nine in Berlin in winter is eight in UTC.
        let utc = calendar("UTC")
        XCTAssertEqual(input.start?.date, date(2026, 12, 21, 8, in: utc))
        XCTAssertEqual(input.end?.date, date(2026, 12, 21, 9, in: utc))
        XCTAssertEqual(input.timeZone, "Europe/Berlin")
        XCTAssertNil(input.startDate)
        XCTAssertNil(input.endDate)
        XCTAssertEqual(input.title, "Design review")
        XCTAssertEqual(input.calendarId, "me@example.com")
        XCTAssertEqual(input.guests, ["ada@example.com"])
        XCTAssertTrue(input.addMeet)
        XCTAssertNil(input.location)
        XCTAssertNil(input.repeat)
    }

    func testAnAllDayEventIsSentAsThePhonesOwnDatesAndNoZone() {
        // West of Greenwich, where a date taken in UTC would be a day late.
        let losAngeles = calendar("America/Los_Angeles")
        var draft = MobileCalendarDraft(
            calendarID: "primary",
            start: date(2026, 12, 24, 20, in: losAngeles),
            end: date(2026, 12, 25, 23, 30, in: losAngeles),
            timeZoneID: "America/Los_Angeles"
        )
        draft.allDay = true
        let input = draft.input(calendar: losAngeles)

        XCTAssertEqual(input.startDate, "2026-12-24")
        XCTAssertEqual(input.endDate, "2026-12-25")
        XCTAssertNil(input.start)
        XCTAssertNil(input.end)
        XCTAssertNil(input.timeZone)
    }

    // MARK: - Time zones

    func testMovingToAnotherZoneKeepsWhatTheClockSays() {
        let lisbon = calendar("Europe/Lisbon")
        let newYork = calendar("America/New_York")
        var draft = MobileCalendarDraft(
            calendarID: "primary",
            start: date(2026, 12, 21, 10, in: lisbon),
            end: date(2026, 12, 21, 11, 30, in: lisbon),
            timeZoneID: "Europe/Lisbon"
        )
        draft.move(toZone: "America/New_York")

        XCTAssertEqual(draft.timeZoneID, "America/New_York")
        XCTAssertEqual(draft.start, date(2026, 12, 21, 10, in: newYork))
        XCTAssertEqual(draft.end, date(2026, 12, 21, 11, 30, in: newYork))
        XCTAssertEqual(draft.input(calendar: lisbon).timeZone, "America/New_York")

        let unchanged = draft
        draft.move(toZone: "Not/AZone")
        XCTAssertEqual(draft, unchanged)
    }

    func testMovingTheStartKeepsTheLength() {
        let lisbon = calendar("Europe/Lisbon")
        var draft = MobileCalendarDraft(
            calendarID: "primary",
            start: date(2026, 12, 21, 10, in: lisbon),
            end: date(2026, 12, 21, 11, 30, in: lisbon),
            timeZoneID: "Europe/Lisbon"
        )
        let previous = draft.start
        draft.start = date(2026, 12, 22, 15, in: lisbon)
        draft.moveStart(from: previous)
        XCTAssertEqual(draft.end, date(2026, 12, 22, 16, 30, in: lisbon))
    }

    func testZonesAreNamedByPlaceAndDistanceFromGreenwich() {
        let utc = calendar("UTC")
        let winter = date(2026, 12, 21, 12, in: utc)
        let summer = date(2026, 7, 1, 12, in: utc)
        XCTAssertEqual(MobileCalendarZone.label("Europe/Lisbon", at: winter), "Lisbon (GMT+0)")
        XCTAssertEqual(MobileCalendarZone.label("Europe/Lisbon", at: summer), "Lisbon (GMT+1)")
        XCTAssertEqual(MobileCalendarZone.label("America/New_York", at: winter), "New York (GMT-5)")
        XCTAssertEqual(MobileCalendarZone.label("Asia/Kolkata", at: winter), "Kolkata (GMT+5:30)")
    }

    // MARK: - Repeating

    func testARepeatEndsAtTheLastMomentOfItsLastDayOnTheEventsClock() {
        let lisbon = calendar("Europe/Lisbon")
        let utc = calendar("UTC")
        var draft = MobileCalendarDraft(
            calendarID: "primary",
            start: date(2026, 12, 21, 10, in: lisbon),
            end: date(2026, 12, 21, 11, in: lisbon),
            timeZoneID: "Europe/Lisbon"
        )
        draft.repeats = .everyTwoWeeks
        draft.repeatsUntil = date(2027, 3, 31, 9, in: lisbon)
        let timed = draft.input(calendar: lisbon).repeat

        XCTAssertEqual(timed?.frequency, .weekly)
        XCTAssertEqual(timed?.interval, 2)
        // Lisbon is an hour ahead of UTC by the end of March.
        XCTAssertEqual(timed?.until?.date, date(2027, 3, 31, 22, 59, 59, in: utc))
        XCTAssertNil(timed?.untilDate)

        draft.allDay = true
        let wholeDays = draft.input(calendar: lisbon).repeat
        XCTAssertEqual(wholeDays?.untilDate, "2027-03-31")
        XCTAssertNil(wholeDays?.until)

        draft.repeats = .daily
        draft.repeatsUntil = nil
        let forEver = draft.input(calendar: lisbon).repeat
        XCTAssertEqual(forEver?.frequency, .daily)
        XCTAssertNil(forEver?.interval)
        XCTAssertNil(forEver?.untilDate)

        draft.repeats = .never
        XCTAssertNil(draft.input(calendar: lisbon).repeat)
    }

    // MARK: - Guests and checks

    func testGuestsAreSplitOnAnythingReasonable() {
        var draft = MobileCalendarDraft(
            calendarID: "primary", start: Date(), end: Date().addingTimeInterval(60), timeZoneID: "UTC"
        )
        draft.guests = "ada@example.com, bob@example.com;cy@example.com\n dee@example.com  "
        XCTAssertEqual(
            draft.guestList,
            ["ada@example.com", "bob@example.com", "cy@example.com", "dee@example.com"]
        )
        draft.guests = "   "
        XCTAssertEqual(draft.guestList, [])
    }

    func testTheFormSaysWhatIsWrong() {
        let lisbon = calendar("Europe/Lisbon")
        var draft = MobileCalendarDraft(
            calendarID: "primary",
            start: date(2026, 12, 21, 10, in: lisbon),
            end: date(2026, 12, 21, 11, in: lisbon),
            timeZoneID: "Europe/Lisbon"
        )
        XCTAssertNil(draft.problem(calendar: lisbon))

        draft.guests = "ada@example.com, bob"
        XCTAssertEqual(draft.problem(calendar: lisbon), "\"bob\" is not an email address.")
        draft.guests = ""

        draft.end = draft.start
        XCTAssertEqual(draft.problem(calendar: lisbon), "The event ends before it starts.")

        // An all-day event may start and end on the same day.
        draft.allDay = true
        XCTAssertNil(draft.problem(calendar: lisbon))
        draft.end = date(2026, 12, 20, 12, in: lisbon)
        XCTAssertEqual(draft.problem(calendar: lisbon), "The last day is before the first.")

        draft.end = draft.start
        draft.repeats = .weekly
        draft.repeatsUntil = date(2026, 12, 1, in: lisbon)
        XCTAssertEqual(draft.problem(calendar: lisbon), "The repeat ends before the first event.")
    }

    // MARK: - Editing

    func testEditingShowsAnAllDayEventsLastDayAndOnlyItsGuests() {
        let lisbon = calendar("Europe/Lisbon")
        let offsite = event(
            start: date(2026, 12, 24, in: lisbon),
            end: date(2026, 12, 26, in: lisbon),
            allDay: true,
            timeZone: nil,
            attendees: [
                CalendarAttendee(name: nil, email: "me@example.com", response: .accepted, isSelf: true, organizer: true),
                CalendarAttendee(name: "Ada", email: "ada@example.com", response: .declined, isSelf: false, organizer: false),
                CalendarAttendee(name: nil, email: "bob@example.com", response: .needsAction, isSelf: false, organizer: false),
            ],
            meetingUrl: "https://meet.google.com/abc"
        )
        let draft = MobileCalendarDraft.editing(offsite, calendar: lisbon)

        XCTAssertEqual(draft.editingID, "primary:e1")
        XCTAssertTrue(draft.isEditing)
        XCTAssertTrue(draft.allDay)
        XCTAssertEqual(draft.start, date(2026, 12, 24, in: lisbon))
        XCTAssertEqual(draft.end, date(2026, 12, 25, in: lisbon))
        XCTAssertEqual(draft.guests, "ada@example.com, bob@example.com")
        XCTAssertEqual(draft.location, "Room 4")
        XCTAssertTrue(draft.hasCall)

        let input = draft.input(calendar: lisbon)
        XCTAssertEqual(input.startDate, "2026-12-24")
        XCTAssertEqual(input.endDate, "2026-12-25")
        XCTAssertFalse(input.addMeet)
        XCTAssertNil(input.repeat)
    }

    func testEditingATimedEventKeepsTheZoneItWasMadeIn() {
        let lisbon = calendar("Europe/Lisbon")
        let tokyo = calendar("Asia/Tokyo")
        let call = event(
            start: date(2026, 12, 21, 18, in: tokyo),
            end: date(2026, 12, 21, 19, in: tokyo),
            allDay: false,
            timeZone: "Asia/Tokyo"
        )
        let draft = MobileCalendarDraft.editing(call, calendar: lisbon)
        XCTAssertEqual(draft.timeZoneID, "Asia/Tokyo")
        XCTAssertEqual(draft.input(calendar: lisbon).timeZone, "Asia/Tokyo")
        XCTAssertEqual(draft.input(calendar: lisbon).start?.date, date(2026, 12, 21, 18, in: tokyo))

        let unzoned = event(start: call.start, end: call.end, allDay: false, timeZone: nil)
        XCTAssertEqual(MobileCalendarDraft.editing(unzoned, calendar: lisbon).timeZoneID, "Europe/Lisbon")
    }


    // MARK: - A tap on the timeline

    func testATapStartsAnHourAtTheHalfHourItFellIn() {
        let lisbon = calendar("Europe/Lisbon")
        let day = date(2026, 12, 21, in: lisbon)
        let draft = MobileCalendarDraft.new(
            on: day,
            tappedMinute: 14 * 60 + 47,
            calendarID: "primary",
            calendar: lisbon
        )
        XCTAssertEqual(draft.start, date(2026, 12, 21, 14, 30, in: lisbon))
        XCTAssertEqual(draft.end, date(2026, 12, 21, 15, 30, in: lisbon))
        XCTAssertEqual(draft.timeZoneID, "Europe/Lisbon")
        XCTAssertEqual(draft.calendarID, "primary")
    }

    func testADragBecomesAnEventOverTheQuarterHoursAroundIt() {
        XCTAssertTrue(MobileCalendarDraft.draggedSpan(9 * 60 + 5, 10 * 60 + 20) == (9 * 60, 10 * 60 + 30))
        // Upwards is the same stretch.
        XCTAssertTrue(MobileCalendarDraft.draggedSpan(10 * 60 + 20, 9 * 60 + 5) == (9 * 60, 10 * 60 + 30))
        // Half an hour at least, and never past midnight.
        XCTAssertTrue(MobileCalendarDraft.draggedSpan(14 * 60, 14 * 60 + 3) == (14 * 60, 14 * 60 + 30))
        XCTAssertTrue(MobileCalendarDraft.draggedSpan(23 * 60 + 50, 5_000) == (23 * 60 + 30, 24 * 60))
        XCTAssertTrue(MobileCalendarDraft.draggedSpan(.nan, -30) == (0, 30))

        let berlin = calendar("Europe/Berlin")
        let draft = MobileCalendarDraft.new(
            on: date(2026, 12, 24, 18, in: berlin),
            draggedFrom: 13 * 60 + 40,
            to: 15 * 60,
            calendarID: "primary",
            calendar: berlin
        )
        XCTAssertEqual(draft.start, date(2026, 12, 24, 13, 30, in: berlin))
        XCTAssertEqual(draft.end, date(2026, 12, 24, 15, in: berlin))
    }

    func testRemindersAreSetForWhatIsComingUp() {
        let berlin = calendar("Europe/Berlin")
        let now = date(2026, 12, 21, 9, in: berlin)
        func made(
            _ id: String,
            _ start: Date,
            allDay: Bool = false,
            declined: Bool = false,
            reminders: [Int]? = nil
        ) -> MobileCalendarEvent {
            let base = event(start: start, end: start.addingTimeInterval(1_800), allDay: allDay, timeZone: nil)
            let old = base.details
            let details = CalendarEvent(
                id: id, calendarId: old.calendarId, title: old.title, start: old.start, end: old.end,
                allDay: allDay, isOrganizer: true, canEdit: true, location: old.location,
                attendees: [], reminderMinutes: reminders
            )
            return MobileCalendarEvent(
                id: id, title: base.title, start: base.start, end: base.end, allDay: allDay,
                calendarName: nil, colorHex: nil, declined: declined, details: details
            )
        }
        let plan = MobileCalendarReminders.plan(
            events: [
                made("later", date(2026, 12, 22, 15, in: berlin)),
                made("soon", date(2026, 12, 21, 10, 30, in: berlin)),
                made("soon", date(2026, 12, 21, 10, 30, in: berlin)),
                made("too-close", date(2026, 12, 21, 9, 5, in: berlin)),
                made("past", date(2026, 12, 21, 8, in: berlin)),
                made("whole-day", date(2026, 12, 22, in: berlin), allDay: true),
                made("declined", date(2026, 12, 22, 11, in: berlin), declined: true),
                made("far", date(2026, 12, 30, 11, in: berlin)),
            ],
            now: now,
            locale: Locale(identifier: "en_GB"),
            timeZone: berlin.timeZone
        )
        XCTAssertEqual(plan.map(\.eventID), ["soon", "later"])
        XCTAssertEqual(plan.map(\.id), ["soon:10", "later:10"])
        XCTAssertEqual(plan.first?.at, date(2026, 12, 21, 10, 20, in: berlin))

        // An event's own reminders are kept to, each of them; one that asks
        // for none is reminded of as usual.
        let own = MobileCalendarReminders.plan(
            events: [
                made("two", date(2026, 12, 21, 12, in: berlin), reminders: [30, 5]),
                made("none", date(2026, 12, 21, 14, in: berlin), reminders: []),
                made("gone", date(2026, 12, 21, 9, 20, in: berlin), reminders: [30]),
            ],
            now: now,
            locale: Locale(identifier: "en_GB"),
            timeZone: berlin.timeZone
        )
        XCTAssertEqual(own.map(\.id), ["two:30", "two:5", "none:10"])
        XCTAssertEqual(own.first?.at, date(2026, 12, 21, 11, 30, in: berlin))
        XCTAssertEqual(plan.first?.title, "Offsite")
        XCTAssertEqual(plan.first?.body, "10:30 – 11:00 · Room 4")
    }

    func testATappedSlotStaysWithinTheDay() {
        XCTAssertEqual(MobileCalendarDraft.slotStart(0), 0)
        XCTAssertEqual(MobileCalendarDraft.slotStart(29.9), 0)
        XCTAssertEqual(MobileCalendarDraft.slotStart(30), 30)
        XCTAssertEqual(MobileCalendarDraft.slotStart(-40), 0)
        XCTAssertEqual(MobileCalendarDraft.slotStart(23 * 60 + 50), 23 * 60)
        XCTAssertEqual(MobileCalendarDraft.slotStart(5_000), 23 * 60)
        XCTAssertEqual(MobileCalendarDraft.slotStart(.nan), 0)
    }

    func testATapOnTheDayTheClocksChangeIsReadOffTheClock() {
        // Lisbon went from 1:00 to 2:00 on 29 March 2026, so ten o'clock is
        // nine hours after midnight that day.
        let lisbon = calendar("Europe/Lisbon")
        let day = date(2026, 3, 29, in: lisbon)
        let draft = MobileCalendarDraft.new(
            on: day,
            tappedMinute: 10 * 60,
            calendarID: "primary",
            calendar: lisbon
        )
        XCTAssertEqual(draft.start, date(2026, 3, 29, 10, 0, in: lisbon))
    }
}
