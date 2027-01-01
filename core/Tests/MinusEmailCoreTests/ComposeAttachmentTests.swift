import XCTest
@testable import MinusEmailCore

final class ComposeAttachmentTests: XCTestCase {
    private let file = ComposeAttachment(
        id: "local-1",
        filename: "Report.pdf",
        contentType: "application/pdf",
        sizeBytes: 1_200,
        uploadId: "upload-1"
    )
    private let waiting = ComposeAttachment(
        id: "local-2",
        filename: "Photo 1.jpg",
        contentType: "image/jpeg",
        sizeBytes: 900
    )
    private let forwarded = ComposeAttachment(
        id: "forward:attachment-9",
        filename: "Invoice.pdf",
        contentType: "application/pdf",
        sizeBytes: 4_000,
        forwardedAttachmentId: "attachment-9"
    )

    private func makeSystem() throws -> (LocalStore, FakeOutboundSender, TestClock, OutboundController) {
        let store = try LocalStore.inMemory()
        let sender = FakeOutboundSender()
        let clock = TestClock(Fixtures.baseDate)
        let controller = OutboundController(
            store: store,
            sender: sender,
            accountId: "account-1",
            clock: clock,
            retractWindow: 5,
            makeID: { "fixed-id" }
        )
        return (store, sender, clock, controller)
    }

    // MARK: - What phones already hold

    func testADraftWrittenBeforeAttachmentsDecodesWithNone() throws {
        let json = """
        {"to":["ada@example.com"],"cc":[],"bcc":["grace@example.com"],"subject":"Hi",
         "bodyText":"Body","inReplyToMessageId":"message-2","sendAndArchive":false,
         "from":"me@example.com"}
        """
        let draft = try JSONDecoder().decode(ComposeDraft.self, from: Data(json.utf8))

        XCTAssertEqual(
            draft,
            ComposeDraft(
                to: ["ada@example.com"],
                bcc: ["grace@example.com"],
                subject: "Hi",
                bodyText: "Body",
                inReplyToMessageId: "message-2",
                sendAndArchive: false,
                from: "me@example.com"
            )
        )
        XCTAssertTrue(draft.attachments.isEmpty)
    }

    func testAnOutboxRowWrittenBeforeAttachmentsStillDecodes() throws {
        let json = """
        {"id":"send-1","state":"failed","createdAt":700000000,"idempotencyKey":"send:send-1",
         "lastError":"network down","releaseAttempts":3,
         "draft":{"to":["ada@example.com"],"cc":[],"bcc":[],"subject":"Hi","bodyText":"Body",
                  "sendAndArchive":true}}
        """
        let record = try JSONDecoder().decode(OutboxRecord.self, from: Data(json.utf8))

        XCTAssertEqual(record.id, "send-1")
        XCTAssertEqual(record.state, .failed)
        XCTAssertEqual(record.draft.subject, "Hi")
        XCTAssertTrue(record.draft.attachments.isEmpty)
        XCTAssertNil(record.draft.attachmentUploadIds)
        XCTAssertNil(record.draft.forwardAttachmentIds)
    }

    func testASavedDraftWrittenBeforeAttachmentsStillDecodes() throws {
        let json = """
        {"id":"draft-1","kind":"reply","threadId":"thread-1","messageId":"message-2",
         "isInline":false,"signature":"Me","updatedAt":700000000,
         "draft":{"to":["ada@example.com"],"cc":[],"bcc":[],"subject":"Re: Hi",
                  "bodyText":"Typed","inReplyToMessageId":"message-2","sendAndArchive":false},
         "opening":{"to":["ada@example.com"],"cc":[],"bcc":[],"subject":"Re: Hi",
                    "bodyText":"> Hi","inReplyToMessageId":"message-2","sendAndArchive":false}}
        """
        let saved = try JSONDecoder().decode(SavedDraft.self, from: Data(json.utf8))

        XCTAssertEqual(saved.id, "draft-1")
        XCTAssertEqual(saved.kind, .reply)
        XCTAssertEqual(saved.draft.bodyText, "Typed")
        XCTAssertTrue(saved.draft.attachments.isEmpty)
        XCTAssertTrue(saved.opening.attachments.isEmpty)
    }

    func testAttachmentsSurviveBeingStored() async throws {
        let store = try LocalStore.inMemory()
        let draft = ComposeDraft(
            to: ["ada@example.com"],
            subject: "Files",
            sendAndArchive: false,
            attachments: [file, waiting, forwarded]
        )
        let saved = SavedDraft(
            id: "draft-1",
            draft: draft,
            kind: .forward,
            opening: ComposeDraft(to: [], attachments: [forwarded]),
            updatedAt: Fixtures.baseDate
        )
        try await store.saveDraft(saved)

        let read = try await store.draft(id: "draft-1")
        XCTAssertEqual(read, saved)
        XCTAssertEqual(read?.draft.attachments.map(\.id), ["local-1", "local-2", "forward:attachment-9"])
    }

    // MARK: - What the server is told

    func testAMessageNamesItsUploadsAndItsForwardsSeparately() {
        let draft = ComposeDraft(to: ["ada@example.com"], attachments: [file, waiting, forwarded])

        XCTAssertEqual(draft.attachmentUploadIds, ["upload-1"], "a file not uploaded yet has no id to send")
        XCTAssertEqual(draft.forwardAttachmentIds, ["attachment-9"])
        XCTAssertNil(ComposeDraft(to: ["ada@example.com"]).attachmentUploadIds)
        XCTAssertNil(ComposeDraft(to: ["ada@example.com"]).forwardAttachmentIds)
    }

    func testAMessageWithOnlyAnAttachmentIsNotEmpty() {
        XCTAssertTrue(ComposeDraft(to: []).isEmpty)
        XCTAssertFalse(ComposeDraft(to: [], attachments: [file]).isEmpty)
    }

    func testSendCarriesTheAttachmentIds() async throws {
        let (_, sender, clock, controller) = try makeSystem()
        let draft = ComposeDraft(
            to: ["ada@example.com"],
            subject: "Files",
            bodyText: "Body",
            attachments: [file, forwarded]
        )
        _ = try await controller.send(draft)

        await clock.advance(by: 5.1)
        try await waitUntil { await sender.sent.count == 1 }

        let sent = await sender.sent
        XCTAssertEqual(sent.first?.attachmentIds, ["upload-1"])
        XCTAssertEqual(sent.first?.forwardAttachmentIds, ["attachment-9"])
    }

    func testAMessageWithoutAttachmentsIsSentAsBefore() async throws {
        let (_, sender, clock, controller) = try makeSystem()
        _ = try await controller.send(ComposeDraft(to: ["ada@example.com"], subject: "Hi", bodyText: "Body"))

        await clock.advance(by: 5.1)
        try await waitUntil { await sender.sent.count == 1 }

        let sent = await sender.sent
        XCTAssertNil(sent.first?.attachmentIds)
        XCTAssertNil(sent.first?.forwardAttachmentIds)
    }

    func testARetriedSendCarriesTheSameAttachmentIds() async throws {
        let (store, sender, clock, controller) = try makeSystem()
        await sender.setSendError(GraphQLClientError.httpStatus(502))
        let draft = ComposeDraft(
            to: ["ada@example.com"],
            subject: "Files",
            bodyText: "Body",
            attachments: [file, forwarded]
        )
        let record = try await controller.send(draft)

        await clock.advance(by: 5.1)
        try await waitUntil {
            let saved = try? await store.outbox(id: record.id)
            return saved?.state == .failed && saved?.releaseAttempts == 1
        }

        await sender.setSendError(nil)
        await clock.advance(by: 1.1)
        try await waitUntil { await sender.sent.count == 2 }

        let sent = await sender.sent
        XCTAssertEqual(sent.map(\.attachmentIds), [["upload-1"], ["upload-1"]])
        XCTAssertEqual(sent.map(\.forwardAttachmentIds), [["attachment-9"], ["attachment-9"]])
    }

    func testScheduleCarriesTheAttachmentIds() async throws {
        let (_, sender, _, controller) = try makeSystem()
        let draft = ComposeDraft(
            to: ["ada@example.com"],
            subject: "Files",
            bodyText: "Body",
            attachments: [file, forwarded]
        )
        _ = try await controller.schedule(draft, at: Fixtures.baseDate.addingTimeInterval(3_600))

        let scheduled = await sender.scheduled
        XCTAssertEqual(scheduled.first?.attachmentIds, ["upload-1"])
        XCTAssertEqual(scheduled.first?.forwardAttachmentIds, ["attachment-9"])
    }

    func testARefusedSendKeepsTheServersOwnWords() async throws {
        let (store, sender, clock, controller) = try makeSystem()
        let words = "An attached file is no longer available. Remove it and attach it again."
        await sender.setSendError(GraphQLClientError.graphQL(messages: [words]))
        let record = try await controller.send(
            ComposeDraft(to: ["ada@example.com"], bodyText: "Body", attachments: [file])
        )

        await clock.advance(by: 5.1)
        try await waitUntil {
            let saved = try? await store.outbox(id: record.id)
            return saved?.state == .failed
        }

        let saved = try await store.outbox(id: record.id)
        XCTAssertEqual(saved?.lastError, words)
    }
}
