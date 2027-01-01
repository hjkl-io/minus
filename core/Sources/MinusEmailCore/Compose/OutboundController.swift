import Foundation

public enum OutboundError: Error, Equatable, Sendable {
    case emptyDraft
    case notFound
    case retractWindowClosed
    case missingServerID
    case notRetryable
}

public enum OutboundEvent: Equatable, Sendable {
    case created(OutboxRecord)
    case releasing(OutboxRecord)
    case sent(OutboxRecord)
    case scheduled(OutboxRecord)
    case cancelled(OutboxRecord)
    case failed(OutboxRecord)
}

public protocol OutboundSending: Sendable {
    func sendMessage(_ input: SendMessageInput) async throws -> SendMessagePayload
    func scheduleSend(_ input: ScheduleSendInput) async throws -> SendMessagePayload
    func cancelScheduledSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow
}

extension GraphQLClient: OutboundSending {
    public func sendMessage(_ input: SendMessageInput) async throws -> SendMessagePayload {
        try await execute(SendMessageMutation.self, variables: .init(input: input)).sendMessage
    }

    public func scheduleSend(_ input: ScheduleSendInput) async throws -> SendMessagePayload {
        try await execute(ScheduleSendMutation.self, variables: .init(input: input)).scheduleSend
    }

    public func cancelScheduledSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        try await execute(
            CancelScheduledSendMutation.self,
            variables: .init(id: id, idempotencyKey: idempotencyKey)
        ).cancelScheduledSend
    }
}

public protocol OutboundClock: Sendable {
    func now() async -> Date
    func sleep(until date: Date) async throws
}

public struct SystemOutboundClock: OutboundClock {
    public init() {}

    public func now() async -> Date {
        Date()
    }

    public func sleep(until date: Date) async throws {
        let interval = date.timeIntervalSinceNow
        guard interval > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
    }
}

private final class OutboundEventBus: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<OutboundEvent>.Continuation] = [:]

    func makeStream() -> AsyncStream<OutboundEvent> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock()
            continuations[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations[id] = nil
                self.lock.unlock()
            }
        }
    }

    func publish(_ event: OutboundEvent) {
        lock.lock()
        let streams = Array(continuations.values)
        lock.unlock()
        for stream in streams {
            stream.yield(event)
        }
    }
}

/// The client half of the outbound queue. `send` shows an optimistic sent state
/// and holds the message locally for the retract window (default 5s).
/// Releasing after the window uses the durable queue's idempotency key,
/// so a crash or retry cannot duplicate a message.
public actor OutboundController {
    private let store: LocalStore
    private let sender: OutboundSending
    private let clock: OutboundClock
    private let accountId: String
    private let retractWindow: TimeInterval
    private let recorder: LatencyRecorder?
    private let makeID: @Sendable () -> String
    private let bus = OutboundEventBus()
    private var releaseTasks: [String: Task<Void, Never>] = [:]
    private var releaseGenerations: [String: Int] = [:]
    private static let maxReleaseAttempts = 3
    /// Delays after the first and second failed attempt. A third failure is
    /// terminal, so there is no third delay.
    private static let releaseBackoff: [TimeInterval] = [1, 2]

    public init(
        store: LocalStore,
        sender: OutboundSending,
        accountId: String,
        clock: OutboundClock = SystemOutboundClock(),
        retractWindow: TimeInterval = 5,
        recorder: LatencyRecorder? = nil,
        makeID: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.store = store
        self.sender = sender
        self.accountId = accountId
        self.clock = clock
        self.retractWindow = max(0, min(retractWindow, 30))
        self.recorder = recorder
        self.makeID = makeID
    }

    public func events() -> AsyncStream<OutboundEvent> {
        bus.makeStream()
    }

    /// Optimistic send. Returns immediately with a `pendingRetract` row whose
    /// release is scheduled at the end of the retract window.
    @discardableResult
    public func send(_ draft: ComposeDraft) async throws -> OutboxRecord {
        guard !draft.isEmpty else { throw OutboundError.emptyDraft }
        let clockStart = ContinuousClock().now
        let now = await clock.now()
        let id = makeID()
        let record = OutboxRecord(
            id: id,
            draft: draft,
            state: .pendingRetract,
            releaseAt: now.addingTimeInterval(retractWindow),
            createdAt: now,
            idempotencyKey: "send:\(id)"
        )
        try await store.saveOutbox(record)
        bus.publish(.created(record))
        await recorder?.record(
            .sendOptimistic,
            duration: ContinuousClock().now - clockStart
        )
        scheduleRelease(id: id, at: record.releaseAt ?? now)
        return record
    }

    /// Retract before the client releases the message. After the window, this
    /// fails honestly: Gmail has the message and it cannot be recalled. The
    /// `pendingRetract -> cancelled` transition is a store compare-and-set, so
    /// it cannot race a release that is already claiming the same row.
    @discardableResult
    public func retract(_ id: String) async throws -> OutboxRecord {
        guard let record = try await store.transitionOutbox(
            id: id,
            from: [.pendingRetract],
            to: .cancelled
        ) else {
            guard try await store.outbox(id: id) != nil else {
                throw OutboundError.notFound
            }
            throw OutboundError.retractWindowClosed
        }
        cancelReleaseTask(id)
        bus.publish(.cancelled(record))
        return record
    }

    /// `⌘Z` targets the most recent send that is still inside its window.
    @discardableResult
    public func retractLatest() async throws -> OutboxRecord? {
        let pending = try await store.outbox()
            .filter { $0.state == .pendingRetract }
            .sorted { $0.createdAt > $1.createdAt }
        guard let latest = pending.first else { return nil }
        return try await retract(latest.id)
    }

    /// Explicit retry for a release whose automatic budget was exhausted. The
    /// stable idempotency key makes a repeat safe even if the first attempt
    /// reached the server.
    @discardableResult
    public func retry(_ id: String) async throws -> OutboxRecord {
        guard let record = try await store.outbox(id: id) else {
            throw OutboundError.notFound
        }
        guard record.state == .failed, record.idempotencyKey.hasPrefix("send:") else {
            throw OutboundError.notRetryable
        }
        cancelReleaseTask(id)
        guard let claimed = try await claimForRelease(id, resetAttempts: true) else {
            guard let latest = try await store.outbox(id: id) else {
                throw OutboundError.notFound
            }
            return latest
        }
        bus.publish(.releasing(claimed))
        switch await performRelease(claimed) {
        case .finished:
            cancelReleaseTask(id)
        case .retry(let next):
            scheduleRelease(id: id, at: next)
        }
        guard let latest = try await store.outbox(id: id) else {
            throw OutboundError.notFound
        }
        return latest
    }

    @discardableResult
    public func schedule(_ draft: ComposeDraft, at date: Date) async throws -> OutboxRecord {
        guard !draft.isEmpty else { throw OutboundError.emptyDraft }
        let now = await clock.now()
        let id = makeID()
        let record = OutboxRecord(
            id: id,
            draft: draft,
            state: .scheduled,
            releaseAt: date,
            createdAt: now,
            idempotencyKey: "schedule:\(id)",
            scheduledAt: date
        )
        // Persist before the network call. If the process stops after the
        // server accepts the row, the same idempotency key is already on disk,
        // so `resume` can find it or recreate it instead of stranding a
        // server-side scheduled send.
        try await store.saveOutbox(record)
        return try await submitSchedule(record)
    }

    @discardableResult
    private func submitSchedule(_ record: OutboxRecord) async throws -> OutboxRecord {
        do {
            let payload = try await sender.scheduleSend(scheduleInput(for: record))
            var scheduled = record
            scheduled.serverId = payload.row.id
            try await store.saveOutbox(scheduled)
            bus.publish(.scheduled(scheduled))
            return scheduled
        } catch {
            var failed = record
            failed.state = .failed
            failed.lastError = Self.note(for: error)
            try? await store.saveOutbox(failed)
            bus.publish(.failed(failed))
            throw error
        }
    }

    private func scheduleInput(for record: OutboxRecord) -> ScheduleSendInput {
        ScheduleSendInput(
            accountId: accountId,
            to: record.draft.to,
            cc: record.draft.cc,
            bcc: record.draft.bcc,
            subject: record.draft.subject,
            body: MessageBodyInput(text: record.draft.bodyText, html: record.draft.bodyHtml),
            scheduledAt: GraphQLDateTime(record.scheduledAt ?? record.releaseAt ?? record.createdAt),
            inReplyToMessageId: record.draft.inReplyToMessageId,
            sendAndArchive: record.draft.sendAndArchive,
            idempotencyKey: record.idempotencyKey,
            clientIdempotencyKey: record.id,
            from: record.draft.from,
            attachmentIds: record.draft.attachmentUploadIds,
            forwardAttachmentIds: record.draft.forwardAttachmentIds
        )
    }

    /// What a failed send says in the outbox. When the server refused the
    /// message its own words are kept: they are written for the reader.
    private static func note(for error: Error) -> String {
        if let refused = error as? GraphQLClientError,
           case .graphQL(let messages) = refused,
           let first = messages.first {
            return first
        }
        return String(describing: error)
    }

    @discardableResult
    public func cancelScheduled(_ id: String) async throws -> OutboxRecord {
        guard var record = try await store.outbox(id: id) else {
            throw OutboundError.notFound
        }
        guard let serverId = record.serverId else {
            throw OutboundError.missingServerID
        }
        _ = try await sender.cancelScheduledSend(
            id: serverId,
            idempotencyKey: "cancel:\(record.idempotencyKey)"
        )
        record.state = .cancelled
        try await store.saveOutbox(record)
        bus.publish(.cancelled(record))
        return record
    }

    public func remainingRetractWindow(_ id: String) async -> TimeInterval? {
        guard let record = try? await store.outbox(id: id),
              record.state == .pendingRetract,
              let deadline = record.releaseAt
        else { return nil }
        let remaining = deadline.timeIntervalSince(await clock.now())
        return remaining > 0 ? remaining : nil
    }

    public func outbox() async throws -> [OutboxRecord] {
        try await store.outbox()
    }

    /// Called at launch. Restores any retract window that was paused by a
    /// normal quit, re-arms the rest, holds rows whose window elapsed without
    /// a clean suspend for a fresh window, and gives a failed release one more
    /// bounded chance. Idempotency keys make the release safe to repeat.
    public func resume() async {
        guard let records = try? await store.outbox() else { return }
        let now = await clock.now()
        for record in records {
            switch record.state {
            case .pendingRetract:
                if let paused = record.pausedRemaining, paused > 0 {
                    // The app quit with retract time left. The window was
                    // paused, so restart it from the saved remaining time.
                    var resumed = record
                    resumed.releaseAt = now.addingTimeInterval(paused)
                    resumed.pausedRemaining = nil
                    try? await store.saveOutbox(resumed)
                    bus.publish(.created(resumed))
                    scheduleRelease(id: resumed.id, at: resumed.releaseAt ?? now)
                } else if let deadline = record.releaseAt, deadline <= now {
                    // The process stopped without a clean suspend, so the
                    // release never ran. Hold the message for a fresh window
                    // and surface the banner instead of sending silently.
                    var refreshed = record
                    refreshed.releaseAt = now.addingTimeInterval(retractWindow)
                    refreshed.pausedRemaining = nil
                    try? await store.saveOutbox(refreshed)
                    bus.publish(.created(refreshed))
                    scheduleRelease(id: refreshed.id, at: refreshed.releaseAt ?? now)
                } else if let deadline = record.releaseAt {
                    scheduleRelease(id: record.id, at: deadline)
                }
            case .releasing:
                scheduleRelease(id: record.id, at: now)
            case .scheduled:
                guard record.serverId == nil,
                      record.idempotencyKey.hasPrefix("schedule:")
                else { continue }
                // The row was persisted before the server call, so a crash can
                // leave it without a server id. Re-issue with the same
                // idempotency key; the server creates or deduplicates it.
                _ = try? await submitSchedule(record)
            case .failed:
                guard record.idempotencyKey.hasPrefix("send:"),
                      (record.releaseAttempts ?? 0) < Self.maxReleaseAttempts
                else { continue }
                scheduleRelease(id: record.id, at: max(now, record.nextRetryAt ?? now))
            case .sent, .cancelled:
                continue
            }
        }
    }

    private enum ReleaseOutcome {
        case finished
        case retry(at: Date)
    }

    /// Called on a clean quit. Saves the remaining retract time for every
    /// pending send so the next launch can restore it instead of releasing
    /// while the app is closed.
    public func suspend() async {
        guard let records = try? await store.outbox() else { return }
        let now = await clock.now()
        for record in records where record.state == .pendingRetract {
            guard let deadline = record.releaseAt else { continue }
            let remaining = deadline.timeIntervalSince(now)
            guard remaining > 0 else { continue }
            var paused = record
            paused.pausedRemaining = remaining
            try? await store.saveOutbox(paused)
        }
    }

    private func scheduleRelease(id: String, at date: Date) {
        cancelReleaseTask(id)
        let generation = (releaseGenerations[id] ?? 0) + 1
        releaseGenerations[id] = generation
        let clock = self.clock
        let bus = self.bus
        releaseTasks[id] = Task { [weak self] in
            var when = date
            while !Task.isCancelled {
                try? await clock.sleep(until: when)
                if Task.isCancelled { return }
                guard let self else { return }
                guard let claimed = try? await self.claimForRelease(
                    id,
                    resetAttempts: false
                ) else {
                    await self.finishRelease(id, generation: generation)
                    return
                }
                bus.publish(.releasing(claimed))
                switch await self.performRelease(claimed) {
                case .finished:
                    await self.finishRelease(id, generation: generation)
                    return
                case .retry(let next):
                    when = next
                }
            }
        }
    }

    private func cancelReleaseTask(_ id: String) {
        releaseTasks[id]?.cancel()
        releaseTasks[id] = nil
        // Keep the generation counter. A cancelled task can still be finishing
        // `performRelease`, and resetting to nil would let its stale
        // `finishRelease` clear a freshly scheduled task's slot.
    }

    private func finishRelease(_ id: String, generation: Int) {
        guard releaseGenerations[id] == generation else { return }
        releaseTasks[id] = nil
        releaseGenerations[id] = nil
    }

    private func claimForRelease(
        _ id: String,
        resetAttempts: Bool
    ) async throws -> OutboxRecord? {
        try await store.transitionOutbox(
            id: id,
            from: [.pendingRetract, .releasing, .failed],
            to: .releasing,
            update: { record in
                record.releaseAttempts = resetAttempts
                    ? 1
                    : (record.releaseAttempts ?? 0) + 1
                record.nextRetryAt = nil
            }
        )
    }

    private func performRelease(_ record: OutboxRecord) async -> ReleaseOutcome {
        do {
            let payload = try await sender.sendMessage(
                SendMessageInput(
                    accountId: accountId,
                    to: record.draft.to,
                    cc: record.draft.cc,
                    bcc: record.draft.bcc,
                    subject: record.draft.subject,
                    body: MessageBodyInput(text: record.draft.bodyText, html: record.draft.bodyHtml),
                    inReplyToMessageId: record.draft.inReplyToMessageId,
                    sendAndArchive: record.draft.sendAndArchive,
                    idempotencyKey: record.idempotencyKey,
                    clientIdempotencyKey: record.id,
                    from: record.draft.from,
                    attachmentIds: record.draft.attachmentUploadIds,
                    forwardAttachmentIds: record.draft.forwardAttachmentIds
                )
            )
            var sent = record
            sent.state = .sent
            sent.serverId = payload.row.id
            sent.lastError = nil
            sent.nextRetryAt = nil
            try? await store.saveOutbox(sent)
            bus.publish(.sent(sent))
            return .finished
        } catch {
            var failed = record
            failed.state = .failed
            failed.lastError = Self.note(for: error)
            let attempts = failed.releaseAttempts ?? 1
            guard attempts < Self.maxReleaseAttempts else {
                failed.nextRetryAt = nil
                try? await store.saveOutbox(failed)
                bus.publish(.failed(failed))
                return .finished
            }
            let index = min(attempts - 1, Self.releaseBackoff.count - 1)
            let next = (await clock.now())
                .addingTimeInterval(Self.releaseBackoff[index])
            failed.nextRetryAt = next
            try? await store.saveOutbox(failed)
            bus.publish(.failed(failed))
            return .retry(at: next)
        }
    }
}
