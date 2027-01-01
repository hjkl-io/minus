import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    /// What the composer is doing with the attachments, in words; nil when
    /// it is doing nothing.
    public var attachmentStatus: String? {
        if let uploadProgress {
            return uploadProgress.label
        }
        return isAttaching ? "Adding…" : nil
    }

    /// Picked photos are about to arrive, one call each.
    public func beginAttaching() {
        isAttaching = true
        errorMessage = nil
        filesTooLarge = []
        filesUnreadable = []
    }

    /// Everything picked has arrived. Says so when something was left out.
    public func finishAttaching() {
        isAttaching = false
        if let note = MobileAttachments.leftOutNote(
            tooLarge: filesTooLarge,
            unreadable: filesUnreadable
        ) {
            errorMessage = note
        }
        filesTooLarge = []
        filesUnreadable = []
    }

    /// Adds a photo picked from the library. `data` is the picture as the
    /// picker handed it over, nil when it could not be read. The type and
    /// the ending are what the picker says the photo is, used when the
    /// bytes do not say.
    public func attachPhoto(_ data: Data?, contentType: String?, fileExtension: String?) async {
        let message = draftID
        guard var data, !data.isEmpty else {
            filesUnreadable.append("A photo")
            return
        }
        var kind = MobileAttachments.imageKind(of: data)
        // The picker is asked for pictures any mail reader can open. One
        // that still arrives as HEIC is made a JPEG here.
        if kind == .heic, let converted = await OutgoingFiles.jpeg(from: data) {
            data = converted
            kind = .jpeg
        }
        let name = MobileAttachments.photoName(
            fileExtension: kind?.fileExtension ?? fileExtension ?? "",
            among: draftAttachments
        )
        guard MobileAttachments.fits(data.count, with: draftAttachments) else {
            filesTooLarge.append(name)
            return
        }
        let attachment = ComposeAttachment(
            id: UUID().uuidString,
            filename: name,
            contentType: kind?.contentType ?? contentType ?? "application/octet-stream",
            sizeBytes: data.count
        )
        heldFileIDs.insert(attachment.id)
        defer { heldFileIDs.remove(attachment.id) }
        do {
            try await OutgoingFiles.write(data, id: attachment.id)
        } catch {
            filesUnreadable.append(name)
            return
        }
        add(attachment, to: message)
    }

    /// Adds the files chosen in the file browser, one after another.
    public func attachFiles(_ urls: [URL]) async {
        beginAttaching()
        for url in urls {
            await attachFile(at: url)
        }
        finishAttaching()
    }

    private func attachFile(at url: URL) async {
        let message = draftID
        let name = url.lastPathComponent
        // A file of another app or of iCloud may only be read between
        // these two calls.
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let id = UUID().uuidString
        heldFileIDs.insert(id)
        defer { heldFileIDs.remove(id) }
        do {
            let taken = try await OutgoingFiles.take(
                url,
                id: id,
                room: MobileAttachments.room(with: draftAttachments)
            )
            switch taken {
            case .kept(let attachment):
                add(attachment, to: message)
            case .tooLarge:
                filesTooLarge.append(name)
            }
        } catch {
            filesUnreadable.append(name)
        }
    }

    /// Lists a file that has been copied in, unless the composer has moved
    /// on from the message it was picked for: then the copy is not wanted.
    private func add(_ attachment: ComposeAttachment, to message: String) {
        guard message == draftID, isComposerPresented, !draftWasSent else {
            OutgoingFiles.remove(ids: [attachment.id])
            return
        }
        draftAttachments.append(attachment)
    }

    /// Takes an attachment off the message. A kept file is deleted once
    /// the saved draft no longer names it.
    public func removeDraftAttachment(id: String) {
        guard !isSending, let index = draftAttachments.firstIndex(where: { $0.id == id }) else {
            return
        }
        let removed = draftAttachments.remove(at: index)
        draftSaveTask?.cancel()
        saveComposerDraft()
        discardFiles(MobileAttachments.fileIDs(of: [removed]))
    }

    /// The kept files the model knows are needed: those of the drafts, of
    /// the message in the composer, and those between owners.
    private func neededFileIDs() -> Set<String> {
        var ids = MobileAttachments.fileIDs(in: drafts)
        if (isComposerPresented || isSending) && !draftWasSent {
            ids.formUnion(MobileAttachments.fileIDs(of: draftAttachments))
        }
        ids.formUnion(heldFileIDs)
        return ids
    }

    /// Deletes kept files nothing here needs any more, once the drafts on
    /// the phone have stopped naming them.
    func discardFiles(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let writes = draftWrites
        Task { [weak self] in
            await writes?.value
            guard let self else { return }
            OutgoingFiles.remove(ids: ids.subtracting(self.neededFileIDs()))
        }
    }

    /// Clears out kept files that no draft, no message in the composer and
    /// no unfinished send refers to. Run once the drafts are read: until
    /// then nothing is known to be unneeded.
    func sweepOutgoingFiles() async {
        guard didLoadDrafts, let mailbox else { return }
        // Listed first: a file that arrives from here on is left alone.
        let names = OutgoingFiles.keptNames()
        guard !names.isEmpty else { return }
        var needed = neededFileIDs()
        guard let outbox = try? await mailbox.outboxRows(),
              self.mailbox === mailbox, didLoadDrafts
        else { return }
        needed.formUnion(MobileAttachments.fileIDs(inUnfinished: outbox))
        // A message can have gone from the composer to the outbox, or come
        // back as a draft, while the outbox was read.
        needed.formUnion(neededFileIDs())
        OutgoingFiles.remove(names: names, except: needed)
    }

    /// Shows which file is going up. The mailbox reports from its own
    /// actor; a report that lands after the send is over is dropped.
    private func uploadReporter() -> @Sendable (MobileUploadProgress) -> Void {
        return { [weak self] progress in
            Task { @MainActor in
                guard let self, self.isSending else { return }
                self.uploadProgress = progress
            }
        }
    }

    func present(
        _ draft: ComposeDraft,
        kind: SavedDraft.Kind,
        threadID: String? = nil,
        messageID: String? = nil,
        sheet: Bool = true
    ) {
        draftSaveTask?.cancel()
        inlineQuote = ""
        draftID = UUID().uuidString
        draftKind = kind
        draftThreadID = threadID
        draftMessageID = messageID
        draftOpening = draft
        draftWasSent = false
        replyInReplyToID = draft.inReplyToMessageId
        composerTitle = MobileDrafts.title(for: kind)
        draftTo = draft.to.joined(separator: ", ")
        draftCc = draft.cc.joined(separator: ", ")
        draftBcc = draft.bcc.joined(separator: ", ")
        draftFrom = draft.from ?? ""
        draftSubject = draft.subject
        draftQuote = draft.bodyText
        draftSignature = signature(for: draftFrom)
        draftBodyHTML = nil
        draftBody = MobileSignature.body(typed: "", signature: draftSignature, quoted: draft.bodyText)
        draftAttachments = draft.attachments
        errorMessage = nil
        isComposerPresented = sheet
    }

    public func sendDraft() async {
        guard let mailbox else { return }
        let draft = currentDraft()
        guard MobileReply.isSendable(draft, signature: draftSignature) else {
            errorMessage = "Add a recipient and a message before sending."
            return
        }

        let sending = draftID
        isSending = true
        errorMessage = nil
        defer {
            isSending = false
            uploadProgress = nil
        }
        // Felt as Send is tapped, not when the server has answered.
        Haptics.firm()
        do {
            // The files go up first. Only then is the message in the
            // outbox, and its few seconds for Undo begin.
            _ = try await mailbox.send(draft, progress: uploadReporter())
            discardSentDraft(id: sending)
            isComposerPresented = false
            isSendLaterPresented = false
            // The message is safely in the outbox. Show that at once; the
            // server's view of the queue can catch up afterwards.
            await refreshBanner()
            Task { [weak self] in
                await self?.refreshQueue()
                await self?.loadCachedMail()
            }
        } catch {
            Haptics.failed()
            errorMessage = friendlyMessage(error)
            keepUnsentDraft()
        }
    }

    public func scheduleDraft(at date: Date) async {
        guard let mailbox else { return }
        let draft = currentDraft()
        guard MobileReply.isSendable(draft, signature: draftSignature) else {
            errorMessage = "Add a recipient and a message before sending."
            return
        }

        let sending = draftID
        isSending = true
        errorMessage = nil
        defer {
            isSending = false
            uploadProgress = nil
        }
        Haptics.firm()
        do {
            _ = try await mailbox.schedule(draft, at: date, progress: uploadReporter())
            discardSentDraft(id: sending)
            // The server holds the message and its files from here on.
            discardFiles(MobileAttachments.fileIDs(of: draft.attachments))
            isComposerPresented = false
            isSendLaterPresented = false
            setNote("Scheduled for \(MobileFormatting.scheduleLabel(date)).")
            await refreshQueue()
        } catch {
            Haptics.failed()
            errorMessage = friendlyMessage(error)
            keepUnsentDraft()
        }
    }

    func currentDraft() -> ComposeDraft {
        var draft = MobileComposerFields(
            to: draftTo,
            cc: draftCc,
            bcc: draftBcc,
            from: draftFrom,
            subject: draftSubject,
            body: draftBody,
            attachments: draftAttachments
        ).draft(inReplyToMessageId: replyInReplyToID)
        draft.bodyHtml = formattedBody()
        return draft
    }

    /// The body as HTML, when it says more than its plain text does:
    /// formatting the writer gave it, or a signature that has some.
    private func formattedBody() -> String? {
        let document: RichText.Document
        if let html = draftBodyHTML, RichText.document(html: html).plainText == draftBody {
            document = RichText.document(html: html)
        } else {
            document = RichText.document(
                plain: draftBody,
                signature: draftSignature,
                signatureHTML: draftSignatureHTML
            )
        }
        return document.hasFormatting ? document.html : nil
    }

    /// The signature the message being written was given, for the editor
    /// to show as it is formatted.
    public var draftSignatureText: String {
        draftSignature
    }

    /// That signature's formatting, when it has any.
    public var draftSignatureHTML: String? {
        signatureHTML(of: draftFrom)
    }

    /// The formatting of the signature an address signs with, as HTML.
    /// Nil when it has none: the signature is then its plain text.
    public func signatureHTML(of email: String) -> String? {
        let address = MobileSignature.address(from: email, addresses: senderAddresses)
        return MobileSignature.formatting(ownSignatureHTML[address], of: signatureBox(of: address))
    }
}
