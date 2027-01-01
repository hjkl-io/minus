import MinusEmailCore
import XCTest
@testable import MinusEmailIOS
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class GmailOutboundTests: XCTestCase {
    private static let uploadPath = "POST \(GmailAPI.sendWholeURL)"

    private var folder: URL!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("minus-outbox-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func json(_ object: [String: Any], status: Int = 200) -> GoogleHTTPResponse {
        ScriptedGoogle.json(object, status: status)
    }

    private func outbound(
        _ google: RoutedGoogle,
        outbox: PhoneOutbox? = nil,
        now: ManualNow = ManualNow()
    ) async throws -> GmailOutbound {
        GmailOutbound(
            gmail: GmailAPI(tokens: try await GmailFixtures.tokens(), send: google.send, pause: { _ in }),
            outbox: outbox ?? PhoneOutbox(directory: folder),
            now: { now.date }
        )
    }

    private func message(
        key: String = "k1",
        replyTo: String? = nil,
        archive: Bool = false,
        from: String? = nil,
        files: [String]? = nil,
        forwarded: [String]? = nil
    ) -> SendMessageInput {
        SendMessageInput(
            accountId: "account-1",
            to: ["ada@example.com"],
            cc: [],
            bcc: [],
            subject: "Hello",
            body: MessageBodyInput(text: "Hi", html: nil),
            inReplyToMessageId: replyTo,
            sendAndArchive: archive,
            idempotencyKey: key,
            clientIdempotencyKey: nil,
            from: from,
            attachmentIds: files,
            forwardAttachmentIds: forwarded
        )
    }

    private func later(key: String = "s1", at date: Date, files: [String]? = nil) -> ScheduleSendInput {
        ScheduleSendInput(
            accountId: "account-1",
            to: ["ada@example.com"],
            cc: [],
            bcc: [],
            subject: "Later",
            body: MessageBodyInput(text: "Hi", html: nil),
            scheduledAt: GraphQLDateTime(date),
            inReplyToMessageId: nil,
            sendAndArchive: false,
            idempotencyKey: key,
            clientIdempotencyKey: nil,
            from: nil,
            attachmentIds: files,
            forwardAttachmentIds: nil
        )
    }

    /// The message a JSON send carried, written out.
    private func sentMessage(_ google: RoutedGoogle) throws -> (text: String, thread: String?) {
        let body = try XCTUnwrap(google.body(of: "POST /messages/send"))
        let object = try XCTUnwrap(GoogleJSON.object(Data(body.utf8)))
        var raw = try XCTUnwrap(object["raw"] as? String)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while raw.count % 4 != 0 {
            raw += "="
        }
        let data = try XCTUnwrap(Data(base64Encoded: raw))
        return (String(decoding: data, as: UTF8.self), object["threadId"] as? String)
    }

    private func keptFile(_ outbox: PhoneOutbox, _ text: String = "hello") async throws -> MobileUploadedFile {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("minus-file-\(UUID().uuidString)")
        try Data(text.utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        return try await outbox.keep(
            ComposeAttachment(id: "c1", filename: "a.txt", contentType: "text/plain", sizeBytes: text.utf8.count),
            from: source
        )
    }

    // MARK: - Sending now

    func testAMessageGoesToGmailOnceAndComesBackSent() async throws {
        let google = RoutedGoogle { [self] method, path in
            if method == "POST", path == "/messages/send" {
                return json(["id": "g1", "threadId": "t9"])
            }
            return GmailFixtures.notFound()
        }
        let sender = try await outbound(google)

        let payload = try await sender.sendMessage(message())

        XCTAssertEqual(google.requests, ["POST /messages/send"])
        XCTAssertEqual(payload.row.state, .sent)
        XCTAssertEqual(payload.row.providerMessageId, "g1")
        XCTAssertFalse(payload.deduplicated)
        let sent = try sentMessage(google)
        XCTAssertTrue(sent.text.hasPrefix("To: ada@example.com\r\nSubject: Hello\r\n"))
        XCTAssertTrue(sent.text.contains("X-Minus-Message-ID: <minus-k1@minus.invalid>\r\n"))
        XCTAssertFalse(sent.text.contains("From:"))
        XCTAssertNil(sent.thread)
    }

    func testAReplyJoinsItsThreadAndCanArchiveIt() async throws {
        let google = RoutedGoogle { [self] method, path in
            if method == "GET", path.hasPrefix("/messages/m1?format=metadata") {
                let top: [String: Any] = [
                    "headers": GmailFixtures.headers([("Message-Id", "<orig@mail>"), ("References", "<first@mail>")]),
                ]
                return json(["id": "m1", "threadId": "t1", "payload": top])
            }
            if method == "POST", path == "/messages/send" {
                return json(["id": "g2", "threadId": "t1"])
            }
            if method == "POST", path == "/threads/t1/modify" {
                return json(["id": "t1"])
            }
            return GmailFixtures.notFound()
        }
        let sender = try await outbound(google)

        _ = try await sender.sendMessage(message(replyTo: "m1", archive: true))

        let sent = try sentMessage(google)
        XCTAssertEqual(sent.thread, "t1")
        XCTAssertTrue(sent.text.contains("In-Reply-To: <orig@mail>\r\nReferences: <first@mail> <orig@mail>\r\n"))
        XCTAssertEqual(google.requests.last, "POST /threads/t1/modify")
        XCTAssertTrue(google.body(of: "POST /threads/t1/modify")?.contains("INBOX") == true)
    }

    func testAMessageFromAnotherAddressCarriesTheNameGmailHasForIt() async throws {
        let google = RoutedGoogle { [self] method, path in
            if path == "/settings/sendAs" {
                let known: [[String: Any]] = [
                    ["sendAsEmail": "me@example.com", "isPrimary": true, "isDefault": true],
                    ["sendAsEmail": "Alias@example.com", "displayName": "Work Me", "verificationStatus": "accepted"],
                ]
                return json(["sendAs": known])
            }
            if method == "POST", path == "/messages/send" {
                return json(["id": "g3"])
            }
            return GmailFixtures.notFound()
        }
        let sender = try await outbound(google)

        _ = try await sender.sendMessage(message(from: "alias@example.com"))
        XCTAssertTrue(try sentMessage(google).text.hasPrefix("From: \"Work Me\" <Alias@example.com>\r\n"))

        do {
            _ = try await sender.sendMessage(message(key: "k2", from: "stranger@example.com"))
            XCTFail("Gmail does not know that address")
        } catch is PhoneMailError {}
        XCTAssertEqual(google.requests.filter { $0 == "POST /messages/send" }.count, 1)
    }

    func testASecondTryFindsWhatTheFirstSentInsteadOfSendingAgain() async throws {
        let google = RoutedGoogle { [self] method, path in
            if method == "POST" {
                // Gmail took the message; the answer was lost.
                return json(["error": ["message": "Backend error"] as [String: Any]], status: 500)
            }
            if path.hasPrefix("/messages?q=rfc822msgid") {
                return json([:])
            }
            if path.hasPrefix("/messages?q=in") {
                let listed: [[String: Any]] = [["id": "other"], ["id": "g7"]]
                return json(["messages": listed])
            }
            if path.hasPrefix("/messages/other?") {
                return json(["id": "other", "payload": ["headers": [[String: Any]]()] as [String: Any]])
            }
            if path.hasPrefix("/messages/g7?") {
                let top: [String: Any] = [
                    "headers": GmailFixtures.headers([("X-Minus-Message-ID", "<minus-k1@minus.invalid>")]),
                ]
                return json(["id": "g7", "payload": top])
            }
            return GmailFixtures.notFound()
        }
        let sender = try await outbound(google)

        do {
            _ = try await sender.sendMessage(message())
            XCTFail("the first answer was an error")
        } catch is GoogleAPIError {}
        // A send is asked once: a second request could send it twice.
        XCTAssertEqual(google.requests, ["POST /messages/send"])

        let payload = try await sender.sendMessage(message())
        XCTAssertTrue(payload.deduplicated)
        XCTAssertEqual(payload.row.providerMessageId, "g7")
        XCTAssertEqual(google.requests.filter { $0 == "POST /messages/send" }.count, 1)
    }

    // MARK: - Files

    func testAMessageWithAFileIsSentWholeAndTheFileIsLetGo() async throws {
        let google = RoutedGoogle { [self] method, _ in
            method == "POST" ? json(["id": "g4"]) : GmailFixtures.notFound()
        }
        let outbox = PhoneOutbox(directory: folder)
        let sender = try await outbound(google, outbox: outbox)
        let file = try await keptFile(outbox)
        XCTAssertEqual(file.filename, "a.txt")
        XCTAssertEqual(file.sizeBytes, 5)

        _ = try await sender.sendMessage(message(files: [file.id]))

        XCTAssertEqual(google.requests, [Self.uploadPath])
        let sent = try XCTUnwrap(google.body(of: Self.uploadPath))
        XCTAssertTrue(sent.contains("Content-Type: multipart/mixed; boundary=\"minus-mixed-"))
        XCTAssertTrue(sent.contains("filename=\"a.txt\"\r\nContent-Transfer-Encoding: base64\r\n\r\naGVsbG8=\r\n"))
        let gone = await outbox.upload(file.id)
        XCTAssertNil(gone)
    }

    func testAForwardedFileIsReadFromGmail() async throws {
        let google = RoutedGoogle { [self] method, path in
            if method == "POST" {
                return json(["id": "g5"])
            }
            if path.hasPrefix("/messages/m1/attachments/att-report") {
                return json(["data": GmailFixtures.encoded("PDF!")])
            }
            if path.hasPrefix("/messages/m1") {
                return json(GmailFixtures.richMessage())
            }
            return GmailFixtures.notFound()
        }
        let sender = try await outbound(google)

        _ = try await sender.sendMessage(message(forwarded: ["m1_2"]))

        let sent = try XCTUnwrap(google.body(of: Self.uploadPath))
        XCTAssertTrue(sent.contains("Content-Type: application/pdf\r\nContent-Disposition: attachment;\r\n filename=\"Report.pdf\"\r\n"))
        XCTAssertTrue(sent.contains("\r\n\r\nUERGIQ==\r\n"))
    }

    func testAMessageWhoseFileIsGoneIsNotSent() async throws {
        let google = RoutedGoogle { [self] _, _ in json(["id": "g6"]) }
        let sender = try await outbound(google)

        do {
            _ = try await sender.sendMessage(message(files: ["0000-missing"]))
            XCTFail("the file is not on the phone")
        } catch is PhoneMailError {}
        XCTAssertEqual(google.requests, [])
    }

    func testOnlyAnIdTheOutboxGaveNamesAFile() async {
        XCTAssertTrue(PhoneOutbox.isID("3f2a9c1e-0000-4abc-9def-001122334455"))
        XCTAssertFalse(PhoneOutbox.isID("../scheduled"))
        XCTAssertFalse(PhoneOutbox.isID(""))
        let outbox = PhoneOutbox(directory: folder)
        let found = await outbox.upload("../scheduled")
        XCTAssertNil(found)
    }

    // MARK: - Sending later

    func testAScheduledMessageWaitsForItsTimeOnThePhone() async throws {
        let google = RoutedGoogle { [self] method, _ in
            method == "POST" ? json(["id": "g8"]) : GmailFixtures.notFound()
        }
        let now = ManualNow()
        let sender = try await outbound(google, now: now)
        let input = later(at: now.date.addingTimeInterval(3_600))

        let first = try await sender.scheduleSend(input)
        let again = try await sender.scheduleSend(input)
        XCTAssertEqual(first.row.state, .scheduled)
        XCTAssertFalse(first.deduplicated)
        XCTAssertTrue(again.deduplicated)
        XCTAssertEqual(again.row.id, first.row.id)

        let waiting = try await sender.outboundQueue()
        XCTAssertEqual(waiting.map(\.id), [first.row.id])
        XCTAssertEqual(waiting.first?.subject, "Later")

        let early = try await sender.sendDue()
        XCTAssertEqual(early, [])
        XCTAssertEqual(google.requests, [])

        now.advance(3_601)
        let due = try await sender.sendDue()
        XCTAssertEqual(due.map(\.id), [first.row.id])
        XCTAssertEqual(due.first?.state, .sent)
        XCTAssertEqual(google.requests, ["POST /messages/send"])

        let left = try await sender.outboundQueue()
        XCTAssertEqual(left, [])
        let nothing = try await sender.sendDue()
        XCTAssertEqual(nothing, [])
    }

    func testAScheduledMessageOutlivesTheApp() async throws {
        let google = RoutedGoogle { [self] _, _ in json(["id": "g9"]) }
        let now = ManualNow()
        let first = try await outbound(google, outbox: PhoneOutbox(directory: folder), now: now)
        let kept = try await first.scheduleSend(later(at: now.date.addingTimeInterval(60)))

        // The app starts again: a new outbox over the same folder.
        let second = try await outbound(google, outbox: PhoneOutbox(directory: folder), now: now)
        let waiting = try await second.outboundQueue()
        XCTAssertEqual(waiting.map(\.id), [kept.row.id])
        XCTAssertEqual(waiting.first?.scheduledAt?.date, now.date.addingTimeInterval(60))
    }

    func testACancelledMessageIsNeverSent() async throws {
        let google = RoutedGoogle { [self] _, _ in json(["id": "g10"]) }
        let now = ManualNow()
        let outbox = PhoneOutbox(directory: folder)
        let sender = try await outbound(google, outbox: outbox, now: now)
        let file = try await keptFile(outbox)
        let kept = try await sender.scheduleSend(later(at: now.date.addingTimeInterval(60), files: [file.id]))

        let row = try await sender.cancelScheduledSend(id: kept.row.id, idempotencyKey: "cancel")
        XCTAssertEqual(row.state, .cancelled)
        let gone = await outbox.upload(file.id)
        XCTAssertNil(gone)

        now.advance(120)
        let due = try await sender.sendDue()
        XCTAssertEqual(due, [])
        XCTAssertEqual(google.requests, [])

        do {
            _ = try await sender.cancelScheduledSend(id: kept.row.id, idempotencyKey: "cancel")
            XCTFail("it is no longer waiting")
        } catch is PhoneMailError {}
    }

    func testAMessageGmailRefusesFailsAtOnce() async throws {
        let google = RoutedGoogle { [self] method, _ in
            method == "POST"
                ? json(["error": ["message": "Invalid To header"] as [String: Any]], status: 400)
                : json([:])
        }
        let now = ManualNow()
        let sender = try await outbound(google, now: now)
        _ = try await sender.scheduleSend(later(at: now.date))

        let due = try await sender.sendDue()
        XCTAssertEqual(due.first?.state, .failed)
        XCTAssertEqual(due.first?.needsAttention, true)
        XCTAssertEqual(due.first?.lastError, "Gmail said: Invalid To header")
    }

    func testAMessageThatCannotGetThroughIsTriedThreeTimes() async throws {
        let google = RoutedGoogle { [self] method, _ in
            method == "POST" ? json([:], status: 503) : json([:])
        }
        let now = ManualNow()
        let sender = try await outbound(google, now: now)
        _ = try await sender.scheduleSend(later(at: now.date))

        let first = try await sender.sendDue()
        let second = try await sender.sendDue()
        XCTAssertEqual(first, [])
        XCTAssertEqual(second, [])
        let waiting = try await sender.outboundQueue()
        XCTAssertEqual(waiting.first?.attempts, 2)
        XCTAssertEqual(waiting.first?.state, .scheduled)

        let third = try await sender.sendDue()
        XCTAssertEqual(third.first?.state, .failed)
        XCTAssertEqual(google.requests.filter { $0 == "POST /messages/send" }.count, 3)
    }

    func testTheIdAMessageCarriesComesFromItsKey() {
        XCTAssertEqual(GmailOutbound.messageID(for: "send:Outbox 1"), "minus-send-outbox-1@minus.invalid")
    }
}
