import MinusEmailCore
import Foundation

extension MobileMailbox {
    // MARK: - Compose, send, schedule

    public func replyDraft(threadId: String, accountEmail: String?) async throws -> ComposeDraft {
        guard let thread = try await store.cachedThread(id: threadId) else {
            throw MobileMailboxError.threadNotFound(threadId)
        }
        return MobileReply.draft(for: thread, accountEmail: accountEmail)
    }

    /// Uploads the message's files, then puts it in the outbox with their
    /// ids, where the retract window starts. If an upload fails this throws
    /// and nothing is sent. `progress` is told which file is going up.
    @discardableResult
    /// A message as it leaves: plain text, with an HTML form beside it when
    /// it was written with formatting, or carries the standard signature,
    /// which is a link there.
    static func linked(_ draft: ComposeDraft) -> ComposeDraft {
        var draft = draft
        // A message written with formatting brings its own.
        if draft.bodyHtml == nil {
            draft.bodyHtml = MobileSignature.html(for: draft.bodyText)
        }
        return draft
    }

    public func send(
        _ draft: ComposeDraft,
        progress: (@Sendable (MobileUploadProgress) -> Void)? = nil
    ) async throws -> OutboxRecord {
        let ready = try await uploadingAttachments(of: Self.linked(draft), progress: progress)
        do {
            let record = try await outbound.send(ready)
            forgetUploads(of: ready)
            return record
        } catch {
            // The server refused the message as it stands, which can be
            // about its uploads: the next try sends the files again.
            if let refused = error as? GraphQLClientError, case .graphQL = refused {
                forgetUploads(of: ready)
            }
            throw error
        }
    }

    /// The same for a message to send later: its files are uploaded first.
    @discardableResult
    public func schedule(
        _ draft: ComposeDraft,
        at date: Date,
        progress: (@Sendable (MobileUploadProgress) -> Void)? = nil
    ) async throws -> OutboxRecord {
        let ready = try await uploadingAttachments(of: Self.linked(draft), progress: progress)
        do {
            let record = try await outbound.schedule(ready, at: date)
            forgetUploads(of: ready)
            return record
        } catch {
            // The server refused the message as it stands, which can be
            // about its uploads: the next try sends the files again.
            if let refused = error as? GraphQLClientError, case .graphQL = refused {
                forgetUploads(of: ready)
            }
            throw error
        }
    }

    /// The message with every file of its own uploaded. Runs of uploads
    /// take turns, so two messages never upload at once.
    private func uploadingAttachments(
        of draft: ComposeDraft,
        progress: (@Sendable (MobileUploadProgress) -> Void)?
    ) async throws -> ComposeDraft {
        guard draft.attachments.contains(where: { !$0.isForwarded && $0.uploadId == nil }) else {
            return draft
        }
        let earlier = uploadTurn
        let work = Task<ComposeDraft, Error> {
            await earlier?.value
            return try await self.upload(draft, progress: progress)
        }
        uploadTurn = Task<Void, Never> {
            _ = try? await work.value
        }
        return try await work.value
    }

    /// Uploads, one after another, the files the server does not have. A
    /// failure stops the run; what was uploaded before it is remembered.
    private func upload(
        _ draft: ComposeDraft,
        progress: (@Sendable (MobileUploadProgress) -> Void)?
    ) async throws -> ComposeDraft {
        var ready = draft
        let now = clock()
        var waiting: [Int] = []
        for index in ready.attachments.indices {
            let attachment = ready.attachments[index]
            guard !attachment.isForwarded, attachment.uploadId == nil else { continue }
            if let kept = keptUploads[attachment.id],
               now.timeIntervalSince(kept.at) < Self.uploadLifetime {
                ready.attachments[index].uploadId = kept.id
            } else {
                waiting.append(index)
            }
        }
        for (position, index) in waiting.enumerated() {
            guard let uploader else { throw MobileUploadError.unavailable }
            let attachment = ready.attachments[index]
            progress?(MobileUploadProgress(file: position + 1, total: waiting.count))
            let stored = try await uploader.upload(attachment)
            keptUploads[attachment.id] = KeptUpload(id: stored.id, at: clock())
            ready.attachments[index].uploadId = stored.id
        }
        return ready
    }

    /// The message is in the outbox, or the server will not have its
    /// uploads: either way they are not offered to another try.
    private func forgetUploads(of draft: ComposeDraft) {
        for attachment in draft.attachments {
            keptUploads[attachment.id] = nil
        }
    }

    @discardableResult
    public func retract(_ id: String) async throws -> OutboxRecord {
        try await outbound.retract(id)
    }

    // MARK: - Drafts

    /// The messages being written, the one changed last first. They are on
    /// this phone only, and the server is never asked about them.
    public func drafts() async throws -> [SavedDraft] {
        try await store.drafts()
    }

    public func saveDraft(_ draft: SavedDraft) async throws {
        try await store.saveDraft(draft)
    }

    public func deleteDraft(id: String) async throws {
        try await store.deleteDraft(id: id)
    }

    // MARK: - Queue

    public func outboxRows() async throws -> [OutboxRecord] {
        try await outbound.outbox()
    }

    public func remainingRetractWindow(_ id: String) async -> TimeInterval? {
        await outbound.remainingRetractWindow(id)
    }

    /// Local rows the device owns plus server rows it has not seen yet. A
    /// server read failure is non-fatal: the local outbox still shows.
    public func queueItems() async throws -> [MobileQueueItem] {
        let local = try await outbound.outbox()
        let server: [OutboundQueueRow]
        if let queueSource {
            server = (try? await queueSource.outboundQueue()) ?? []
        } else {
            server = []
        }
        return MobileOutbound.queueItems(local: local, server: server)
    }

    /// Sends the scheduled messages whose time has come, where the queue is
    /// the phone's own, and brings the outbox in line with what happened.
    /// Returns how many rows changed.
    @discardableResult
    public func releaseDue() async -> Int {
        guard let queueSource, let rows = try? await queueSource.sendDue(), !rows.isEmpty else {
            return 0
        }
        let local = (try? await store.outbox()) ?? []
        for row in rows {
            guard var record = local.first(where: { $0.serverId == row.id }) else { continue }
            switch row.state {
            case .sent:
                record.state = .sent
                record.lastError = nil
            case .failed:
                record.state = .failed
                record.lastError = row.lastError
            default:
                continue
            }
            try? await store.saveOutbox(record)
        }
        return rows.count
    }

    /// The banner for the newest send on this device.
    public func banner() async throws -> RetractBannerState? {
        let rows = try await outbound.outbox()
        guard let newest = rows.max(by: { $0.createdAt < $1.createdAt }) else {
            return nil
        }
        let remaining = await outbound.remainingRetractWindow(newest.id)
        return RetractBannerState(record: newest, remaining: remaining)
    }

    @discardableResult
    public func cancel(item: MobileQueueItem) async throws -> MobileQueueItem {
        if let localOutboxId = item.localOutboxId {
            let record = try await outbound.cancelScheduled(localOutboxId)
            return MobileOutbound.item(for: record) ?? item
        }
        guard let queueId = item.queueId, let queueSource else {
            throw MobileMailboxError.missingServerID
        }
        let row = try await queueSource.cancelScheduledSend(
            id: queueId,
            idempotencyKey: MobileOutbound.cancelKey(queueId: queueId)
        )
        return MobileOutbound.item(for: row) ?? item
    }

    @discardableResult
    public func retract(item: MobileQueueItem) async throws -> MobileQueueItem {
        if item.state == .holding, let localOutboxId = item.localOutboxId {
            let record = try await outbound.retract(localOutboxId)
            return MobileOutbound.item(for: record) ?? item
        }
        guard let queueId = item.queueId, let queueSource else {
            throw MobileMailboxError.missingServerID
        }
        let row = try await queueSource.retractSend(
            id: queueId,
            idempotencyKey: MobileOutbound.retractKey(queueId: queueId)
        )
        return MobileOutbound.item(for: row) ?? item
    }
}
