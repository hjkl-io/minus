import XCTest
@testable import MinusEmailCore

final class ThreadPlacementTests: XCTestCase {
    private func system(_ name: String) -> MailLabel {
        Fixtures.label(id: "label-\(name)", name: name, kind: .system)
    }

    func testLabelsDecideTheLocation() {
        XCTAssertEqual(
            Fixtures.summary(id: "a", labels: [system("INBOX"), system("UNREAD")]).serverLocation,
            .inbox
        )
        XCTAssertEqual(Fixtures.summary(id: "a", labels: [system("SENT")]).serverLocation, .archived)
        XCTAssertEqual(
            Fixtures.summary(id: "a", labels: [system("CATEGORY_UPDATES")]).serverLocation,
            .archived
        )
        XCTAssertEqual(
            Fixtures.summary(id: "a", labels: [system("INBOX"), system("TRASH")]).serverLocation,
            .trashed
        )
    }

    func testNoGmailLabelMeansNoOpinion() {
        XCTAssertNil(Fixtures.summary(id: "a", labels: []).serverLocation)
        XCTAssertNil(Fixtures.summary(id: "a", labels: [system("Work")]).serverLocation)
        XCTAssertNil(
            Fixtures.summary(
                id: "a",
                labels: [Fixtures.label(id: "u", name: "INBOX", kind: .user)]
            ).serverLocation
        )
    }

    func testUpsertFilesThreadsByTheirLabels() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([
            Fixtures.summary(id: "inbox", labels: [system("INBOX")]),
            Fixtures.summary(id: "sent", labels: [system("SENT")]),
            Fixtures.summary(id: "sample", labels: []),
        ])
        let inbox = try await store.summaries(in: .inbox).map(\.id).sorted()
        XCTAssertEqual(inbox, ["inbox", "sample"])
        let archived = try await store.summaries(in: .archived).map(\.id)
        XCTAssertEqual(archived, ["sent"])
    }

    func testALaterUpsertMovesTheThread() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([Fixtures.summary(id: "one", labels: [system("INBOX")])])

        // Archived somewhere else.
        try await store.upsert([Fixtures.summary(id: "one", labels: [system("CATEGORY_PERSONAL")])])
        let afterArchive = try await store.summaries(in: .inbox)
        XCTAssertTrue(afterArchive.isEmpty)

        // A summary with no Gmail label leaves the thread where it is.
        try await store.upsert([Fixtures.summary(id: "one", labels: [])])
        let afterBare = try await store.summaries(in: .inbox)
        XCTAssertTrue(afterBare.isEmpty)

        // Back in the inbox, as after a snooze ends.
        try await store.upsert([Fixtures.summary(id: "one", labels: [system("INBOX")])])
        let afterReturn = try await store.summaries(in: .inbox).map(\.id)
        XCTAssertEqual(afterReturn, ["one"])
    }

    /// Mail a service sent with no label at all is archived mail that was
    /// read and never sorted, not new mail.
    func testMailFromAServiceWithoutLabelsIsArchived() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert(
            [
                Fixtures.summary(id: "bare", labels: []),
                Fixtures.summary(id: "labelled", labels: [MailLabel(id: "w", name: "Work", kind: .user, color: nil, unreadCount: 0)]),
                Fixtures.summary(id: "inbox", labels: [system("INBOX")]),
            ],
            fromService: true
        )
        let inbox = try await store.summaries(in: .inbox).map(\.id)
        XCTAssertEqual(inbox, ["inbox"])
        let archived = try await store.summaries(in: .archived).map(\.id).sorted()
        XCTAssertEqual(archived, ["bare", "labelled"])

        // Archived and read elsewhere: every label is gone, and so is the
        // thread from the inbox.
        try await store.upsert([Fixtures.summary(id: "inbox", labels: [])], fromService: true)
        let after = try await store.summaries(in: .inbox)
        XCTAssertTrue(after.isEmpty)
    }

    /// What an earlier version put in the inbox by mistake leaves it, once.
    func testUnlabelledMailFiledInTheInboxIsPutRightOnce() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([
            Fixtures.summary(id: "bare", labels: []),
            Fixtures.summary(id: "inbox", labels: [system("INBOX")]),
        ])
        let before = try await store.summaries(in: .inbox).map(\.id).sorted()
        XCTAssertEqual(before, ["bare", "inbox"])

        let moved = try await store.refileUnlabelledOnce()
        XCTAssertEqual(moved, 1)
        let after = try await store.summaries(in: .inbox).map(\.id)
        XCTAssertEqual(after, ["inbox"])

        // A second run leaves alone what has been filed since.
        try await store.upsert([Fixtures.summary(id: "sample", labels: [])])
        let again = try await store.refileUnlabelledOnce()
        XCTAssertEqual(again, 0)
        let kept = try await store.summaries(in: .inbox).map(\.id).sorted()
        XCTAssertEqual(kept, ["inbox", "sample"])
    }
}
