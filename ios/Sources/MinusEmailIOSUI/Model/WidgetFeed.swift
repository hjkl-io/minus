import MinusEmailCore
import MinusEmailIOS
import Combine
import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Keeps the widgets told. The widgets read what the app last left them
/// (`WidgetSnapshot`): the newest of every signed-in account's inbox, and
/// the events of the coming days.
@MainActor
final class WidgetFeed {
    /// Each account's inbox as last seen.
    private var mail: [String: [WidgetSnapshot.Mail]] = [:]
    private var events: [WidgetSnapshot.Event] = []
    private var hasCalendar = false
    private var calendarReadAt = Date.distantPast

    /// One watch on each account's mail, by the account it is of.
    private var watches: [ObjectIdentifier: AnyCancellable] = [:]

    /// The calendar is read for the widgets no more often than this: the
    /// app comes forward far more often than a calendar changes.
    private static let calendarEvery: TimeInterval = 600

    /// Calls `changed` whenever the list or the count of unread mail of
    /// one of `sessions` changes; a burst of changes is told once. An
    /// account already watched is not watched twice.
    func follow(_ sessions: [String: MobileAppModel], changed: @escaping @MainActor () -> Void) {
        let present = Set(sessions.values.map { ObjectIdentifier($0) })
        watches = watches.filter { present.contains($0.key) }
        for model in sessions.values where watches[ObjectIdentifier(model)] == nil {
            watches[ObjectIdentifier(model)] = model.$threads
                .map { _ in () }
                .merge(with: model.$unreadCount.map { _ in () })
                // Both tell of a value at once when watched: that is not news.
                .dropFirst(2)
                .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
                .sink { _ in
                    MainActor.assumeIsolated { changed() }
                }
        }
    }

    /// Writes what the widgets show, when it has changed. The mail is
    /// what the accounts already hold, and is written first: the calendar
    /// is asked for over the network, and out of sight the system may
    /// stop the app before an answer comes.
    func update(_ sessions: [String: MobileAppModel]) async {
        let ready = sessions.filter { $0.value.phase == .ready && !$0.value.isDemo }
        // An account still starting is not a signed-out one.
        if ready.isEmpty, sessions.values.contains(where: { $0.phase == .launching }) {
            return
        }
        await readMail(of: ready)
        write(snapshot(of: ready))
        guard !ready.isEmpty, Date().timeIntervalSince(calendarReadAt) > Self.calendarEvery else { return }
        calendarReadAt = Date()
        await readCalendar(of: Array(ready.values))
        write(snapshot(of: ready))
    }

    /// An account showing another list still has an inbox: it is read
    /// from what the device keeps.
    private func readMail(of ready: [String: MobileAppModel]) async {
        mail = mail.filter { ready[$0.key] != nil }
        for (key, model) in ready {
            if model.mailboxView == .inbox {
                mail[key] = model.threads.prefix(WidgetSnapshot.mailLimit).map(Self.line)
            } else if let kept = try? await model.mailbox?.threads(in: .inbox, limit: WidgetSnapshot.mailLimit) {
                mail[key] = kept.threads.prefix(WidgetSnapshot.mailLimit).map(Self.line)
            }
        }
    }

    private func snapshot(of ready: [String: MobileAppModel]) -> WidgetSnapshot {
        let newest = mail.values.joined().sorted { $0.date > $1.date }
        return WidgetSnapshot(
            savedAt: Date(),
            signedIn: !ready.isEmpty,
            unread: ready.values.reduce(0) { $0 + $1.unreadCount },
            mail: Array(newest.prefix(WidgetSnapshot.mailLimit)),
            events: ready.isEmpty ? [] : events,
            hasCalendar: !ready.isEmpty && hasCalendar
        )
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
    /// the system counts how often an app asks for that. What was written
    /// last is read back, not remembered: the extension that draws an
    /// alert writes there too.
    private func write(_ snapshot: WidgetSnapshot) {
        if let kept = WidgetSnapshot.decoded(WidgetKeychain.read()), kept.showsTheSame(as: snapshot) {
            return
        }
        guard let prefix = AlertKeychain.teamPrefix(),
              let data = try? JSONEncoder().encode(snapshot),
              WidgetKeychain.save(data, prefix: prefix)
        else { return }
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
