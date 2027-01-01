import MinusEmailCore
import Foundation

/// Why a calendar request was not carried out, in words for the person.
public struct GoogleCalendarError: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    /// What an account that only let its calendar be read is told.
    public static let notAllowed = GoogleCalendarError("Calendar changes have not been allowed for this account.")
}

/// Google Calendar asked from the phone itself, with the account's own
/// sign-in. Nothing is kept here: every query asks Google for the calendars
/// the account shows and their events in the range. The same rules as the
/// server's `calendar.rs` and `calendar_write.rs`, which this mirrors.
public struct GoogleCalendarSource: MobileCalendarSource {
    static let base = "https://www.googleapis.com/calendar/v3"
    /// The longest range one query may cover; a month view asks for six weeks.
    static let maxRangeDays = 100.0
    /// Pages of 250 events read from one calendar before stopping.
    static let maxPages = 4

    private let tokens: GoogleTokenSource
    private let api: GoogleAPI

    public init(tokens: GoogleTokenSource, send: @escaping GoogleHTTPSend) {
        self.tokens = tokens
        self.api = GoogleAPI(send: send)
    }

    // MARK: - Reading

    public func calendarEvents(from: Date, to: Date) async throws -> CalendarEvents {
        guard to > from else {
            throw GoogleCalendarError("The range must end after it starts.")
        }
        let to = min(to, from.addingTimeInterval(Self.maxRangeDays * 86_400))
        guard let grant = await tokens.grant(), grant.has(GoogleScope.calendarRead) else {
            return Self.noAccess
        }
        // Changing events is a second permission the account may not have given.
        let canWrite = grant.has(GoogleScope.calendarEvents)
        let token = try await tokens.accessToken()

        let list: [String: Any]
        do {
            list = try await api.call("GET", "\(Self.base)/users/me/calendarList?maxResults=250", token: token)
        } catch let error as GoogleAPIError where error.lacksScope {
            return Self.noAccess
        }
        let calendars = GoogleCalendarMapping.shownCalendars(list)
        let timeMin = GoogleCalendarMapping.instant(from)
        let timeMax = GoogleCalendarMapping.instant(to)

        let client = api
        var found: [GoogleCalendarMapping.Placed] = []
        await withTaskGroup(of: [GoogleCalendarMapping.Placed].self) { group in
            for calendar in calendars {
                group.addTask {
                    // One calendar that cannot be read should not hide the others.
                    (try? await Self.events(of: calendar, from: timeMin, to: timeMax, api: client, token: token)) ?? []
                }
            }
            for await events in group {
                found.append(contentsOf: events)
            }
        }
        found.sort { ($0.start, $0.end, $0.event.id) < ($1.start, $1.end, $1.event.id) }
        return CalendarEvents(
            hasAccess: true,
            canWrite: canWrite,
            calendars: calendars,
            events: found.map(\.event)
        )
    }

    private static func events(
        of calendar: EventCalendar,
        from timeMin: String,
        to timeMax: String,
        api: GoogleAPI,
        token: String
    ) async throws -> [GoogleCalendarMapping.Placed] {
        var found: [GoogleCalendarMapping.Placed] = []
        var pageToken: String?
        for _ in 0..<maxPages {
            var url = "\(base)/calendars/\(GoogleJSON.encoded(calendar.id))/events"
                + "?singleEvents=true&orderBy=startTime&maxResults=250"
                + "&timeMin=\(GoogleJSON.encoded(timeMin))&timeMax=\(GoogleJSON.encoded(timeMax))"
            if let pageToken {
                url += "&pageToken=\(GoogleJSON.encoded(pageToken))"
            }
            let page = try await api.call("GET", url, token: token)
            // The calendar's own reminders come with its events.
            let reminders = GoogleCalendarMapping.popups(GoogleJSON.objects(page, "defaultReminders"))
            found.append(
                contentsOf: GoogleJSON.objects(page, "items")
                    .compactMap {
                        GoogleCalendarMapping.event($0, calendar: calendar, defaultReminders: reminders)
                    }
            )
            pageToken = GoogleJSON.text(page, "nextPageToken")
            if pageToken == nil {
                break
            }
        }
        return found
    }

    static var noAccess: CalendarEvents {
        CalendarEvents(hasAccess: false, canWrite: false, calendars: [], events: [])
    }

    // MARK: - Changing

    public func createCalendarEvent(_ input: CalendarEventInput) async throws -> CalendarEvent {
        let body = try GoogleCalendarMapping.eventBody(input, existing: nil)
        let token = try await writerToken()
        let created = try await change {
            try await api.call("POST", Self.eventURL(input.calendarId, nil), token: token, body: body)
        }
        return try Self.shown(created, calendarID: input.calendarId)
    }

    /// Changes an event in place. It stays on its calendar, and a repeating
    /// event keeps its pattern: with an occurrence's id only that one changes.
    public func updateCalendarEvent(id: String, input: CalendarEventInput) async throws -> CalendarEvent {
        let (calendarID, eventID) = try GoogleCalendarMapping.splitID(id)
        let token = try await writerToken()
        let updated = try await change {
            let existing = try await api.call("GET", Self.eventURL(calendarID, eventID), token: token)
            let body = try GoogleCalendarMapping.eventBody(input, existing: existing)
            return try await api.call("PATCH", Self.eventURL(calendarID, eventID), token: token, body: body)
        }
        return try Self.shown(updated, calendarID: calendarID)
    }

    /// Deletes one event; with a series' id, every occurrence of it.
    public func deleteCalendarEvent(id: String) async throws {
        let (calendarID, eventID) = try GoogleCalendarMapping.splitID(id)
        let token = try await writerToken()
        _ = try await change {
            try await api.call("DELETE", Self.eventURL(calendarID, eventID), token: token)
        }
    }

    /// Answers an invitation; with a series' id, for every occurrence.
    public func respondToCalendarEvent(id: String, response: CalendarResponse) async throws -> CalendarEvent {
        let (calendarID, eventID) = try GoogleCalendarMapping.splitID(id)
        let token = try await writerToken()
        let updated = try await change {
            let existing = try await api.call("GET", Self.eventURL(calendarID, eventID), token: token)
            guard let attendees = GoogleCalendarMapping.answered(existing, response: response) else {
                throw GoogleCalendarError("This account is not a guest of that event.")
            }
            return try await api.call(
                "PATCH",
                Self.eventURL(calendarID, eventID),
                token: token,
                body: ["attendees": attendees]
            )
        }
        return try Self.shown(updated, calendarID: calendarID)
    }

    /// A token for an account that may change its calendar.
    private func writerToken() async throws -> String {
        guard let grant = await tokens.grant(), grant.has(GoogleScope.calendarEvents) else {
            throw GoogleCalendarError.notAllowed
        }
        return try await tokens.accessToken()
    }

    /// Runs a change and puts Google's refusal into words for the person.
    private func change(_ action: () async throws -> [String: Any]) async throws -> [String: Any] {
        do {
            return try await action()
        } catch let error as GoogleAPIError {
            throw error.lacksScope ? GoogleCalendarError.notAllowed : GoogleCalendarError(error.message)
        }
    }

    /// Guests and organisers are told of what changes, as they are from
    /// Google Calendar itself; version 1 lets a call link be asked for.
    static func eventURL(_ calendarID: String, _ eventID: String?) -> String {
        var url = "\(base)/calendars/\(GoogleJSON.encoded(calendarID))/events"
        if let eventID {
            url += "/\(GoogleJSON.encoded(eventID))"
        }
        return url + "?sendUpdates=all&conferenceDataVersion=1"
    }

    private static func shown(_ item: [String: Any], calendarID: String) throws -> CalendarEvent {
        // It was just written to, so it can be.
        let calendar = EventCalendar(id: calendarID, name: calendarID, color: nil, primary: false, canEdit: true)
        guard let placed = GoogleCalendarMapping.event(item, calendar: calendar) else {
            throw GoogleCalendarError("Google returned an event that cannot be shown.")
        }
        return placed.event
    }
}

/// Google's calendars and events as the app shows them, and the app's event
/// form as Google takes it.
enum GoogleCalendarMapping {
    /// More calendars than anyone shows at once; a bound on the fan-out.
    static let maxCalendars = 25
    static let maxGuests = 100

    /// An event with its times, for putting events in order.
    struct Placed: Sendable {
        let event: CalendarEvent
        let start: Date
        let end: Date
    }

    // MARK: Reading

    /// The calendars ticked in Google Calendar, the account's own first.
    /// With none ticked, the account's own calendar alone.
    static func shownCalendars(_ list: [String: Any]) -> [EventCalendar] {
        let items = GoogleJSON.objects(list, "items")
            .filter { !GoogleJSON.flag($0, "deleted") && !GoogleJSON.flag($0, "hidden") }
        var shown = items.filter { GoogleJSON.flag($0, "selected") }.compactMap(calendar)
        if shown.isEmpty {
            shown = items.filter { GoogleJSON.flag($0, "primary") }.compactMap(calendar)
        }
        shown.sort { first, second in
            if first.primary != second.primary {
                return first.primary
            }
            return first.name.lowercased() < second.name.lowercased()
        }
        return Array(shown.prefix(maxCalendars))
    }

    private static func calendar(_ item: [String: Any]) -> EventCalendar? {
        guard let id = GoogleJSON.text(item, "id") else { return nil }
        // The name the account gave it, when it renamed someone else's calendar.
        let name = GoogleJSON.text(item, "summaryOverride") ?? GoogleJSON.text(item, "summary") ?? id
        let role = GoogleJSON.text(item, "accessRole")
        return EventCalendar(
            id: id,
            name: name,
            color: GoogleJSON.text(item, "backgroundColor"),
            primary: GoogleJSON.flag(item, "primary"),
            canEdit: role == "owner" || role == "writer"
        )
    }

    /// One event as the app shows it. Nil for a cancelled event or one
    /// without usable times.
    static func event(
        _ item: [String: Any],
        calendar: EventCalendar,
        defaultReminders: [Int] = []
    ) -> Placed? {
        guard GoogleJSON.text(item, "status") != "cancelled",
              let id = GoogleJSON.text(item, "id"),
              let start = moment(item["start"] as? [String: Any]),
              let end = moment(item["end"] as? [String: Any])
        else { return nil }

        let attendees: [CalendarAttendee] = GoogleJSON.objects(item, "attendees")
            // Rooms and equipment are booked like guests but are not people.
            .filter { !GoogleJSON.flag($0, "resource") }
            .compactMap { attendee in
                guard let email = GoogleJSON.text(attendee, "email") else { return nil }
                return CalendarAttendee(
                    name: GoogleJSON.text(attendee, "displayName"),
                    email: email,
                    response: response(attendee),
                    isSelf: GoogleJSON.flag(attendee, "self"),
                    organizer: GoogleJSON.flag(attendee, "organizer")
                )
            }
        let myResponse = attendees.first(where: \.isSelf)?.response

        // An event can be changed by whoever organises it, on a calendar they
        // may write to. A guest may only answer, unless the organiser said
        // guests may change it. A shared calendar organises its own events.
        let organizer = item["organizer"] as? [String: Any]
        let isOrganizer = organizer.map { GoogleJSON.flag($0, "self") } ?? true
        let organizedByCalendar = GoogleJSON.text(organizer, "email")?.lowercased() == calendar.id.lowercased()
        let canEdit = calendar.canEdit
            && (isOrganizer || organizedByCalendar || GoogleJSON.flag(item, "guestsCanModify"))

        let event = CalendarEvent(
            id: "\(calendar.id):\(id)",
            calendarId: calendar.id,
            recurringEventId: GoogleJSON.text(item, "recurringEventId").map { "\(calendar.id):\($0)" },
            title: GoogleJSON.text(item, "summary") ?? "",
            start: GraphQLDateTime(start.date),
            end: GraphQLDateTime(end.date),
            allDay: start.allDay,
            timeZone: GoogleJSON.text(item["start"] as? [String: Any], "timeZone"),
            isOrganizer: isOrganizer,
            canEdit: canEdit,
            location: GoogleJSON.text(item, "location"),
            notes: GoogleJSON.text(item, "description"),
            attendees: attendees,
            myResponse: myResponse,
            webUrl: GoogleJSON.text(item, "htmlLink"),
            meetingUrl: meetingURL(item),
            reminderMinutes: reminderMinutes(item, defaults: defaultReminders)
        )
        return Placed(event: event, start: start.date, end: end.date)
    }

    /// The reminders that are shown, as opposed to sent by mail, in minutes
    /// before the start, soonest first.
    static func popups(_ reminders: [[String: Any]]) -> [Int] {
        let minutes = reminders
            .filter { GoogleJSON.text($0, "method") == "popup" }
            .compactMap { ($0["minutes"] as? Int) ?? ($0["minutes"] as? NSNumber)?.intValue }
            .filter { $0 >= 0 }
        return Array(Set(minutes)).sorted()
    }

    /// An event's own reminders, or its calendar's when it keeps to those.
    private static func reminderMinutes(_ item: [String: Any], defaults: [Int]) -> [Int]? {
        guard let reminders = item["reminders"] as? [String: Any] else { return nil }
        if GoogleJSON.flag(reminders, "useDefault") {
            return defaults
        }
        return popups(GoogleJSON.objects(reminders, "overrides"))
    }

    /// A start or end: an instant, or for an all-day event a date, carried
    /// as midnight UTC of that date.
    private static func moment(_ value: [String: Any]?) -> (date: Date, allDay: Bool)? {
        if let instant = GoogleJSON.text(value, "dateTime") {
            guard let date = GraphQLDateTime.parse(instant) else { return nil }
            return (date, false)
        }
        guard let text = GoogleJSON.text(value, "date"), let date = day(text) else { return nil }
        return (date, true)
    }

    private static func response(_ attendee: [String: Any]) -> CalendarResponse {
        switch GoogleJSON.text(attendee, "responseStatus") {
        case "accepted": return .accepted
        case "declined": return .declined
        case "tentative": return .tentative
        default: return .needsAction
        }
    }

    /// The video link: Meet's own field, or the video entry of another
    /// provider.
    private static func meetingURL(_ item: [String: Any]) -> String? {
        if let link = GoogleJSON.text(item, "hangoutLink") {
            return link
        }
        let conference = item["conferenceData"] as? [String: Any]
        return GoogleJSON.objects(conference, "entryPoints")
            .first { GoogleJSON.text($0, "entryPointType") == "video" }
            .flatMap { GoogleJSON.text($0, "uri") }
    }

    // MARK: Dates

    private static let utc = TimeZone(secondsFromGMT: 0)!

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = format
        formatter.isLenient = false
        return formatter
    }

    /// An instant as Google takes it: `2026-12-21T10:00:00Z`.
    static func instant(_ date: Date) -> String {
        formatter("yyyy-MM-dd'T'HH:mm:ss'Z'").string(from: date)
    }

    /// A date like `2026-12-24`, as midnight UTC of that day.
    static func day(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 10 else { return nil }
        return formatter("yyyy-MM-dd").date(from: trimmed)
    }

    private static func dayText(_ date: Date) -> String {
        formatter("yyyy-MM-dd").string(from: date)
    }

    // MARK: Changing

    /// `calendar:event`, as the read side hands ids out. Neither part has a
    /// colon of its own.
    static func splitID(_ id: String) throws -> (calendar: String, event: String) {
        guard let colon = id.lastIndex(of: ":") else {
            throw GoogleCalendarError("That is not an event id.")
        }
        let calendar = String(id[..<colon])
        let event = String(id[id.index(after: colon)...])
        guard !calendar.isEmpty, !event.isEmpty else {
            throw GoogleCalendarError("That is not an event id.")
        }
        return (calendar, event)
    }

    /// What Google is sent for a new event, or to change `existing` into
    /// what the input says.
    static func eventBody(_ input: CalendarEventInput, existing: [String: Any]?) throws -> [String: Any] {
        let (start, end) = try times(input, replacing: existing != nil)
        let invited = try guests(input.guests)
        var body: [String: Any] = [
            "summary": input.title.trimmingCharacters(in: .whitespacesAndNewlines),
            "location": (input.location ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            "description": (input.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            "start": start,
            "end": end,
            "attendees": attendees(existing: existing, guests: invited),
        ]
        if existing == nil, let pattern = input.repeat {
            let rule = try rrule(pattern, allDay: input.allDay)
            body["recurrence"] = [rule]
        }
        let hasCall = existing.map {
            GoogleJSON.text($0, "hangoutLink") != nil || $0["conferenceData"] != nil
        } ?? false
        if input.addMeet && !hasCall {
            body["conferenceData"] = [
                "createRequest": [
                    "requestId": UUID().uuidString.lowercased(),
                    "conferenceSolutionKey": ["type": "hangoutsMeet"],
                ] as [String: Any],
            ]
        }
        return body
    }

    /// The start and end as Google takes them.
    ///
    /// A timed event is an instant with the IANA zone its clock times are
    /// meant in: guests see it in their own zone, and a repeating event
    /// keeps to that zone's clock when the clocks change. An all-day event
    /// is dates with no zone, so it is the same days everywhere; Google's
    /// end is the day after the last. When replacing, the other kind's
    /// fields are cleared.
    private static func times(
        _ input: CalendarEventInput,
        replacing: Bool
    ) throws -> (start: [String: Any], end: [String: Any]) {
        if input.allDay {
            let first = try requiredDay(input.startDate)
            let last = try requiredDay(input.endDate ?? input.startDate)
            guard last >= first else {
                throw GoogleCalendarError("An event cannot end before it starts.")
            }
            func whole(_ date: Date) -> [String: Any] {
                var value: [String: Any] = ["date": dayText(date)]
                if replacing {
                    value["dateTime"] = NSNull()
                    value["timeZone"] = NSNull()
                }
                return value
            }
            return (whole(first), whole(last.addingTimeInterval(86_400)))
        }

        guard let start = input.start?.date, let end = input.end?.date else {
            throw GoogleCalendarError("A timed event needs a start and an end.")
        }
        guard end > start else {
            throw GoogleCalendarError("An event must end after it starts.")
        }
        guard let zone = input.timeZone?.trimmingCharacters(in: .whitespacesAndNewlines),
              plausibleZone(zone)
        else {
            throw GoogleCalendarError("A timed event needs the time zone its times are in.")
        }
        func moment(_ date: Date) -> [String: Any] {
            var value: [String: Any] = ["dateTime": instant(date), "timeZone": zone]
            if replacing {
                value["date"] = NSNull()
            }
            return value
        }
        return (moment(start), moment(end))
    }

    private static func requiredDay(_ value: String?) throws -> Date {
        guard let value else {
            throw GoogleCalendarError("An all-day event needs its days.")
        }
        guard let date = day(value) else {
            throw GoogleCalendarError("\"\(value)\" is not a date like 2026-12-24.")
        }
        return date
    }

    /// An IANA name such as `Europe/Lisbon` or `UTC`: Google checks that it
    /// exists, this only keeps anything else out of the request.
    private static func plausibleZone(_ zone: String) -> Bool {
        !zone.isEmpty && zone.count <= 64 && zone.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII
                && (CharacterSet.alphanumerics.contains(scalar) || "/_-+".unicodeScalars.contains(scalar))
        }
    }

    /// The guest list as addresses: trimmed, each once, in the order given.
    static func guests(_ raw: [String]) throws -> [String] {
        var seen = Set<String>()
        var emails: [String] = []
        for entry in raw {
            let email = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            if email.isEmpty {
                continue
            }
            let parts = email.split(separator: "@", omittingEmptySubsequences: false)
            let valid = parts.count == 2
                && !parts[0].isEmpty
                && parts[1].contains(".")
                && !email.contains(where: { $0.isWhitespace || ",;<>".contains($0) })
            guard valid else {
                throw GoogleCalendarError("\"\(email)\" is not an email address.")
            }
            if seen.insert(email.lowercased()).inserted {
                emails.append(email)
            }
        }
        guard emails.count <= maxGuests else {
            throw GoogleCalendarError("An event can have at most \(maxGuests) guests here.")
        }
        return emails
    }

    /// The attendee list to send. Someone already invited keeps their entry,
    /// and with it their answer. The account itself, the organiser and any
    /// room stay whether or not the form lists them. Anyone else not listed
    /// is removed.
    static func attendees(existing: [String: Any]?, guests: [String]) -> [[String: Any]] {
        var listed = Set<String>()
        var result: [[String: Any]] = []
        let wanted = Set(guests.map { $0.lowercased() })
        for attendee in GoogleJSON.objects(existing, "attendees") {
            let email = (GoogleJSON.text(attendee, "email") ?? "").lowercased()
            let stays = GoogleJSON.flag(attendee, "self")
                || GoogleJSON.flag(attendee, "organizer")
                || GoogleJSON.flag(attendee, "resource")
                || wanted.contains(email)
            if stays && listed.insert(email).inserted {
                result.append(attendee)
            }
        }
        for guest in guests where listed.insert(guest.lowercased()).inserted {
            result.append(["email": guest])
        }
        return result
    }

    /// The event's attendees with the account's own answer changed. Nil
    /// when the account is not among them.
    static func answered(_ event: [String: Any], response: CalendarResponse) -> [[String: Any]]? {
        var attendees = GoogleJSON.objects(event, "attendees")
        guard let mine = attendees.firstIndex(where: { GoogleJSON.flag($0, "self") }) else {
            return nil
        }
        let answer: String
        switch response {
        case .accepted: answer = "accepted"
        case .declined: answer = "declined"
        case .tentative: answer = "tentative"
        case .needsAction: answer = "needsAction"
        }
        attendees[mine]["responseStatus"] = answer
        return attendees
    }

    /// The repeat pattern as an iCalendar rule. The last day of an all-day
    /// series is a date; of a timed one, an instant in UTC, as the format
    /// wants.
    static func rrule(_ pattern: CalendarRepeatInput, allDay: Bool) throws -> String {
        let interval = pattern.interval ?? 1
        guard (1...99).contains(interval) else {
            throw GoogleCalendarError("An event can repeat every 1 to 99 days, weeks, months or years.")
        }
        var rule = "RRULE:FREQ=\(pattern.frequency.rawValue)"
        if interval > 1 {
            rule += ";INTERVAL=\(interval)"
        }
        if allDay {
            if let last = pattern.untilDate {
                let day = try requiredDay(last)
                rule += ";UNTIL=" + formatter("yyyyMMdd").string(from: day)
            }
        } else if let until = pattern.until?.date {
            rule += ";UNTIL=" + formatter("yyyyMMdd'T'HHmmss'Z'").string(from: until)
        }
        return rule
    }
}
