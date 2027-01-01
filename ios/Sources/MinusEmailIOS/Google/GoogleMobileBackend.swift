import MinusEmailCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The phone does the mail work itself: it asks Gmail and Google Calendar
/// with the account's own sign-in, and no server takes part. Mail is kept in
/// the phone's store and nowhere else. See `docs/architecture.md`.
///
/// Sending needs somewhere to keep a message's files and the messages
/// scheduled for later: `outbox`, with `outgoingFile` saying where the app
/// keeps the file of an attachment being written. Without them nothing can
/// be sent. News of new mail comes through `relay`, when the build names
/// one: see `RelayPush`.
public struct GoogleMobileBackend: MobileBackend {
    private let tokens: GoogleTokenSource
    private let send: GoogleHTTPSend
    private let gmail: GmailAPI
    private let outbox: PhoneOutbox?
    private let outgoingFile: (@Sendable (ComposeAttachment) -> URL)?
    private let relay: URL?

    /// `account` names whose Gmail this is, so every backend made for it
    /// counts what it asks in the same place.
    public init(
        account: String,
        tokens: GoogleTokenSource,
        send: @escaping GoogleHTTPSend,
        outbox: PhoneOutbox? = nil,
        outgoingFile: (@Sendable (ComposeAttachment) -> URL)? = nil,
        relay: URL? = nil
    ) {
        self.relay = relay
        self.tokens = tokens
        self.send = send
        self.gmail = GmailAPI(tokens: tokens, send: send, allowance: GmailAllowance.of(account: account))
        self.outbox = outbox
        self.outgoingFile = outgoingFile
    }

    public var mail: MobileMailboxSource { GmailSource(gmail: gmail) }
    public var triage: TriageSending { GmailTriage(gmail: gmail) }

    /// The phone's own list of messages scheduled for later.
    public var queue: MobileQueueSource? {
        outbox.map { GmailOutbound(gmail: gmail, outbox: $0) }
    }

    public var outbound: OutboundSending {
        if let outbox {
            return GmailOutbound(gmail: gmail, outbox: outbox)
        }
        return NoOutbound()
    }

    public var uploader: MobileAttachmentUploading? {
        guard let outbox, let outgoingFile else { return nil }
        return PhoneAttachmentUploader(outbox: outbox, file: outgoingFile)
    }

    public var calendar: MobileCalendarSource? { GoogleCalendarSource(tokens: tokens, send: send) }
    /// The relay tells this device when the mailbox has news; Gmail is
    /// asked to announce that news where the relay hears it.
    public var push: PushSending? {
        guard let relay else { return nil }
        return RelayPush(
            relay: relay,
            idToken: { [tokens] in try await tokens.idToken() },
            watch: { [gmail] topic in
                _ = try await gmail.call(
                    "POST",
                    "/watch",
                    body: ["topicName": topic, "labelIds": ["INBOX"]]
                )
            },
            send: send
        )
    }

    /// Gmail's own drafts, asked for from this device.
    public var drafts: DraftSyncing? { GmailDrafts(gmail: gmail) }

    /// The picture the account has at Google. A sign-in made before the
    /// profile was asked for may be told it all the same; when it is not,
    /// there is none until the account signs in again.
    public func picture() async -> String? {
        guard let token = try? await tokens.accessToken(),
              let answer = try? await GoogleAPI(send: send).call(
                  "GET",
                  "https://www.googleapis.com/oauth2/v3/userinfo",
                  token: token
              )
        else { return nil }
        return MobileAccountLook.picture(fromUserInfo: answer)
    }

    /// Who is signed in, from Gmail. When Google no longer accepts the
    /// sign-in this still answers, from what the phone kept, and says so.
    public func profile() async throws -> Viewer {
        let kept = await tokens.grant()?.email ?? ""
        do {
            let profile = try await gmail.get("/profile")
            let email = GoogleJSON.text(profile, "emailAddress") ?? kept
            // Mail is read without these; only the sender choice needs them.
            let aliases = (try? await gmail.get("/settings/sendAs")).map(GmailMapping.sendAs) ?? []
            return Viewer(
                accountId: email.lowercased(),
                email: email,
                provider: "gmail",
                syncCursor: "",
                sendAs: aliases,
                needsReconnect: false
            )
        } catch GoogleSignInError.refused {
            return Viewer(
                accountId: kept.lowercased(),
                email: kept,
                provider: "gmail",
                syncCursor: "",
                sendAs: [],
                needsReconnect: true
            )
        }
    }

    public func downloadAttachment(id: String) async throws -> URL {
        guard let place = GmailMapping.split(attachmentID: id),
              let message = try await gmail.message(place.messageID),
              let part = GmailMapping.part(message, partID: place.partID),
              let spot = GmailMapping.content(part),
              let data = try await gmail.content(spot, messageID: place.messageID)
        else { throw URLError(.fileDoesNotExist) }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("minus-\(UUID().uuidString)")
        try data.write(to: file)
        return file
    }

    public func inlineImage(messageID: String, contentID: String) async throws -> MobileInlineImage {
        guard let message = try await gmail.message(messageID),
              let image = GmailMapping.inlineImage(message, contentID: contentID),
              let data = try await gmail.content(image.content, messageID: messageID)
        else { throw URLError(.fileDoesNotExist) }
        return MobileInlineImage(data: data, type: image.type)
    }

    public func unsubscribe(messageID: String) async throws -> MailUnsubscribe? {
        guard let message = try await gmail.find(
            "/messages/\(GoogleJSON.encoded(messageID))?format=metadata"
                + "&metadataHeaders=List-Unsubscribe&metadataHeaders=List-Unsubscribe-Post"
        ) else { return nil }
        let payload = message["payload"] as? [String: Any]
        return MailUnsubscribe(
            listUnsubscribe: GmailMapping.header(payload, "List-Unsubscribe"),
            listUnsubscribePost: GmailMapping.header(payload, "List-Unsubscribe-Post")
        )
    }
}

/// A backend with nowhere to keep messages on their way cannot send.
struct NoOutbound: OutboundSending {
    func sendMessage(_ input: SendMessageInput) async throws -> SendMessagePayload {
        throw PhoneMailError.noSending
    }

    func scheduleSend(_ input: ScheduleSendInput) async throws -> SendMessagePayload {
        throw PhoneMailError.noSending
    }

    func cancelScheduledSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        throw PhoneMailError.noSending
    }
}
