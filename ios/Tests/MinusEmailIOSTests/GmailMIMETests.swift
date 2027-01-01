import XCTest
@testable import MinusEmailIOS

final class GmailMIMETests: XCTestCase {
    private func mail(
        from: String? = nil,
        to: [String] = ["ada@example.com"],
        cc: [String] = [],
        bcc: [String] = [],
        subject: String = "Hello",
        text: String = "Hi",
        html: String? = nil,
        inReplyTo: String? = nil,
        references: String? = nil
    ) -> OutgoingMail {
        OutgoingMail(
            from: from,
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject,
            text: text,
            html: html,
            messageID: "minus-k1@minus.invalid",
            inReplyTo: inReplyTo,
            references: references,
            date: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    private func written(_ message: Data) -> String {
        String(decoding: message, as: UTF8.self)
    }

    func testAPlainMessageIsWrittenOutWhole() {
        let expected = "To: ada@example.com\r\n"
            + "Subject: Hello\r\n"
            + "Date: Fri, 15 Jan 2027 08:00:00 +0000\r\n"
            + "Message-ID: <minus-k1@minus.invalid>\r\n"
            + "X-Minus-Message-ID: <minus-k1@minus.invalid>\r\n"
            + "X-Mailer: Minus\r\n"
            + "MIME-Version: 1.0\r\n"
            + "Content-Type: text/plain; charset=\"UTF-8\"\r\n"
            + "Content-Transfer-Encoding: base64\r\n"
            + "\r\n"
            + "SGk=\r\n"
        XCTAssertEqual(written(GmailMIME.message(mail(), boundary: "b")), expected)
    }

    func testEveryKindOfRecipientAndTheSenderHaveTheirHeader() {
        let headers = GmailMIME.headers(mail(
            from: "\"Me\" <alias@example.com>",
            to: ["ada@example.com", "bob@example.com"],
            cc: ["carol@example.com"],
            bcc: ["dan@example.com"]
        ))
        XCTAssertTrue(headers.hasPrefix("From: \"Me\" <alias@example.com>\r\nTo: ada@example.com, bob@example.com\r\n"))
        XCTAssertTrue(headers.contains("\r\nCc: carol@example.com\r\n"))
        XCTAssertTrue(headers.contains("\r\nBcc: dan@example.com\r\n"))
    }

    func testAReplyNamesWhatItAnswersAndTheMessagesBeforeIt() {
        let headers = GmailMIME.headers(mail(inReplyTo: "<orig@mail>", references: "<first@mail>"))
        XCTAssertTrue(headers.contains("In-Reply-To: <orig@mail>\r\nReferences: <first@mail> <orig@mail>\r\n"))

        let first = GmailMIME.headers(mail(inReplyTo: "<orig@mail>"))
        XCTAssertTrue(first.contains("In-Reply-To: <orig@mail>\r\nReferences: <orig@mail>\r\n"))

        XCTAssertFalse(GmailMIME.headers(mail()).contains("In-Reply-To"))
    }

    func testASubjectThatIsNotASCIIIsAnEncodedWord() {
        XCTAssertTrue(GmailMIME.headers(mail(subject: "Olá")).contains("Subject: =?UTF-8?B?T2zDoQ==?=\r\n"))
    }

    func testNothingWrittenInAFieldCanStartAnotherHeader() {
        let headers = GmailMIME.headers(mail(
            to: ["ada@example.com\r\nBcc: thief@example.com"],
            subject: "Hi\r\nBcc: thief@example.com"
        ))
        XCTAssertFalse(headers.contains("\r\nBcc:"))
        // One line per header: To, Subject, Date, two ids, the mailer and
        // MIME-Version.
        XCTAssertEqual(headers.components(separatedBy: "\r\n").count, 8)
    }

    func testTextAndHTMLTravelAsAlternatives() {
        let body = GmailMIME.body(mail(html: "<p>Hi</p>"), boundary: "b")
        let expected = "Content-Type: multipart/alternative; boundary=\"b\"\r\n\r\n"
            + "--b\r\n"
            + "Content-Type: text/plain; charset=\"UTF-8\"\r\n"
            + "Content-Transfer-Encoding: base64\r\n\r\n"
            + "SGk=\r\n"
            + "--b\r\n"
            + "Content-Type: text/html; charset=\"UTF-8\"\r\n"
            + "Content-Transfer-Encoding: base64\r\n\r\n"
            + "PHA+SGk8L3A+\r\n"
            + "--b--\r\n"
        XCTAssertEqual(body, expected)
    }

    func testBase64ComesInLinesOfSeventySix() {
        let lines = GmailMIME.wrapped(Data(count: 100)).components(separatedBy: "\r\n")
        XCTAssertEqual(lines.map(\.count), [76, 60])
        XCTAssertEqual(GmailMIME.wrapped(Data()), "")
    }

    func testFilesTravelInAMixedMessage() {
        let files = [
            GmailMIME.File(filename: "a.txt", contentType: "text/plain", data: Data("hello".utf8)),
            GmailMIME.File(filename: "mail.eml", contentType: "message/rfc822", data: Data("x".utf8)),
        ]
        let message = written(GmailMIME.message(mail(), files: files, boundary: "b", mixedBoundary: "mix"))

        XCTAssertTrue(message.contains("MIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"mix\"\r\n\r\n--mix\r\nContent-Type: text/plain; charset=\"UTF-8\"\r\n"))
        XCTAssertTrue(message.contains(
            "--mix\r\nContent-Type: text/plain\r\n"
                + "Content-Disposition: attachment;\r\n filename=\"a.txt\"\r\n"
                + "Content-Transfer-Encoding: base64\r\n\r\naGVsbG8=\r\n"
        ))
        // A message inside a message may not be base64, so it goes as bytes.
        XCTAssertTrue(message.contains("--mix\r\nContent-Type: application/octet-stream\r\nContent-Disposition: attachment;\r\n filename=\"mail.eml\"\r\n"))
        XCTAssertTrue(message.hasSuffix("--mix--\r\n"))
    }

    func testAFileNameIsMadeSafeForAHeader() {
        XCTAssertEqual(GmailMIME.attachmentFilename("../../etc/passwd"), "passwd")
        XCTAssertEqual(GmailMIME.attachmentFilename("C:\\Users\\me\\report.pdf"), "report.pdf")
        XCTAssertEqual(GmailMIME.attachmentFilename("a\r\nb.txt"), "ab.txt")
        XCTAssertEqual(GmailMIME.attachmentFilename(".."), "attachment")
        XCTAssertEqual(GmailMIME.attachmentFilename(""), "attachment")

        let long = GmailMIME.attachmentFilename(String(repeating: "a", count: 300) + ".pdf")
        XCTAssertEqual(long.count, GmailMIME.maxFilenameLength)
        XCTAssertTrue(long.hasSuffix(".pdf"))
    }

    func testAFileNameThatIsNotASCIIIsGivenTwice() {
        XCTAssertEqual(GmailMIME.filenameParameters("report.pdf"), "filename=\"report.pdf\"")
        XCTAssertEqual(
            GmailMIME.filenameParameters("José.pdf"),
            "filename=\"Jos_.pdf\";\r\n filename*=UTF-8''Jos%C3%A9.pdf"
        )
        XCTAssertEqual(
            GmailMIME.filenameParameters("a \"b\".txt"),
            "filename=\"a _b_.txt\";\r\n filename*=UTF-8''a%20%22b%22.txt"
        )
    }

    func testOnlyAPlainContentTypeGoesOn() {
        XCTAssertEqual(GmailMIME.safeContentType("application/pdf; name=x"), "application/pdf")
        XCTAssertEqual(GmailMIME.safeContentType("Text/HTML"), "text/html")
        XCTAssertEqual(GmailMIME.safeContentType("nonsense"), "application/octet-stream")
        XCTAssertEqual(GmailMIME.safeContentType("text/plain\r\nBcc: x"), "application/octet-stream")
        XCTAssertEqual(GmailMIME.safeContentType(""), "application/octet-stream")
    }

    func testTheSenderHeaderCarriesTheNameGmailHas() {
        XCTAssertEqual(GmailMIME.fromHeader(name: "Ada Lovelace", email: "ada@example.com"), "\"Ada Lovelace\" <ada@example.com>")
        XCTAssertEqual(GmailMIME.fromHeader(name: nil, email: "ada@example.com"), "ada@example.com")
        XCTAssertEqual(GmailMIME.fromHeader(name: "José", email: "jose@example.com"), "=?UTF-8?B?Sm9zw6k=?= <jose@example.com>")
        XCTAssertEqual(GmailMIME.fromHeader(name: "A \"B\"", email: "a@example.com>\r\nBcc: x"), "\"A B\" <a@example.comBcc:x>")
    }

    func testTheJSONSendTakesBase64WithDashAndUnderscore() {
        XCTAssertEqual(GmailMIME.raw(Data([0xFB, 0xFF])), "-_8")
    }
}
