import MinusEmailCore
import Foundation

/// The triage intents the app offers. Each intent resolves to the
/// concrete `TriageAction` for the row it targets, so a swipe action never
/// has to guess whether a thread is read or starred.
public enum MobileTriageIntent: Equatable, Sendable {
    case archive
    case trash
    /// Back to the inbox, from the archive or the trash.
    case moveToInbox
    /// Read, whatever the thread was: opening a thread must never mark it
    /// unread, which a toggle does when the phone's copy is out of date.
    case markRead
    case toggleRead
    case toggleStar
    case snooze(until: Date)

    public var title: String {
        switch self {
        case .archive: return "Archive"
        case .trash: return "Trash"
        case .moveToInbox: return "Move to Inbox"
        case .markRead: return "Mark read"
        case .toggleRead: return "Read"
        case .toggleStar: return "Star"
        case .snooze: return "Snooze"
        }
    }

    /// Local mirror of the server action, used to project the list
    /// optimistically without waiting for the cache round trip.
    public func action(for thread: ThreadSummary?) -> TriageAction {
        switch self {
        case .archive:
            return .archive
        case .trash:
            return .trash
        case .moveToInbox:
            return .moveToInbox
        case .markRead:
            return .markRead
        case .toggleRead:
            return (thread?.unread ?? false) ? .markRead : .markUnread
        case .toggleStar:
            return (thread?.starred ?? false) ? .unstar : .star
        case .snooze:
            return .snooze
        }
    }

    /// Whether the row leaves the current list once the action is applied.
    /// Unread/star toggles keep the row in place; archive, trash and snooze
    /// remove it.
    public var removesFromInbox: Bool {
        switch self {
        case .archive, .trash, .snooze: return true
        case .toggleRead, .toggleStar, .moveToInbox, .markRead: return false
        }
    }
}

/// How to take back an archive, a trash or a snooze: the threads go back to
/// where they were, which for one that was not in the inbox is not the inbox.
/// Made when the action is, from what was true just before it.
public struct MobileTriageUndo: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case archive
        case trash
        case snooze(until: Date)
    }

    /// One call to the server, in the order the calls are made.
    public struct Step: Equatable, Sendable {
        public let action: TriageAction
        public let threadIds: [String]

        public init(action: TriageAction, threadIds: [String]) {
            self.action = action
            self.threadIds = threadIds
        }
    }

    public let kind: Kind
    /// Every thread the action changed.
    public let threadIds: [String]
    /// Those of them that were in the inbox before it.
    public let inboxThreadIds: [String]

    /// Nil for an action there is nothing to take back from: a star or a
    /// read mark is undone by doing it again, and archiving a thread that
    /// was not in the inbox changed nothing.
    public init?(intent: MobileTriageIntent, threadIds: [String], inInbox: Set<String>) {
        let inbox = threadIds.filter { inInbox.contains($0) }
        switch intent {
        case .archive:
            guard !inbox.isEmpty else { return nil }
            self.kind = .archive
            self.threadIds = inbox
        case .trash:
            guard !threadIds.isEmpty else { return nil }
            self.kind = .trash
            self.threadIds = threadIds
        case .snooze(let until):
            guard !threadIds.isEmpty else { return nil }
            self.kind = .snooze(until: until)
            self.threadIds = threadIds
        case .moveToInbox, .markRead, .toggleRead, .toggleStar:
            return nil
        }
        self.inboxThreadIds = inbox
    }

    public var steps: [Step] {
        let elsewhere = threadIds.filter { !inboxThreadIds.contains($0) }
        var steps: [Step] = []
        switch kind {
        case .archive:
            steps.append(Step(action: .moveToInbox, threadIds: inboxThreadIds))
        case .trash:
            // Out of the trash first: Gmail keeps a trashed thread out of
            // the inbox until then.
            steps.append(Step(action: .untrash, threadIds: threadIds))
            steps.append(Step(action: .moveToInbox, threadIds: inboxThreadIds))
        case .snooze:
            steps.append(Step(action: .moveToInbox, threadIds: inboxThreadIds))
            // Archiving ends a snooze and moves nothing that was already
            // out of the inbox.
            steps.append(Step(action: .archive, threadIds: elsewhere))
        }
        return steps.filter { !$0.threadIds.isEmpty }
    }

    /// What the line with the Undo button says.
    public var title: String {
        let count = threadIds.count
        switch kind {
        case .archive:
            return count == 1 ? "Archived" : "\(count) threads archived"
        case .trash:
            return count == 1 ? "Moved to trash" : "\(count) threads moved to trash"
        case .snooze(let until):
            let when = MobileFormatting.scheduleLabel(until)
            return count == 1 ? "Snoozed until \(when)" : "\(count) threads snoozed until \(when)"
        }
    }
}

/// Row-level optimistic projection. The cache is still the source of truth;
/// this keeps the list responsive between the tap and the next cache read.
/// Which rows leave depends on the list: archiving empties the inbox, not a
/// label.
public enum MobileTriageProjection {
    public static func apply(
        _ intent: MobileTriageIntent,
        to threads: [ThreadSummary],
        threadIds: Set<String>,
        in view: MobileMailboxView = .inbox
    ) -> [ThreadSummary] {
        threads.compactMap { thread in
            guard threadIds.contains(thread.id) else { return thread }
            if view.loses(thread, after: intent) {
                return nil
            }
            switch intent {
            case .markRead:
                return thread.minusEmailReplacing(unread: false)
            case .toggleRead:
                return thread.minusEmailReplacing(unread: !thread.unread)
            case .toggleStar:
                return thread.minusEmailReplacing(starred: !thread.starred)
            case .archive, .trash, .snooze, .moveToInbox:
                return thread
            }
        }
    }
}

extension ThreadSummary {
    public func minusEmailReplacing(
        unread: Bool? = nil,
        starred: Bool? = nil,
        labels: [MailLabel]? = nil
    ) -> ThreadSummary {
        ThreadSummary(
            id: id,
            subject: subject,
            snippet: snippet,
            participants: participants,
            lastMessageAt: lastMessageAt,
            unread: unread ?? self.unread,
            starred: starred ?? self.starred,
            labels: labels ?? self.labels,
            messageCount: messageCount,
            hasAttachments: hasAttachments
        )
    }
}
