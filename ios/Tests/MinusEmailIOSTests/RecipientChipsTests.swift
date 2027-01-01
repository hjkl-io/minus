import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class RecipientChipsTests: XCTestCase {
    func testAnAddressIsAChipOnceASeparatorEndsIt() {
        XCTAssertEqual(RecipientChips.entered(in: "ada@example.com"), [])
        XCTAssertEqual(RecipientChips.typing(in: "ada@example.com"), "ada@example.com")
        XCTAssertEqual(RecipientChips.entered(in: "ada@example.com, grace@example.com; li"), [
            "ada@example.com", "grace@example.com",
        ])
        XCTAssertEqual(RecipientChips.typing(in: "ada@example.com, grace@example.com; li"), "li")
        XCTAssertEqual(RecipientChips.typing(in: "ada@example.com, "), "")
    }

    func testTheFieldIsWrittenBackAsItIsSent() {
        XCTAssertEqual(RecipientChips.field(entered: [], typing: "ad"), "ad")
        XCTAssertEqual(RecipientChips.field(entered: ["ada@example.com"], typing: ""), "ada@example.com, ")
        XCTAssertEqual(
            RecipientChips.field(entered: ["ada@example.com", "grace@example.com"], typing: "li"),
            "ada@example.com, grace@example.com, li"
        )
    }

    func testACommaTypedEndsTheAddress() {
        let field = RecipientChips.field("ada@example.com, ", typed: "grace@example.com,")
        XCTAssertEqual(RecipientChips.entered(in: field), ["ada@example.com", "grace@example.com"])
        XCTAssertEqual(RecipientChips.typing(in: field), "")
    }

    func testASpaceEndsAWholeAddressButNotAName() {
        XCTAssertEqual(RecipientChips.field("", typed: "ada@example.com "), "ada@example.com, ")
        XCTAssertEqual(RecipientChips.field("", typed: "ada "), "ada ")
        XCTAssertEqual(RecipientChips.field("", typed: "ada love"), "ada love")
    }

    func testLeavingTheFieldSettlesAWholeAddressOnly() {
        XCTAssertEqual(RecipientChips.settled("ada@example.com"), "ada@example.com, ")
        XCTAssertEqual(RecipientChips.settled("grace@example.com, ada@example.com"), "grace@example.com, ada@example.com, ")
        XCTAssertEqual(RecipientChips.settled("ada"), "ada")
        XCTAssertEqual(RecipientChips.settled("ada@"), "ada@")
        XCTAssertEqual(RecipientChips.settled(""), "")
    }

    func testAChipIsRemovedAndWhatIsTypedStays() {
        let field = "ada@example.com, grace@example.com, li"
        XCTAssertEqual(RecipientChips.removing(at: 0, from: field), "grace@example.com, li")
        XCTAssertEqual(RecipientChips.removingLast(from: field), "ada@example.com, li")
        XCTAssertEqual(RecipientChips.removingLast(from: "li"), "li")
    }

    func testAChipIsTurnedBackIntoText() {
        XCTAssertEqual(
            RecipientChips.editing(at: 0, in: "ada@example.com, grace@example.com, "),
            "grace@example.com, ada@example.com"
        )
        XCTAssertEqual(
            RecipientChips.editing(at: 0, in: "ada@example.com, li@example.com"),
            "li@example.com, ada@example.com"
        )
    }

    func testAChipSaysTheNameWhenTheAddressIsKnown() {
        let contacts = [Contact(name: "Grace Hopper", email: "Grace@Example.com"), Contact(name: " ", email: "li@example.com")]
        XCTAssertEqual(RecipientChips.label(for: "grace@example.com", among: contacts), "Grace Hopper")
        XCTAssertEqual(RecipientChips.label(for: "li@example.com", among: contacts), "li@example.com")
        XCTAssertEqual(RecipientChips.label(for: "new@example.com", among: contacts), "new@example.com")
    }
}
