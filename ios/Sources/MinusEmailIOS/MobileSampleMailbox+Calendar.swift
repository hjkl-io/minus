import MinusEmailCore
import Foundation

extension MobileSampleMailbox {
    public static func events(for account: Account, now: Date = Date()) -> [CalendarEvent] {
        func at(_ days: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            time(days, hour, minute, from: now)
        }
        let me = CalendarAttendee(name: ownerName, email: account.email, response: .accepted, isSelf: true, organizer: false)
        func guest(_ name: String, _ email: String, organizer: Bool = false) -> CalendarAttendee {
            CalendarAttendee(name: name, email: email, response: .accepted, isSelf: false, organizer: organizer)
        }
        if account.key == workKey {
            let priya = guest("Priya Raman", "priya@northwind.example", organizer: true)
            let maya = guest("Maya Chen", "maya@northwind.example")
            let sofia = guest("Sofia Alvarez", "sofia@northwind.example", organizer: true)
            let jonas = guest("Jonas Weber", "jonas@northwind.example", organizer: true)
            return [
                event("sample-work-event-1", account, "Standup", at(0, 9, 30), at(0, 9, 45)),
                event("sample-work-event-2", account, "Launch review", at(0, 11), at(0, 12),
                      location: "Room Birch", guests: [priya, maya, me]),
                event("sample-work-event-3", account, "One to one with Priya", at(0, 15), at(0, 15, 30),
                      guests: [priya, me]),
                event("sample-work-event-4", account, "Standup", at(1, 9, 30), at(1, 9, 45)),
                event("sample-work-event-5", account, "Customer call", at(1, 10), at(1, 10, 45),
                      guests: [sofia, me]),
                event("sample-work-event-6", account, "Design critique", at(1, 14), at(1, 15),
                      location: "Room Alder", guests: [jonas, me]),
                event("sample-work-event-7", account, "Standup", at(2, 9, 30), at(2, 9, 45)),
                event("sample-work-event-8", account, "Offsite planning", at(2, 13), at(2, 14, 30),
                      guests: [maya, me]),
                event("sample-work-event-9", account, "Launch day", at(4, 0), at(5, 0), allDay: true),
                event("sample-work-event-10", account, "Standup", at(-1, 9, 30), at(-1, 9, 45)),
                event("sample-work-event-11", account, "Budget check", at(-1, 16), at(-1, 16, 30)),
            ]
        }
        let mina = guest("Mina Okafor", "mina@okafor.example", organizer: true)
        return [
            event("sample-personal-event-1", account, "Gym", at(0, 7), at(0, 8)),
            event("sample-personal-event-2", account, "Dinner with Mina", at(0, 19, 30), at(0, 21, 30),
                  location: "Olive & Thyme", guests: [mina, me]),
            event("sample-personal-event-3", account, "Dentist", at(1, 8, 30), at(1, 9, 15),
                  location: "Harbour Dental"),
            event("sample-personal-event-4", account, "Trail run", at(3, 7), at(3, 9),
                  location: "North car park"),
            event("sample-personal-event-5", account, "Mum's birthday lunch", at(5, 13), at(5, 15)),
            event("sample-personal-event-6", account, "Book club", at(-2, 19), at(-2, 20, 30)),
        ]
    }

    static func event(
        _ id: String,
        _ account: Account,
        _ title: String,
        _ start: Date,
        _ end: Date,
        allDay: Bool = false,
        location: String? = nil,
        guests: [CalendarAttendee] = []
    ) -> CalendarEvent {
        CalendarEvent(
            id: id,
            calendarId: account.email,
            title: title,
            start: GraphQLDateTime(start),
            end: GraphQLDateTime(end),
            allDay: allDay,
            isOrganizer: guests.isEmpty,
            canEdit: false,
            location: location,
            attendees: guests,
            myResponse: guests.isEmpty ? nil : .accepted
        )
    }
}
