import XCTest
@testable import MinusEmailIOS

final class RichTextTests: XCTestCase {
    private typealias Run = RichText.Run
    private typealias Block = RichText.Block

    func testPlainTextComesBackAsItWent() {
        for text in ["", "Hi", "Hi\n\nThere", "> quoted\n>\n> more\n\nmine", ">not a quote", "- a\n3. b", "\n\n"] {
            XCTAssertEqual(RichText.document(plain: text).plainText, text, text)
        }
        XCTAssertFalse(RichText.document(plain: "> quoted\n- a\n1. b").hasFormatting)
    }

    func testFormattingGoesToHTMLAndBack() {
        let document = RichText.Document([
            Block(.paragraph, [Run("Hello "), Run("there", bold: true), Run(" & <you>", italic: true, underline: true)]),
            Block(.paragraph, []),
            Block(.bullet, [Run("one")]),
            Block(.bullet, [Run("two", strike: true)]),
            Block(.numbered(1), [Run("first")]),
            Block(.numbered(2), [Run("second")]),
            Block(.quote, [Run("said")]),
            Block(.quote, []),
            Block(.paragraph, [Run("See "), Run("the doc", link: "https://example.com/?a=1&b=2")]),
        ])
        XCTAssertTrue(document.hasFormatting)
        let html = document.html
        XCTAssertTrue(html.contains("<b>there</b>"))
        XCTAssertTrue(html.contains("<ul><li>one</li><li><s>two</s></li></ul>"))
        XCTAssertTrue(html.contains("<ol><li value=\"1\">first</li><li value=\"2\">second</li></ol>"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com/?a=1&amp;b=2\">the doc</a>"))
        XCTAssertEqual(RichText.document(html: html), document)
        XCTAssertEqual(
            document.plainText,
            "Hello there & <you>\n\n- one\n- two\n1. first\n2. second\n> said\n>\nSee the doc"
        )
    }

    func testOtherPeoplesHTMLReadsAsItsText() {
        let html = """
        <html><head><style>p { color: red }</style></head><body>
        <p>Best,<br>
        <strong>Dewi</strong> Hartono</p>
        <p><a href='mailto:dewi@example.com'>dewi@example.com</a>&nbsp;&#8226; <span style="color:#888">Ops</span></p>
        </body></html>
        """
        let document = RichText.document(html: html)
        XCTAssertEqual(document.plainText, "Best,\nDewi Hartono\ndewi@example.com \u{2022} Ops")
        XCTAssertEqual(document.blocks[1].runs.first, Run("Dewi", bold: true))
        XCTAssertEqual(document.blocks[2].runs.first?.link, "mailto:dewi@example.com")
    }

    func testTheSignatureInPlainTextIsShownAsItIsFormatted() {
        let body = "Hi\n\n---\nSent from Minus\n\n> ---\n> Sent from Minus"
        let standard = RichText.document(plain: body, signature: MobileSignature.standard, signatureHTML: nil)
        XCTAssertEqual(standard.plainText, body)
        XCTAssertEqual(standard.blocks[2].runs, [Run("---", small: true)])
        XCTAssertEqual(standard.blocks[3].runs, [
            Run("Sent from ", small: true),
            Run("Minus", link: "https://minus.email", small: true),
        ])
        // The one quoted from other mail is left as it is.
        XCTAssertEqual(standard.blocks[6].runs, [Run("Sent from Minus")])
        // A size down survives being written as HTML and read again.
        XCTAssertEqual(RichText.document(html: RichText.standardSignature.html), RichText.standardSignature)

        let own = RichText.document(
            plain: "Hi\n\nCheers\nMe",
            signature: "Cheers\nMe",
            signatureHTML: "<div><i>Cheers</i></div><div>Me</div>"
        )
        XCTAssertEqual(own.blocks[2].runs, [Run("Cheers", italic: true)])
        XCTAssertEqual(own.plainText, "Hi\n\nCheers\nMe")

        // A signature that is not in the text changes nothing.
        let none = RichText.document(plain: "Hi", signature: "Cheers", signatureHTML: "<b>Cheers</b>")
        XCTAssertEqual(none, RichText.document(plain: "Hi"))
    }

    func testOneSignatureTakesTheOthersPlaceAndTheFormattingAroundItStays() {
        let whole = RichText.Document([
            Block(.paragraph, [Run("Hi "), Run("all", bold: true)]),
            Block(.paragraph, []),
            Block(.paragraph, [Run("Old one")]),
        ])
        let next = RichText.replacing(
            RichText.document(plain: "Old one"),
            with: RichText.standardSignature,
            in: whole
        )
        XCTAssertEqual(next?.plainText, "Hi all\n\n---\nSent from Minus")
        XCTAssertEqual(next?.blocks[0].runs, [Run("Hi "), Run("all", bold: true)])
        XCTAssertNil(RichText.replacing(RichText.document(plain: "Gone"), with: RichText.standardSignature, in: whole))
    }

    func testAReplyTypedWithFormattingKeepsItAboveTheMailItAnswers() {
        let typed = "Yes, the signed copy"
        let body = typed + "\n\n---\nSent from Minus\n\nOn Monday Dewi wrote:\n> Can you?"
        let document = RichText.document(
            typedHTML: "<div>Yes, the <b>signed</b> copy</div>",
            typed: typed,
            body: body,
            signature: MobileSignature.standard,
            signatureHTML: nil
        )
        XCTAssertEqual(document.plainText, body)
        XCTAssertEqual(document.blocks[0].runs[1], Run("signed", bold: true))
        XCTAssertEqual(document.blocks.last?.kind, .quote)
        XCTAssertTrue(document.html.contains("<a href=\"https://minus.email\">"))
    }

    func testLinkAddresses() {
        XCTAssertEqual(RichText.linkAddress(" example.com/a "), "https://example.com/a")
        XCTAssertEqual(RichText.linkAddress("http://example.com"), "http://example.com")
        XCTAssertEqual(RichText.linkAddress("me@example.com"), "mailto:me@example.com")
        XCTAssertNil(RichText.linkAddress("two words"))
        XCTAssertNil(RichText.linkAddress("javascript:alert(1)"))
        XCTAssertNil(RichText.linkAddress("word"))
        XCTAssertTrue(RichText.isAddress("https://example.com/x"))
        XCTAssertFalse(RichText.isAddress("example.com"))
    }

    func testASignaturesFormattingIsKeptOnlyWhileItsWordsAreTheSignatures() {
        let html = "<div><br></div><div> <b>Cheers</b>, me </div><div><br></div>"
        XCTAssertEqual(MobileSignature.formatting(html, of: "Cheers, me"), "<div><b>Cheers</b>, me</div>")
        XCTAssertNil(MobileSignature.formatting(html, of: "Regards"))
        XCTAssertNil(MobileSignature.formatting(nil, of: "Cheers, me"))
        XCTAssertNil(MobileSignature.formatting(html, of: ""))
    }
}
