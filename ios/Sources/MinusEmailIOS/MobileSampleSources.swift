import MinusEmailCore
import Foundation

/// The sample's calendar: the account's events, to look at. Nothing is
/// written anywhere, so it takes no changes.
public struct SampleMobileCalendarSource: MobileCalendarSource {
    private let account: MobileSampleMailbox.Account

    public init(account: MobileSampleMailbox.Account = MobileSampleMailbox.personal) {
        self.account = account
    }

    public func calendarEvents(from: Date, to: Date) async throws -> CalendarEvents {
        let events = MobileSampleMailbox.events(for: account).filter { event in
            guard let start = event.start.date, let end = event.end.date else { return false }
            return end > from && start < to
        }
        return CalendarEvents(
            hasAccess: true,
            canWrite: false,
            calendars: [EventCalendar(id: account.email, name: account.name, primary: true, canEdit: false)],
            events: events
        )
    }

    public func createCalendarEvent(_ input: CalendarEventInput) async throws -> CalendarEvent {
        throw URLError(.resourceUnavailable)
    }

    public func updateCalendarEvent(id: String, input: CalendarEventInput) async throws -> CalendarEvent {
        throw URLError(.resourceUnavailable)
    }

    public func deleteCalendarEvent(id: String) async throws {
        throw URLError(.resourceUnavailable)
    }

    public func respondToCalendarEvent(id: String, response: CalendarResponse) async throws -> CalendarEvent {
        throw URLError(.resourceUnavailable)
    }
}

/// A demo-mode mailbox source: one delta with the fixtures, then caught up.
public struct SampleMobileMailboxSource: MobileMailboxSource {
    private let account: MobileSampleMailbox.Account

    public init(account: MobileSampleMailbox.Account = MobileSampleMailbox.personal) {
        self.account = account
    }

    public func mailboxDelta(cursor: String?) async throws -> MailboxDelta {
        if cursor == MobileSampleMailbox.cursor {
            return MailboxDelta(
                nextCursor: MobileSampleMailbox.cursor,
                hasMore: false,
                resetRequired: false,
                upserts: [],
                labels: account.labels,
                deletedThreadIds: []
            )
        }
        return MailboxDelta(
            nextCursor: MobileSampleMailbox.cursor,
            hasMore: false,
            resetRequired: true,
            upserts: MobileSampleMailbox.summaries(for: account),
            labels: account.labels,
            deletedThreadIds: []
        )
    }

    public func thread(id: String) async throws -> MailThread? {
        MobileSampleMailbox.threads(for: account).first { $0.id == id }
    }

    /// Everyone in the sample mail but the sample account itself.
    public func contacts(limit: Int) async throws -> [Contact] {
        var seen: Set<String> = [account.email.lowercased()]
        var people: [Contact] = []
        let everyone = MobileSampleMailbox.threads(for: account).flatMap { $0.participants }
        for person in everyone where seen.insert(person.email.lowercased()).inserted {
            people.append(Contact(name: person.name, email: person.email))
        }
        return Array(people.prefix(limit))
    }
}

/// Demo-mode triage: confirms immediately with a synthetic undo token.
public struct SampleMobileTriageSender: TriageSending {
    public init() {}

    public func triage(_ input: TriageInput) async throws -> TriagePayload {
        TriagePayload(
            threadIds: input.threadIds,
            action: input.action,
            appliedAt: GraphQLDateTime(Date()),
            undoToken: "sample-undo:\(input.idempotencyKey)"
        )
    }
}

/// Demo-mode uploads: nothing leaves the phone, and every file is given an
/// id as if the server had taken it.
public struct SampleMobileAttachmentUploader: MobileAttachmentUploading {
    public init() {}

    public func upload(_ attachment: ComposeAttachment) async throws -> MobileUploadedFile {
        MobileUploadedFile(
            id: "sample-upload-\(attachment.id)",
            filename: attachment.filename,
            contentType: attachment.contentType,
            sizeBytes: attachment.sizeBytes,
            sha256: ""
        )
    }
}

/// Demo-mode send/schedule/cancel: marshals the server rows locally.
public struct SampleMobileOutboundSender: OutboundSending, MobileQueueSource {
    private let account: MobileSampleMailbox.Account

    public init(account: MobileSampleMailbox.Account = MobileSampleMailbox.personal) {
        self.account = account
    }

    public func sendMessage(_ input: SendMessageInput) async throws -> SendMessagePayload {
        SendMessagePayload(
            row: queueRow(
                id: "sample-queue-\(input.idempotencyKey)",
                subject: input.subject,
                to: input.to,
                state: .queued
            ),
            deduplicated: false
        )
    }

    public func scheduleSend(_ input: ScheduleSendInput) async throws -> SendMessagePayload {
        SendMessagePayload(
            row: queueRow(
                id: "sample-queue-\(input.idempotencyKey)",
                subject: input.subject,
                to: input.to,
                state: .scheduled,
                scheduledAt: input.scheduledAt
            ),
            deduplicated: false
        )
    }

    public func cancelScheduledSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        queueRow(id: id, subject: "(cancelled)", to: [], state: .cancelled)
    }

    public func retractSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        queueRow(id: id, subject: "(retracted)", to: [], state: .cancelled)
    }

    /// The message the sample has set to go out later.
    public func outboundQueue() async throws -> [OutboundQueueRow] {
        MobileSampleMailbox.scheduled(for: account, now: Date()).map { item in
            queueRow(
                id: item.id,
                subject: item.subject,
                to: item.to,
                state: .scheduled,
                scheduledAt: GraphQLDateTime(item.at)
            )
        }
    }

    private func queueRow(
        id: String,
        subject: String,
        to: [String],
        state: OutboundQueueState,
        scheduledAt: GraphQLDateTime? = nil
    ) -> OutboundQueueRow {
        let now = GraphQLDateTime(Date())
        return OutboundQueueRow(
            id: id,
            accountId: account.accountId,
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
            lastError: nil,
            needsAttention: false,
            createdAt: now,
            updatedAt: now,
            audit: []
        )
    }
}
