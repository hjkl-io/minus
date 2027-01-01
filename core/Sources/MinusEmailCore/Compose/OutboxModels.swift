import Foundation

/// One thing a message being written carries: a file the device keeps until
/// the message is sent, or an attachment of a received message, which the
/// server sends on again by its own id.
public struct ComposeAttachment: Codable, Equatable, Sendable, Identifiable {
    /// Made on the device. A kept file is stored under this name.
    public let id: String
    public var filename: String
    public var contentType: String
    public var sizeBytes: Int
    /// The id of the received attachment being forwarded; nil for a file
    /// the device keeps.
    public var forwardedAttachmentId: String?
    /// The server's id for the uploaded file, which is good for one message;
    /// nil until the file is uploaded, and always for a forwarded one.
    public var uploadId: String?

    public init(
        id: String,
        filename: String,
        contentType: String,
        sizeBytes: Int,
        forwardedAttachmentId: String? = nil,
        uploadId: String? = nil
    ) {
        self.id = id
        self.filename = filename
        self.contentType = contentType
        self.sizeBytes = sizeBytes
        self.forwardedAttachmentId = forwardedAttachmentId
        self.uploadId = uploadId
    }

    public var isForwarded: Bool {
        forwardedAttachmentId != nil
    }
}

public struct ComposeDraft: Codable, Equatable, Sendable {
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var bodyText: String
    public var bodyHtml: String?
    public var inReplyToMessageId: String?
    public var sendAndArchive: Bool
    /// One of the account's send-as addresses; nil sends from the default.
    public var from: String?
    /// The files and forwarded attachments the message carries, in the order
    /// they were added.
    public var attachments: [ComposeAttachment]

    private enum CodingKeys: String, CodingKey {
        case to
        case cc
        case bcc
        case subject
        case bodyText
        case bodyHtml
        case inReplyToMessageId
        case sendAndArchive
        case from
        case attachments
    }

    public init(
        to: [String],
        cc: [String] = [],
        bcc: [String] = [],
        subject: String = "",
        bodyText: String = "",
        bodyHtml: String? = nil,
        inReplyToMessageId: String? = nil,
        sendAndArchive: Bool = true,
        from: String? = nil,
        attachments: [ComposeAttachment] = []
    ) {
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.bodyText = bodyText
        self.bodyHtml = bodyHtml
        self.inReplyToMessageId = inReplyToMessageId
        self.sendAndArchive = sendAndArchive
        self.from = from
        self.attachments = attachments
    }

    /// Outbox rows and drafts written before messages could carry files have
    /// no `attachments` key. They decode as messages with none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        to = try container.decode([String].self, forKey: .to)
        cc = try container.decode([String].self, forKey: .cc)
        bcc = try container.decode([String].self, forKey: .bcc)
        subject = try container.decode(String.self, forKey: .subject)
        bodyText = try container.decode(String.self, forKey: .bodyText)
        bodyHtml = try container.decodeIfPresent(String.self, forKey: .bodyHtml)
        inReplyToMessageId = try container.decodeIfPresent(String.self, forKey: .inReplyToMessageId)
        sendAndArchive = try container.decode(Bool.self, forKey: .sendAndArchive)
        from = try container.decodeIfPresent(String.self, forKey: .from)
        attachments = try container.decodeIfPresent([ComposeAttachment].self, forKey: .attachments) ?? []
    }

    public var isEmpty: Bool {
        to.isEmpty && cc.isEmpty && bcc.isEmpty && subject.isEmpty && bodyText.isEmpty
            && attachments.isEmpty
    }

    /// The uploaded files as the server is told of them; nil when the
    /// message has none, so such a message is sent as it always was.
    public var attachmentUploadIds: [String]? {
        let ids = attachments.compactMap { $0.isForwarded ? nil : $0.uploadId }
        return ids.isEmpty ? nil : ids
    }

    /// The received attachments the server is to send on; nil when the
    /// message forwards none.
    public var forwardAttachmentIds: [String]? {
        let ids = attachments.compactMap(\.forwardedAttachmentId)
        return ids.isEmpty ? nil : ids
    }
}

/// A client-side outbox row. `pendingRetract` is the 5s retract window; the
/// message has not been released to the server yet.
public struct OutboxRecord: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case pendingRetract
        case releasing
        case sent
        case scheduled
        case cancelled
        case failed
    }

    public let id: String
    public let draft: ComposeDraft
    public var state: State
    /// Retract deadline for `pendingRetract`; dispatch time for `scheduled`.
    public var releaseAt: Date?
    public let createdAt: Date
    public let idempotencyKey: String
    public var serverId: String?
    public var lastError: String?
    public var scheduledAt: Date?
    /// Seconds left in the retract window when the app suspended. The window
    /// pauses while the app is not running, so a relaunch restores the same
    /// amount of retract time instead of silently sending.
    public var pausedRemaining: TimeInterval?
    /// Number of release attempts made for a `send:` row. Optional so outbox
    /// payloads written before bounded retry existed still decode.
    public var releaseAttempts: Int?
    /// Next automatic release retry for a `send:` row. Nil when the row is
    /// waiting for an explicit `retry(id)`.
    public var nextRetryAt: Date?

    public init(
        id: String,
        draft: ComposeDraft,
        state: State,
        releaseAt: Date?,
        createdAt: Date,
        idempotencyKey: String,
        serverId: String? = nil,
        lastError: String? = nil,
        scheduledAt: Date? = nil,
        pausedRemaining: TimeInterval? = nil,
        releaseAttempts: Int? = nil,
        nextRetryAt: Date? = nil
    ) {
        self.id = id
        self.draft = draft
        self.state = state
        self.releaseAt = releaseAt
        self.createdAt = createdAt
        self.idempotencyKey = idempotencyKey
        self.serverId = serverId
        self.lastError = lastError
        self.scheduledAt = scheduledAt
        self.pausedRemaining = pausedRemaining
        self.releaseAttempts = releaseAttempts
        self.nextRetryAt = nextRetryAt
    }

    public var retractDeadline: Date? {
        state == .pendingRetract ? releaseAt : nil
    }
}

/// A message being written, kept on the device until it is sent or deleted.
/// It is not in the outbox and nothing about it reaches the server.
public struct SavedDraft: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case new
        case reply
        case replyAll
        case forward
    }

    public let id: String
    /// The message as it stands. For a reply written under its thread the
    /// body is only what was typed; the quoted mail is in `opening`.
    public var draft: ComposeDraft
    public var kind: Kind
    /// The thread a reply or a forward belongs to.
    public var threadId: String?
    /// The message of that thread being answered or forwarded.
    public var messageId: String?
    /// Written in the box under the thread instead of the composer.
    public var isInline: Bool
    /// The signature the app put in the body; empty when there is none.
    public var signature: String
    /// The message as the composer was first given it, before any signature:
    /// who it was to, its subject, and the quoted or forwarded mail as its
    /// body. What differs from this is what the writer changed.
    public var opening: ComposeDraft
    public var updatedAt: Date
    /// The mail service's own id for the draft, once it is kept there too.
    public var remoteId: String?
    /// The id the mail service gave the draft's message when it was last
    /// written there or read from there. The service gives a new one every
    /// time the draft is written, so a different one means it was changed
    /// somewhere else.
    public var remoteMessageId: String?

    public init(
        id: String,
        draft: ComposeDraft,
        kind: Kind,
        threadId: String? = nil,
        messageId: String? = nil,
        isInline: Bool = false,
        signature: String = "",
        opening: ComposeDraft,
        updatedAt: Date,
        remoteId: String? = nil,
        remoteMessageId: String? = nil
    ) {
        self.remoteId = remoteId
        self.remoteMessageId = remoteMessageId
        self.id = id
        self.draft = draft
        self.kind = kind
        self.threadId = threadId
        self.messageId = messageId
        self.isInline = isInline
        self.signature = signature
        self.opening = opening
        self.updatedAt = updatedAt
    }

    /// The quoted or forwarded mail the message began with.
    public var quote: String {
        opening.bodyText
    }
}

public enum ThreadLocation: String, Codable, Sendable, CaseIterable {
    case inbox
    case archived
    case trashed
}

public struct ThreadSnapshot: Equatable, Sendable {
    public let summary: ThreadSummary
    public let location: ThreadLocation
    public let snoozedUntil: Date?

    public init(summary: ThreadSummary, location: ThreadLocation, snoozedUntil: Date?) {
        self.summary = summary
        self.location = location
        self.snoozedUntil = snoozedUntil
    }
}
