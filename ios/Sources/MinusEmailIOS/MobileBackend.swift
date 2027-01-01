import MinusEmailCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An image a message shows in place, and what kind of image it is.
public struct MobileInlineImage: Equatable, Sendable {
    public let data: Data
    public let type: String

    public init(data: Data, type: String) {
        self.data = data
        self.type = type
    }
}

/// Whatever does the mail work for the account: today an `minus-sync`
/// server, later the phone itself talking to the mail service. The mailbox,
/// the app model and the screens ask only this, so they do not know which
/// one answers. See `docs/architecture.md`.
public protocol MobileBackend: Sendable {
    /// What changed, one thread, search, contacts, older mail.
    var mail: MobileMailboxSource { get }
    /// Messages waiting to go; nil when there is no such list to read.
    var queue: MobileQueueSource? { get }
    var triage: TriageSending { get }
    var outbound: OutboundSending { get }
    /// Takes the files of a message being written; nil when it cannot.
    var uploader: MobileAttachmentUploading? { get }
    /// Nil when the account has no calendar to ask, or is signed out.
    var calendar: MobileCalendarSource? { get }
    /// Where this phone is registered for notifications; nil when nowhere.
    var push: PushSending? { get }
    /// Where drafts are kept besides this device, so another device has
    /// them too; nil when they are kept here alone.
    var drafts: DraftSyncing? { get }

    /// Who is signed in: the address, the addresses mail can be sent from,
    /// and whether the mail service wants the sign-in done again.
    func profile() async throws -> Viewer

    /// Where the account's own picture is; nil when there is none to give.
    func picture() async -> String?

    /// One attachment's content, in a temporary file the caller moves or
    /// removes. Throws `URLError(.fileDoesNotExist)` when the id is unknown.
    func downloadAttachment(id: String) async throws -> URL

    /// An image a message shows in place, by the id its HTML uses for it.
    func inlineImage(messageID: String, contentID: String) async throws -> MobileInlineImage

    /// How a message's own headers say its mailing can be left; nil when
    /// they do not say.
    func unsubscribe(messageID: String) async throws -> MailUnsubscribe?

    /// Erases what is kept for the account anywhere but on this device.
    /// Throws when it could not be done, and then nothing here is removed
    /// either.
    func deleteAccount() async throws
}

extension MobileBackend {
    /// Nobody to ask, unless the backend says otherwise.
    public func picture() async -> String? {
        nil
    }

    /// Kept on the device alone, unless the backend says otherwise.
    public var drafts: DraftSyncing? {
        nil
    }

    /// Nothing is kept anywhere else, unless the backend says otherwise.
    public func deleteAccount() async throws {}
}

/// The demo: fixtures instead of a network, and nothing to download.
public struct SampleMobileBackend: MobileBackend {
    private let account: MobileSampleMailbox.Account
    private let sender: SampleMobileOutboundSender

    public init(account: MobileSampleMailbox.Account = MobileSampleMailbox.personal) {
        self.account = account
        self.sender = SampleMobileOutboundSender(account: account)
    }

    public var mail: MobileMailboxSource { SampleMobileMailboxSource(account: account) }
    public var queue: MobileQueueSource? { sender }
    public var triage: TriageSending { SampleMobileTriageSender() }
    public var outbound: OutboundSending { sender }
    public var uploader: MobileAttachmentUploading? { SampleMobileAttachmentUploader() }
    public var calendar: MobileCalendarSource? { SampleMobileCalendarSource(account: account) }
    public var push: PushSending? { nil }

    public func profile() async throws -> Viewer {
        throw URLError(.resourceUnavailable)
    }

    public func downloadAttachment(id: String) async throws -> URL {
        throw URLError(.resourceUnavailable)
    }

    public func inlineImage(messageID: String, contentID: String) async throws -> MobileInlineImage {
        throw URLError(.resourceUnavailable)
    }

    public func unsubscribe(messageID: String) async throws -> MailUnsubscribe? {
        nil
    }
}
