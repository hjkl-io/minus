import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    // MARK: - Reading

    /// Opens a thread for the reader, and keeps trying while it is not there.
    ///
    /// The work runs in a task of its own. A screen's task is cancelled when
    /// the screen is rebuilt, as it can be while the app comes forward from a
    /// notification, and a cancelled task fails every attempt at once.
    public func open(threadID: String) async {
        if let running = threadLoads[threadID] {
            await running.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.load(threadID: threadID)
        }
        threadLoads[threadID] = task
        await task.value
        threadLoads[threadID] = nil
    }

    private func load(threadID: String) async {
        guard let mailbox else { return }
        threadFailures[threadID] = nil

        // A thread opened from a notification is often not on the phone
        // yet, and the server may not be reachable the moment the app
        // wakes. Keep trying for about twenty seconds, behind the reader's
        // spinner, before saying it could not be loaded.
        var failure: Error?
        for pause in [0, 0.5, 1, 2, 3, 4, 5, 5] {
            if pause > 0 {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            }
            do {
                let opened = try await mailbox.openThread(id: threadID)
                openedThreads[threadID] = opened.thread
                activeThread = opened.thread
                activeThreadSource = opened.source
                var current = opened.thread
                // The phone's copy is as old as the last time it was read.
                // Ask the server again, so replies sent or received since
                // are here; offline, the copy on screen stays.
                if opened.source == .cache, !isDemo,
                   let fresh = try? await mailbox.refreshThread(id: threadID) {
                    update(thread: fresh)
                    current = fresh
                }
                let listedUnread = threads.first(where: { $0.id == threadID })?.unread ?? false
                if current.unread || listedUnread {
                    await triage(.markRead, threadIds: [threadID], reportErrors: false)
                    // Keep the phone's copy in step, or the next open would
                    // take mail that has been read for new.
                    if !isDemo, let read = try? await mailbox.refreshThread(id: threadID) {
                        openedThreads[threadID] = read
                    }
                }
                return
            } catch {
                failure = error
            }
        }
        // A copy already on screen stays. Otherwise the reader says so, with
        // the reason and a way to try again, where the thread would be.
        if let failure, !Task.isCancelled, thread(for: threadID) == nil {
            threadFailures[threadID] = friendlyMessage(failure)
        }
    }

    public func thread(for threadID: String) -> MailThread? {
        openedThreads[threadID] ?? (activeThread?.id == threadID ? activeThread : nil)
    }

    /// Puts a newer copy of an opened thread on screen. The same copy again
    /// changes nothing, so the reader is not redrawn for it.
    func update(thread: MailThread) {
        guard openedThreads[thread.id] != thread else { return }
        objectWillChange.send()
        openedThreads[thread.id] = thread
        if activeThread?.id == thread.id {
            activeThread = thread
        }
    }

    /// Reads the thread on screen again when the list says it has changed:
    /// a reply arrived, or one was sent from somewhere else.
    func refreshOpenThread() async {
        guard !isDemo, let mailbox, let threadID = path.last, let shown = thread(for: threadID) else {
            return
        }
        if let listed = threads.first(where: { $0.id == threadID }),
           listed.messageCount == shown.messages.count,
           listed.lastMessageAt == shown.lastMessageAt {
            return
        }
        if let fresh = try? await mailbox.refreshThread(id: threadID) {
            update(thread: fresh)
        }
    }

    /// A reply handed to the server reaches Gmail, and then its thread, a
    /// moment later. Read the thread on screen again then, so the reply
    /// shows under what it answers; stop once the thread has grown.
    func refreshOpenThreadAfterSending() {
        guard !isDemo, let threadID = path.last else { return }
        let before = thread(for: threadID)?.messages.count ?? 0
        sentRefreshTask?.cancel()
        sentRefreshTask = Task { [weak self] in
            for pause in [2.0, 4.0] {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard !Task.isCancelled, let self, self.path.last == threadID,
                      let mailbox = self.mailbox
                else { return }
                if let fresh = try? await mailbox.refreshThread(id: threadID) {
                    self.update(thread: fresh)
                    if fresh.messages.count > before {
                        return
                    }
                }
            }
        }
    }

    public func closeThread() {
        activeThread = nil
    }

    // MARK: - Inline images

    /// An image a message shows in place, by the id its HTML uses for it.
    public func inlineImage(messageID: String, contentID: String) async -> (data: Data, type: String)? {
        guard !isDemo else { return nil }
        let backend = self.backend
        guard let image = try? await InlineImages.fetch(
            messageID: messageID,
            contentID: contentID,
            load: { try await backend.inlineImage(messageID: messageID, contentID: contentID) }
        )
        else { return nil }
        return (image.data, image.type)
    }

    /// A message's pictures as files, for looking at them one by one.
    /// One that cannot be had is `nil`, so the others keep their places.
    public func inlineImageFiles(messageID: String, contentIDs: [String]) async -> [URL?] {
        guard !isDemo else { return contentIDs.map { _ in nil } }
        let backend = self.backend
        var files: [URL?] = []
        for (index, contentID) in contentIDs.enumerated() {
            files.append(try? await InlineImages.file(
                messageID: messageID,
                contentID: contentID,
                number: index + 1,
                load: { try await backend.inlineImage(messageID: messageID, contentID: contentID) }
            ))
        }
        return files
    }

    /// Puts a label on the threads or takes it off, and shows it at once.
    public func setLabel(_ label: MailLabel, applied: Bool, threadIDs: [String]) async {
        guard let mailbox, !threadIDs.isEmpty else { return }
        do {
            try await mailbox.setLabel(label, applied: applied, threadIds: threadIDs)
        } catch {
            errorMessage = friendlyMessage(error)
        }
        await loadCachedMail()
    }

    public func moveToInbox(threadIDs: [String]) async {
        errorMessage = nil
        await triage(.moveToInbox, threadIds: threadIDs)
        if errorMessage == nil {
            setNote(
                threadIDs.count == 1
                    ? "Moved to the inbox."
                    : "Moved \(threadIDs.count) threads to the inbox."
            )
        }
    }

    public func trash(threadID: String) async {
        await triage(.trash, threadIds: [threadID])
    }

    public func toggleStar(threadID: String) async {
        await triage(.toggleStar, threadIds: [threadID])
    }

    public func snooze(threadID: String, until date: Date) async {
        await triage(.snooze(until: date), threadIds: [threadID])
    }

    // MARK: - Attachments

    /// Downloads an attachment, or returns the copy already on the phone.
    public func attachmentFile(_ attachment: MailAttachment, in message: MailMessage) async throws -> URL {
        guard !isDemo else {
            throw URLError(.resourceUnavailable)
        }
        let current = renumberedAttachments[attachment.id] ?? attachment
        do {
            return try await download(current)
        } catch let error as URLError where error.code == .fileDoesNotExist {
            // The thread on the phone is older than the server's and names
            // the attachment by an id the server has since replaced. Read
            // the thread again and ask for the same file by its new id.
            guard let mailbox,
                  let fresh = try await mailbox.refreshThread(id: message.threadId),
                  let match = fresh.messages
                      .first(where: { $0.id == message.id })?
                      .attachments
                      .first(where: { $0.filename == attachment.filename && $0.sizeBytes == attachment.sizeBytes }),
                  match.id != current.id
            else { throw error }
            // The screen keeps the old id, so later taps are sent the same way.
            renumberedAttachments[attachment.id] = match
            return try await download(match)
        }
    }

    private func download(_ attachment: MailAttachment) async throws -> URL {
        let backend = self.backend
        return try await AttachmentFiles.fetch(attachment) { id in
            try await backend.downloadAttachment(id: id)
        }
    }
}
