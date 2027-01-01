import MinusEmailCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sending through Gmail from the phone itself, and the phone's own list of
/// messages scheduled for later. The outbox above still holds a message for
/// its retract window before it asks this to send.
public struct GmailOutbound: OutboundSending, MobileQueueSource {
    /// Tries after which a scheduled message is given up on.
    static let scheduledAttempts = 3
    /// How many of the newest sent messages are looked through for a send
    /// whose answer was lost.
    static let sentScan = 25

    let gmail: GmailAPI
    let outbox: PhoneOutbox
    let now: @Sendable () -> Date

    init(gmail: GmailAPI, outbox: PhoneOutbox, now: @escaping @Sendable () -> Date = { Date() }) {
        self.gmail = gmail
        self.outbox = outbox
        self.now = now
    }

    /// What a message to send now and one to send later have in common.
    struct Letter: Equatable {
        var accountId: String
        var to: [String]
        var cc: [String]
        var bcc: [String]
        var subject: String
        var text: String
        var html: String?
        var inReplyToMessageId: String?
        var sendAndArchive: Bool
        var idempotencyKey: String
        var clientIdempotencyKey: String?
        var from: String?
        var attachmentIds: [String]
        var forwardAttachmentIds: [String]

        init(_ input: SendMessageInput) {
            accountId = input.accountId
            to = input.to
            cc = input.cc
            bcc = input.bcc
            subject = input.subject
            text = input.body.text
            html = input.body.html
            inReplyToMessageId = input.inReplyToMessageId
            sendAndArchive = input.sendAndArchive
            idempotencyKey = input.idempotencyKey
            clientIdempotencyKey = input.clientIdempotencyKey
            from = input.from
            attachmentIds = input.attachmentIds ?? []
            forwardAttachmentIds = input.forwardAttachmentIds ?? []
        }

        init(_ input: ScheduleSendInput) {
            accountId = input.accountId
            to = input.to
            cc = input.cc
            bcc = input.bcc
            subject = input.subject
            text = input.body.text
            html = input.body.html
            inReplyToMessageId = input.inReplyToMessageId
            sendAndArchive = input.sendAndArchive
            idempotencyKey = input.idempotencyKey
            clientIdempotencyKey = input.clientIdempotencyKey
            from = input.from
            attachmentIds = input.attachmentIds ?? []
            forwardAttachmentIds = input.forwardAttachmentIds ?? []
        }
    }

    // MARK: - Sending now

    public func sendMessage(_ input: SendMessageInput) async throws -> SendMessagePayload {
        let letter = Letter(input)
        let sent = try await deliver(letter)
        let at = now()
        return SendMessagePayload(
            row: Self.row(
                id: sent.id,
                letter: letter,
                state: .sent,
                scheduledAt: nil,
                attempts: 1,
                providerMessageId: sent.id,
                lastError: nil,
                createdAt: at,
                updatedAt: at
            ),
            deduplicated: sent.known
        )
    }

    /// The id a message carries so a second try can find the first. It is
    /// made from the send's own key, which does not change between tries.
    static func messageID(for idempotencyKey: String) -> String {
        let plain = idempotencyKey.unicodeScalars.map { scalar -> String in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : "-"
        }.joined()
        return "minus-\(plain.lowercased())@minus.invalid"
    }

    /// Sends one message through Gmail and returns Gmail's id for it.
    /// `known` is true when an earlier try had already sent it.
    func deliver(_ letter: Letter) async throws -> (id: String, known: Bool) {
        let stable = Self.messageID(for: letter.idempotencyKey)
        // An earlier try may have reached Gmail before its answer was lost.
        if await outbox.noteAttempt(letter.idempotencyKey),
           let found = try await alreadySent(stable) {
            await outbox.removeUploads(letter.attachmentIds)
            return (found, true)
        }

        var mail = OutgoingMail(
            from: nil,
            to: letter.to,
            cc: letter.cc,
            bcc: letter.bcc,
            subject: letter.subject,
            text: letter.text,
            html: letter.html,
            messageID: stable,
            inReplyTo: nil,
            references: nil,
            date: now()
        )
        if let from = letter.from, !from.isEmpty {
            mail.from = try await fromHeader(from)
        }

        var threadID: String?
        if let answered = letter.inReplyToMessageId, !answered.isEmpty,
           let original = try await gmail.find(
               "/messages/\(GoogleJSON.encoded(answered))?format=metadata"
                   + "&metadataHeaders=Message-ID&metadataHeaders=References"
           ) {
            threadID = GoogleJSON.text(original, "threadId")
            let top = GmailMapping.payload(original)
            mail.inReplyTo = GmailMapping.header(top, "Message-ID")
            mail.references = GmailMapping.header(top, "References")
        }

        var files: [GmailMIME.File] = []
        for id in letter.attachmentIds {
            guard let kept = await outbox.upload(id) else {
                throw PhoneMailError("An attachment is no longer on this phone. Remove it and attach it again.")
            }
            files.append(
                GmailMIME.File(filename: kept.upload.filename, contentType: kept.upload.contentType, data: kept.data)
            )
        }
        for id in letter.forwardAttachmentIds {
            files.append(try await forwarded(id))
        }

        let boundary = "minus-\(UUID().uuidString.lowercased())"
        let answer: [String: Any]
        await gmail.allowance.note(GmailCost.send)
        if files.isEmpty {
            var body: [String: Any] = ["raw": GmailMIME.raw(GmailMIME.message(mail, boundary: boundary))]
            if let threadID {
                body["threadId"] = threadID
            }
            // Asked once: a second request could send the message twice.
            answer = try await gmail.call(
                "POST", "/messages/send", body: body, once: true, patience: .alreadyShown
            )
        } else {
            let mime = GmailMIME.message(
                mail,
                files: files,
                boundary: boundary,
                mixedBoundary: "minus-mixed-\(UUID().uuidString.lowercased())"
            )
            answer = try await gmail.sendWhole(mime)
        }
        let id = GoogleJSON.text(answer, "id") ?? stable
        await outbox.removeUploads(letter.attachmentIds)

        if letter.sendAndArchive, let thread = threadID ?? GoogleJSON.text(answer, "threadId") {
            // The message is sent either way; the thread can be archived by hand.
            let change: [String: Any] = ["addLabelIds": [String](), "removeLabelIds": ["INBOX"]]
            _ = try? await gmail.call("POST", "/threads/\(GoogleJSON.encoded(thread))/modify", body: change)
        }
        return (id, false)
    }

    /// Gmail's id for a message an earlier try sent, if one did. Gmail
    /// gives a sent message its own Message-ID, so after asking for ours
    /// the newest sent mail is looked through for the header that keeps it.
    private func alreadySent(_ stable: String) async throws -> String? {
        let direct = try await gmail.get(
            "/messages" + GmailAPI.query([("q", "rfc822msgid:\(stable)"), ("maxResults", "1")])
        )
        if let id = GoogleJSON.objects(direct, "messages").first.flatMap({ GoogleJSON.text($0, "id") }) {
            return id
        }
        let since = Int(now().timeIntervalSince1970) - 86_400
        let recent = try await gmail.get(
            "/messages" + GmailAPI.query([("q", "in:sent after:\(since)"), ("maxResults", String(Self.sentScan))])
        )
        for listed in GoogleJSON.objects(recent, "messages") {
            guard let id = GoogleJSON.text(listed, "id"),
                  let message = try await gmail.find(
                      "/messages/\(GoogleJSON.encoded(id))?format=metadata&metadataHeaders=X-Minus-Message-ID"
                  ),
                  let stamp = GmailMapping.header(GmailMapping.payload(message), "X-Minus-Message-ID")
            else { continue }
            if stamp.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) == stable {
                return id
            }
        }
        return nil
    }

    /// The `From` header for one of the account's addresses, with the name
    /// Gmail has for it. Gmail only sends from an address it has verified.
    private func fromHeader(_ email: String) async throws -> String {
        let known = GmailMapping.sendAs(try await gmail.get("/settings/sendAs"))
        guard let address = known.first(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame }) else {
            throw PhoneMailError("Gmail does not let this account send from \(email).")
        }
        return GmailMIME.fromHeader(name: address.name, email: address.email)
    }

    /// A file of a received message, to send on with a forward.
    private func forwarded(_ attachmentID: String) async throws -> GmailMIME.File {
        guard let place = GmailMapping.split(attachmentID: attachmentID),
              let message = try await gmail.message(place.messageID),
              let part = GmailMapping.part(message, partID: place.partID),
              let spot = GmailMapping.content(part),
              let data = try await gmail.content(spot, messageID: place.messageID)
        else {
            throw PhoneMailError("A file of the forwarded message could not be read from Gmail.")
        }
        return GmailMIME.File(
            filename: (part["filename"] as? String) ?? "attachment",
            contentType: (part["mimeType"] as? String) ?? "application/octet-stream",
            data: data
        )
    }

    // MARK: - Sending later

    public func scheduleSend(_ input: ScheduleSendInput) async throws -> SendMessagePayload {
        let kept = try await outbox.schedule(input, now: now())
        return SendMessagePayload(row: Self.row(kept.entry), deduplicated: kept.known)
    }

    public func cancelScheduledSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        guard var entry = await outbox.entry(id) else {
            throw PhoneMailError("That message is no longer waiting to be sent.")
        }
        entry.state = .cancelled
        entry.updatedAt = now()
        try await outbox.update(entry)
        await outbox.removeUploads(entry.input.attachmentIds ?? [])
        return Self.row(entry)
    }

    public func outboundQueue() async throws -> [OutboundQueueRow] {
        await outbox.entries().map { Self.row($0) }
    }

    public func retractSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        // The retract window is the phone's own; Gmail never has a message
        // that can still be taken back.
        throw PhoneMailError("That message has already been sent.")
    }

    /// Sends every scheduled message whose time has come. One that cannot
    /// be sent waits for the next call, until it has failed for good.
    public func sendDue() async throws -> [OutboundQueueRow] {
        let current = now()
        await outbox.sweepUploads(now: current)
        var changed: [OutboundQueueRow] = []
        for entry in await outbox.entries() where entry.state == .scheduled {
            guard let at = entry.input.scheduledAt.date, at <= current else { continue }
            var next = entry
            next.attempts += 1
            next.updatedAt = current
            do {
                _ = try await deliver(Letter(entry.input))
                next.state = .sent
                next.lastError = nil
            } catch {
                next.lastError = Self.note(for: error)
                if Self.isFinal(error) || next.attempts >= Self.scheduledAttempts {
                    next.state = .failed
                }
            }
            try await outbox.update(next)
            if next.state != .scheduled {
                changed.append(Self.row(next))
            }
        }
        return changed
    }

    /// Whether trying again could not help: the message itself is refused.
    static func isFinal(_ error: Error) -> Bool {
        if error is PhoneMailError {
            return true
        }
        if let refused = error as? GoogleAPIError {
            return (400..<500).contains(refused.status) && refused.status != 401 && !GmailAPI.isBusy(refused)
        }
        return false
    }

    static func note(for error: Error) -> String {
        if let unbuilt = error as? PhoneMailError {
            return unbuilt.message
        }
        if let refused = error as? GoogleAPIError {
            return "Gmail said: \(String(refused.message.prefix(160)))"
        }
        return "The message could not be sent. It will be tried again."
    }

    // MARK: - Rows

    static func row(_ entry: PhoneOutbox.Entry) -> OutboundQueueRow {
        row(
            id: entry.id,
            letter: Letter(entry.input),
            state: entry.state,
            scheduledAt: entry.input.scheduledAt,
            attempts: entry.attempts,
            providerMessageId: nil,
            lastError: entry.lastError,
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt
        )
    }

    static func row(
        id: String,
        letter: Letter,
        state: OutboundQueueState,
        scheduledAt: GraphQLDateTime?,
        attempts: Int,
        providerMessageId: String?,
        lastError: String?,
        createdAt: Date,
        updatedAt: Date
    ) -> OutboundQueueRow {
        OutboundQueueRow(
            id: id,
            accountId: letter.accountId,
            state: state,
            idempotencyKey: letter.idempotencyKey,
            clientIdempotencyKey: letter.clientIdempotencyKey,
            to: letter.to,
            cc: letter.cc,
            bcc: letter.bcc,
            subject: letter.subject,
            inReplyToMessageId: letter.inReplyToMessageId,
            sendAndArchive: letter.sendAndArchive,
            scheduledAt: scheduledAt,
            attempts: attempts,
            providerMessageId: providerMessageId,
            lastError: lastError,
            needsAttention: state == .failed,
            createdAt: GraphQLDateTime(createdAt),
            updatedAt: GraphQLDateTime(updatedAt),
            audit: []
        )
    }
}
