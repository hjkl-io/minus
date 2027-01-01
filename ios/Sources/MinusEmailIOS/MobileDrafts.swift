import MinusEmailCore
import Foundation

/// Messages kept on the phone while they are being written: what counts as
/// one, which one a thread's reply picks up again, and what the Drafts list
/// says about each. Nothing here is sent to Gmail.
public enum MobileDrafts {
    /// How long after the last change a message being written is saved.
    public static let saveDelay: TimeInterval = 2

    /// The composer's title for each kind of message.
    public static func title(for kind: SavedDraft.Kind) -> String {
        switch kind {
        case .new: return "New message"
        case .reply: return "Reply"
        case .replyAll: return "Reply all"
        case .forward: return "Forward"
        }
    }

    /// The id of the reply written under a thread. A thread has one box, so
    /// it has one such draft.
    public static func inlineID(threadID: String) -> String {
        "inline:\(threadID)"
    }

    // MARK: - What is worth keeping

    /// Whether the writer has changed the message since the composer opened
    /// it: `opening` is the message as the composer was given it, and
    /// `signature` the one the app put in the body. A new message nobody
    /// has typed in, or a reply that is still only its quoted mail and the
    /// signature, is not a draft. Choosing another sender is not writing.
    /// Attaching a file is, and so is taking one off a forward.
    public static func isWorthSaving(
        _ draft: ComposeDraft,
        opening: ComposeDraft,
        signature: String = ""
    ) -> Bool {
        if addresses(draft.to) != addresses(opening.to)
            || addresses(draft.cc) != addresses(opening.cc)
            || addresses(draft.bcc) != addresses(opening.bcc) {
            return true
        }
        if trimmed(draft.subject) != trimmed(opening.subject) {
            return true
        }
        if draft.attachments.map(\.id) != opening.attachments.map(\.id) {
            return true
        }
        let untouched = MobileSignature.body(typed: "", signature: signature, quoted: opening.bodyText)
        return trimmed(draft.bodyText) != trimmed(untouched)
    }

    /// Whether the box under a thread holds anything to keep.
    public static func isBlank(_ text: String) -> Bool {
        trimmed(text).isEmpty
    }

    /// What the writer typed in a body: the body without the quoted mail it
    /// began with and without the signature the app put in. Quoted mail the
    /// writer has edited is theirs, and stays.
    public static func typedText(in body: String, signature: String, quote: String) -> String {
        var text = body
        if !quote.isEmpty, text.hasSuffix(quote) {
            text = String(text.dropLast(quote.count))
        }
        return trimmed(MobileSignature.removing(signature, from: text))
    }

    // MARK: - The list of drafts

    /// The list once a draft is saved: it takes the place of its earlier
    /// version, and the draft changed last comes first. A draft saved again
    /// with nothing changed keeps its time, and the list is the same list.
    public static func list(_ drafts: [SavedDraft], saving draft: SavedDraft) -> [SavedDraft] {
        if let index = drafts.firstIndex(where: { $0.id == draft.id }) {
            var unchanged = draft
            unchanged.updatedAt = drafts[index].updatedAt
            if unchanged == drafts[index] {
                return drafts
            }
        }
        var next = drafts.filter { $0.id != draft.id }
        next.append(draft)
        return next.sorted {
            $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
        }
    }

    /// The draft in the composer that answers or forwards this message of
    /// this thread in this way, so asking for the same again carries on
    /// with it. A reply still under its thread is not one of these.
    public static func composerDraft(
        in drafts: [SavedDraft],
        kind: SavedDraft.Kind,
        threadID: String,
        messageID: String?
    ) -> SavedDraft? {
        drafts.first {
            !$0.isInline && $0.kind == kind && $0.threadId == threadID && $0.messageId == messageID
        }
    }

    /// The reply typed under a thread and not sent.
    public static func inlineReply(in drafts: [SavedDraft], threadID: String) -> SavedDraft? {
        let id = inlineID(threadID: threadID)
        return drafts.first { $0.id == id && $0.isInline }
    }

    /// The saved form of what is typed under a thread. `reply` is the reply
    /// the thread calls for, with the quoted mail as its body: the quoted
    /// mail is held back, so the draft's body is only the typed text.
    public static func savedInlineReply(
        _ text: String,
        reply: ComposeDraft,
        all: Bool,
        threadID: String,
        messageID: String?,
        signature: String,
        updatedAt: Date
    ) -> SavedDraft {
        var draft = reply
        draft.bodyText = text
        return SavedDraft(
            id: inlineID(threadID: threadID),
            draft: draft,
            kind: all ? .replyAll : .reply,
            threadId: threadID,
            messageId: messageID,
            isInline: true,
            signature: signature,
            opening: reply,
            updatedAt: updatedAt
        )
    }

    // MARK: - Drafts kept with the mail service

    /// What the local id of a draft that came from the mail service begins
    /// with.
    public static let remotePrefix = "gmail:"

    /// The most drafts the mail service is asked for at once. A list this
    /// long may have been cut short.
    public static let remoteLimit = 40

    /// How long after the last change a draft is given to the mail service.
    public static let remoteDelay: TimeInterval = 4

    /// How long a draft just written is kept even when the mail service
    /// does not list it: a list read straight after a write may be behind.
    public static let settleTime: TimeInterval = 120

    /// A draft as the mail service is given it. Its text is what goes;
    /// files stay on the device they were attached on.
    public static func upload(of saved: SavedDraft) -> SaveDraftInput {
        SaveDraftInput(
            id: saved.remoteId,
            to: addresses(saved.draft.to),
            cc: addresses(saved.draft.cc),
            bcc: addresses(saved.draft.bcc),
            subject: saved.draft.subject,
            bodyText: saved.draft.bodyText,
            from: saved.draft.from,
            threadId: saved.threadId,
            inReplyToMessageId: saved.draft.inReplyToMessageId
        )
    }

    /// What reading the mail service's drafts changes on this device.
    public struct Reconciled: Equatable, Sendable {
        /// The whole list afterwards.
        public var drafts: [SavedDraft]
        /// The drafts that are new or changed, to write to the device.
        public var saved: [SavedDraft]
        /// The ids of the drafts that are gone, to remove from the device.
        public var removed: [String]

        public var isUnchanged: Bool {
            saved.isEmpty && removed.isEmpty
        }
    }

    /// Brings the device's drafts in step with the mail service's.
    ///
    /// - A draft the service has that the device does not is added, unless
    ///   it carries files: those cannot be shown here, and writing the
    ///   draft from here would lose them.
    /// - A draft both have that the service's copy says was written again
    ///   somewhere else takes that copy's text. Files attached to it on
    ///   this device stay.
    /// - A draft the device got from the service, or gave it, that the
    ///   service no longer has was sent or deleted somewhere else, and
    ///   goes. Only when `complete`: when the service's list was cut short
    ///   a missing draft may only be an old one. And not one changed in
    ///   the last two minutes, which the list may not have caught up with.
    ///
    /// `busy` are drafts being written at this moment, which are left
    /// alone; `doomed` are the service's ids of drafts deleted here whose
    /// deletion has not reached the service yet.
    public static func reconciled(
        local: [SavedDraft],
        remote: [MailDraft],
        complete: Bool,
        busy: Set<String> = [],
        doomed: Set<String> = [],
        now: Date = Date()
    ) -> Reconciled {
        let listed = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var known = Set<String>()
        var next: [SavedDraft] = []
        var saved: [SavedDraft] = []
        var removed: [String] = []

        for draft in local {
            guard let remoteID = draft.remoteId else {
                next.append(draft)
                continue
            }
            known.insert(remoteID)
            if busy.contains(draft.id) {
                next.append(draft)
                continue
            }
            guard let theirs = listed[remoteID] else {
                if complete, now.timeIntervalSince(draft.updatedAt) > settleTime {
                    removed.append(draft.id)
                } else {
                    next.append(draft)
                }
                continue
            }
            if theirs.hasAttachments {
                // Files were added to it somewhere else: it is theirs now.
                removed.append(draft.id)
                continue
            }
            guard theirs.messageId != draft.remoteMessageId else {
                next.append(draft)
                continue
            }
            var changed = draft
            changed.draft.to = theirs.to
            changed.draft.cc = theirs.cc
            changed.draft.bcc = theirs.bcc
            changed.draft.subject = theirs.subject
            changed.draft.bodyText = theirs.bodyText
            changed.draft.from = theirs.from ?? draft.draft.from
            changed.remoteMessageId = theirs.messageId
            changed.updatedAt = theirs.updatedAt.date ?? now
            if !draft.isInline {
                // Whatever it began as, all of it is the writer's by now.
                changed.signature = ""
                changed.opening = ComposeDraft(to: [])
            }
            next.append(changed)
            saved.append(changed)
        }

        for theirs in remote where !known.contains(theirs.id) && !doomed.contains(theirs.id) {
            guard !theirs.hasAttachments else { continue }
            let added = SavedDraft(
                id: remotePrefix + theirs.id,
                draft: ComposeDraft(
                    to: theirs.to,
                    cc: theirs.cc,
                    bcc: theirs.bcc,
                    subject: theirs.subject,
                    bodyText: theirs.bodyText,
                    inReplyToMessageId: theirs.inReplyToMessageId,
                    sendAndArchive: false,
                    from: theirs.from
                ),
                kind: theirs.threadId == nil ? .new : .reply,
                threadId: theirs.threadId,
                messageId: theirs.inReplyToMessageId,
                opening: ComposeDraft(to: []),
                updatedAt: theirs.updatedAt.date ?? now,
                remoteId: theirs.id,
                remoteMessageId: theirs.messageId
            )
            // The same draft twice, should the device already hold it.
            guard !next.contains(where: { $0.id == added.id }) else { continue }
            next.append(added)
            saved.append(added)
        }

        next.sort {
            $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
        }
        return Reconciled(drafts: next, saved: saved, removed: removed)
    }

    // MARK: - Helpers

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    fileprivate static func addresses(_ list: [String]) -> [String] {
        list.map(trimmed).filter { !$0.isEmpty }
    }
}

/// What the composer's fields hold for a message: each list of addresses is
/// one line of text, as it is typed.
public struct MobileComposerFields: Equatable, Sendable {
    public var to: String
    public var cc: String
    public var bcc: String
    /// Empty means the default address.
    public var from: String
    public var subject: String
    public var body: String
    /// The files and forwarded attachments the message carries.
    public var attachments: [ComposeAttachment]

    public init(
        to: String = "",
        cc: String = "",
        bcc: String = "",
        from: String = "",
        subject: String = "",
        body: String = "",
        attachments: [ComposeAttachment] = []
    ) {
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.from = from
        self.subject = subject
        self.body = body
        self.attachments = attachments
    }

    /// The fields as a message puts them back in the composer.
    public init(_ draft: ComposeDraft) {
        self.init(
            to: draft.to.joined(separator: ", "),
            cc: draft.cc.joined(separator: ", "),
            bcc: draft.bcc.joined(separator: ", "),
            from: draft.from ?? "",
            subject: draft.subject,
            body: draft.bodyText,
            attachments: draft.attachments
        )
    }

    /// The message the fields make. Addresses end at a comma or a semicolon.
    public func draft(inReplyToMessageId: String? = nil) -> ComposeDraft {
        func addresses(_ text: String) -> [String] {
            text.split(whereSeparator: { $0 == "," || $0 == ";" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return ComposeDraft(
            to: addresses(to),
            cc: addresses(cc),
            bcc: addresses(bcc),
            subject: subject,
            bodyText: body,
            inReplyToMessageId: inReplyToMessageId,
            sendAndArchive: false,
            from: from.isEmpty ? nil : from,
            attachments: attachments
        )
    }
}

/// One row of the Drafts list.
public struct MobileDraftRow: Equatable, Sendable, Identifiable {
    public static let previewLimit = 140

    public let id: String
    /// Who the message is to, or that nobody is named yet.
    public let recipients: String
    public let subject: String
    /// The start of what was typed, on one line: not the quoted mail and
    /// not the signature.
    public let preview: String
    public let updatedAt: Date
    /// A reply written under its thread; opening it opens the thread.
    public let isInline: Bool
    /// The draft carries files or forwarded attachments.
    public let hasAttachments: Bool

    public init(_ saved: SavedDraft) {
        id = saved.id
        let people = MobileDrafts.addresses(saved.draft.to + saved.draft.cc + saved.draft.bcc)
        recipients = people.isEmpty ? "No recipients" : people.joined(separator: ", ")
        let title = saved.draft.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        subject = title.isEmpty ? "(No subject)" : title
        let typed = saved.isInline
            ? saved.draft.bodyText
            : MobileDrafts.typedText(
                in: saved.draft.bodyText,
                signature: saved.signature,
                quote: saved.quote
            )
        let line = typed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        preview = String(line.prefix(Self.previewLimit))
        updatedAt = saved.updatedAt
        isInline = saved.isInline
        hasAttachments = !saved.draft.attachments.isEmpty
    }

    /// When the draft was last changed, as the mail list writes dates.
    public func dateLabel(
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        MobileFormatting.listRowDate(updatedAt, now: now, calendar: calendar, locale: locale)
    }
}
