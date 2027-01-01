import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class GmailMappingTests: XCTestCase {
    private var labels: [String: MailLabel] {
        GmailMapping.labels(GmailFixtures.labelList())
    }

    // MARK: - Labels and addresses

    func testASystemLabelIsKnownByItsIdAndAUserLabelByItsName() {
        let table = labels
        XCTAssertEqual(table["INBOX"]?.name, "INBOX")
        XCTAssertEqual(table["INBOX"]?.kind, .system)
        XCTAssertEqual(table["Label_7"]?.name, "Clients/Acme")
        XCTAssertEqual(table["Label_7"]?.kind, .user)
        XCTAssertEqual(table["Label_7"]?.color, "#16a765")
    }

    func testAnIdGmailDidNotListIsKeptOnlyWhenItIsGmailsOwn() {
        let found = GmailMapping.labels(ids: ["CATEGORY_FORUMS", "Label_99", "INBOX", "INBOX"], table: labels)
        XCTAssertEqual(found.map(\.id), ["CATEGORY_FORUMS", "INBOX"])
        XCTAssertEqual(found.first?.kind, .system)
    }

    func testACommaInsideANameDoesNotEndAnAddress() {
        let people = GmailMapping.addresses("\"Lovelace, Ada\" <ada@example.com>, bob@example.com,  Carol <carol@example.com>")
        XCTAssertEqual(people, [
            Participant(name: "Lovelace, Ada", email: "ada@example.com"),
            Participant(name: nil, email: "bob@example.com"),
            Participant(name: "Carol", email: "carol@example.com"),
        ])
        XCTAssertEqual(GmailMapping.addresses("  "), [])
    }

    // MARK: - A thread read whole

    func testAThreadIsReadWithItsBodiesPeopleAndFiles() throws {
        let value: [String: Any] = [
            "id": "t1",
            // Gmail's order is not relied on.
            "messages": [GmailFixtures.reply(), GmailFixtures.richMessage()],
        ]
        let thread = try XCTUnwrap(GmailMapping.thread(value, labels: labels))

        XCTAssertEqual(thread.id, "t1")
        XCTAssertEqual(thread.subject, "Quarterly report")
        XCTAssertEqual(thread.messages.map(\.id), ["m1", "m2"])
        XCTAssertTrue(thread.unread)
        XCTAssertTrue(thread.starred)
        // The latest writer first.
        XCTAssertEqual(thread.participants.map(\.email), ["me@example.com", "ada@example.com"])
        XCTAssertEqual(thread.labels.map(\.id), ["Label_7", "INBOX", "SENT", "STARRED", "UNREAD"])
        XCTAssertEqual(thread.lastMessageAt.date, Date(timeIntervalSince1970: 1_800_000_060))

        let first = thread.messages[0]
        XCTAssertEqual(first.from, Participant(name: "Lovelace, Ada", email: "ada@example.com"))
        XCTAssertEqual(first.to.map(\.email), ["me@example.com", "bob@example.com"])
        XCTAssertEqual(first.cc.map(\.email), ["carol@example.com"])
        XCTAssertEqual(first.bodyText, "Hello")
        XCTAssertEqual(first.bodyHtml, "<p>Hello <img src=\"cid:logo@mail\"></p>")
        XCTAssertEqual(first.snippet, "Here's the report & more")
        XCTAssertTrue(first.unread)
        // The logo is part of the body; the report is a file.
        XCTAssertEqual(first.attachments.map(\.filename), ["Report.pdf"])
        XCTAssertEqual(first.attachments.first?.id, "m1_2")
        XCTAssertEqual(first.attachments.first?.contentType, "application/pdf")
        XCTAssertEqual(first.attachments.first?.sizeBytes, 4_096)
        XCTAssertTrue(first.hasAttachments)

        let second = thread.messages[1]
        XCTAssertEqual(second.bodyText, "Thanks")
        XCTAssertNil(second.bodyHtml)
        XCTAssertFalse(second.unread)
        XCTAssertFalse(second.hasAttachments)
    }

    func testAThreadWithoutMessagesIsNoThread() {
        let empty: [String: Any] = ["id": "t1", "messages": [[String: Any]]()]
        XCTAssertNil(GmailMapping.thread(empty, labels: labels))
        XCTAssertNil(GmailMapping.summary(empty, labels: labels))
    }

    func testTextIsReadInTheCharacterSetItsPartNames() {
        let top = GmailFixtures.part(
            "",
            "text/plain",
            headers: [("From", "ana@example.com"), ("Content-Type", "text/plain; charset=\"ISO-8859-1\"")],
            data: GmailFixtures.encoded("Olá, até já", as: .isoLatin1),
            size: 11
        )
        let message = GmailFixtures.message("m1", thread: "t1", labels: [], millis: 1, payload: top)
        XCTAssertEqual(GmailMapping.bodies(message).text, "Olá, até já")
        XCTAssertEqual(GmailMapping.encoding(contentType: "text/html; charset=utf-8"), .utf8)
        XCTAssertNil(GmailMapping.encoding(contentType: "text/html"))
    }

    // MARK: - A thread in a list

    func testAListRowComesFromTheShortForm() throws {
        let row = try XCTUnwrap(
            GmailMapping.summary(
                GmailFixtures.listed("t9", labels: ["INBOX", "UNREAD", "Label_7"], subject: "Lunch?", kind: "multipart/mixed"),
                labels: labels
            )
        )
        XCTAssertEqual(row.id, "t9")
        XCTAssertEqual(row.subject, "Lunch?")
        XCTAssertEqual(row.snippet, "Hi")
        XCTAssertEqual(row.participants, [Participant(name: "Ada", email: "ada@example.com")])
        XCTAssertTrue(row.unread)
        XCTAssertFalse(row.starred)
        XCTAssertEqual(row.messageCount, 1)
        XCTAssertTrue(row.hasAttachments)
        XCTAssertNil(row.snoozedUntil)
        // Filed by its labels, as a row from the server is.
        XCTAssertEqual(row.serverLocation, .inbox)

        let archived = try XCTUnwrap(GmailMapping.summary(GmailFixtures.listed("t8", labels: ["SENT"]), labels: labels))
        XCTAssertEqual(archived.serverLocation, .archived)
        XCTAssertFalse(archived.hasAttachments)
    }

    // MARK: - Images and files

    func testAnImageIsFoundByTheIdTheHTMLUsesWhateverItsCase() throws {
        let image = try XCTUnwrap(GmailMapping.inlineImage(GmailFixtures.richMessage(), contentID: "logo@MAIL"))
        XCTAssertEqual(image.type, "image/png")
        XCTAssertEqual(image.content, .fetch(attachmentID: "att-logo"))
        XCTAssertNil(GmailMapping.inlineImage(GmailFixtures.richMessage(), contentID: "other"))
    }

    func testAnImageLabelledAsAPlainFileIsKnownByItsName() {
        let part = GmailFixtures.part(
            "1",
            "application/octet-stream",
            filename: "Photo.JPG",
            headers: [("Content-ID", "<p1>")],
            data: GmailFixtures.encoded("jpeg"),
            size: 4
        )
        XCTAssertEqual(GmailMapping.imageType(part), "image/jpeg")
        XCTAssertEqual(GmailMapping.contentID(part), "p1")
        XCTAssertEqual(GmailMapping.content(part), .here(Data("jpeg".utf8)))
        XCTAssertNil(GmailMapping.imageType(GmailFixtures.part("2", "application/octet-stream", filename: "notes.txt")))
    }

    func testAnAttachmentIsNamedByItsMessageAndItsPlaceInIt() throws {
        let id = GmailMapping.attachmentID(messageID: "18c2f", partID: "0.1")
        XCTAssertEqual(id, "18c2f_0.1")
        let place = try XCTUnwrap(GmailMapping.split(attachmentID: id))
        XCTAssertEqual(place.messageID, "18c2f")
        XCTAssertEqual(place.partID, "0.1")
        XCTAssertNil(GmailMapping.split(attachmentID: "no-mark"))

        let part = try XCTUnwrap(GmailMapping.part(GmailFixtures.richMessage(), partID: "2"))
        XCTAssertEqual(part["filename"] as? String, "Report.pdf")
        XCTAssertNil(GmailMapping.part(GmailFixtures.richMessage(), partID: "7"))
    }

    // MARK: - Who is signed in

    func testOnlyVerifiedAddressesCanSendAndSignaturesBecomeText() {
        let entries: [[String: Any]] = [
            [
                "sendAsEmail": "me@example.com",
                "displayName": "Me",
                "isPrimary": true,
                "isDefault": true,
                "signature": "<div>Kind regards,<br>Me &amp; Co</div><div><b>Minus</b></div>",
            ],
            ["sendAsEmail": "sales@example.com", "verificationStatus": "accepted", "signature": "<div><br></div>"],
            ["sendAsEmail": "pending@example.com", "verificationStatus": "pending"],
        ]
        let addresses = GmailMapping.sendAs(["sendAs": entries])
        XCTAssertEqual(addresses.map(\.email), ["me@example.com", "sales@example.com"])
        XCTAssertEqual(addresses[0].name, "Me")
        XCTAssertTrue(addresses[0].isDefault)
        XCTAssertEqual(addresses[0].signature, "Kind regards,\nMe & Co\nMinus")
        XCTAssertNil(addresses[1].signature)
        XCTAssertFalse(addresses[1].isDefault)
    }

    func testASignaturesMarkupIsNotText() {
        XCTAssertEqual(GmailMapping.signatureText("a  <b>b</b>\n c"), "a b c")
        XCTAssertEqual(GmailMapping.signatureText("&lt;b&gt; 1 < 2"), "<b> 1 < 2")
        XCTAssertNil(GmailMapping.signatureText("<p>&nbsp;</p>"))
    }
}
