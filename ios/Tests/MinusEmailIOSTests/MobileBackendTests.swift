import MinusEmailCore
import XCTest
@testable import MinusEmailIOS
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class MobileBackendTests: XCTestCase {
    /// The demo has a mailbox to read and write and a calendar to look at,
    /// and nothing that needs a network: no notifications, no files to fetch.
    func testTheDemoBackendWorksWithoutANetwork() async throws {
        let backend = SampleMobileBackend()

        let delta = try await backend.mail.mailboxDelta(cursor: nil)
        XCTAssertFalse(delta.upserts.isEmpty)
        XCTAssertNotNil(backend.queue)
        XCTAssertNotNil(backend.uploader)
        let week = try await backend.calendar?.calendarEvents(
            from: Date().addingTimeInterval(-86_400), to: Date().addingTimeInterval(86_400)
        )
        XCTAssertEqual(week?.events.isEmpty, false)
        XCTAssertEqual(week?.canWrite, false)
        XCTAssertNil(backend.push)

        do {
            _ = try await backend.downloadAttachment(id: "attachment-1")
            XCTFail("the demo has no files to download")
        } catch {}
        do {
            _ = try await backend.inlineImage(messageID: "message-1", contentID: "logo")
            XCTFail("the demo has no images to fetch")
        } catch {}
    }

    // MARK: - The phone itself

    private func fakeGoogle() -> RoutedGoogle {
        RoutedGoogle { _, path in
            if path == "/profile" {
                return ScriptedGoogle.json(["emailAddress": "Me@Example.com", "historyId": "1000"])
            }
            if path == "/settings/sendAs" {
                let me: [String: Any] = ["sendAsEmail": "me@example.com", "isPrimary": true, "isDefault": true]
                return ScriptedGoogle.json(["sendAs": [me]])
            }
            if path == "/messages/m1?format=full" {
                return ScriptedGoogle.json(GmailFixtures.richMessage())
            }
            if path == "/messages/m1/attachments/att-report" {
                return ScriptedGoogle.json(["size": 4, "data": GmailFixtures.encoded("%PDF")])
            }
            if path == "/messages/m1/attachments/att-logo" {
                return ScriptedGoogle.json(["size": 3, "data": GmailFixtures.encoded("png")])
            }
            return GmailFixtures.notFound()
        }
    }

    /// With the account signed in on the phone, the phone asks Google for
    /// mail and calendar itself; what needs a server is absent.
    func testThePhoneBackendAsksGoogleItself() async throws {
        let google = fakeGoogle()
        let backend = GoogleMobileBackend(account: "me@example.com", tokens: try await GmailFixtures.tokens(), send: google.send)

        XCTAssertNotNil(backend.calendar)
        XCTAssertNil(backend.queue)
        XCTAssertNil(backend.uploader)
        XCTAssertNil(backend.push)

        let viewer = try await backend.profile()
        XCTAssertEqual(viewer.email, "Me@Example.com")
        XCTAssertEqual(viewer.accountId, "me@example.com")
        XCTAssertEqual(viewer.sendAs.map(\.email), ["me@example.com"])
        XCTAssertFalse(viewer.needsReconnect)
    }

    func testThePhoneBackendFetchesFilesAndImagesFromGmail() async throws {
        let google = fakeGoogle()
        let backend = GoogleMobileBackend(account: "me@example.com", tokens: try await GmailFixtures.tokens(), send: google.send)

        // The id is the one the thread listed the file under.
        let file = try await backend.downloadAttachment(id: "m1_2")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file), Data("%PDF".utf8))

        let image = try await backend.inlineImage(messageID: "m1", contentID: "logo@mail")
        XCTAssertEqual(image, MobileInlineImage(data: Data("png".utf8), type: "image/png"))

        for unknown in ["m1_9", "m7_0", "not an id"] {
            do {
                _ = try await backend.downloadAttachment(id: unknown)
                XCTFail("there is no such file")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .fileDoesNotExist)
            }
        }
    }

    func testAPhoneBackendWithNowhereToKeepMessagesCannotSend() async throws {
        let backend = GoogleMobileBackend(account: "me@example.com", tokens: try await GmailFixtures.tokens(), send: fakeGoogle().send)
        do {
            _ = try await backend.outbound.cancelScheduledSend(id: "q1", idempotencyKey: "k")
            XCTFail("there is no outbox")
        } catch let error as PhoneMailError {
            XCTAssertEqual(error, .noSending)
        }
    }

    func testAPhoneBackendWithAnOutboxSendsAndKeepsItsOwnQueue() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("minus-backend-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backend = GoogleMobileBackend(
            account: "me@example.com",
            tokens: try await GmailFixtures.tokens(),
            send: fakeGoogle().send,
            outbox: PhoneOutbox(directory: folder),
            outgoingFile: { folder.appendingPathComponent($0.id) }
        )

        XCTAssertNotNil(backend.uploader)
        XCTAssertTrue(backend.outbound is GmailOutbound)
        let queue = try XCTUnwrap(backend.queue)
        let waiting = try await queue.outboundQueue()
        XCTAssertEqual(waiting, [])

        // A file the app no longer has is not taken in.
        let missing = ComposeAttachment(id: "gone", filename: "gone.txt", contentType: "text/plain", sizeBytes: 1)
        do {
            _ = try await backend.uploader?.upload(missing)
            XCTFail("the file is not there")
        } catch let error as MobileUploadError {
            XCTAssertEqual(error, .missingFile("gone.txt"))
        }
    }

    /// Google stopped accepting the sign-in: the profile still answers, from
    /// what the phone kept, and asks for the sign-in to be done again.
    func testAWithdrawnSignInAsksForAReconnect() async throws {
        let refusing: GoogleHTTPSend = { _ in
            ScriptedGoogle.json(["error": "invalid_grant"], status: 400)
        }
        let tokens = try await GmailFixtures.tokens(expired: true, send: refusing)
        let backend = GoogleMobileBackend(account: "me@example.com", tokens: tokens, send: fakeGoogle().send)

        let viewer = try await backend.profile()
        XCTAssertTrue(viewer.needsReconnect)
        XCTAssertEqual(viewer.email, "me@example.com")
    }

    /// The sample is two accounts, each with its own mail, and what one
    /// has the other has not: one list of both needs every id to be one
    /// thread.
    func testTheSampleIsTwoAccountsWithMailOfTheirOwn() async throws {
        let now = Date()
        let personal = MobileSampleMailbox.threads(for: MobileSampleMailbox.personal, now: now)
        let work = MobileSampleMailbox.threads(for: MobileSampleMailbox.work, now: now)
        XCTAssertFalse(personal.isEmpty)
        XCTAssertFalse(work.isEmpty)
        let ids = (personal + work).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(MobileSampleMailbox.account(for: "anything else"), MobileSampleMailbox.personal)
        // Nothing is dated after now, and the newest is from today.
        for thread in personal + work {
            XCTAssertLessThanOrEqual(thread.lastMessageAt.date ?? .distantFuture, now)
        }

        // Laid out in a store: the mail, less the thread that is snoozed,
        // and a draft.
        let store = try LocalStore.inMemory()
        try await MobileSampleMailbox.seed(into: store, account: MobileSampleMailbox.work, now: now)
        let drafts = try await store.drafts()
        XCTAssertEqual(drafts.count, 1)
        let snoozed = try await store.snapshot(id: "sample-work-7")
        XCTAssertNotNil(snoozed?.snoozedUntil)

        let queue = try await SampleMobileBackend(account: MobileSampleMailbox.work).queue?.outboundQueue()
        XCTAssertEqual(queue?.first?.state, .scheduled)
    }
}
