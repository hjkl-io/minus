import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class GmailDraftsTests: XCTestCase {
    private func draft(
        id: String = "r-1",
        message: String = "m-9",
        thread: String = "t-4",
        payload: [String: Any]
    ) -> [String: Any] {
        [
            "id": id,
            "message": GmailFixtures.message(message, thread: thread, labels: ["DRAFT"], millis: 1_800_000_000_000, payload: payload),
        ]
    }

    func testADraftIsReadWithWhoItIsToAndItsText() throws {
        let payload = GmailFixtures.part(
            "",
            "text/plain",
            headers: [
                ("To", "Ada <ada@example.com>, bob@example.com"),
                ("From", "Me <me@example.com>"),
                ("Subject", "Lunch"),
            ],
            data: GmailFixtures.encoded("Shall we?\r\nNoon.")
        )
        let shown = try XCTUnwrap(GmailDrafts.shown(draft(payload: payload), now: GmailFixtures.now))
        XCTAssertEqual(shown.id, "r-1")
        XCTAssertEqual(shown.messageId, "m-9")
        XCTAssertEqual(shown.to, ["ada@example.com", "bob@example.com"])
        XCTAssertEqual(shown.cc, [])
        XCTAssertEqual(shown.from, "me@example.com")
        XCTAssertEqual(shown.subject, "Lunch")
        XCTAssertEqual(shown.bodyText, "Shall we?\nNoon.")
        XCTAssertFalse(shown.hasAttachments)
        // A new message is a thread of its own, which is no thread here.
        XCTAssertNil(shown.threadId)
        XCTAssertEqual(shown.updatedAt.date, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testAnAnswerBelongsToItsThreadAndHTMLIsReadAsText() throws {
        let html = "<div>One</div><div>Two<br>Three</div>"
        let payload = GmailFixtures.part(
            "",
            "text/html",
            headers: [("In-Reply-To", "<abc@mail>"), ("Subject", "Re: Lunch")],
            data: GmailFixtures.encoded(html)
        )
        let shown = try XCTUnwrap(GmailDrafts.shown(draft(payload: payload), now: GmailFixtures.now))
        XCTAssertEqual(shown.threadId, "t-4")
        XCTAssertEqual(shown.bodyText, "One\nTwo\nThree")
        XCTAssertEqual(shown.to, [])

        // What it answers is the thread's newest mail, not the draft.
        let plain = GmailFixtures.part("", "text/plain", data: GmailFixtures.encoded("x"))
        let thread: [String: Any] = ["id": "t-4", "messages": [
            GmailFixtures.message("m-1", thread: "t-4", labels: ["INBOX"], millis: 1_000, payload: plain),
            GmailFixtures.message("m-2", thread: "t-4", labels: ["SENT"], millis: 2_000, payload: plain),
            GmailFixtures.message("m-9", thread: "t-4", labels: ["DRAFT"], millis: 3_000, payload: plain),
        ]]
        let answer = GmailDrafts.answering(shown, thread: thread)
        XCTAssertEqual(answer.inReplyToMessageId, "m-2")
        XCTAssertEqual(answer.threadId, "t-4")
        // With the thread gone it is a new message.
        XCTAssertNil(GmailDrafts.answering(shown, thread: nil).threadId)
    }

    func testWhatGmailIsSentNamesTheThreadOnlyForAnAnswer() {
        let alone = GmailDrafts.body(raw: "abc", threadID: nil)
        XCTAssertEqual((alone["message"] as? [String: String]) ?? [:], ["raw": "abc"])
        let answer = GmailDrafts.body(raw: "abc", threadID: "t-4")
        XCTAssertEqual((answer["message"] as? [String: String]) ?? [:], ["raw": "abc", "threadId": "t-4"])
    }

    func testTheDraftGmailKeptIsKnownByBothItsIds() {
        let kept = GmailDrafts.reference(["id": "r-1", "message": ["id": "m-10"]])
        XCTAssertEqual(kept, SavedDraftRef(id: "r-1", messageId: "m-10"))
        XCTAssertNil(GmailDrafts.reference(["id": "r-1"]))
    }

    /// A draft in a thread is a message being written, not mail of the
    /// thread, and a thread that is only a draft is no thread.
    func testADraftIsNotMailOfItsThread() throws {
        func message(_ id: String, _ labels: [String], _ millis: Int, _ text: String) -> [String: Any] {
            GmailFixtures.message(
                id,
                thread: "t1",
                labels: labels,
                millis: millis,
                snippet: text,
                payload: GmailFixtures.part(
                    "",
                    "text/plain",
                    headers: [("From", "Ada <ada@example.com>"), ("Subject", "Lunch")],
                    data: GmailFixtures.encoded(text)
                )
            )
        }
        let received = message("m1", ["INBOX"], 1_000, "Shall we?")
        let unsent = message("m2", ["DRAFT"], 2_000, "Yes, at")

        let thread = try XCTUnwrap(
            GmailMapping.thread(["id": "t1", "messages": [received, unsent]], labels: [:])
        )
        XCTAssertEqual(thread.messages.map(\.id), ["m1"])
        XCTAssertFalse(thread.labels.contains { $0.name == "DRAFT" })

        let row = try XCTUnwrap(
            GmailMapping.summary(["id": "t1", "messages": [received, unsent]], labels: [:])
        )
        XCTAssertEqual(row.messageCount, 1)
        XCTAssertEqual(row.snippet, "Shall we?")

        XCTAssertNil(GmailMapping.thread(["id": "t2", "messages": [unsent]], labels: [:]))
        XCTAssertNil(GmailMapping.summary(["id": "t2", "messages": [unsent]], labels: [:]))
    }
}
