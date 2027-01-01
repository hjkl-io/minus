import MinusEmailCore
import MinusEmailIOS
import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Keeps the widgets told. The widgets read what the app last left them
/// (`WidgetSnapshot`): the newest of every signed-in account's inbox, and
/// the events of the coming days.
@MainActor
final class WidgetFeed {
    /// Each account's inbox as last seen. An account showing another list
    /// keeps what it had: its inbox is not what is on screen.
    private var mail: [String: [WidgetSnapshot.Mail]] = [:]
    private var events: [WidgetSnapshot.Event] = []
    private var hasCalendar = false
    private var calendarReadAt = Date.distantPast
    private var written: WidgetSnapshot?

    /// The calendar is read for the widgets no more often than this: the
    /// app comes forward far more often than a calendar changes.
    private static let calendarEvery: TimeInterval = 600

    /// Writes what the widgets show, when it has changed. The calendar is
    /// asked for when it has not been for a while; the mail is what the
    /// accounts already hold.
    func update(_ sessions: [String: MobileAppModel]) async {
        let ready = sessions.filter { $0.value.phase == .ready && !$0.value.isDemo }
        if Date().timeIntervalSince(calendarReadAt) > Self.calendarEvery, !ready.isEmpty {
            calendarReadAt = Date()
            await readCalendar(of: Array(ready.values))
        }
        mail = mail.filter { ready[$0.key] != nil }
        for (key, model) in ready where model.mailboxView == .inbox {
            mail[key] = model.threads.prefix(WidgetSnapshot.mailLimit).map(Self.line)
        }
        let newest = mail.values.joined().sorted { $0.date > $1.date }
        let snapshot = WidgetSnapshot(
            savedAt: Date(),
            signedIn: !ready.isEmpty,
            unread: ready.values.reduce(0) { $0 + $1.unreadCount },
            mail: Array(newest.prefix(WidgetSnapshot.mailLimit)),
            events: ready.isEmpty ? [] : events,
            hasCalendar: !ready.isEmpty && hasCalendar
        )
        write(snapshot)
    }

    private func readCalendar(of models: [MobileAppModel]) async {
        var found: [WidgetSnapshot.Event] = []
        var read = false
        for model in models {
            guard let upcoming = await model.calendar.upcoming(days: WidgetSnapshot.daysAhead + 1) else { continue }
            read = true
            found += upcoming.map {
                WidgetSnapshot.Event(
                    id: $0.id, title: $0.title, start: $0.start, end: $0.end, allDay: $0.allDay, colorHex: $0.colorHex
                )
            }
        }
        // A calendar that could not be read leaves what was read before.
        guard read else { return }
        events = Array(found.sorted { $0.start < $1.start }.prefix(WidgetSnapshot.eventLimit))
        hasCalendar = true
    }

    private static func line(_ thread: ThreadSummary) -> WidgetSnapshot.Mail {
        WidgetSnapshot.Mail(
            id: thread.id,
            sender: MobileFormatting.senderLine(thread.participants),
            subject: thread.subject,
            date: thread.lastMessageAt.date ?? Date(),
            unread: thread.unread
        )
    }

    /// Only a change is written: the widgets are redrawn on each one, and
    /// the system counts how often an app asks for that.
    private func write(_ snapshot: WidgetSnapshot) {
        var same = snapshot
        same.savedAt = written?.savedAt ?? snapshot.savedAt
        guard same != written else { return }
        guard let prefix = AlertKeychain.teamPrefix(),
              let data = try? JSONEncoder().encode(snapshot),
              WidgetKeychain.save(data, prefix: prefix)
        else { return }
        written = snapshot
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
