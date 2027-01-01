import MinusEmailCore
import Foundation

extension MobileMailbox {
    /// One intent can cover rows with different states (a mixed read/unread
    /// selection), so resolve per thread and group by the real action.
    @discardableResult
    public func triage(
        _ intent: MobileTriageIntent,
        threadIds: [String]
    ) async throws -> [TriageConfirmation] {
        guard !threadIds.isEmpty else { return [] }

        var byAction: [TriageAction: [String]] = [:]
        var trashed: [String] = []
        for id in threadIds {
            let snapshot = try await store.snapshot(id: id)
            if intent == .moveToInbox, snapshot?.location == .trashed {
                trashed.append(id)
            }
            let action = intent.action(for: snapshot?.summary)
            byAction[action, default: []].append(id)
        }

        var snoozeUntil: Date?
        if case .snooze(let date) = intent {
            snoozeUntil = date
        }

        var confirmations: [TriageConfirmation] = []
        // Gmail keeps a trashed thread out of the inbox until it has left
        // the trash, so that comes first.
        if !trashed.isEmpty {
            let confirmation = try await triage.apply(.untrash, threadIds: trashed, snoozeUntil: nil)
            confirmations.append(confirmation)
        }
        for action in byAction.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let ids = byAction[action] ?? []
            guard !ids.isEmpty else { continue }
            let confirmation = try await triage.apply(
                action,
                threadIds: ids,
                snoozeUntil: snoozeUntil
            )
            confirmations.append(confirmation)
        }
        return confirmations
    }

    /// Asks the server for mail older than `before` in a list and keeps it
    /// on the phone. Returns where the next page starts; nil at the end.
    public func fetchOlder(
        in view: MobileMailboxView,
        before: Date?,
        cursor: String?,
        limit: Int = 30
    ) async throws -> String? {
        guard view.keepsOlderMail else { return nil }
        let page = try await source.olderThreads(
            in: view,
            before: before,
            cursor: cursor,
            limit: limit
        )
        try await store.upsert(page.threads, keepingSnoozes: ownsSnoozes, fromService: filesByLabels)
        return page.nextCursor
    }

    /// Puts a label on threads, or takes it off them.
    public func setLabel(_ label: MailLabel, applied: Bool, threadIds: [String]) async throws {
        guard !threadIds.isEmpty else { return }
        _ = try await triage.apply(
            applied ? .applyLabel : .removeLabel,
            threadIds: threadIds,
            labels: [label]
        )
    }

    /// Reports threads as spam, or says they are not. Spam is a label of
    /// the mail service's own: reporting puts it on and takes the thread
    /// out of the inbox, and the other way round brings the thread back.
    public func setSpam(_ spam: Bool, label: MailLabel, threadIds: [String]) async throws {
        guard !threadIds.isEmpty else { return }
        if spam {
            _ = try await triage.apply(.applyLabel, threadIds: threadIds, labels: [label])
            _ = try await triage.apply(.archive, threadIds: threadIds, snoozeUntil: nil)
        } else {
            _ = try await triage.apply(.removeLabel, threadIds: threadIds, labels: [label])
            _ = try await triage.apply(.moveToInbox, threadIds: threadIds, snoozeUntil: nil)
        }
    }

    /// Takes back an archive, a trash or a snooze: every thread returns to
    /// where it was before the action.
    public func undo(_ undo: MobileTriageUndo) async throws {
        for step in undo.steps {
            _ = try await triage.apply(step.action, threadIds: step.threadIds, snoozeUntil: nil)
        }
    }

    /// Brings back the snoozed threads whose time has come: into the inbox
    /// and unread, as a server does. Only for a mailbox that keeps its own
    /// snoozes. Returns how many came back.
    @discardableResult
    public func wakeSnoozed() async throws -> Int {
        guard ownsSnoozes else { return 0 }
        let due = try await store.dueSnoozes(now: clock())
        guard !due.isEmpty else { return 0 }
        _ = try await triage.apply(.moveToInbox, threadIds: due, snoozeUntil: nil)
        _ = try await triage.apply(.markUnread, threadIds: due, snoozeUntil: nil)
        return due.count
    }

    /// Marks threads unread whatever their current state, unlike the toggle.
    @discardableResult
    public func markUnread(threadIds: [String]) async throws -> TriageConfirmation? {
        guard !threadIds.isEmpty else { return nil }
        return try await triage.apply(.markUnread, threadIds: threadIds, snoozeUntil: nil)
    }

    /// The next undo target while the retract window is open.
    public func retractLatest() async throws -> OutboxRecord? {
        try await outbound.retractLatest()
    }
}
