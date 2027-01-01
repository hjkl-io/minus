import XCTest
@testable import MinusEmailCore

final class MessageTextTests: XCTestCase {
    func testPlainTextBodyWins() {
        XCTAssertEqual(
            MessageText.readable(bodyText: "Hello", bodyHtml: "<p>Other</p>", snippet: "Snip"),
            "Hello"
        )
    }

    /// The server sends an empty text body for an HTML-only message.
    func testEmptyTextBodyFallsBackToHTML() {
        XCTAssertEqual(
            MessageText.readable(bodyText: "", bodyHtml: "<p>Hello <b>there</b></p>", snippet: "Snip"),
            "Hello there"
        )
        XCTAssertEqual(
            MessageText.readable(bodyText: " \n", bodyHtml: "<div>Hi</div>", snippet: "Snip"),
            "Hi"
        )
    }

    func testFallsBackToSnippetWhenNothingReadable() {
        XCTAssertEqual(MessageText.readable(bodyText: nil, bodyHtml: nil, snippet: "Snip"), "Snip")
        XCTAssertEqual(MessageText.readable(bodyText: "", bodyHtml: "<img src=\"a.png\">", snippet: "Snip"), "Snip")
    }

    func testBlocksBecomeParagraphs() {
        let html = """
        <html><head><title>Ignored</title><style>p { color: red; }</style></head>
        <body>
          <h1>Receipt</h1>
          <p>Thanks for your
             order.</p>
          <p>Line one<br>Line two</p>
          <ul><li>First</li><li>Second</li></ul>
        </body></html>
        """
        XCTAssertEqual(
            MessageText.plainText(fromHTML: html),
            "Receipt\n\nThanks for your order.\n\nLine one\nLine two\n\n• First\n• Second"
        )
    }

    func testScriptsCommentsAndTagsAreDropped() {
        let html = "<!-- hidden --><script>alert('x')</script><a href=\"https://example.com\">Open</a> now"
        XCTAssertEqual(MessageText.plainText(fromHTML: html), "Open now")
    }

    func testEntitiesAreDecoded() {
        XCTAssertEqual(
            MessageText.plainText(fromHTML: "Tom&nbsp;&amp; Jerry &lt;3 &#8212; &#x263A; &quot;hi&quot; &unknown;"),
            "Tom & Jerry <3 — ☺ \"hi\" &unknown;"
        )
        XCTAssertEqual(MessageText.plainText(fromHTML: "&amp;lt;"), "&lt;")
    }

    func testInvisiblePaddingIsRemoved() {
        XCTAssertEqual(
            MessageText.plainText(fromHTML: "<div>Preview&zwnj;&#847;&#8203; &nbsp;</div><div>Body</div>"),
            "Preview\n\nBody"
        )
    }

    func testTableCellsStaySeparated() {
        XCTAssertEqual(
            MessageText.plainText(fromHTML: "<table><tr><td>Total</td><td>$5</td></tr></table>"),
            "Total $5"
        )
    }
}
