import XCTest
@testable import MinusEmailCore

final class OutboundControllerTests: XCTestCase {
    private let draft = ComposeDraft(
        to: ["ada@example.com"],
        subject: "Hello",
        bodyText: "Body"
    )

    private func makeSystem(
        now: Date = Fixtures.baseDate,
        makeID: @escaping @Sendable () -> String = { "fixed-id" }
    ) throws -> (LocalStore, FakeOutboundSender, TestClock, OutboundController) {
        let store = try LocalStore.inMemory()
        let sender = FakeOutboundSender()
        let clock = TestClock(now)
        let controller = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: clock,
            retractWindow: 5,
            makeID: makeID
        )
        return (store, sender, clock, controller)
    }

    func testSendIsOptimisticAndReleasesAfterWindow() async throws {
        let (store, sender, clock, controller) = try makeSystem()
        let record = try await controller.send(draft)

        XCTAssertEqual(record.state, .pendingRetract)
        XCTAssertEqual(record.idempotencyKey, "send:fixed-id")
        let remaining = await controller.remainingRetractWindow(record.id)
        XCTAssertEqual(try XCTUnwrap(remaining), 5, accuracy: 0.001)

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .pendingRetract)

        await clock.advance(by: 5.1)
        try await waitUntil { await sender.sent.count == 1 }

        let sent = await sender.sent
        XCTAssertEqual(sent.first?.accountId, "account-1")
        XCTAssertEqual(sent.first?.idempotencyKey, "send:fixed-id")
        XCTAssertEqual(sent.first?.clientIdempotencyKey, record.id)

        let final = try await store.outbox(id: record.id)
        XCTAssertEqual(final?.state, .sent)
        XCTAssertEqual(final?.serverId, "server-send-1")
    }

    func testRetractWithinWindowPreventsRelease() async throws {
        let (store, sender, clock, controller) = try makeSystem()
        let record = try await controller.send(draft)

        let retracted = try await controller.retract(record.id)
        XCTAssertEqual(retracted.state, .cancelled)

        await clock.advance(by: 30)
        try await Task.sleep(nanoseconds: 50_000_000)
        let sent = await sender.sent
        XCTAssertTrue(sent.isEmpty)
        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .cancelled)
    }

    func testRetractAfterReleaseIsRefused() async throws {
        let (store, sender, clock, controller) = try makeSystem()
        let record = try await controller.send(draft)
        await clock.advance(by: 5.1)
        try await waitUntil { await sender.sent.count == 1 }

        do {
            _ = try await controller.retract(record.id)
            XCTFail("retract must fail after release")
        } catch let error as OutboundError {
            XCTAssertEqual(error, .retractWindowClosed)
        }
        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .sent)
    }

    func testRetractLatestPicksNewestPendingSend() async throws {
        let counter = IDCounter()
        let (_, sender, clock, controller) = try makeSystem(makeID: { counter.next() })
        let first = try await controller.send(draft)
        let second = try await controller.send(draft)
        XCTAssertNotEqual(first.id, second.id)

        let retracted = try await controller.retractLatest()
        XCTAssertEqual(retracted?.state, .cancelled)

        await clock.advance(by: 6)
        try await waitUntil { await sender.sent.count == 1 }
        let sent = await sender.sent
        XCTAssertEqual(sent.count, 1)
    }

    func testResumeHoldsOverduePendingSendForFreshRetractWindow() async throws {
        let store = try LocalStore.inMemory()
        let sender = FakeOutboundSender()
        let sendClock = TestClock(Fixtures.baseDate)
        let senderController = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: sendClock,
            makeID: { "fixed-id" }
        )
        let record = try await senderController.send(draft)

        let resumeTime = Fixtures.baseDate.addingTimeInterval(10)
        let resumeClock = TestClock(resumeTime)
        let resumeController = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: resumeClock
        )
        await resumeController.resume()

        // The process stopped before releasing, so the message was never sent.
        // Hold it with a fresh window and let the UI show the banner again.
        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .pendingRetract)
        XCTAssertNil(saved?.pausedRemaining)
        let deadline = try XCTUnwrap(saved?.releaseAt)
        XCTAssertEqual(deadline.timeIntervalSince(resumeTime), 5, accuracy: 0.001)
        let remaining = await resumeController.remainingRetractWindow(record.id)
        XCTAssertEqual(try XCTUnwrap(remaining), 5, accuracy: 0.001)
        let sent = await sender.sent
        XCTAssertTrue(sent.isEmpty)

        await resumeClock.advance(by: 5.1)
        try await waitUntil { await sender.sent.count == 1 }
        let final = try await store.outbox(id: record.id)
        XCTAssertEqual(final?.state, .sent)
    }

    func testSuspendPausesRetractWindowAcrossRelaunch() async throws {
        let store = try LocalStore.inMemory()
        let sender = FakeOutboundSender()
        let sendClock = TestClock(Fixtures.baseDate)
        let senderController = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: sendClock,
            makeID: { "fixed-id" }
        )
        let record = try await senderController.send(draft)

        // Quit with 3s left. The app is closed for 100s in wall-clock time.
        await sendClock.advance(by: 2)
        await senderController.suspend()
        let paused = try await store.outbox(id: record.id)
        XCTAssertEqual(paused?.state, .pendingRetract)
        XCTAssertEqual(try XCTUnwrap(paused?.pausedRemaining), 3, accuracy: 0.001)

        let resumeTime = Fixtures.baseDate.addingTimeInterval(100)
        let resumeClock = TestClock(resumeTime)
        let resumeController = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: resumeClock
        )
        await resumeController.resume()

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .pendingRetract)
        XCTAssertNil(saved?.pausedRemaining)
        let deadline = try XCTUnwrap(saved?.releaseAt)
        XCTAssertEqual(deadline.timeIntervalSince(resumeTime), 3, accuracy: 0.001)
        let sent = await sender.sent
        XCTAssertTrue(sent.isEmpty)

        await resumeClock.advance(by: 3.1)
        try await waitUntil { await sender.sent.count == 1 }
        let final = try await store.outbox(id: record.id)
        XCTAssertEqual(final?.state, .sent)
    }

    func testScheduleAndCancelScheduledSend() async throws {
        let (store, sender, _, controller) = try makeSystem()
        let when = Fixtures.baseDate.addingTimeInterval(8 * 60 * 60)
        let record = try await controller.schedule(draft, at: when)

        XCTAssertEqual(record.state, .scheduled)
        XCTAssertEqual(record.serverId, "server-schedule-1")
        let scheduled = await sender.scheduled
        XCTAssertEqual(scheduled.first?.scheduledAt.date, when)
        XCTAssertEqual(scheduled.first?.sendAndArchive, true)

        let cancelled = try await controller.cancelScheduled(record.id)
        XCTAssertEqual(cancelled.state, .cancelled)
        let calls = await sender.cancelled
        XCTAssertEqual(calls.first?.0, "server-schedule-1")

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .cancelled)
    }

    func testFailedReleaseNeedsAttention() async throws {
        let (store, sender, clock, controller) = try makeSystem()
        await sender.setSendError(GraphQLClientError.httpStatus(502))
        let record = try await controller.send(draft)

        await clock.advance(by: 5.1)
        try await waitUntil {
            let saved = try? await store.outbox(id: record.id)
            return saved?.state == .failed
        }

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .failed)
        XCTAssertNotNil(saved?.lastError)
    }

    func testEmptyDraftIsRejected() async throws {
        let (_, _, _, controller) = try makeSystem()
        do {
            _ = try await controller.send(ComposeDraft(to: []))
            XCTFail("expected emptyDraft")
        } catch let error as OutboundError {
            XCTAssertEqual(error, .emptyDraft)
        }
    }

    func testEventsReportCreatedAndSent() async throws {
        let (_, _, clock, controller) = try makeSystem()
        let collector = EventCollector()
        let stream = await controller.events()
        let consumer = Task {
            for await event in stream {
                await collector.append(event)
                if case .sent = event { return }
            }
        }

        _ = try await controller.send(draft)
        await clock.advance(by: 6)
        try await waitUntil(timeout: 2) {
            await collector.hasSent()
        }
        consumer.cancel()

        let events = await collector.all()
        XCTAssertTrue(events.contains { if case .created = $0 { return true }; return false })
        XCTAssertTrue(events.contains { if case .sent = $0 { return true }; return false })
    }

    func testRetractIsRefusedAfterReleaseClaimsTheRow() async throws {
        let (store, sender, _, controller) = try makeSystem()
        let record = try await controller.send(draft)

        let claimed = try await store.transitionOutbox(
            id: record.id,
            from: [.pendingRetract, .releasing, .failed],
            to: .releasing
        )
        XCTAssertEqual(claimed?.state, .releasing)

        do {
            _ = try await controller.retract(record.id)
            XCTFail("retract must fail once release claimed the row")
        } catch let error as OutboundError {
            XCTAssertEqual(error, .retractWindowClosed)
        }
        let sent = await sender.sent
        XCTAssertTrue(sent.isEmpty)
    }

    func testRetractClaimBlocksTheScheduledRelease() async throws {
        let (store, sender, clock, controller) = try makeSystem()
        let record = try await controller.send(draft)

        let cancelled = try await store.transitionOutbox(
            id: record.id,
            from: [.pendingRetract],
            to: .cancelled
        )
        XCTAssertEqual(cancelled?.state, .cancelled)

        await clock.advance(by: 6)
        try await Task.sleep(nanoseconds: 50_000_000)
        let sent = await sender.sent
        XCTAssertTrue(sent.isEmpty)
        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .cancelled)
    }

    func testFailedReleaseRetriesWithBoundedBackoffAndSends() async throws {
        let (store, sender, clock, controller) = try makeSystem()
        await sender.setSendError(GraphQLClientError.httpStatus(502))
        let record = try await controller.send(draft)

        await clock.advance(by: 5.1)
        try await waitUntil {
            let saved = try? await store.outbox(id: record.id)
            return saved?.state == .failed && saved?.releaseAttempts == 1
        }

        await sender.setSendError(nil)
        await clock.advance(by: 1.1)
        try await waitUntil { await sender.sent.count == 2 }

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .sent)
        XCTAssertEqual(saved?.releaseAttempts, 2)
        let sent = await sender.sent
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(Set(sent.map(\.idempotencyKey)), ["send:fixed-id"])
    }

    func testExhaustedReleaseWaitsForExplicitRetry() async throws {
        let (store, sender, clock, controller) = try makeSystem()
        await sender.setSendError(GraphQLClientError.httpStatus(502))
        let record = try await controller.send(draft)

        await clock.advance(by: 5.1)
        try await waitUntil {
            let saved = try? await store.outbox(id: record.id)
            return saved?.state == .failed && saved?.releaseAttempts == 1
        }
        await clock.advance(by: 1.1)
        try await waitUntil {
            let saved = try? await store.outbox(id: record.id)
            return saved?.state == .failed && saved?.releaseAttempts == 2
        }
        await clock.advance(by: 2.1)
        try await waitUntil {
            let saved = try? await store.outbox(id: record.id)
            return saved?.state == .failed && saved?.releaseAttempts == 3
        }

        await clock.advance(by: 30)
        try await Task.sleep(nanoseconds: 50_000_000)
        let exhausted = try await store.outbox(id: record.id)
        XCTAssertEqual(exhausted?.state, .failed)
        XCTAssertNil(exhausted?.nextRetryAt)
        let attemptsBeforeRetry = await sender.sent.count
        XCTAssertEqual(attemptsBeforeRetry, 3)

        await sender.setSendError(nil)
        let retried = try await controller.retry(record.id)
        XCTAssertEqual(retried.state, .sent)
        XCTAssertEqual(retried.releaseAttempts, 1)
        let sent = await sender.sent
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(sent.last?.idempotencyKey, "send:fixed-id")
    }

    func testResumeRetriesFailedReleaseWithinBudget() async throws {
        let store = try LocalStore.inMemory()
        let sender = FakeOutboundSender()
        let clock = TestClock(Fixtures.baseDate.addingTimeInterval(60))
        let record = OutboxRecord(
            id: "failed-1",
            draft: draft,
            state: .failed,
            releaseAt: Fixtures.baseDate,
            createdAt: Fixtures.baseDate,
            idempotencyKey: "send:failed-1",
            lastError: "network down",
            releaseAttempts: 1
        )
        try await store.saveOutbox(record)

        let controller = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: clock
        )
        await controller.resume()
        try await waitUntil { await sender.sent.count == 1 }

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .sent)
    }

    func testResumeLeavesExhaustedFailedRelease() async throws {
        let store = try LocalStore.inMemory()
        let sender = FakeOutboundSender()
        let clock = TestClock(Fixtures.baseDate.addingTimeInterval(60))
        let record = OutboxRecord(
            id: "failed-2",
            draft: draft,
            state: .failed,
            releaseAt: Fixtures.baseDate,
            createdAt: Fixtures.baseDate,
            idempotencyKey: "send:failed-2",
            lastError: "network down",
            releaseAttempts: 3
        )
        try await store.saveOutbox(record)

        let controller = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: clock
        )
        await controller.resume()
        try await Task.sleep(nanoseconds: 50_000_000)

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .failed)
        let sent = await sender.sent
        XCTAssertTrue(sent.isEmpty)
    }

    func testResumeReissuesScheduledRowPersistedBeforeServerAck() async throws {
        let store = try LocalStore.inMemory()
        let sender = FakeOutboundSender()
        let clock = TestClock(Fixtures.baseDate.addingTimeInterval(60))
        let scheduledAt = Fixtures.baseDate.addingTimeInterval(3_600)
        let record = OutboxRecord(
            id: "schedule-crash-1",
            draft: draft,
            state: .scheduled,
            releaseAt: scheduledAt,
            createdAt: Fixtures.baseDate,
            idempotencyKey: "schedule:schedule-crash-1",
            scheduledAt: scheduledAt
        )
        try await store.saveOutbox(record)

        let controller = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: clock
        )
        await controller.resume()
        try await waitUntil { await sender.scheduled.count == 1 }

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.state, .scheduled)
        XCTAssertEqual(saved?.serverId, "server-schedule-1")
        let scheduled = await sender.scheduled
        XCTAssertEqual(scheduled.first?.idempotencyKey, "schedule:schedule-crash-1")
        XCTAssertEqual(scheduled.first?.scheduledAt.date, scheduledAt)
    }

    func testResumeLeavesAcknowledgedScheduledRowAlone() async throws {
        let store = try LocalStore.inMemory()
        let sender = FakeOutboundSender()
        let clock = TestClock(Fixtures.baseDate.addingTimeInterval(60))
        let scheduledAt = Fixtures.baseDate.addingTimeInterval(3_600)
        let record = OutboxRecord(
            id: "schedule-ack-1",
            draft: draft,
            state: .scheduled,
            releaseAt: scheduledAt,
            createdAt: Fixtures.baseDate,
            idempotencyKey: "schedule:schedule-ack-1",
            serverId: "server-schedule-9",
            scheduledAt: scheduledAt
        )
        try await store.saveOutbox(record)

        let controller = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: clock
        )
        await controller.resume()
        try await Task.sleep(nanoseconds: 50_000_000)

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.serverId, "server-schedule-9")
        let scheduled = await sender.scheduled
        XCTAssertTrue(scheduled.isEmpty)
    }

    func testRetryRejectsFailedScheduledSend() async throws {
        let (store, sender, _, controller) = try makeSystem()
        await sender.setScheduleError(GraphQLClientError.httpStatus(500))
        do {
            _ = try await controller.schedule(draft, at: Fixtures.baseDate.addingTimeInterval(3600))
            XCTFail("expected schedule failure")
        } catch {
            // expected
        }
        let saved = try await store.outbox()
        let failed = try XCTUnwrap(saved.first)
        XCTAssertEqual(failed.idempotencyKey, "schedule:fixed-id")

        do {
            _ = try await controller.retry(failed.id)
            XCTFail("a failed scheduled send is not a release retry")
        } catch let error as OutboundError {
            XCTAssertEqual(error, .notRetryable)
        }
        let sent = await sender.sent
        XCTAssertTrue(sent.isEmpty)
    }
}

final class IDCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> String {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return "id-\(value)"
    }
}

actor EventCollector {
    private var events: [OutboundEvent] = []

    func append(_ event: OutboundEvent) {
        events.append(event)
    }

    func hasSent() -> Bool {
        events.contains { if case .sent = $0 { return true }; return false }
    }

    func all() -> [OutboundEvent] {
        events
    }
}
