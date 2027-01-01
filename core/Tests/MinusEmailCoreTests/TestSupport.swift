import Foundation
@testable import MinusEmailCore

enum Fixtures {
    static let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    static func date(_ offset: TimeInterval = 0) -> GraphQLDateTime {
        GraphQLDateTime(baseDate.addingTimeInterval(offset))
    }

    static func participant(name: String? = "Ada Lovelace", email: String = "ada@example.com") -> Participant {
        Participant(name: name, email: email)
    }

    static func label(
        id: String = "label-inbox",
        name: String = "Inbox",
        kind: LabelKind = .system,
        unreadCount: Int = 0
    ) -> MailLabel {
        MailLabel(id: id, name: name, kind: kind, color: nil, unreadCount: unreadCount)
    }

    static func summary(
        id: String,
        subject: String = "Quarterly budget",
        snippet: String = "The numbers are attached",
        participants: [Participant]? = nil,
        lastMessageAt: GraphQLDateTime? = nil,
        unread: Bool = true,
        starred: Bool = false,
        labels: [MailLabel] = [],
        messageCount: Int = 1,
        hasAttachments: Bool = false,
        snoozedUntil: GraphQLDateTime? = nil
    ) -> ThreadSummary {
        ThreadSummary(
            id: id,
            subject: subject,
            snippet: snippet,
            participants: participants ?? [participant()],
            lastMessageAt: lastMessageAt ?? date(),
            unread: unread,
            starred: starred,
            labels: labels,
            messageCount: messageCount,
            hasAttachments: hasAttachments,
            snoozedUntil: snoozedUntil
        )
    }

    static func message(
        id: String = "message-1",
        threadId: String = "thread-1",
        bodyText: String? = "Hello from the fixture",
        receivedAt: GraphQLDateTime? = nil,
        unread: Bool = true
    ) -> MailMessage {
        MailMessage(
            id: id,
            threadId: threadId,
            from: participant(),
            to: [participant(name: nil, email: "noor@example.com")],
            cc: [],
            subject: "Subject",
            snippet: "Snippet",
            bodyText: bodyText,
            bodyHtml: nil,
            bodySha256: nil,
            receivedAt: receivedAt ?? date(),
            unread: unread,
            hasAttachments: false,
            attachments: []
        )
    }

    static func thread(
        id: String = "thread-1",
        subject: String = "Quarterly budget",
        messages: [MailMessage] = [message()],
        unread: Bool = true
    ) -> MinusEmailCore.MailThread {
        MinusEmailCore.MailThread(
            id: id,
            subject: subject,
            participants: [participant()],
            labels: [],
            lastMessageAt: messages.last?.receivedAt ?? date(),
            unread: unread,
            starred: false,
            messages: messages
        )
    }

    static func outboundRow(
        id: String,
        state: OutboundQueueState = .queued,
        scheduledAt: Date? = nil
    ) -> OutboundQueueRow {
        OutboundQueueRow(
            id: id,
            accountId: "account-1",
            state: state,
            idempotencyKey: "server-key",
            clientIdempotencyKey: nil,
            to: ["ada@example.com"],
            cc: [],
            bcc: [],
            subject: "Subject",
            bodySha256: nil,
            inReplyToMessageId: nil,
            sendAndArchive: true,
            scheduledAt: scheduledAt.map(GraphQLDateTime.init),
            holdUntil: nil,
            retractUntil: nil,
            attempts: 0,
            leaseOwner: nil,
            leaseExpiresAt: nil,
            providerMessageId: nil,
            lastError: nil,
            needsAttention: false,
            createdAt: date(),
            updatedAt: date(),
            audit: []
        )
    }

    static func triagePayload(
        threadIds: [String],
        action: TriageAction
    ) -> TriagePayload {
        TriagePayload(
            threadIds: threadIds,
            action: action,
            appliedAt: date(),
            undoToken: "undo-token"
        )
    }
}

actor FakeTriageSender: TriageSending {
    private(set) var inputs: [TriageInput] = []
    var error: Error?

    func setError(_ error: Error?) {
        self.error = error
    }

    func triage(_ input: TriageInput) async throws -> TriagePayload {
        inputs.append(input)
        if let error { throw error }
        return Fixtures.triagePayload(threadIds: input.threadIds, action: input.action)
    }
}

actor FakeOutboundSender: OutboundSending {
    private(set) var sent: [SendMessageInput] = []
    private(set) var scheduled: [ScheduleSendInput] = []
    private(set) var cancelled: [(String, String)] = []
    var sendError: Error?
    var scheduleError: Error?

    func setSendError(_ error: Error?) { sendError = error }
    func setScheduleError(_ error: Error?) { scheduleError = error }

    func sendMessage(_ input: SendMessageInput) async throws -> SendMessagePayload {
        sent.append(input)
        if let sendError { throw sendError }
        return SendMessagePayload(
            row: Fixtures.outboundRow(id: "server-send-\(sent.count)", state: .queued),
            deduplicated: false
        )
    }

    func scheduleSend(_ input: ScheduleSendInput) async throws -> SendMessagePayload {
        scheduled.append(input)
        if let scheduleError { throw scheduleError }
        return SendMessagePayload(
            row: Fixtures.outboundRow(
                id: "server-schedule-\(scheduled.count)",
                state: .scheduled,
                scheduledAt: input.scheduledAt.date
            ),
            deduplicated: false
        )
    }

    func cancelScheduledSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        cancelled.append((id, idempotencyKey))
        return Fixtures.outboundRow(id: id, state: .cancelled)
    }
}

actor TestClock: OutboundClock {
    private var current: Date
    private var waiters: [(id: UUID, date: Date, continuation: CheckedContinuation<Void, Never>)] = []

    init(_ current: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = current
    }

    func now() async -> Date {
        current
    }

    func sleep(until date: Date) async throws {
        if date <= current { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if date <= current {
                continuation.resume()
            } else {
                waiters.append((UUID(), date, continuation))
            }
        }
    }

    func advance(by interval: TimeInterval) {
        current = current.addingTimeInterval(interval)
        let due = waiters.filter { $0.date <= current }
        waiters.removeAll { $0.date <= current }
        for waiter in due {
            waiter.continuation.resume()
        }
    }
}

struct TestTimeout: Error {}

func waitUntil(
    timeout: TimeInterval = 2,
    _ condition: @Sendable () async -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
    throw TestTimeout()
}

struct StubTransport: GraphQLTransport {
    let response: Data
    let error: Error?

    init(response: String, error: Error? = nil) {
        self.response = Data(response.utf8)
        self.error = error
    }

    func send(_ request: GraphQLTransportRequest) async throws -> Data {
        if let error { throw error }
        return response
    }
}

actor RecordingTransport: GraphQLTransport {
    private(set) var requests: [GraphQLTransportRequest] = []
    let response: Data
    let error: Error?

    init(response: String, error: Error? = nil) {
        self.response = Data(response.utf8)
        self.error = error
    }

    func send(_ request: GraphQLTransportRequest) async throws -> Data {
        requests.append(request)
        if let error { throw error }
        return response
    }
}
