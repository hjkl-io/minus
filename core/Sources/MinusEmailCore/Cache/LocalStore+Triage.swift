import Foundation

extension LocalStore {
    /// Applies triage locally and returns the previous state plus the fields
    /// the action touched. A failed server call rolls back only those fields,
    /// so a concurrent triage action on another field survives.
    public func applyTriage(
        _ action: TriageAction,
        threadIds: [String],
        labels: [MailLabel] = [],
        snoozeUntil: Date? = nil
    ) throws -> [TriageRollback] {
        var rollbacks: [TriageRollback] = []
        for id in threadIds {
            guard let snapshot = try snapshot(id: id) else { continue }
            var summary = snapshot.summary
            var location = snapshot.location
            var snoozed = snapshot.snoozedUntil
            var fields: TriageRollback.Fields = []
            var labelIds: [String] = []

            switch action {
            case .archive:
                location = .archived
                fields = .location
                // Archiving a snoozed thread ends the snooze, as on the server.
                if snoozed != nil {
                    snoozed = nil
                    fields = [.location, .snoozedUntil]
                }
            case .moveToInbox:
                location = .inbox
                snoozed = nil
                fields = [.location, .snoozedUntil]
            case .markRead:
                summary = summary.replacing(unread: false)
                fields = .unread
            case .markUnread:
                summary = summary.replacing(unread: true)
                fields = .unread
            case .star:
                summary = summary.replacing(starred: true)
                fields = .starred
            case .unstar:
                summary = summary.replacing(starred: false)
                fields = .starred
            case .trash:
                location = .trashed
                fields = .location
            case .untrash:
                location = .inbox
                fields = .location
            case .snooze:
                snoozed = snoozeUntil ?? Date()
                location = .inbox
                fields = [.location, .snoozedUntil]
            case .unsnooze:
                snoozed = nil
                fields = .snoozedUntil
            case .applyLabel:
                summary = summary.adding(labels: labels)
                fields = .labels
                labelIds = labels.map(\.id)
            case .removeLabel:
                summary = summary.removingLabelIds(labels.map(\.id))
                fields = .labels
                labelIds = labels.map(\.id)
            }
            let optimistic = ThreadSnapshot(
                summary: summary,
                location: location,
                snoozedUntil: snoozed
            )
            try write(optimistic)
            rollbacks.append(
                TriageRollback(
                    threadId: id,
                    original: snapshot,
                    optimistic: optimistic,
                    fields: fields,
                    labelIds: labelIds
                )
            )
        }
        return rollbacks
    }

    /// Reverses only the fields an action touched and only when the cache
    /// still matches the optimistic value. Concurrent triage wins instead of
    /// being overwritten by an unrelated action's rollback.
    public func rollbackTriage(_ rollbacks: [TriageRollback]) throws {
        for rollback in rollbacks {
            guard let current = try snapshot(id: rollback.threadId) else { continue }
            var summary = current.summary
            var location = current.location
            var snoozed = current.snoozedUntil

            if rollback.fields.contains(.location),
               current.location == rollback.optimistic.location {
                location = rollback.original.location
            }
            if rollback.fields.contains(.snoozedUntil),
               current.snoozedUntil == rollback.optimistic.snoozedUntil {
                snoozed = rollback.original.snoozedUntil
            }
            if rollback.fields.contains(.unread),
               current.summary.unread == rollback.optimistic.summary.unread {
                summary = summary.replacing(unread: rollback.original.summary.unread)
            }
            if rollback.fields.contains(.starred),
               current.summary.starred == rollback.optimistic.summary.starred {
                summary = summary.replacing(starred: rollback.original.summary.starred)
            }
            if rollback.fields.contains(.labels) {
                summary = summary.rollingBack(
                    labelIds: rollback.labelIds,
                    original: rollback.original.summary.labels,
                    optimistic: rollback.optimistic.summary.labels
                )
            }
            try write(
                ThreadSnapshot(
                    summary: summary,
                    location: location,
                    snoozedUntil: snoozed
                )
            )
        }
    }
}
