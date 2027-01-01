import MinusEmailCore
import XCTest
@testable import MinusEmailIOS
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class GoogleCalendarTests: XCTestCase {
    private func writable(_ id: String) -> EventCalendar {
        EventCalendar(id: id, name: id, color: nil, primary: true, canEdit: true)
    }

    private func input(
        title: String = "Lunch",
        allDay: Bool = false,
        start: Date? = Date(timeIntervalSince1970: 1_800_000_000),
        end: Date? = Date(timeIntervalSince1970: 1_800_003_600),
        startDate: String? = nil,
        endDate: String? = nil,
        timeZone: String? = "Europe/Lisbon",
        guests: [String] = [],
        addMeet: Bool = false,
        pattern: CalendarRepeatInput? = nil
    ) -> CalendarEventInput {
        CalendarEventInput(
            calendarId: "primary",
            title: title,
            allDay: allDay,
            start: start.map { GraphQLDateTime($0) },
            end: end.map { GraphQLDateTime($0) },
            startDate: startDate,
            endDate: endDate,
            timeZone: timeZone,
            location: " Room 4 ",
            notes: nil,
            guests: guests,
            addMeet: addMeet,
            repeat: pattern
        )
    }

    // MARK: - Reading

    func testATimedEventKeepsItsInstantAndItsPeople() throws {
        let item: [String: Any] = [
            "id": "e1",
            "summary": " Design review ",
            "location": "Room 4",
            "htmlLink": "https://calendar.google.com/event?eid=e1",
            "hangoutLink": "https://meet.google.com/abc-defg-hij",
            "start": ["dateTime": "2026-12-21T10:00:00+01:00", "timeZone": "Europe/Lisbon"],
            "end": ["dateTime": "2026-12-21T11:30:00+01:00"],
            "attendees": [
                ["email": "ada@example.com", "displayName": "Ada", "responseStatus": "accepted", "organizer": true],
                ["email": "me@example.com", "self": true, "responseStatus": "tentative"],
                ["email": "room-4@resource.calendar.google.com", "resource": true, "responseStatus": "accepted"],
            ] as [[String: Any]],
        ]
        let placed = try XCTUnwrap(GoogleCalendarMapping.event(item, calendar: writable("primary")))
        let event = placed.event
        XCTAssertEqual(event.id, "primary:e1")
        XCTAssertEqual(event.title, "Design review")
        XCTAssertFalse(event.allDay)
        XCTAssertEqual(event.start.date, GraphQLDateTime.parse("2026-12-21T09:00:00Z"))
        XCTAssertEqual(event.end.date, GraphQLDateTime.parse("2026-12-21T10:30:00Z"))
        XCTAssertEqual(event.timeZone, "Europe/Lisbon")
        XCTAssertEqual(event.meetingUrl, "https://meet.google.com/abc-defg-hij")
        // The room is not a person.
        XCTAssertEqual(event.attendees.map(\.email), ["ada@example.com", "me@example.com"])
        XCTAssertEqual(event.myResponse, .tentative)
        // No organiser entry: the event is the account's own.
        XCTAssertTrue(event.isOrganizer)
        XCTAssertTrue(event.canEdit)
    }

    func testAnEventKeepsItsOwnRemindersOrItsCalendars() throws {
        let base: [String: Any] = [
            "id": "e1",
            "start": ["dateTime": "2026-12-21T10:00:00Z"],
            "end": ["dateTime": "2026-12-21T11:00:00Z"],
        ]
        func minutes(_ reminders: [String: Any]?) -> [Int]? {
            var item = base
            item["reminders"] = reminders
            return GoogleCalendarMapping.event(item, calendar: writable("primary"), defaultReminders: [10])?
                .event.reminderMinutes
        }
        XCTAssertEqual(minutes(["useDefault": true]), [10])
        XCTAssertEqual(
            minutes([
                "useDefault": false,
                "overrides": [
                    ["method": "popup", "minutes": 30],
                    ["method": "email", "minutes": 60],
                    ["method": "popup", "minutes": 5],
                ] as [[String: Any]],
            ]),
            [5, 30]
        )
        XCTAssertEqual(minutes(["useDefault": false]), [])
        XCTAssertNil(minutes(nil))
    }

    func testAnAllDayEventIsMidnightUTCOfItsDays() throws {
        let item: [String: Any] = [
            "id": "e2",
            "summary": "Holiday",
            "start": ["date": "2026-12-24"],
            "end": ["date": "2026-12-26"],
        ]
        let event = try XCTUnwrap(GoogleCalendarMapping.event(item, calendar: writable("primary"))).event
        XCTAssertTrue(event.allDay)
        XCTAssertEqual(event.start.date, GraphQLDateTime.parse("2026-12-24T00:00:00Z"))
        XCTAssertEqual(event.end.date, GraphQLDateTime.parse("2026-12-26T00:00:00Z"))
    }

    func testACancelledEventOrOneWithoutTimesIsLeftOut() {
        let cancelled: [String: Any] = ["id": "e3", "status": "cancelled", "start": ["date": "2026-12-24"], "end": ["date": "2026-12-25"]]
        XCTAssertNil(GoogleCalendarMapping.event(cancelled, calendar: writable("primary")))
        XCTAssertNil(GoogleCalendarMapping.event(["id": "e4"], calendar: writable("primary")))
    }

    func testAGuestMayOnlyChangeAnEventWhenTheOrganiserSaidSo() throws {
        var item: [String: Any] = [
            "id": "e5",
            "organizer": ["email": "ada@example.com"],
            "start": ["date": "2026-12-24"],
            "end": ["date": "2026-12-25"],
        ]
        let guest = try XCTUnwrap(GoogleCalendarMapping.event(item, calendar: writable("primary"))).event
        XCTAssertFalse(guest.isOrganizer)
        XCTAssertFalse(guest.canEdit)

        item["guestsCanModify"] = true
        XCTAssertTrue(try XCTUnwrap(GoogleCalendarMapping.event(item, calendar: writable("primary"))).event.canEdit)

        // A shared calendar organises its own events.
        item["guestsCanModify"] = false
        let shared = try XCTUnwrap(GoogleCalendarMapping.event(item, calendar: writable("Ada@example.com"))).event
        XCTAssertTrue(shared.canEdit)
    }

    func testTheCalendarsShownAreTheTickedOnesOwnFirst() {
        let list: [String: Any] = [
            "items": [
                ["id": "team@group.calendar.google.com", "summary": "Team", "selected": true, "accessRole": "reader"],
                ["id": "me@example.com", "summary": "me@example.com", "summaryOverride": "Mine", "selected": true, "primary": true, "accessRole": "owner", "backgroundColor": "#123456"],
                ["id": "old@group.calendar.google.com", "summary": "Old", "selected": true, "hidden": true],
                ["id": "quiet@group.calendar.google.com", "summary": "Quiet"],
            ] as [[String: Any]],
        ]
        let shown = GoogleCalendarMapping.shownCalendars(list)
        XCTAssertEqual(shown.map(\.name), ["Mine", "Team"])
        XCTAssertEqual(shown.map(\.canEdit), [true, false])
        XCTAssertEqual(shown[0].color, "#123456")

        // With none ticked, the account's own alone.
        let none: [String: Any] = [
            "items": [
                ["id": "team@group.calendar.google.com", "summary": "Team"],
                ["id": "me@example.com", "summary": "Me", "primary": true],
            ] as [[String: Any]],
        ]
        XCTAssertEqual(GoogleCalendarMapping.shownCalendars(none).map(\.id), ["me@example.com"])
    }

    // MARK: - Changing

    func testATimedEventIsSentAsInstantsInItsZone() throws {
        let body = try GoogleCalendarMapping.eventBody(input(guests: [" ada@example.com ", "ADA@example.com"]), existing: nil)
        XCTAssertEqual(body["summary"] as? String, "Lunch")
        XCTAssertEqual(body["location"] as? String, "Room 4")
        let start = try XCTUnwrap(body["start"] as? [String: Any])
        XCTAssertEqual(start["dateTime"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(start["timeZone"] as? String, "Europe/Lisbon")
        XCTAssertNil(start["date"])
        // Each guest once.
        let attendees = try XCTUnwrap(body["attendees"] as? [[String: Any]])
        XCTAssertEqual(attendees.compactMap { $0["email"] as? String }, ["ada@example.com"])
        XCTAssertNil(body["conferenceData"])
        XCTAssertNil(body["recurrence"])
    }

    func testAnAllDayEventEndsTheDayAfterItsLast() throws {
        let body = try GoogleCalendarMapping.eventBody(
            input(allDay: true, start: nil, end: nil, startDate: "2026-12-24", endDate: "2026-12-25", timeZone: nil),
            existing: nil
        )
        XCTAssertEqual((body["start"] as? [String: Any])?["date"] as? String, "2026-12-24")
        XCTAssertEqual((body["end"] as? [String: Any])?["date"] as? String, "2026-12-26")
    }

    func testReplacingAnEventClearsTheOtherKindOfTime() throws {
        let existing: [String: Any] = ["id": "e1", "start": ["date": "2026-12-24"], "end": ["date": "2026-12-25"]]
        let body = try GoogleCalendarMapping.eventBody(input(), existing: existing)
        let start = try XCTUnwrap(body["start"] as? [String: Any])
        XCTAssertTrue(start["date"] is NSNull)
        // What Google is sent says so in so many words.
        let sent = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        XCTAssertTrue(sent.contains("\"date\":null"))
    }

    func testAnEventThatCannotBeIsRefusedInWords() {
        XCTAssertThrowsError(try GoogleCalendarMapping.eventBody(input(end: Date(timeIntervalSince1970: 1_800_000_000)), existing: nil)) { error in
            XCTAssertEqual(error as? GoogleCalendarError, GoogleCalendarError("An event must end after it starts."))
        }
        XCTAssertThrowsError(try GoogleCalendarMapping.eventBody(input(timeZone: nil), existing: nil))
        XCTAssertThrowsError(try GoogleCalendarMapping.eventBody(input(timeZone: "Europe/Lisbon; DROP"), existing: nil))
        XCTAssertThrowsError(try GoogleCalendarMapping.eventBody(input(guests: ["not an address"]), existing: nil)) { error in
            XCTAssertEqual(error as? GoogleCalendarError, GoogleCalendarError("\"not an address\" is not an email address."))
        }
        XCTAssertThrowsError(
            try GoogleCalendarMapping.eventBody(
                input(allDay: true, start: nil, end: nil, startDate: "24/12/2026", timeZone: nil),
                existing: nil
            )
        )
    }

    func testACallLinkIsAskedForOnceAndARepeatOnlyWhenNew() throws {
        let pattern = CalendarRepeatInput(frequency: .weekly, interval: 2, until: nil, untilDate: nil)
        let new = try GoogleCalendarMapping.eventBody(input(addMeet: true, pattern: pattern), existing: nil)
        XCTAssertNotNil(new["conferenceData"])
        XCTAssertEqual(new["recurrence"] as? [String], ["RRULE:FREQ=WEEKLY;INTERVAL=2"])

        let existing: [String: Any] = ["id": "e1", "hangoutLink": "https://meet.google.com/abc"]
        let changed = try GoogleCalendarMapping.eventBody(input(addMeet: true, pattern: pattern), existing: existing)
        XCTAssertNil(changed["conferenceData"])
        XCTAssertNil(changed["recurrence"])
    }

    func testPeopleAlreadyInvitedKeepTheirAnswers() {
        let existing: [String: Any] = [
            "attendees": [
                ["email": "me@example.com", "self": true, "responseStatus": "accepted"],
                ["email": "ada@example.com", "responseStatus": "declined"],
                ["email": "bob@example.com", "responseStatus": "accepted"],
                ["email": "room@resource.calendar.google.com", "resource": true],
            ] as [[String: Any]],
        ]
        let sent = GoogleCalendarMapping.attendees(existing: existing, guests: ["Ada@example.com", "cy@example.com"])
        XCTAssertEqual(
            sent.compactMap { $0["email"] as? String },
            ["me@example.com", "ada@example.com", "room@resource.calendar.google.com", "cy@example.com"]
        )
        XCTAssertEqual(sent[1]["responseStatus"] as? String, "declined")
    }

    func testAnAnswerChangesOnlyTheAccountsOwnEntry() throws {
        let event: [String: Any] = [
            "attendees": [
                ["email": "ada@example.com", "responseStatus": "accepted"],
                ["email": "me@example.com", "self": true, "responseStatus": "needsAction"],
            ] as [[String: Any]],
        ]
        let answered = try XCTUnwrap(GoogleCalendarMapping.answered(event, response: .declined))
        XCTAssertEqual(answered[0]["responseStatus"] as? String, "accepted")
        XCTAssertEqual(answered[1]["responseStatus"] as? String, "declined")
        XCTAssertNil(GoogleCalendarMapping.answered(["attendees": [["email": "ada@example.com"]]], response: .accepted))
    }

    func testARepeatIsWrittenAsARule() throws {
        let daily = CalendarRepeatInput(frequency: .daily, interval: nil, until: nil, untilDate: nil)
        XCTAssertEqual(try GoogleCalendarMapping.rrule(daily, allDay: false), "RRULE:FREQ=DAILY")

        let until = CalendarRepeatInput(
            frequency: .monthly,
            interval: 1,
            until: GraphQLDateTime(rawValue: "2027-03-01T09:30:00Z"),
            untilDate: "2027-03-01"
        )
        XCTAssertEqual(try GoogleCalendarMapping.rrule(until, allDay: false), "RRULE:FREQ=MONTHLY;UNTIL=20270301T093000Z")
        XCTAssertEqual(try GoogleCalendarMapping.rrule(until, allDay: true), "RRULE:FREQ=MONTHLY;UNTIL=20270301")

        let tooOften = CalendarRepeatInput(frequency: .yearly, interval: 100, until: nil, untilDate: nil)
        XCTAssertThrowsError(try GoogleCalendarMapping.rrule(tooOften, allDay: false))
    }

    func testAnEventIDIsItsCalendarAndItsOwn() throws {
        let parts = try GoogleCalendarMapping.splitID("me@example.com:abc123")
        XCTAssertEqual(parts.calendar, "me@example.com")
        XCTAssertEqual(parts.event, "abc123")
        XCTAssertThrowsError(try GoogleCalendarMapping.splitID("abc123"))
        XCTAssertThrowsError(try GoogleCalendarMapping.splitID(":abc123"))
    }

    // MARK: - The source

    private func makeSource(_ google: ScriptedGoogle, scopes: [String]) async throws -> GoogleCalendarSource {
        let tokens = GoogleTokenSource(
            client: GoogleClient(clientID: "1234-abc.apps.googleusercontent.com")!,
            secrets: InMemorySecretStore(),
            secretName: "google",
            send: google.send
        )
        try await tokens.save(GoogleGrant(
            refreshToken: "refresh-1",
            accessToken: "access-1",
            expiresAt: Date().addingTimeInterval(3000),
            scopes: scopes
        ))
        return GoogleCalendarSource(tokens: tokens, send: google.send)
    }

    func testTheCalendarIsReadFromGoogleWithTheAccountsToken() async throws {
        let google = ScriptedGoogle([
            ScriptedGoogle.json(["items": [
                ["id": "me@example.com", "summary": "Me", "primary": true, "selected": true, "accessRole": "owner"],
            ] as [[String: Any]]]),
            ScriptedGoogle.json(["items": [
                ["id": "late", "summary": "Late", "start": ["dateTime": "2026-12-21T15:00:00Z"], "end": ["dateTime": "2026-12-21T16:00:00Z"]],
                ["id": "early", "summary": "Early", "start": ["dateTime": "2026-12-21T09:00:00Z"], "end": ["dateTime": "2026-12-21T10:00:00Z"]],
            ] as [[String: Any]]]),
        ])
        let source = try await makeSource(google, scopes: [GoogleScope.calendarRead])
        let from = try XCTUnwrap(GraphQLDateTime.parse("2026-12-21T00:00:00Z"))
        let result = try await source.calendarEvents(from: from, to: from.addingTimeInterval(86_400))

        XCTAssertTrue(result.hasAccess)
        // Reading was allowed, changing was not.
        XCTAssertFalse(result.canWrite)
        XCTAssertEqual(result.calendars.map(\.id), ["me@example.com"])
        XCTAssertEqual(result.events.map(\.title), ["Early", "Late"])

        let asked = google.asked
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(asked[0].value(forHTTPHeaderField: "Authorization"), "Bearer access-1")
        let events = try XCTUnwrap(asked[1].url?.absoluteString)
        XCTAssertTrue(events.contains("/calendars/me%40example.com/events?"))
        XCTAssertTrue(events.contains("timeMin=2026-12-21T00%3A00%3A00Z"))
        XCTAssertTrue(events.contains("singleEvents=true"))
    }

    func testWithoutThePermissionNothingIsAskedOfGoogle() async throws {
        let google = ScriptedGoogle([])
        let source = try await makeSource(google, scopes: ["email"])
        let result = try await source.calendarEvents(from: Date(), to: Date().addingTimeInterval(3600))
        XCTAssertFalse(result.hasAccess)
        XCTAssertTrue(google.asked.isEmpty)

        do {
            _ = try await source.createCalendarEvent(input())
            XCTFail("changing was not allowed")
        } catch {
            XCTAssertEqual(error as? GoogleCalendarError, .notAllowed)
        }
        XCTAssertTrue(google.asked.isEmpty)
    }

    func testANewEventIsPostedAndShownAsGoogleReturnsIt() async throws {
        let google = ScriptedGoogle([
            ScriptedGoogle.json([
                "id": "new1",
                "summary": "Lunch",
                "start": ["dateTime": "2027-01-15T08:00:00Z", "timeZone": "Europe/Lisbon"],
                "end": ["dateTime": "2027-01-15T09:00:00Z"],
            ]),
        ])
        let source = try await makeSource(google, scopes: [GoogleScope.calendarRead, GoogleScope.calendarEvents])
        let event = try await source.createCalendarEvent(input())
        XCTAssertEqual(event.id, "primary:new1")
        XCTAssertTrue(event.canEdit)

        let request = try XCTUnwrap(google.asked.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(
            request.url?.absoluteString,
            "https://www.googleapis.com/calendar/v3/calendars/primary/events?sendUpdates=all&conferenceDataVersion=1"
        )
        XCTAssertTrue(ScriptedGoogle.body(request).contains("\"summary\":\"Lunch\""))
    }

    func testGooglesRefusalIsPassedOnInItsWords() async throws {
        let google = ScriptedGoogle([
            ScriptedGoogle.json(["error": ["code": 403, "message": "Forbidden for non-organizer."] as [String: Any]], status: 403),
        ])
        let source = try await makeSource(google, scopes: [GoogleScope.calendarEvents])
        do {
            try await source.deleteCalendarEvent(id: "primary:e1")
            XCTFail("Google refused")
        } catch {
            XCTAssertEqual(error as? GoogleCalendarError, GoogleCalendarError("Forbidden for non-organizer."))
        }
        XCTAssertEqual(google.asked.first?.httpMethod, "DELETE")
    }
}
