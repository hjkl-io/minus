import Foundation

public extension ThreadSummary {
    /// Where the server's labels put this thread, or `nil` when the summary
    /// carries no Gmail system label to judge by (sample and offline data).
    ///
    /// A thread is in the inbox when it has the `INBOX` label; without it the
    /// thread is archived. Sent and archived mail arrives in the same feed, so
    /// the cache must not assume every thread belongs in the inbox.
    var serverLocation: ThreadLocation? {
        let system = Set(labels.filter { $0.kind == .system }.map(\.name))
        guard system.contains(where: Self.isGmailSystemLabel) else { return nil }
        if system.contains("TRASH") { return .trashed }
        if system.contains("INBOX") { return .inbox }
        return .archived
    }

    private static let gmailSystemLabels: Set<String> = [
        "INBOX", "TRASH", "SENT", "DRAFT", "SPAM", "UNREAD", "STARRED", "IMPORTANT", "CHAT",
    ]

    private static func isGmailSystemLabel(_ name: String) -> Bool {
        gmailSystemLabels.contains(name) || name.hasPrefix("CATEGORY_")
    }
}

/// Which cached threads a list shows.
public enum ThreadListFilter: Equatable, Sendable {
    /// In the inbox and not snoozed.
    case inbox
    case starred
    /// Waiting to come back to the inbox, soonest first.
    case snoozed
    /// A Gmail system label, by its name (`SENT`).
    case systemLabel(String)
    /// Any label, by its server ID.
    case label(id: String)
    /// Everything except trash and spam.
    case allMail
    case trash
}
