import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileRecipientsTests: XCTestCase {
    private let contacts = [
        Contact(name: "Ada Lovelace", email: "ada@example.com"),
        Contact(name: nil, email: "billing@lovelace.example"),
        Contact(name: "Zoë Faßbender-Åberg", email: "z.aberg@nordic.example"),
        Contact(name: "Grace Hopper", email: "Grace.Hopper@navy.example"),
        Contact(name: "Alan Turing", email: "alan@example.com"),
    ]

    private func emails(_ field: String, limit: Int = MobileRecipients.suggestionLimit) -> [String] {
        MobileRecipients.suggestions(for: field, among: contacts, limit: limit).map(\.email)
    }

    func testNothingTypedSuggestsNothing() {
        XCTAssertEqual(emails(""), [])
        XCTAssertEqual(emails("   "), [])
        XCTAssertEqual(emails("ada@example.com, "), [])
        XCTAssertEqual(emails("ada@example.com,"), [])
    }

    func testTheStartOfTheAddressMatchesWhateverTheCase() {
        XCTAssertEqual(emails("ad"), ["ada@example.com"])
        XCTAssertEqual(emails("GRACE.h"), ["Grace.Hopper@navy.example"])
        XCTAssertEqual(emails("da@"), [])
    }

    func testTheStartOfTheDomainMatches() {
        XCTAssertEqual(emails("navy"), ["Grace.Hopper@navy.example"])
        XCTAssertEqual(emails("exam"), ["ada@example.com", "alan@example.com"])
        XCTAssertEqual(emails("xample"), [])
    }

    func testTheStartOfAnyWordOfTheNameMatches() {
        // A name and a domain can both begin with what is typed.
        XCTAssertEqual(emails("love"), ["ada@example.com", "billing@lovelace.example"])
        XCTAssertEqual(emails("hop"), ["Grace.Hopper@navy.example"])
        XCTAssertEqual(emails("ada lo"), ["ada@example.com"])
        XCTAssertEqual(emails("berg"), [])
        XCTAssertEqual(emails("ovelace"), [])
    }

    func testAccentsDoNotMatterEitherWay() {
        XCTAssertEqual(emails("zoe"), ["z.aberg@nordic.example"])
        XCTAssertEqual(emails("Zoë"), ["z.aberg@nordic.example"])
        XCTAssertEqual(emails("aberg"), ["z.aberg@nordic.example"])
        XCTAssertEqual(emails("ålan"), ["alan@example.com"])
    }

    func testOnlyTheAddressBeingTypedIsMatched() {
        XCTAssertEqual(emails("grace.hopper@navy.example, al"), ["alan@example.com"])
        XCTAssertEqual(emails("someone@else.example; ad"), ["ada@example.com"])
    }

    func testAddressesAlreadyInTheFieldAreNotOfferedAgain() {
        XCTAssertEqual(emails("alan@example.com, ad"), ["ada@example.com"])
        XCTAssertEqual(emails("ADA@example.com, ad"), [])
        // Typed out in full, there is nothing left to complete.
        XCTAssertEqual(emails("Ada@Example.com"), [])
        XCTAssertEqual(emails("ada@example.co"), ["ada@example.com"])
        XCTAssertEqual(emails(" ada@example.com ,alan@example.com, exa"), [])
    }

    func testTheOrderGivenIsKeptAndTheListIsShort() {
        let many = (1...8).map { Contact(name: "Person \($0)", email: "p\($0)@example.com") }
        XCTAssertEqual(
            MobileRecipients.suggestions(for: "p", among: many).map(\.email),
            ["p1@example.com", "p2@example.com", "p3@example.com", "p4@example.com", "p5@example.com"]
        )
        XCTAssertEqual(emails("a", limit: 1), ["ada@example.com"])
        XCTAssertEqual(emails("a", limit: 0), [])
    }

    func testChoosingReplacesWhatWasBeingTyped() {
        let ada = contacts[0]
        XCTAssertEqual(MobileRecipients.applying(ada, to: "ad"), "ada@example.com, ")
        XCTAssertEqual(MobileRecipients.applying(ada, to: ""), "ada@example.com, ")
        XCTAssertEqual(
            MobileRecipients.applying(ada, to: "alan@example.com, love"),
            "alan@example.com, ada@example.com, "
        )
        XCTAssertEqual(
            MobileRecipients.applying(ada, to: "alan@example.com,lo"),
            "alan@example.com, ada@example.com, "
        )
    }

    func testChoosingInsertsTheBareAddressNotTheName() {
        let grace = Contact(name: "Hopper, Grace", email: " grace@navy.example ")
        let field = MobileRecipients.applying(grace, to: "gr")
        XCTAssertEqual(field, "grace@navy.example, ")
        // Nothing is left to suggest once the address is in.
        XCTAssertEqual(MobileRecipients.suggestions(for: field, among: [grace]), [])
    }

    func testTheTypedPartOfASuggestionIsFoundAtTheStartOfAWord() {
        let name = "Mary Gray"
        XCTAssertEqual(MobileRecipients.match(of: "gr", in: name).map { String(name[$0]) }, "Gr")
        XCTAssertEqual(MobileRecipients.match(of: "ma", in: name).map { String(name[$0]) }, "Ma")
        XCTAssertNil(MobileRecipients.match(of: "ray", in: name))
        XCTAssertNil(MobileRecipients.match(of: "", in: name))
        let accented = "José Ortega"
        XCTAssertEqual(MobileRecipients.match(of: "jose", in: accented).map { String(accented[$0]) }, "José")
    }

    func testWhatIsBeingTypedIsWhatFollowsTheLastSeparator() {
        XCTAssertEqual(MobileRecipients.typing(in: "ada@example.com, gr"), "gr")
        XCTAssertEqual(MobileRecipients.typing(in: "gr"), "gr")
        XCTAssertEqual(MobileRecipients.typing(in: "ada@example.com, "), "")
    }
}
