import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    // MARK: - Drafts

    /// Puts a saved draft back in the composer as it was left: the same
    /// text, sender, signature and attachments, so a change of sender
    /// still swaps the signature and an untouched signature still is not
    /// a message.
    func resume(_ saved: SavedDraft) {
        dismissSavedDraft()
        draftSaveTask?.cancel()
        let fields = MobileComposerFields(saved.draft)
        inlineQuote = ""
        draftID = saved.id
        draftKind = saved.kind
        draftThreadID = saved.threadId
        draftMessageID = saved.messageId
        draftOpening = saved.opening
        draftWasSent = false
        replyInReplyToID = saved.draft.inReplyToMessageId
        composerTitle = MobileDrafts.title(for: saved.kind)
        draftTo = fields.to
        draftCc = fields.cc
        draftBcc = fields.bcc
        draftFrom = fields.from
        draftSubject = fields.subject
        draftQuote = saved.quote
        draftSignature = saved.signature
        draftBodyHTML = saved.draft.bodyHtml
        draftBody = fields.body
        draftAttachments = fields.attachments
        errorMessage = nil
        isComposerPresented = true
    }

    /// Opens the composer on the draft that answers or forwards the
    /// thread's latest message in this way. False when there is none.
    func resumeDraft(kind: SavedDraft.Kind, of thread: MailThread) -> Bool {
        guard let saved = MobileDrafts.composerDraft(
            in: drafts,
            kind: kind,
            threadID: thread.id,
            messageID: thread.messages.last?.id
        ) else { return false }
        resume(saved)
        return true
    }

    /// A field of the composer changed. The message is saved a moment
    /// after the last change, so a crash loses no more than that moment.
    func draftEdited() {
        guard isComposerPresented else { return }
        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(MobileDrafts.saveDelay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.isComposerPresented else { return }
            self.saveComposerDraft()
        }
    }

    /// Saves the message in the composer when the writer has changed it,
    /// and removes its draft when they have changed it all back. Returns
    /// the draft as it is now kept.
    @discardableResult
    func saveComposerDraft() -> SavedDraft? {
        guard !draftWasSent else { return nil }
        let draft = currentDraft()
        guard MobileDrafts.isWorthSaving(draft, opening: draftOpening, signature: draftSignature) else {
            removeDraft(id: draftID)
            return nil
        }
        return keepDraft(
            SavedDraft(
                id: draftID,
                draft: draft,
                kind: draftKind,
                threadId: draftThreadID,
                messageId: draftMessageID,
                isInline: false,
                signature: draftSignature,
                opening: draftOpening,
                updatedAt: Date()
            )
        )
    }

    /// The composer went away. Unless its message was sent, what was
    /// written is kept, and a line says so for a few seconds.
    func composerClosed() {
        draftSaveTask?.cancel()
        // What went wrong with the message was said in the composer.
        errorMessage = nil
        guard let saved = saveComposerDraft() else { return }
        offerSavedDraft(saved)
        // Left as it is now: the mail service has it without the wait.
        scheduleRemoteDrafts(after: 0.5)
    }

    /// The message is in the outbox, so its draft is done with. `id` is
    /// the draft it was when Send was tapped: a composer closed while its
    /// message was on the way may hold another message by now.
    func discardSentDraft(id: String) {
        if id == draftID {
            draftWasSent = true
            draftSaveTask?.cancel()
            if let threadID = draftThreadID, id == MobileDrafts.inlineID(threadID: threadID) {
                forgetPendingInlineReply(threadID: threadID)
            }
        }
        removeDraft(id: id)
    }

    /// A send that failed leaves the message in the composer; it is saved
    /// at once instead of at the next change.
    func keepUnsentDraft() {
        guard isComposerPresented else { return }
        draftSaveTask?.cancel()
        saveComposerDraft()
    }

    /// Puts a draft in the list and on the phone. Returns it as it is
    /// kept: one saved again with nothing changed keeps its earlier time.
    @discardableResult
    func keepDraft(_ draft: SavedDraft) -> SavedDraft? {
        guard mailbox != nil else { return nil }
        var draft = draft
        // It is still the same draft at the mail service.
        if let earlier = drafts.first(where: { $0.id == draft.id }) {
            draft.remoteId = draft.remoteId ?? earlier.remoteId
            draft.remoteMessageId = draft.remoteMessageId ?? earlier.remoteMessageId
        }
        let next = MobileDrafts.list(drafts, saving: draft)
        if next != drafts {
            drafts = next
            writeDraft(.save(draft))
            draftsToSend.insert(draft.id)
            scheduleRemoteDrafts(after: MobileDrafts.remoteDelay)
        }
        return drafts.first(where: { $0.id == draft.id })
    }

    func removeDraft(id: String) {
        if savedDraftID == id {
            dismissSavedDraft()
        }
        draftsToSend.remove(id)
        guard let draft = drafts.first(where: { $0.id == id }) else { return }
        drafts.removeAll { $0.id == id }
        writeDraft(.delete(id))
        // Sent or thrown away: the mail service's copy goes too.
        if let remote = draft.remoteId {
            draftsToDelete.insert(remote)
        }
        scheduleRemoteDrafts(after: 0.5)
    }

    // MARK: - Drafts kept with the mail service

    /// Brings the drafts here in step with the mail service's: what was
    /// written here goes there, and what was written, sent or deleted
    /// somewhere else shows here. Asked often, it reads once a minute
    /// unless `force`.
    public func syncDrafts(force: Bool = false) {
        if !force, let draftsReadAt, Date().timeIntervalSince(draftsReadAt) < 60 {
            return
        }
        draftsReadAt = Date()
        runRemoteDrafts(reading: true)
    }

    /// Gives the mail service what changed, a moment after the last
    /// change, so a message being typed is not sent with every pause.
    private func scheduleRemoteDrafts(after delay: TimeInterval) {
        remoteDraftTimer?.cancel()
        remoteDraftTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.runRemoteDrafts(reading: false)
        }
    }

    private func runRemoteDrafts(reading: Bool) {
        remoteDraftTimer?.cancel()
        guard let mailbox, let remote = backend.drafts else { return }
        let earlier = remoteDraftWork
        remoteDraftWork = Task { [weak self] in
            await earlier?.value
            await self?.sendDrafts(to: remote, of: mailbox)
            if reading {
                await self?.readDrafts(from: remote, of: mailbox)
            }
        }
    }

    private func sendDrafts(to remote: DraftSyncing, of mailbox: MobileMailbox) async {
        var failed: Set<String> = []
        while let id = draftsToSend.first {
            guard self.mailbox === mailbox else { return }
            draftsToSend.remove(id)
            guard let draft = drafts.first(where: { $0.id == id }) else { continue }
            do {
                let kept = try await remote.saveRemoteDraft(MobileDrafts.upload(of: draft))
                guard self.mailbox === mailbox else { return }
                if let index = drafts.firstIndex(where: { $0.id == id }) {
                    // Changed again meanwhile, it is waiting to go again.
                    drafts[index].remoteId = kept.id
                    drafts[index].remoteMessageId = kept.messageId
                    writeDraft(.save(drafts[index]))
                } else {
                    // Sent or thrown away while it was on its way.
                    draftsToDelete.insert(kept.id)
                }
            } catch {
                failed.insert(id)
            }
        }
        // Tried again with the next change, or the next time drafts are read.
        draftsToSend.formUnion(failed.filter { id in drafts.contains { $0.id == id } })

        for id in draftsToDelete {
            guard self.mailbox === mailbox else { return }
            if (try? await remote.deleteRemoteDraft(id: id)) != nil {
                draftsToDelete.remove(id)
            }
        }
    }

    private func readDrafts(from remote: DraftSyncing, of mailbox: MobileMailbox) async {
        guard didLoadDrafts,
              let theirs = try? await remote.remoteDrafts(),
              self.mailbox === mailbox
        else { return }
        // What is being written at this moment is left as it is.
        var busy = draftsToSend
        if isComposerPresented {
            busy.insert(draftID)
        }
        if let pendingInlineReply {
            busy.insert(MobileDrafts.inlineID(threadID: pendingInlineReply.threadID))
        }
        let result = MobileDrafts.reconciled(
            local: drafts,
            remote: theirs,
            complete: theirs.count < MobileDrafts.remoteLimit,
            busy: busy,
            doomed: draftsToDelete
        )
        if !result.isUnchanged {
            if let shown = savedDraftID, result.removed.contains(shown) {
                dismissSavedDraft()
            }
            drafts = result.drafts
            result.saved.forEach { writeDraft(.save($0)) }
            result.removed.forEach { writeDraft(.delete($0)) }
            Task { [weak self] in await self?.sweepOutgoingFiles() }
        }
        // Drafts from before they were kept there, and ones that failed.
        let unsent = drafts.filter { $0.remoteId == nil }.map(\.id)
        if !unsent.isEmpty {
            draftsToSend.formUnion(unsent)
            scheduleRemoteDrafts(after: 0.5)
        }
    }

    /// Writes to the phone run one after another, in a task of the model's
    /// own: closing the composer or leaving a thread cancels none of them.
    private func writeDraft(_ change: DraftWrite) {
        guard let mailbox else { return }
        let earlier = draftWrites
        draftWrites = Task {
            await earlier?.value
            switch change {
            case .save(let draft):
                try? await mailbox.saveDraft(draft)
            case .delete(let id):
                try? await mailbox.deleteDraft(id: id)
            }
        }
    }

    /// Reads the drafts the phone holds, once. From then on the list here
    /// is the one that is written, so it is never behind the phone's.
    func loadDrafts() async {
        guard !didLoadDrafts, let mailbox else { return }
        didLoadDrafts = true
        await draftWrites?.value
        guard let saved = try? await mailbox.drafts() else {
            didLoadDrafts = false
            return
        }
        guard self.mailbox === mailbox else { return }
        // Anything saved while the phone was being read is newer.
        drafts = drafts.reduce(saved) { MobileDrafts.list($0, saving: $1) }
        Task { [weak self] in await self?.sweepOutgoingFiles() }
        syncDrafts(force: true)
    }

    /// Before the phone's store is emptied: nothing still on its way may
    /// land there afterwards.
    func finishDraftWrites() async {
        draftSaveTask?.cancel()
        inlineSaveTask?.cancel()
        pendingInlineReply = nil
        remoteDraftTimer?.cancel()
        await draftWrites?.value
    }

    /// The app is going away and may not come back: what is being written
    /// is saved without waiting for a pause in the typing.
    func saveDraftsNow() {
        if isComposerPresented {
            draftSaveTask?.cancel()
            saveComposerDraft()
        }
        savePendingInlineReply()
        if !draftsToSend.isEmpty || !draftsToDelete.isEmpty {
            runRemoteDrafts(reading: false)
        }
    }

    /// Shows the line that says a draft was saved, with Delete, for a few
    /// seconds. A newer draft takes the line over.
    private func offerSavedDraft(_ draft: SavedDraft) {
        let id = draft.id
        savedDraftTask?.cancel()
        savedDraftID = id
        savedDraftTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self, self.savedDraftID == id else { return }
            self.savedDraftID = nil
        }
    }

    /// Deletes the draft the line is about.
    public func deleteSavedDraft() {
        guard let id = savedDraftID else { return }
        deleteDraft(id: id)
    }

    public func dismissSavedDraft() {
        savedDraftTask?.cancel()
        guard savedDraftID != nil else { return }
        savedDraftID = nil
    }

    // MARK: - The Drafts list

    /// Opens the list of drafts, from the mailbox menu.
    public func showDrafts() {
        isMailboxMenuPresented = false
        chosenDraftID = nil
        showsScheduled = false
        if !query.isEmpty {
            query = ""
        }
        tab = .mail
        if !path.isEmpty {
            path = []
        }
        isDraftsPresented = true
    }

    /// Shows the messages set to go out later, under Later.
    public func showScheduled() async {
        await show(.snoozed)
        tab = .mail
        showsScheduled = true
        await refreshQueue()
    }

    /// Deletes every draft, and the files they kept.
    public func deleteAllDrafts() {
        for id in drafts.map(\.id) {
            deleteDraft(id: id)
        }
    }

    /// Deletes a draft for good, and the files it kept.
    public func deleteDraft(id: String) {
        let files = drafts.first(where: { $0.id == id })
            .map { MobileAttachments.fileIDs(of: $0.draft.attachments) } ?? []
        removeDraft(id: id)
        discardFiles(files)
    }

    /// A draft was picked in the list: a message opens in the composer,
    /// over the list, and a reply written under a thread in that thread.
    public func openDraft(id: String) {
        chosenDraftID = id
        openChosenDraft()
    }

    /// Opens the picked draft, once: a message in the composer, a reply
    /// written under a thread in that thread, where its text is waiting.
    private func openChosenDraft() {
        guard let id = chosenDraftID else { return }
        chosenDraftID = nil
        chosenDraftTask?.cancel()
        chosenDraftTask = nil
        guard !isComposerPresented,
              let saved = drafts.first(where: { $0.id == id })
        else { return }
        if saved.isInline, let threadID = saved.threadId {
            // The thread is in the list of mail, not among the drafts.
            isDraftsPresented = false
            tab = .mail
            path = [threadID]
            Task { [weak self] in await self?.open(threadID: threadID) }
        } else {
            resume(saved)
        }
    }
}
