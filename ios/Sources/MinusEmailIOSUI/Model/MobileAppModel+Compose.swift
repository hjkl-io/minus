import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    // MARK: - Compose, send, schedule

    /// A blank message to anyone.
    public func beginCompose() {
        present(ComposeDraft(to: [], sendAndArchive: false), kind: .new)
    }

    /// A new message begun from a `mailto:` link, here or in another app.
    /// A link that arrives before the account is ready waits for it.
    public func beginCompose(mailto url: URL) {
        guard let link = MailtoLink(url) else { return }
        guard phase == .ready else {
            pendingMailto = url
            return
        }
        pendingMailto = nil
        present(
            ComposeDraft(to: link.to, cc: link.cc, bcc: link.bcc, subject: link.subject, sendAndArchive: false),
            kind: .new
        )
        if !link.body.isEmpty {
            // What the link says is typed text, above the signature.
            draftBody = MobileSignature.body(typed: link.body, signature: draftSignature, quoted: "")
        }
    }

    /// Opens the message a link asked for while the app was starting.
    public func composePendingMailto() {
        if let url = pendingMailto, phase == .ready {
            beginCompose(mailto: url)
        }
    }

    /// The thread is named by the screen that asks: `activeThread` is only
    /// the last one loaded, which is not always the one on screen. A reply
    /// to the same message that was begun in the composer and left there
    /// is carried on with, as is a reply to all or a forward.
    public func beginReply(threadID: String) {
        guard let thread = thread(for: threadID) else { return }
        if resumeDraft(kind: .reply, of: thread) { return }
        present(
            MobileReply.draft(
                for: thread,
                accountEmail: accountEmail ?? configuration.accountEmail,
                aliases: aliasEmails
            ),
            kind: .reply,
            threadID: threadID,
            messageID: thread.messages.last?.id
        )
    }

    public func beginReplyAll(threadID: String) {
        guard let thread = thread(for: threadID) else { return }
        if resumeDraft(kind: .replyAll, of: thread) { return }
        present(
            MobileReply.replyAllDraft(
                for: thread,
                accountEmail: accountEmail ?? configuration.accountEmail,
                aliases: aliasEmails
            ),
            kind: .replyAll,
            threadID: threadID,
            messageID: thread.messages.last?.id
        )
    }

    public func beginForward(threadID: String) {
        guard let thread = thread(for: threadID) else { return }
        if resumeDraft(kind: .forward, of: thread) { return }
        present(
            MobileReply.forwardDraft(for: thread),
            kind: .forward,
            threadID: threadID,
            messageID: thread.messages.last?.id
        )
    }

    /// Opens the composer on a reply to the thread's latest message that
    /// was moved there from under the thread and left unsent. False when
    /// there is none: the reply is then written under the thread.
    public func resumeReply(threadID: String, all: Bool) -> Bool {
        guard let thread = thread(for: threadID) else { return false }
        return resumeDraft(kind: all ? .replyAll : .reply, of: thread)
    }

    // MARK: - Inline reply

    /// Fills the draft for a reply written under the thread, without the
    /// composer sheet. The quoted mail is held back and added when sending,
    /// so the small field holds only what the person types.
    public func prepareInlineReply(threadID: String, all: Bool) {
        guard let thread = thread(for: threadID) else { return }
        let account = accountEmail ?? configuration.accountEmail
        let draft = all
            ? MobileReply.replyAllDraft(for: thread, accountEmail: account, aliases: aliasEmails)
            : MobileReply.draft(for: thread, accountEmail: account, aliases: aliasEmails)
        present(
            draft,
            kind: all ? .replyAll : .reply,
            threadID: threadID,
            messageID: thread.messages.last?.id,
            sheet: false
        )
        // Under its thread a reply is that thread's one inline draft.
        draftID = MobileDrafts.inlineID(threadID: threadID)
        inlineQuote = draft.bodyText
        draftBody = ""
    }

    /// Sends what was typed under the thread. False leaves the text in place
    /// and `errorMessage` says why.
    public func sendInlineReply(_ text: String, html: String? = nil) async -> Bool {
        errorMessage = nil
        setInlineBody(text, html: html)
        await sendDraft()
        return errorMessage == nil
    }

    /// The whole message a reply typed under a thread makes: what was
    /// typed, with its formatting, then the signature and the mail it
    /// answers.
    private func setInlineBody(_ text: String, html: String?) {
        let body = MobileSignature.body(typed: text, signature: draftSignature, quoted: inlineQuote)
        draftBodyHTML = html.map {
            RichText.document(
                typedHTML: $0,
                typed: text,
                body: body,
                signature: draftSignature,
                signatureHTML: draftSignatureHTML
            ).html
        }
        draftBody = body
    }

    /// Moves an inline reply into the full composer. From here on it is a
    /// message in the composer like any other, and is saved as one.
    public func expandInlineReply(_ text: String, html: String? = nil) {
        setInlineBody(text, html: html)
        if let threadID = draftThreadID {
            forgetPendingInlineReply(threadID: threadID)
            removeDraft(id: MobileDrafts.inlineID(threadID: threadID))
        }
        draftID = UUID().uuidString
        draftWasSent = false
        saveComposerDraft()
        isComposerPresented = true
    }

    // MARK: - The inline reply as a draft

    /// What was typed under the thread and not sent, for the box to start
    /// with when the thread is opened again.
    public func inlineReply(for threadID: String) -> SavedDraft? {
        MobileDrafts.inlineReply(in: drafts, threadID: threadID)
    }

    /// The text under a thread changed. It is saved a moment after the
    /// last change; an empty box removes the draft.
    public func inlineReplyChanged(_ text: String, html: String? = nil, threadID: String, all: Bool) {
        if let pending = pendingInlineReply, pending.threadID != threadID {
            savePendingInlineReply()
        }
        pendingInlineReply = PendingInlineReply(threadID: threadID, text: text, html: html, all: all)
        inlineSaveTask?.cancel()
        inlineSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(MobileDrafts.saveDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.savePendingInlineReply()
        }
    }

    /// The thread is being left: what is typed under it is saved now.
    public func leaveInlineReply(_ text: String, html: String? = nil, threadID: String, all: Bool) {
        forgetPendingInlineReply(threadID: threadID)
        saveInlineReply(text, html: html, threadID: threadID, all: all)
    }

    func savePendingInlineReply() {
        guard let pending = pendingInlineReply else { return }
        pendingInlineReply = nil
        inlineSaveTask?.cancel()
        saveInlineReply(pending.text, html: pending.html, threadID: pending.threadID, all: pending.all)
    }

    func forgetPendingInlineReply(threadID: String) {
        guard pendingInlineReply?.threadID == threadID else { return }
        pendingInlineReply = nil
        inlineSaveTask?.cancel()
    }

    /// Keeps the text typed under a thread as that thread's inline draft,
    /// with the recipients and subject the reply would have, for the
    /// Drafts list. The quoted mail is not part of it: it is worked out
    /// again when the reply is taken up.
    private func saveInlineReply(_ text: String, html: String?, threadID: String, all: Bool) {
        let id = MobileDrafts.inlineID(threadID: threadID)
        let existing = drafts.first(where: { $0.id == id })
        guard !MobileDrafts.isBlank(text) else {
            removeDraft(id: id)
            return
        }
        let kind: SavedDraft.Kind = all ? .replyAll : .reply
        if let existing, existing.isInline, existing.kind == kind, existing.draft.bodyText == text,
           existing.draft.bodyHtml == html {
            return
        }
        if let thread = thread(for: threadID) {
            let account = accountEmail ?? configuration.accountEmail
            let reply = all
                ? MobileReply.replyAllDraft(for: thread, accountEmail: account, aliases: aliasEmails)
                : MobileReply.draft(for: thread, accountEmail: account, aliases: aliasEmails)
            var saved = MobileDrafts.savedInlineReply(
                text,
                reply: reply,
                all: all,
                threadID: threadID,
                messageID: thread.messages.last?.id,
                signature: signature(for: reply.from ?? ""),
                updatedAt: Date()
            )
            saved.draft.bodyHtml = html
            keepDraft(saved)
        } else if var kept = existing {
            // The thread is not on hand to say who the reply is to.
            kept.draft.bodyText = text
            kept.draft.bodyHtml = html
            kept.updatedAt = Date()
            keepDraft(kept)
        }
    }
}
