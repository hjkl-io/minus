import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileSignatureTests: XCTestCase {
    private let addresses = [
        SendAsAddress(email: "me@example.com", name: "Me", isDefault: true, signature: "Me\nExample Ltd"),
        SendAsAddress(email: "hello@example.org", name: nil, isDefault: false, signature: "  The team\n"),
        SendAsAddress(email: "plain@example.org", name: nil, isDefault: false, signature: nil),
    ]

    private let quoted = "\n\nOn Oct 9, Ada Lovelace wrote:\n> Hello"

    func testAnUntouchedBoxSignsWithTheStandardSignature() {
        // Whatever Gmail has for the address.
        XCTAssertEqual(MobileSignature.text(from: "", addresses: addresses), "---\nSent from Minus")
        XCTAssertEqual(MobileSignature.text(from: " Hello@Example.org ", addresses: addresses), MobileSignature.standard)
        XCTAssertEqual(MobileSignature.text(from: "plain@example.org", addresses: addresses), MobileSignature.standard)
        XCTAssertEqual(MobileSignature.text(from: "other@example.org", addresses: addresses), MobileSignature.standard)
        XCTAssertEqual(MobileSignature.text(from: "", addresses: []), MobileSignature.standard)
        XCTAssertEqual(MobileSignature.box(of: "Me@Example.com", in: [:]), MobileSignature.standard)
    }

    func testTheStandardSignatureIsALinkInTheMessageSent() {
        let body = MobileSignature.body(typed: "Tea at <four> & cake?", signature: MobileSignature.standard, quoted: quoted)
        XCTAssertEqual(
            MobileSignature.html(for: body),
            "<div>Tea at &lt;four&gt; &amp; cake?</div>\n<div><br></div>\n"
                + "<div><small>---</small></div>\n<div><small>Sent from </small><a href=\"https://minus.email\"><small>Minus</small></a></div>\n"
                + "<div><br></div>\n<div>On Oct 9, Ada Lovelace wrote:</div>\n"
                + "<blockquote style=\"margin:0 0 0 0.8ex;border-left:1px solid #ccc;padding-left:1ex\">"
                + "<div>Hello</div></blockquote>"
        )
        // Three dashes set it apart, and only the name is the link.
        XCTAssertEqual(MobileSignature.standard, "---\nSent from Minus")
        // Only the first such line: one in the quoted mail stays words.
        let twice = MobileSignature.html(
            for: "Hi\n\n---\nSent from Minus\n\n> ---\n> Sent from Minus"
        )
        XCTAssertEqual(twice?.components(separatedBy: "<a href").count, 2)
        // Any other message goes as the plain text it is.
        XCTAssertNil(MobileSignature.html(for: "Hi\n\nMe\nExample Ltd"))
        XCTAssertNil(MobileSignature.html(for: "Sent from Minus, more or less"))
    }

    func testWhatIsWrittenInTheBoxIsTheSignatureAndAnEmptyBoxIsGmails() {
        var own = MobileSignature.setting("  Cheers, me \n", for: "Me@Example.com", in: [:])
        XCTAssertEqual(own, ["me@example.com": "Cheers, me"])
        // The default address is found by its own address, not by "".
        XCTAssertEqual(MobileSignature.text(from: "", addresses: addresses, own: own), "Cheers, me")
        XCTAssertEqual(MobileSignature.box(of: "me@example.com", in: own), "Cheers, me")

        // Emptied, the box hands over to the address's Gmail signature.
        own = MobileSignature.setting("", for: "hello@example.org", in: own)
        XCTAssertEqual(MobileSignature.box(of: "hello@example.org", in: own), "")
        XCTAssertEqual(MobileSignature.text(from: "hello@example.org", addresses: addresses, own: own), "The team")
        // And with none in Gmail, the address signs with nothing.
        own = MobileSignature.setting(" ", for: "plain@example.org", in: own)
        XCTAssertEqual(MobileSignature.text(from: "plain@example.org", addresses: addresses, own: own), "")

        // Taking the change away puts the standard signature back.
        own = MobileSignature.setting(nil, for: "hello@example.org", in: own)
        XCTAssertEqual(
            MobileSignature.text(from: "hello@example.org", addresses: addresses, own: own),
            MobileSignature.standard
        )
        XCTAssertEqual(own, ["me@example.com": "Cheers, me", "plain@example.org": ""])
    }

    func testANewMessageStartsWithTwoBlankLinesThenTheSignature() {
        XCTAssertEqual(
            MobileSignature.body(typed: "", signature: "Me\nExample Ltd", quoted: ""),
            "\n\nMe\nExample Ltd"
        )
        XCTAssertEqual(MobileSignature.body(typed: "", signature: "", quoted: ""), "")
    }

    func testTheSignatureGoesAboveTheQuotedMail() {
        XCTAssertEqual(
            MobileSignature.body(typed: "", signature: "Me", quoted: quoted),
            "\n\nMe\n\nOn Oct 9, Ada Lovelace wrote:\n> Hello"
        )
        XCTAssertEqual(
            MobileSignature.body(typed: "Thanks!", signature: "Me", quoted: quoted),
            "Thanks!\n\nMe\n\nOn Oct 9, Ada Lovelace wrote:\n> Hello"
        )
        XCTAssertEqual(
            MobileSignature.body(typed: "See below.", signature: "Me", quoted: "Forwarded"),
            "See below.\n\nMe\n\nForwarded"
        )
        // Without a signature nothing changes.
        XCTAssertEqual(
            MobileSignature.body(typed: "Thanks!", signature: "", quoted: quoted),
            "Thanks!" + quoted
        )
    }

    func testAForwardKeepsTheSignatureAboveTheForwardedMessage() {
        let forward = MobileReply.forwardDraft(
            for: MobileFixtures.thread(),
            locale: MobileFixtures.locale,
            timeZone: TimeZone(identifier: "UTC")!
        )
        let body = MobileSignature.body(typed: "", signature: "Me", quoted: forward.bodyText)
        XCTAssertTrue(body.hasPrefix("\n\nMe\n\n---------- Forwarded message ----------\n"))
        XCTAssertTrue(body.hasSuffix("Thanks, looking now."))
    }

    func testChangingTheSenderSwapsAnUntouchedSignature() {
        let body = MobileSignature.body(typed: "Thanks!", signature: "Me\nExample Ltd", quoted: quoted)
        XCTAssertEqual(
            MobileSignature.swapping("Me\nExample Ltd", for: "The team", in: body, quoted: quoted),
            "Thanks!\n\nThe team" + quoted
        )
        XCTAssertEqual(
            MobileSignature.swapping("Me", for: "Me", in: "anything"),
            "anything"
        )
    }

    func testAnEditedSignatureIsLeftAlone() {
        XCTAssertNil(
            MobileSignature.swapping("Me\nExample Ltd", for: "The team", in: "Thanks!\n\nMe\nExample" + quoted)
        )
        XCTAssertNil(MobileSignature.swapping("Me", for: "The team", in: "Thanks!"))
    }

    func testOnlyTheSignatureOnItsOwnLinesIsSwapped() {
        // The same words in a sentence or in the quoted mail are not it.
        let body = "Me and you\n\nMe\n\nOn Oct 9, Me wrote:\n> Me"
        XCTAssertEqual(
            MobileSignature.swapping("Me", for: "The team", in: body),
            "Me and you\n\nThe team\n\nOn Oct 9, Me wrote:\n> Me"
        )
        XCTAssertNil(MobileSignature.swapping("Me", for: "The team", in: "Me and you\n> Me"))
    }

    func testChangingToAnAddressWithoutASignatureRemovesIt() {
        XCTAssertEqual(MobileSignature.swapping("Me", for: "", in: "\n\nMe"), "")
        XCTAssertEqual(
            MobileSignature.swapping("Me", for: "", in: "Thanks!\n\nMe" + quoted, quoted: quoted),
            "Thanks!" + quoted
        )
        XCTAssertEqual(MobileSignature.swapping("Me", for: "", in: "Me\nP.S. hello"), "P.S. hello")
    }

    func testChangingFromAnAddressWithoutASignatureAddsOne() {
        XCTAssertEqual(MobileSignature.swapping("", for: "Me", in: ""), "\n\nMe")
        XCTAssertEqual(
            MobileSignature.swapping("", for: "Me", in: "Thanks!" + quoted, quoted: quoted),
            "Thanks!\n\nMe" + quoted
        )
        // The quoted mail was edited, so the foot of the message is the place.
        XCTAssertEqual(
            MobileSignature.swapping("", for: "Me", in: "Thanks!\n> Hello", quoted: quoted),
            "Thanks!\n> Hello\n\nMe"
        )
    }

    func testRemovingTheSignatureLeavesWhatWasWritten() {
        XCTAssertEqual(MobileSignature.removing("Me", from: "\n\nMe"), "")
        XCTAssertEqual(MobileSignature.removing("Me", from: "Hi\n\nMe"), "Hi")
        XCTAssertEqual(MobileSignature.removing("Me", from: "Hi\n\nMine"), "Hi\n\nMine")
        XCTAssertEqual(MobileSignature.removing("", from: "Hi"), "Hi")
    }

    func testASignatureAloneIsNotAMessage() {
        let to = ["ada@example.com"]
        let signed = MobileSignature.body(typed: "", signature: "Me\nExample Ltd", quoted: "")
        XCTAssertFalse(
            MobileReply.isSendable(ComposeDraft(to: to, bodyText: signed), signature: "Me\nExample Ltd")
        )
        XCTAssertTrue(
            MobileReply.isSendable(
                ComposeDraft(to: to, bodyText: "Hello" + signed),
                signature: "Me\nExample Ltd"
            )
        )
        // A reply was sendable with only the quoted mail before, and still is.
        let reply = MobileSignature.body(typed: "", signature: "Me", quoted: quoted)
        XCTAssertTrue(MobileReply.isSendable(ComposeDraft(to: to, bodyText: reply), signature: "Me"))
        // Typed by hand, the same words are a message.
        XCTAssertTrue(MobileReply.isSendable(ComposeDraft(to: to, bodyText: "Me")))
    }

    func testASpaceOrACarriageReturnAfterTheSignatureStillLinksIt() {
        let html = MobileSignature.html(for: "Hi\r\n\r\n---\r\nSent from Minus \r\n")
        XCTAssertEqual(html?.contains("<a href=\"https://minus.email\"><small>Minus</small></a>"), true)
    }
}
