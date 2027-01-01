import MinusEmailCore
import Foundation

/// Gmail's own drafts, asked for from the device: listed, written and
/// deleted with the account's own sign-in. The same rules as the server's
/// `drafts.rs`, which this mirrors. A draft's text is what moves; files
/// attached to one stay on the device they were attached on.
struct GmailDrafts: DraftSyncing {
    /// The most drafts read in one go. Gmail lists the newest first.
    static let most = 40

    let gmail: GmailAPI
    var now: @Sendable () -> Date = { Date() }

    func remoteDrafts() async throws -> [MailDraft] {
        let listed = try await gmail.get("/drafts?maxResults=\(Self.most)")
        var drafts: [MailDraft] = []
        for entry in GoogleJSON.objects(listed, "drafts") {
            guard let id = GoogleJSON.text(entry, "id"),
                  // Sent or deleted since it was listed, when nil.
                  let value = try await gmail.read(
                      "/drafts/\(GoogleJSON.encoded(id))?format=full",
                      costing: GmailCost.wholeDraft,
                      for: .background
                  ),
                  var draft = Self.shown(value, now: now())
            else { continue }
            if let thread = draft.threadId {
                // What an answer answers is taken to be the newest message
                // of its thread.
                let whole = try? await gmail.read(
                    "/threads/\(GoogleJSON.encoded(thread))?format=minimal",
                    costing: GmailCost.threadHeaders,
                    for: .background
                )
                draft = Self.answering(draft, thread: whole ?? nil)
            }
            drafts.append(draft)
        }
        return drafts
    }

    func saveRemoteDraft(_ input: SaveDraftInput) async throws -> SavedDraftRef {
        var mail = OutgoingMail(
            from: nil,
            to: Self.cleaned(input.to),
            cc: Self.cleaned(input.cc),
            bcc: Self.cleaned(input.bcc),
            subject: input.subject,
            text: input.bodyText,
            html: nil,
            messageID: "minus-draft-\(UUID().uuidString.lowercased())@minus.invalid",
            inReplyTo: nil,
            references: nil,
            date: now()
        )
        if let from = input.from, !from.isEmpty {
            // An address Gmail does not know is left for Gmail's default.
            let known = GmailMapping.sendAs((try? await gmail.get("/settings/sendAs")) ?? [:])
            if let address = known.first(where: { $0.email.caseInsensitiveCompare(from) == .orderedSame }),
               !address.isDefault {
                mail.from = GmailMIME.fromHeader(name: address.name, email: address.email)
            }
        }

        // An answer is kept with what it answers: Gmail is told the thread,
        // and the headers name that message.
        var threadID = input.threadId
        if let answered = input.inReplyToMessageId, !answered.isEmpty,
           let original = try? await gmail.find(
               "/messages/\(GoogleJSON.encoded(answered))?format=metadata"
                   + "&metadataHeaders=Message-ID&metadataHeaders=References"
           ) {
            threadID = GoogleJSON.text(original, "threadId") ?? threadID
            let top = GmailMapping.payload(original)
            mail.inReplyTo = GmailMapping.header(top, "Message-ID")
            mail.references = GmailMapping.header(top, "References")
        }

        let boundary = "minus-\(UUID().uuidString.lowercased())"
        let body = Self.body(raw: GmailMIME.raw(GmailMIME.message(mail, boundary: boundary)), threadID: threadID)

        let written: [String: Any]
        if let id = input.id, !id.isEmpty {
            do {
                written = try await gmail.call("PUT", "/drafts/\(GoogleJSON.encoded(id))", body: body)
            } catch let error as GoogleAPIError where error.status == 404 {
                // Sent or deleted somewhere else: it is written as new.
                written = try await gmail.call("POST", "/drafts", body: body)
            }
        } else {
            written = try await gmail.call("POST", "/drafts", body: body)
        }
        guard let kept = Self.reference(written) else {
            throw PhoneMailError("Gmail did not say which draft it kept.")
        }
        return kept
    }

    func deleteRemoteDraft(id: String) async throws {
        do {
            _ = try await gmail.call("DELETE", "/drafts/\(GoogleJSON.encoded(id))")
        } catch let error as GoogleAPIError where error.status == 404 {
            // Already gone.
        }
    }

    // MARK: - Gmail's JSON

    /// What Gmail is sent for a draft: the message, and the thread it
    /// belongs to when it answers one.
    static func body(raw: String, threadID: String?) -> [String: Any] {
        var message: [String: Any] = ["raw": raw]
        if let threadID, !threadID.isEmpty {
            message["threadId"] = threadID
        }
        return ["message": message]
    }

    /// The draft Gmail says it kept: its id, and the id of its message,
    /// which is a new one every time the draft is written.
    static func reference(_ value: [String: Any]) -> SavedDraftRef? {
        guard let id = GoogleJSON.text(value, "id"),
              let message = GoogleJSON.text(value["message"] as? [String: Any], "id")
        else { return nil }
        return SavedDraftRef(id: id, messageId: message)
    }

    /// One of Gmail's drafts as the app shows it.
    static func shown(_ value: [String: Any], now: Date) -> MailDraft? {
        guard let id = GoogleJSON.text(value, "id"),
              let message = value["message"] as? [String: Any],
              let messageID = GoogleJSON.text(message, "id")
        else { return nil }
        let top = GmailMapping.payload(message)
        func addresses(_ name: String) -> [String] {
            (GmailMapping.header(top, name).map(GmailMapping.addresses) ?? [])
                .map(\.email)
                .filter { !$0.isEmpty }
        }
        let body = GmailMapping.bodies(message)
        // A draft written in Gmail is HTML alone; it is read as its text.
        var text = (body.text ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let html = body.html {
            text = GmailMapping.signatureText(html) ?? ""
        }
        return MailDraft(
            id: id,
            messageId: messageID,
            // On a device the thread is known by Gmail's own id. A draft of
            // a new message is a thread of its own, which is no thread here:
            // only one that answers something belongs to a thread.
            threadId: GmailMapping.header(top, "In-Reply-To") == nil
                ? nil
                : GoogleJSON.text(message, "threadId"),
            inReplyToMessageId: nil,
            to: addresses("To"),
            cc: addresses("Cc"),
            bcc: addresses("Bcc"),
            from: addresses("From").first,
            subject: GmailMapping.header(top, "Subject") ?? "",
            bodyText: text,
            hasAttachments: !GmailMapping.attachments(message, html: body.html).isEmpty,
            updatedAt: GraphQLDateTime(GmailMapping.receivedAt(message) ?? now)
        )
    }

    /// An answer with the message it answers: the newest of its thread
    /// that is mail and not itself a draft. With no such message, or no
    /// thread, it is a new message.
    static func answering(_ draft: MailDraft, thread: [String: Any]?) -> MailDraft {
        let mail = GoogleJSON.objects(thread, "messages")
            .filter { !GmailMapping.labelIDs($0).contains("DRAFT") }
            .max { (GmailMapping.receivedAt($0) ?? .distantPast) < (GmailMapping.receivedAt($1) ?? .distantPast) }
        let answered = mail.flatMap { GoogleJSON.text($0, "id") }
        return MailDraft(
            id: draft.id,
            messageId: draft.messageId,
            threadId: answered == nil ? nil : draft.threadId,
            inReplyToMessageId: answered,
            to: draft.to,
            cc: draft.cc,
            bcc: draft.bcc,
            from: draft.from,
            subject: draft.subject,
            bodyText: draft.bodyText,
            hasAttachments: draft.hasAttachments,
            updatedAt: draft.updatedAt
        )
    }

    static func cleaned(_ addresses: [String]) -> [String] {
        addresses
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
