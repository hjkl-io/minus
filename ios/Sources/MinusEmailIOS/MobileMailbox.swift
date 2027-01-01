import MinusEmailCore
import Foundation

public struct MobileInboxSnapshot: Equatable, Sendable {
    public let threads: [ThreadSummary]
    public let labels: [MailLabel]
    public let unreadCount: Int
    /// The mail service has more to hand over than this refresh took.
    public let hasMore: Bool

    public init(threads: [ThreadSummary], labels: [MailLabel], unreadCount: Int, hasMore: Bool = false) {
        self.threads = threads
        self.labels = labels
        self.unreadCount = unreadCount
        self.hasMore = hasMore
    }
}

/// One list of threads, and which of them are in the inbox right now. Outside
/// the inbox a row can be either, and what a swipe does depends on it.
public struct MobileThreadListing: Equatable, Sendable {
    public let threads: [ThreadSummary]
    public let inboxIDs: Set<String>
    /// When each snoozed thread in the list comes back.
    public let snoozedUntil: [String: Date]

    public init(threads: [ThreadSummary], inboxIDs: Set<String>, snoozedUntil: [String: Date] = [:]) {
        self.threads = threads
        self.inboxIDs = inboxIDs
        self.snoozedUntil = snoozedUntil
    }
}

public enum MobileThreadSource: Equatable, Sendable {
    case cache
    case network
}

public struct MobileThreadOpen: Equatable, Sendable {
    public let thread: MailThread
    public let source: MobileThreadSource

    public init(thread: MailThread, source: MobileThreadSource) {
        self.thread = thread
        self.source = source
    }
}

/// The phone's view of the shared sync/cache core. Triage is optimistic (the
/// cache changes first, the server confirms), thread open is cache-first, and
/// scheduled/retract state is read from both the local outbox and the server
/// queue because the queue lives server-side. A message's files are uploaded
/// before it enters the outbox, so the outbox only ever holds messages the
/// server can send as they are.
public actor MobileMailbox {
    public static let inboxLimit = 400
    public static let pageLimit = 5
    static let labelsKey = "mailboxLabels"
    static let contactsKey = "contacts"
    static let contactsReadAtKey = "contactsReadAt"
    public static let contactsLimit = 500
    /// How long a list of contacts is used before the server is asked again.
    public static let contactsLifetime: TimeInterval = 24 * 60 * 60
    /// How long an upload that went into no message is used again. The
    /// server deletes one after a day.
    public static let uploadLifetime: TimeInterval = 12 * 60 * 60

    /// A file the server has taken that is not part of a message yet.
    struct KeptUpload {
        let id: String
        let at: Date
    }

    let store: LocalStore
    let source: MobileMailboxSource
    let queueSource: MobileQueueSource?
    let triage: OptimisticTriageController
    let outbound: OutboundController
    let uploader: MobileAttachmentUploading?
    let recorder: LatencyRecorder
    let clock: @Sendable () -> Date
    /// Whether snoozes are kept by this phone alone, as they are when it
    /// does the mail work itself: nothing that arrives says anything about
    /// them, and the phone brings a thread back when its time comes.
    let ownsSnoozes: Bool
    /// Whether what arrives is a mail service's own word on where each
    /// thread is: a thread without the inbox's label is then archived, even
    /// one with no label at all. Sample mail has no such labels.
    let filesByLabels: Bool
    /// Uploads whose message did not get as far as the outbox, by the
    /// attachment's id, so the next try does not send the file again.
    var keptUploads: [String: KeptUpload] = [:]
    /// The latest run of uploads. Each waits for the one before: the server
    /// is given one file at a time.
    var uploadTurn: Task<Void, Never>?

    public init(
        store: LocalStore,
        source: MobileMailboxSource,
        queueSource: MobileQueueSource? = nil,
        triage: OptimisticTriageController,
        outbound: OutboundController,
        uploader: MobileAttachmentUploading? = nil,
        recorder: LatencyRecorder = LatencyRecorder(),
        clock: @escaping @Sendable () -> Date = { Date() },
        ownsSnoozes: Bool = false,
        filesByLabels: Bool = false
    ) {
        self.store = store
        self.source = source
        self.queueSource = queueSource
        self.triage = triage
        self.outbound = outbound
        self.uploader = uploader
        self.recorder = recorder
        self.clock = clock
        self.ownsSnoozes = ownsSnoozes
        self.filesByLabels = filesByLabels
    }

    // MARK: - Lifecycle

    /// Restores any retract window that was paused by a clean background, and
    /// re-arms scheduled rows. Safe to call more than once.
    public func resume() async {
        await outbound.resume()
    }

    /// Pauses the retract window with its remaining time instead of letting a
    /// backgrounded phone release a message silently.
    public func suspend() async {
        await outbound.suspend()
    }

    public func events() async -> AsyncStream<OutboundEvent> {
        await outbound.events()
    }

    public func latencyReport() async -> [LatencyReportLine] {
        await recorder.report()
    }

    // MARK: - Helpers

    func mergeLabels(_ existing: [MailLabel], _ new: [MailLabel]) -> [MailLabel] {
        var byId = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        for label in new {
            byId[label.id] = label
        }
        return byId.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

public enum MobileMailboxError: Error, Equatable, Sendable, CustomStringConvertible {
    case threadNotFound(String)
    case missingServerID

    public var description: String {
        switch self {
        case .threadNotFound(let id): return "Thread \(id) is not available."
        case .missingServerID: return "This send has no server row yet."
        }
    }
}
