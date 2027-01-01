import MinusEmailCore
import Foundation

/// Mobile reply composition: one recipient, one subject, a quoted body. Heavy
/// compose stays on the Mac; the iPhone needs reply to be correct and fast.
public enum MobileReply {
    public static func draft(
        for thread: MailThread,
        accountEmail: String? = nil,
        aliases: [String] = [],
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> ComposeDraft {
        let last = thread.messages.last
        let me = MailIdentity(account: accountEmail, aliases: aliases)
        let recipient = replyRecipient(for: thread, identity: me)
        let quoted = last.map {
            MobileFormatting.quotedReply(for: $0, locale: locale, timeZone: timeZone)
        } ?? ""
        return ComposeDraft(
            to: recipient.map { [$0] } ?? [],
            subject: MobileFormatting.replySubject(thread.subject),
            bodyText: quoted,
            inReplyToMessageId: last?.id,
            sendAndArchive: false,
            from: replySender(for: thread, aliases: aliases)
        )
    }

    /// Answer from the address the mail was sent to: the alias named on the
    /// latest message that names one. Nil leaves the choice to the default.
    public static func replySender(for thread: MailThread, aliases: [String]) -> String? {
        let known = Dictionary(
            aliases.map { (normalized($0), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard !known.isEmpty else { return nil }
        for message in thread.messages.reversed() {
            for participant in message.to + message.cc {
                if let alias = known[normalized(participant.email)] {
                    return alias
                }
            }
        }
        return nil
    }

    /// Reply to the sender and keep everyone else on the last message in Cc.
    public static func replyAllDraft(
        for thread: MailThread,
        accountEmail: String? = nil,
        aliases: [String] = [],
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> ComposeDraft {
        var reply = draft(
            for: thread,
            accountEmail: accountEmail,
            aliases: aliases,
            locale: locale,
            timeZone: timeZone
        )
        guard let last = thread.messages.last else { return reply }
        let me = MailIdentity(account: accountEmail, aliases: aliases)

        var seen = Set(reply.to.map(normalized))
        var cc: [String] = []
        for participant in [last.from] + last.to + last.cc {
            let address = normalized(participant.email)
            guard !address.isEmpty,
                  !me.contains(participant.email),
                  seen.insert(address).inserted
            else { continue }
            cc.append(participant.email.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        reply.cc = cc
        return reply
    }

    /// A new message carrying the last message of the thread, with that
    /// message's attachments. It has no recipients yet. It is sent as
    /// following that message, as Gmail's own forward is, so the sender
    /// finds it in the thread it was forwarded from.
    public static func forwardDraft(
        for thread: MailThread,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> ComposeDraft {
        guard let last = thread.messages.last else {
            return ComposeDraft(
                to: [],
                subject: forwardSubject(thread.subject),
                sendAndArchive: false
            )
        }
        let subject = last.subject.isEmpty ? thread.subject : last.subject
        var header = [
            "---------- Forwarded message ----------",
            "From: \(address(last.from))",
            "Date: \(MobileFormatting.readerDate(last.minusEmailDate, locale: locale, timeZone: timeZone))",
            "Subject: \(subject)",
        ]
        if !last.to.isEmpty {
            header.append("To: \(last.to.map(address).joined(separator: ", "))")
        }
        if !last.cc.isEmpty {
            header.append("Cc: \(last.cc.map(address).joined(separator: ", "))")
        }
        return ComposeDraft(
            to: [],
            subject: forwardSubject(subject),
            bodyText: "\n\n" + header.joined(separator: "\n") + "\n\n" + last.readableText,
            inReplyToMessageId: last.id,
            sendAndArchive: false,
            attachments: MobileAttachments.forwarded(from: last)
        )
    }

    /// Forward subjects never stack: "Fwd: Fwd: x" stays "Fwd: x".
    public static func forwardSubject(_ subject: String) -> String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Fwd:" }
        let lowered = trimmed.lowercased()
        return lowered.hasPrefix("fwd:") || lowered.hasPrefix("fw:") ? trimmed : "Fwd: \(trimmed)"
    }

    private static func address(_ participant: Participant) -> String {
        guard let name = participant.name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty
        else { return participant.email }
        return "\(name) <\(participant.email)>"
    }

    private static func normalized(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Prefer the last message that did not come from the signed-in account;
    /// otherwise use the first participant that is not the account.
    public static func replyRecipient(
        for thread: MailThread,
        accountEmail: String?
    ) -> String? {
        replyRecipient(for: thread, identity: MailIdentity(account: accountEmail))
    }

    public static func replyRecipient(
        for thread: MailThread,
        identity: MailIdentity
    ) -> String? {
        if let last = thread.messages.last,
           !identity.contains(last.from.email) {
            return last.from.email
        }
        if let other = thread.participants.first(where: { !identity.contains($0.email) }) {
            return other.email
        }
        return thread.messages.last?.from.email
    }

    /// A draft is sendable when it has at least one plausible address and
    /// either some body or an attachment. Until then Send says what is
    /// missing. `signature` is the one the app put in the body: on its
    /// own it is not a message.
    public static func isSendable(_ draft: ComposeDraft, signature: String = "") -> Bool {
        missing(from: draft, signature: signature) == nil
    }

    /// What a draft still needs before it can be sent.
    public enum Missing: Equatable, Sendable {
        case recipient
        /// Something in To is not an address.
        case address
        case message

        /// What Send says when pressed too early.
        public var notice: String {
            switch self {
            case .recipient: return "Add someone to send to"
            case .address: return "Check the address in To"
            case .message: return "Write a message first"
            }
        }
    }

    /// The first thing a draft still needs, or nil when it can be sent.
    public static func missing(from draft: ComposeDraft, signature: String = "") -> Missing? {
        guard !draft.to.isEmpty else { return .recipient }
        let addresses = draft.to.allSatisfy { address in
            let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.contains("@") && !trimmed.hasPrefix("@") && !trimmed.hasSuffix("@")
        }
        guard addresses else { return .address }
        let written = MobileSignature.removing(signature, from: draft.bodyText)
        let body = !written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return body || !draft.attachments.isEmpty ? nil : .message
    }
}
