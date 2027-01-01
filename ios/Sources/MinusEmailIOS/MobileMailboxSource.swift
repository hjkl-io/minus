import MinusEmailCore
import Foundation

/// The network surface the app needs. Keeping it a protocol lets the
/// shared core stay the only thing that knows GraphQL, and lets the tests run
/// the whole list/triage/outbox flow without a server.
public protocol MobileMailboxSource: Sendable {
    func mailboxDelta(cursor: String?) async throws -> MailboxDelta
    func thread(id: String) async throws -> MailThread?
    /// Search the whole mailbox on the server, beyond what the phone holds.
    func search(query: String, limit: Int) async throws -> [ThreadSummary]
    /// The people the account has exchanged mail with, best first.
    func contacts(limit: Int) async throws -> [Contact]
    /// One page of a list as the mail service holds it, older than `before`,
    /// for going further back than the phone does. `cursor` carries on from
    /// the page before.
    func olderThreads(in view: MobileMailboxView, before: Date?, cursor: String?, limit: Int) async throws -> MobileThreadPage
}

/// Threads from the server and where to ask for the ones after them.
public struct MobileThreadPage: Equatable, Sendable {
    public let threads: [ThreadSummary]
    public let nextCursor: String?

    public init(threads: [ThreadSummary], nextCursor: String?) {
        self.threads = threads
        self.nextCursor = nextCursor
    }
}

public extension MobileMailboxSource {
    /// Sources without a server (sample data, tests) find nothing more.
    func search(query: String, limit: Int) async throws -> [ThreadSummary] {
        []
    }

    /// Sources without a server have nothing further back.
    func olderThreads(in view: MobileMailboxView, before: Date?, cursor: String?, limit: Int) async throws -> MobileThreadPage {
        MobileThreadPage(threads: [], nextCursor: nil)
    }

    /// Sources without a server know nobody unless they say so.
    func contacts(limit: Int) async throws -> [Contact] {
        []
    }
}

public protocol MobileQueueSource: Sendable {
    func outboundQueue() async throws -> [OutboundQueueRow]
    func cancelScheduledSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow
    func retractSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow
    /// Sends what was scheduled for a time that has come, when the queue is
    /// one only the app can move along, and returns the rows that changed.
    func sendDue() async throws -> [OutboundQueueRow]
}

public extension MobileQueueSource {
    /// A server sends on time by itself; there is nothing to move along.
    func sendDue() async throws -> [OutboundQueueRow] {
        []
    }
}

/// A list as the server is asked for it. The server passes the text to
/// Gmail's search, so this is the one place on the phone that writes it.
enum ServerMailSearch {
    /// What to ask for when a list should go further back than the phone
    /// holds: a search, or a label. Nil for a list Gmail does not keep.
    static func list(_ view: MobileMailboxView) -> (query: String, labelId: String?)? {
        switch view {
        case .inbox: return ("in:inbox", nil)
        case .starred: return ("is:starred", nil)
        case .sent: return ("in:sent", nil)
        case .allMail: return ("-in:spam -in:trash", nil)
        case .spam: return ("in:spam", nil)
        case .trash: return ("in:trash", nil)
        case .label(let id, _): return ("", id)
        case .snoozed: return nil
        }
    }

    /// Gmail takes a time in seconds for `before:`; the second after the
    /// oldest thread on the phone, so one sent in that second is not missed.
    static func older(in view: MobileMailboxView, before: Date?) -> (query: String, labelId: String?)? {
        guard let list = list(view) else { return nil }
        guard let before else { return list }
        let seconds = Int(before.timeIntervalSince1970.rounded(.down)) + 1
        let query = [list.query, "before:\(seconds)"].filter { !$0.isEmpty }.joined(separator: " ")
        return (query, list.labelId)
    }
}

extension GraphQLClient: MobileMailboxSource {
    public func mailboxDelta(cursor: String?) async throws -> MailboxDelta {
        try await execute(MailboxDeltaQuery.self, variables: .init(cursor: cursor)).mailboxDelta
    }

    public func thread(id: String) async throws -> MailThread? {
        try await execute(ThreadQuery.self, variables: .init(id: id)).thread
    }

    public func search(query: String, limit: Int) async throws -> [ThreadSummary] {
        try await execute(
            SearchQuery.self,
            variables: .init(query: query, limit: limit)
        ).search.threads
    }

    public func contacts(limit: Int) async throws -> [Contact] {
        try await execute(ContactsQuery.self, variables: .init(limit: limit)).contacts
    }

    public func olderThreads(in view: MobileMailboxView, before: Date?, cursor: String?, limit: Int) async throws -> MobileThreadPage {
        guard let ask = ServerMailSearch.older(in: view, before: before) else {
            return MobileThreadPage(threads: [], nextCursor: nil)
        }
        let found = try await execute(
            SearchQuery.self,
            variables: .init(query: ask.query, limit: limit, cursor: cursor, labelId: ask.labelId)
        ).search
        return MobileThreadPage(threads: found.threads, nextCursor: found.nextCursor)
    }
}

extension GraphQLClient: MobileQueueSource {
    public func outboundQueue() async throws -> [OutboundQueueRow] {
        try await execute(
            OutboundQueueQuery.self,
            variables: .init(
                states: [.held, .queued, .scheduled, .failed],
                limit: 100
            )
        ).outboundQueue
    }

    public func retractSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        try await execute(
            RetractSendMutation.self,
            variables: .init(id: id, idempotencyKey: idempotencyKey)
        ).retractSend
    }
}
