import XCTest
@testable import MinusEmailIOS

final class MailtoLinkTests: XCTestCase {
    private func link(_ text: String) -> MailtoLink? {
        URL(string: text).flatMap(MailtoLink.init)
    }

    func testAnAddressAlone() {
        let made = link("mailto:ada@example.org")
        XCTAssertEqual(made?.to, ["ada@example.org"])
        XCTAssertEqual(made?.subject, "")
        XCTAssertEqual(made?.body, "")
    }

    func testSeveralAddressesAndEveryField() {
        let made = link(
            "mailto:ada@example.org,bob@example.org?cc=cy@example.org&BCC=di@example.org"
                + "&subject=Hello%20there&body=One%0D%0ATwo"
        )
        XCTAssertEqual(made?.to, ["ada@example.org", "bob@example.org"])
        XCTAssertEqual(made?.cc, ["cy@example.org"])
        XCTAssertEqual(made?.bcc, ["di@example.org"])
        XCTAssertEqual(made?.subject, "Hello there")
        XCTAssertEqual(made?.body, "One\nTwo")
    }

    func testToAsAFieldAddsToTheAddresses() {
        let made = link("mailto:ada@example.org?to=bob@example.org%2Ccy@example.org")
        XCTAssertEqual(made?.to, ["ada@example.org", "bob@example.org", "cy@example.org"])
    }

    func testAPlusStaysAPlus() {
        let made = link("mailto:ada+lists@example.org?subject=1+1")
        XCTAssertEqual(made?.to, ["ada+lists@example.org"])
        XCTAssertEqual(made?.subject, "1+1")
    }

    func testNoAddressIsStillALink() {
        let made = link("mailto:?subject=Hi")
        XCTAssertEqual(made?.to, [])
        XCTAssertEqual(made?.subject, "Hi")
    }

    func testOtherSchemesAreNotLinksToMail() {
        XCTAssertNil(link("https://example.org"))
    }
}
