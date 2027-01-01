import XCTest
@testable import MinusEmailCore

final class OptimisticTriageTests: XCTestCase {
    func testAppliesLocallyThenConfirmsWithServer() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([Fixtures.summary(id: "one")])
        let sender = FakeTriageSender()
        let recorder = LatencyRecorder()
        let controller = OptimisticTriageController(
            store: store,
            sender: sender,
            recorder: recorder,
            makeID: { "fixed-id" }
        )

        let confirmation = try await controller.apply(.archive, threadIds: ["one"])
        XCTAssertEqual(confirmation.payload.action, .archive)

        let inbox = try await store.summaries(in: .inbox)
        XCTAssertTrue(inbox.isEmpty)
        let archived = try await store.summaries(in: .archived)
        XCTAssertEqual(archived.map(\.id), ["one"])

        let inputs = await sender.inputs
        XCTAssertEqual(inputs.first?.idempotencyKey, "triage:fixed-id")
        let samples = await recorder.values(for: .triageServerConfirm)
        XCTAssertEqual(samples.count, 1)
    }

    func testFailureRestoresPreviousState() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([Fixtures.summary(id: "one", unread: true)])
        let sender = FakeTriageSender()
        await sender.setError(GraphQLClientError.httpStatus(500))
        let controller = OptimisticTriageController(store: store, sender: sender)

        do {
            _ = try await controller.apply(.archive, threadIds: ["one"])
            XCTFail("expected the server error to surface")
        } catch {
            // expected
        }

        let inbox = try await store.summaries(in: .inbox)
        XCTAssertEqual(inbox.map(\.id), ["one"])
        XCTAssertEqual(inbox.first?.unread, true)
        let archived = try await store.summaries(in: .archived)
        XCTAssertTrue(archived.isEmpty)
    }

    func testUnknownThreadIsIgnoredButStillSent() async throws {
        let store = try LocalStore.inMemory()
        let sender = FakeTriageSender()
        let controller = OptimisticTriageController(store: store, sender: sender)

        _ = try await controller.apply(.star, threadIds: ["missing"])
        let inputs = await sender.inputs
        XCTAssertEqual(inputs.first?.threadIds, ["missing"])
    }

    func testFailureRollbackKeepsOverlappingTriageChange() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([Fixtures.summary(id: "one", unread: true, starred: false)])
        let sender = ConcurrentFailingTriageSender(store: store, action: .star)
        let controller = OptimisticTriageController(store: store, sender: sender)

        do {
            _ = try await controller.apply(.archive, threadIds: ["one"])
            XCTFail("expected the server error to surface")
        } catch {
            // expected
        }

        let inbox = try await store.summaries(in: .inbox)
        XCTAssertEqual(inbox.map(\.id), ["one"])
        XCTAssertEqual(inbox.first?.starred, true)
        XCTAssertEqual(inbox.first?.unread, true)
        let archived = try await store.summaries(in: .archived)
        XCTAssertTrue(archived.isEmpty)
    }

    func testFailureRollbackKeepsConcurrentChangeToSameField() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([Fixtures.summary(id: "one", unread: true)])
        let sender = ConcurrentFailingTriageSender(store: store, action: .markUnread)
        let controller = OptimisticTriageController(store: store, sender: sender)

        do {
            _ = try await controller.apply(.markRead, threadIds: ["one"])
            XCTFail("expected the server error to surface")
        } catch {
            // expected
        }

        let inbox = try await store.summaries(in: .inbox)
        XCTAssertEqual(inbox.first?.unread, true)
    }
}

actor ConcurrentFailingTriageSender: TriageSending {
    private let store: LocalStore
    private let action: TriageAction

    init(store: LocalStore, action: TriageAction) {
        self.store = store
        self.action = action
    }

    func triage(_ input: TriageInput) async throws -> TriagePayload {
        _ = try await store.applyTriage(action, threadIds: input.threadIds)
        throw GraphQLClientError.httpStatus(503)
    }
}
