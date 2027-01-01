import MinusEmailCore
import Foundation
@testable import MinusEmailIOS

enum MobileFixtures {
    static let base = Date(timeIntervalSince1970: 1_760_000_000)

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static let locale = Locale(identifier: "en_US")

    static func date(_ offset: TimeInterval = 0) -> Date {
        base.addingTimeInterval(offset)
    }

    static func stamp(_ offset: TimeInterval = 0) -> GraphQLDateTime {
        GraphQLDateTime(date(offset))
    }

    static func participant(_ name: String?, _ email: String) -> Participant {
        Participant(name: name, email: email)
    }

    static func summary(
        id: String = "thread-1",
        subject: String = "Quarterly budget",
        snippet: String = "The numbers are attached",
        participants: [Participant] = [participant("Ada Lovelace", "ada@example.com")],
        unread: Bool = true,
        starred: Bool = false,
        messageCount: Int = 1,
        lastMessageAt: GraphQLDateTime? = nil
    ) -> ThreadSummary {
        ThreadSummary(
            id: id,
            subject: subject,
            snippet: snippet,
            participants: participants,
            lastMessageAt: lastMessageAt ?? stamp(),
            unread: unread,
            starred: starred,
            labels: [],
            messageCount: messageCount,
            hasAttachments: false
        )
    }

    static func message(
        id: String = "message-1",
        threadId: String = "thread-1",
        from: Participant = participant("Ada Lovelace", "ada@example.com"),
        to: [Participant] = [participant(nil, "me@example.com")],
        cc: [Participant] = [],
        subject: String = "Quarterly budget",
        body: String = "Hello from the fixture",
        offset: TimeInterval = 0,
        unread: Bool = true,
        attachments: [MailAttachment] = []
    ) -> MailMessage {
        MailMessage(
            id: id,
            threadId: threadId,
            from: from,
            to: to,
            cc: cc,
            subject: subject,
            snippet: body,
            bodyText: body,
            bodyHtml: nil,
            bodySha256: nil,
            receivedAt: stamp(offset),
            unread: unread,
            hasAttachments: !attachments.isEmpty,
            attachments: attachments
        )
    }

    /// An attachment of a received message, as the server lists it.
    static func attachment(
        id: String = "attachment-1",
        filename: String = "Invoice.pdf",
        contentType: String = "application/pdf",
        sizeBytes: Int = 4_000
    ) -> MailAttachment {
        MailAttachment(
            id: id,
            filename: filename,
            contentType: contentType,
            sizeBytes: sizeBytes,
            sha256: nil
        )
    }

    /// A file picked for a message being written, kept on the phone.
    static func file(
        id: String = "local-1",
        filename: String = "Report.pdf",
        contentType: String = "application/pdf",
        sizeBytes: Int = 1_200,
        uploadId: String? = nil
    ) -> ComposeAttachment {
        ComposeAttachment(
            id: id,
            filename: filename,
            contentType: contentType,
            sizeBytes: sizeBytes,
            uploadId: uploadId
        )
    }

    static func thread(
        id: String = "thread-1",
        subject: String = "Quarterly budget",
        participants: [Participant] = [
            participant("Ada Lovelace", "ada@example.com"),
            participant(nil, "me@example.com"),
        ],
        messages: [MailMessage] = [
            message(),
            message(
                id: "message-2",
                from: participant(nil, "me@example.com"),
                to: [participant("Ada Lovelace", "ada@example.com")],
                body: "Thanks, looking now.",
                offset: 60
            ),
        ],
        unread: Bool = true,
        starred: Bool = false
    ) -> MailThread {
        MailThread(
            id: id,
            subject: subject,
            participants: participants,
            labels: [],
            lastMessageAt: messages.last?.receivedAt ?? stamp(),
            unread: unread,
            starred: starred,
            messages: messages
        )
    }

    static func outbox(
        id: String = "outbox-1",
        state: OutboxRecord.State,
        createdAt: Date = base,
        releaseAt: Date? = nil,
        scheduledAt: Date? = nil,
        serverId: String? = nil,
        subject: String = "Hello",
        lastError: String? = nil
    ) -> OutboxRecord {
        OutboxRecord(
            id: id,
            draft: ComposeDraft(
                to: ["ada@example.com"],
                subject: subject,
                bodyText: "Body",
                sendAndArchive: false
            ),
            state: state,
            releaseAt: releaseAt,
            createdAt: createdAt,
            idempotencyKey: "send:\(id)",
            serverId: serverId,
            lastError: lastError,
            scheduledAt: scheduledAt
        )
    }

    static func queueRow(
        id: String = "queue-1",
        state: OutboundQueueState = .scheduled,
        subject: String = "Hello",
        scheduledAt: GraphQLDateTime? = nil,
        to: [String] = ["ada@example.com"],
        lastError: String? = nil
    ) -> OutboundQueueRow {
        let now = stamp()
        return OutboundQueueRow(
            id: id,
            accountId: "account-1",
            state: state,
            idempotencyKey: id,
            clientIdempotencyKey: nil,
            to: to,
            cc: [],
            bcc: [],
            subject: subject,
            bodySha256: nil,
            inReplyToMessageId: nil,
            sendAndArchive: false,
            scheduledAt: scheduledAt,
            holdUntil: nil,
            retractUntil: nil,
            attempts: 0,
            leaseOwner: nil,
            leaseExpiresAt: nil,
            providerMessageId: nil,
            lastError: lastError,
            needsAttention: false,
            createdAt: now,
            updatedAt: now,
            audit: []
        )
    }
}

/// Synchronous locking keeps the test doubles safe without calling `NSLock`
/// from an async context (which Swift 6 rejects).
extension NSLock {
    func locked<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}

/// A mailbox source the tests script page by page.
final class ScriptedMailboxSource: MobileMailboxSource, @unchecked Sendable {
    private let lock = NSLock()
    private var deltas: [MailboxDelta]
    private var threads: [String: MailThread]
    private var people: [Contact]
    private(set) var requestedCursors: [String?] = []
    private(set) var threadRequests: [String] = []
    private(set) var contactRequests = 0

    init(deltas: [MailboxDelta], threads: [MailThread] = [], contacts: [Contact] = []) {
        self.deltas = deltas
        self.threads = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) })
        self.people = contacts
    }

    func setContacts(_ contacts: [Contact]) {
        lock.locked { people = contacts }
    }

    func contacts(limit: Int) async throws -> [Contact] {
        lock.locked {
            contactRequests += 1
            return Array(people.prefix(limit))
        }
    }

    func mailboxDelta(cursor: String?) async throws -> MailboxDelta {
        lock.locked {
            requestedCursors.append(cursor)
            guard !deltas.isEmpty else {
                return MailboxDelta(
                    nextCursor: cursor ?? "end",
                    hasMore: false,
                    resetRequired: false,
                    upserts: [],
                    labels: [],
                    deletedThreadIds: []
                )
            }
            return deltas.removeFirst()
        }
    }

    func thread(id: String) async throws -> MailThread? {
        lock.locked {
            threadRequests.append(id)
            return threads[id]
        }
    }
}

final class ScriptedTriageSender: TriageSending, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var inputs: [TriageInput] = []
    var error: Error?

    init(error: Error? = nil) {
        self.error = error
    }

    func triage(_ input: TriageInput) async throws -> TriagePayload {
        let failure = lock.locked { () -> Error? in
            inputs.append(input)
            return error
        }
        if let failure {
            throw failure
        }
        return TriagePayload(
            threadIds: input.threadIds,
            action: input.action,
            appliedAt: GraphQLDateTime(Date()),
            undoToken: "undo:\(input.idempotencyKey)"
        )
    }
}

final class ScriptedOutboundSender: OutboundSending, MobileQueueSource, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var sent: [SendMessageInput] = []
    private(set) var scheduled: [ScheduleSendInput] = []
    private(set) var cancelled: [String] = []
    private(set) var retracted: [String] = []
    var rows: [OutboundQueueRow] = []
    var failure: Error?

    func sendMessage(_ input: SendMessageInput) async throws -> SendMessagePayload {
        if let failure { throw failure }
        lock.locked { sent.append(input) }
        return SendMessagePayload(
            row: MobileFixtures.queueRow(id: "queue-\(input.idempotencyKey)", state: .queued),
            deduplicated: false
        )
    }

    func scheduleSend(_ input: ScheduleSendInput) async throws -> SendMessagePayload {
        if let failure { throw failure }
        lock.locked { scheduled.append(input) }
        return SendMessagePayload(
            row: MobileFixtures.queueRow(
                id: "queue-\(input.idempotencyKey)",
                state: .scheduled,
                subject: input.subject,
                scheduledAt: input.scheduledAt
            ),
            deduplicated: false
        )
    }

    func cancelScheduledSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        if let failure { throw failure }
        lock.locked { cancelled.append(id) }
        return MobileFixtures.queueRow(id: id, state: .cancelled)
    }

    func retractSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        if let failure { throw failure }
        lock.locked { retracted.append(id) }
        return MobileFixtures.queueRow(id: id, state: .cancelled)
    }

    func outboundQueue() async throws -> [OutboundQueueRow] {
        if let failure { throw failure }
        return rows
    }
}

/// An uploader the tests script: it gives each file an id made from the
/// attachment's own, fails the ones it is told to, and notes whether two
/// uploads ever ran at once.
final class ScriptedAttachmentUploader: MobileAttachmentUploading, @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private var failures: [String: Error] = [:]
    private(set) var uploaded: [String] = []
    private(set) var mostAtOnce = 0

    /// The next upload of this attachment fails with `error`, once.
    func fail(_ id: String, with error: Error) {
        lock.locked { failures[id] = error }
    }

    func upload(_ attachment: ComposeAttachment) async throws -> MobileUploadedFile {
        lock.locked {
            running += 1
            mostAtOnce = max(mostAtOnce, running)
        }
        // Long enough for a second upload to overlap, were one started.
        try? await Task.sleep(nanoseconds: 5_000_000)
        let failure = lock.locked { () -> Error? in
            running -= 1
            if let error = failures.removeValue(forKey: attachment.id) {
                return error
            }
            uploaded.append(attachment.id)
            return nil
        }
        if let failure {
            throw failure
        }
        return MobileUploadedFile(
            id: "upload-\(attachment.id)",
            filename: attachment.filename,
            contentType: attachment.contentType,
            sizeBytes: attachment.sizeBytes,
            sha256: "sha"
        )
    }
}

/// A clock the test advances by hand. `sleep` parks the release task until the
/// test cancels it, so a retract window can be inspected without a release
/// racing the assertions.
final class ManualOutboundClock: OutboundClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(now: Date = MobileFixtures.base) {
        self.current = now
    }

    func now() async -> Date {
        lock.locked { current }
    }

    func sleep(until date: Date) async throws {
        try await Task.sleep(nanoseconds: 60 * 1_000_000_000)
    }

    func advance(_ interval: TimeInterval) {
        lock.locked { current = current.addingTimeInterval(interval) }
    }
}

/// Collects what an upload reports about how far it has got.
final class ManualProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [MobileUploadProgress] = []

    func note(_ progress: MobileUploadProgress) {
        lock.locked { seen.append(progress) }
    }

    var all: [MobileUploadProgress] {
        lock.locked { seen }
    }
}

/// The time of day for code that asks without waiting, moved by hand.
final class ManualNow: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ date: Date = MobileFixtures.base) {
        self.current = date
    }

    var date: Date {
        lock.locked { current }
    }

    func advance(_ interval: TimeInterval) {
        lock.locked { current = current.addingTimeInterval(interval) }
    }
}

struct StubError: Error, Equatable {}
