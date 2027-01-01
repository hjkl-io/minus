import MinusEmailCore
import Foundation

/// The sample: two invented accounts, one of home and one of work, with
/// mail, a draft, a snoozed thread, a message set to go later and a week of
/// events. Nothing here talks to a mail service. The sample seeds the same
/// cache the app uses for real mail, and what is sent from it stays on the
/// device. Every date is counted from now, so it always reads as today's.
public enum MobileSampleMailbox {
    /// One of the sample's accounts.
    public struct Account: Equatable, Sendable {
        public let key: String
        public let accountId: String
        public let email: String
        /// What the account is called in the list of accounts.
        public let name: String
        public let color: MobileAccountColor
        public let labels: [MailLabel]
    }

    public static let personalKey = "sample-personal"
    public static let workKey = "sample-work"
    /// The accounts of the sample, in the order they are listed.
    public static let accountKeys = [personalKey, workKey]

    /// Whose mail the sample is.
    public static let ownerName = "Alex Morgan"
    public static let accountLabel = "Sample inbox"
    public static let cursor = "sample-cursor-2"

    public static let personal = Account(
        key: personalKey,
        accountId: "sample-account-personal",
        email: "alex@morgan.example",
        name: "Personal",
        color: .orange,
        labels: [
            MailLabel(id: "sample-label-home", name: "Home", kind: .user, color: nil, unreadCount: 0),
            MailLabel(id: "sample-label-travel", name: "Travel", kind: .user, color: nil, unreadCount: 0),
            MailLabel(id: "sample-label-receipts", name: "Receipts", kind: .user, color: nil, unreadCount: 0),
        ]
    )

    public static let work = Account(
        key: workKey,
        accountId: "sample-account-work",
        email: "alex@northwind.example",
        name: "Work",
        color: .blue,
        labels: [
            MailLabel(id: "sample-label-launch", name: "Launch", kind: .user, color: nil, unreadCount: 0),
            MailLabel(id: "sample-label-finance", name: "Finance", kind: .user, color: nil, unreadCount: 0),
            MailLabel(id: "sample-label-customers", name: "Customers", kind: .user, color: nil, unreadCount: 0),
        ]
    )

    /// The sample account kept under a key. Any key that is not the work
    /// account's is the personal one, which is also the sample on its own.
    public static func account(for key: String) -> Account {
        key == workKey ? work : personal
    }

    public static func summaries(for account: Account, now: Date = Date()) -> [ThreadSummary] {
        threads(for: account, now: now).map(summary)
    }

    public static func summary(for thread: MailThread) -> ThreadSummary {
        let last = thread.messages.last
        return ThreadSummary(
            id: thread.id,
            subject: thread.subject,
            snippet: last?.snippet ?? "",
            participants: thread.participants,
            lastMessageAt: thread.lastMessageAt,
            unread: thread.unread,
            starred: thread.starred,
            labels: thread.labels,
            messageCount: thread.messages.count,
            hasAttachments: thread.messages.contains { $0.hasAttachments }
        )
    }

    /// Replaces the cache with the account's sample: its mail, the thread
    /// that is snoozed and the draft being written.
    public static func seed(into store: LocalStore, account: Account = personal, now: Date = Date()) async throws {
        try await store.reset()
        let all = threads(for: account, now: now)
        try await store.upsert(all.map(summary))
        for thread in all {
            try await store.cacheThread(thread)
        }
        for (id, until) in snoozes(for: account, now: now) {
            _ = try await store.applyTriage(.snooze, threadIds: [id], snoozeUntil: until)
        }
        for draft in drafts(for: account, now: now) {
            try await store.saveDraft(draft)
        }
        try await store.setSyncCursor(cursor)
    }

    // MARK: - Times

    static let minute: TimeInterval = 60
    static let hour: TimeInterval = 3_600
    static let day: TimeInterval = 86_400

    /// A time of day some days from today, in the device's own calendar.
    static func time(_ days: Int, _ hour: Int, _ minute: Int = 0, from now: Date) -> Date {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        let other = calendar.date(byAdding: .day, value: days, to: start) ?? start
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: other) ?? other
    }

    // MARK: - Snoozed, drafts, scheduled

    /// The threads that are snoozed, and until when.
    static func snoozes(for account: Account, now: Date) -> [(String, Date)] {
        account.key == workKey
            ? [("sample-work-7", time(1, 9, from: now))]
            : [("sample-personal-7", time(2, 8, from: now))]
    }

    static func drafts(for account: Account, now: Date) -> [SavedDraft] {
        if account.key == workKey {
            let draft = ComposeDraft(
                to: ["sofia@northwind.example"],
                subject: "Notes for Thursday's customer call",
                bodyText: """
                Sofia,

                Three things I'd like us to cover on Thursday:

                - what changed in the rollout plan
                - the two open support tickets
                - dates for the next check-in
                """
            )
            return [SavedDraft(
                id: "sample-work-draft-1",
                draft: draft,
                kind: .new,
                opening: ComposeDraft(to: []),
                updatedAt: now.addingTimeInterval(-25 * minute)
            )]
        }
        let draft = ComposeDraft(
            to: ["peter@morgan.example"],
            subject: "Mum's birthday",
            bodyText: "Dad, I can bring the cake. Shall we say lunch at one on Saturday?"
        )
        return [SavedDraft(
            id: "sample-personal-draft-1",
            draft: draft,
            kind: .new,
            opening: ComposeDraft(to: []),
            updatedAt: now.addingTimeInterval(-3 * hour)
        )]
    }

    /// A message set to go out later: its subject, who it is to and when.
    struct Scheduled {
        let id: String
        let subject: String
        let to: [String]
        let at: Date
    }

    static func scheduled(for account: Account, now: Date) -> [Scheduled] {
        guard account.key == workKey else { return [] }
        return [Scheduled(
            id: "sample-work-scheduled-1",
            subject: "Launch announcement for the team",
            to: ["team@northwind.example"],
            at: time(1, 9, from: now)
        )]
    }

    // MARK: - Building

    static func thread(
        id: String,
        subject: String,
        participants: [Participant],
        labels: [MailLabel],
        unread: Bool,
        starred: Bool,
        messages: [MailMessage]
    ) -> MailThread {
        MailThread(
            id: id,
            subject: subject,
            participants: participants,
            labels: labels,
            lastMessageAt: messages.last?.receivedAt ?? GraphQLDateTime(Date()),
            unread: unread,
            starred: starred,
            messages: messages
        )
    }

    static func file(_ id: String, _ name: String, _ type: String, _ size: Int) -> MailAttachment {
        MailAttachment(
            id: id,
            filename: name,
            contentType: type,
            sizeBytes: size,
            sha256: nil
        )
    }

    static func message(
        _ id: String,
        _ threadId: String,
        from: Participant,
        to: String,
        subject: String,
        body: String,
        html: String? = nil,
        at date: Date,
        unread: Bool,
        files: [MailAttachment] = []
    ) -> MailMessage {
        MailMessage(
            id: id,
            threadId: threadId,
            from: from,
            to: [Participant(name: nil, email: to)],
            cc: [],
            subject: subject,
            snippet: body.split(separator: "\n").first(where: { !$0.isEmpty }).map(String.init) ?? body,
            bodyText: body,
            bodyHtml: html,
            bodySha256: nil,
            receivedAt: GraphQLDateTime(date),
            unread: unread,
            hasAttachments: !files.isEmpty,
            attachments: files
        )
    }
}
