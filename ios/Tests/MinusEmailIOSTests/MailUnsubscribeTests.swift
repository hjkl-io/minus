import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MailUnsubscribeTests: XCTestCase {
    func testOneClickIsUsedWhenTheSenderOffersIt() {
        let found = MailUnsubscribe(
            listUnsubscribe: "<mailto:leave@list.example?subject=stop>, <https://list.example/u/abc>",
            listUnsubscribePost: "List-Unsubscribe=One-Click"
        )
        XCTAssertEqual(found?.way, .oneClick(URL(string: "https://list.example/u/abc")!))
    }

    func testAnAddressToWriteToComesBeforeAPage() throws {
        let found = try XCTUnwrap(MailUnsubscribe(
            listUnsubscribe: "<https://list.example/u/abc>,\r\n <mailto:leave@list.example?subject=stop>",
            listUnsubscribePost: nil
        ))
        guard case .mail(let link) = found.way else { return XCTFail("expected mail") }
        XCTAssertEqual(link.to, ["leave@list.example"])
        XCTAssertEqual(link.subject, "stop")
    }

    func testAPageIsWhatIsLeft() {
        let found = MailUnsubscribe(listUnsubscribe: "<https://list.example/u/abc>", listUnsubscribePost: nil)
        XCTAssertEqual(found?.way, .page(URL(string: "https://list.example/u/abc")!))
    }

    func testOneClickNeedsASecureAddress() {
        XCTAssertNil(MailUnsubscribe(
            listUnsubscribe: "<http://list.example/u/abc>",
            listUnsubscribePost: "List-Unsubscribe=One-Click"
        ))
        XCTAssertNil(MailUnsubscribe(listUnsubscribe: nil, listUnsubscribePost: nil))
        XCTAssertNil(MailUnsubscribe(listUnsubscribe: "nothing in brackets", listUnsubscribePost: nil))
    }

    func testAFoldedHeaderIsReadWhole() {
        XCTAssertEqual(
            MailUnsubscribe.addresses(in: "<https://list.example/u/\r\n abc>, <mailto:a@b.example>"),
            ["https://list.example/u/abc", "mailto:a@b.example"]
        )
    }

    func testTheLastUnsubscribeLinkInTheMessageIsFound() {
        let html = """
        <p><a href="https://shop.example/sale">Sale</a></p>
        <p><a style="x" href="https://shop.example/out?u=1&amp;t=2"><span>Unsubscribe</span></a>
        or <a href="https://shop.example/unsubscribe/9">click here</a></p>
        """
        XCTAssertEqual(
            MailUnsubscribe.page(inHTML: html)?.way,
            .page(URL(string: "https://shop.example/unsubscribe/9")!)
        )
        XCTAssertEqual(
            MailUnsubscribe.page(inHTML: "<a href=\"https://shop.example/out?u=1&amp;t=2\">Unsubscribe</a>")?.way,
            .page(URL(string: "https://shop.example/out?u=1&t=2")!)
        )
    }

    func testMailWithNoSuchLinkOffersNothing() {
        XCTAssertNil(MailUnsubscribe.page(inHTML: "<a href=\"https://x.example\">Read more</a>"))
        XCTAssertNil(MailUnsubscribe.page(inHTML: "To unsubscribe, reply to this message."))
        XCTAssertNil(MailUnsubscribe.page(inHTML: "<a href=\"javascript:x\">Unsubscribe</a>"))
        XCTAssertNil(MailUnsubscribe.page(inHTML: nil))
    }

    func testTheRequestIsTheOneTheStandardAsksFor() {
        let request = MailUnsubscribe.oneClickRequest(URL(string: "https://list.example/u/abc")!)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.httpBody, Data("List-Unsubscribe=One-Click".utf8))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
    }

    func testTheMessageSaysUnsubscribeUnlessTheLinkSaysWhat() throws {
        let plain = try XCTUnwrap(MailtoLink(URL(string: "mailto:leave@list.example")!))
        let fields = MailUnsubscribe.message(plain, from: "me@example.org")
        XCTAssertEqual(fields.to, ["leave@list.example"])
        XCTAssertEqual(fields.subject, "unsubscribe")
        XCTAssertEqual(fields.bodyText, "unsubscribe")
        XCTAssertEqual(fields.from, "me@example.org")
        let told = try XCTUnwrap(MailtoLink(URL(string: "mailto:leave@list.example?subject=signoff%20news")!))
        XCTAssertEqual(MailUnsubscribe.message(told, from: nil).subject, "signoff news")
    }
}
