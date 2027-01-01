import XCTest
@testable import MinusEmailCore

final class MessageHTMLTests: XCTestCase {
    func testFragmentIsWrappedInADocument() {
        let document = MessageHTML.document(for: "<p>Hello</p>")
        XCTAssertTrue(document.hasPrefix("<!DOCTYPE html><html><head><meta name=\"viewport\""))
        XCTAssertTrue(document.hasSuffix("<body><p>Hello</p></body></html>"))
        XCTAssertTrue(document.contains("Content-Security-Policy"))
    }

    /// The base style goes first so the message's own styles override it.
    func testInjectionGoesFirstInAnExistingHead() {
        let html = "<html><HEAD lang=\"en\"><style>p{color:red}</style></HEAD><body>Hi</body></html>"
        let document = MessageHTML.document(for: html)
        XCTAssertTrue(document.hasPrefix("<html><HEAD lang=\"en\"><meta name=\"viewport\""))
        XCTAssertTrue(document.hasSuffix("<style>p{color:red}</style></HEAD><body>Hi</body></html>"))
        XCTAssertEqual(document.components(separatedBy: "Content-Security-Policy").count, 2)
    }

    func testHeadIsAddedWhenOnlyTheRootExists() {
        let document = MessageHTML.document(for: "<html><body>Hi</body></html>")
        XCTAssertTrue(document.hasPrefix("<html><head><meta name=\"viewport\""))
        XCTAssertTrue(document.hasSuffix("</head><body>Hi</body></html>"))
    }

    /// `<header>` is body content and must not be taken for `<head>`.
    func testHeaderElementIsNotTheHead() {
        let document = MessageHTML.document(for: "<header>Top</header><p>Hi</p>")
        XCTAssertTrue(document.hasPrefix("<!DOCTYPE html>"))
        XCTAssertTrue(document.contains("<body><header>Top</header>"))
    }

    func testPolicyBlocksScriptsAndFramesButAllowsImages() {
        let policy = MessageHTML.contentSecurityPolicy
        XCTAssertTrue(policy.contains("default-src 'none'"))
        XCTAssertTrue(policy.contains("img-src https: http: data: cid:"))
        XCTAssertFalse(policy.contains("script-src"))
        XCTAssertFalse(policy.contains("frame-src"))
    }

    /// A message is not loaded from an address, so `//host/...` has no
    /// scheme to borrow.
    func testAddressesWithoutASchemeGetHTTPS() {
        let html = """
        <img src="//cdn.example.com/a.png"><img src='//cdn.example.com/b.png'>\
        <td background=//cdn.example.com/c.png style="background: url(//cdn.example.com/d.png)">\
        <a href="//example.com/page">x</a>
        """
        let document = MessageHTML.document(for: html)
        XCTAssertTrue(document.contains(#"<img src="https://cdn.example.com/a.png">"#))
        XCTAssertTrue(document.contains("<img src='https://cdn.example.com/b.png'>"))
        XCTAssertTrue(document.contains("background=https://cdn.example.com/c.png"))
        XCTAssertTrue(document.contains("url(https://cdn.example.com/d.png)"))
        XCTAssertTrue(document.contains(#"href="https://example.com/page""#))
    }

    func testOrdinaryAddressesAndTextAreLeftAlone() {
        let html = #"<img src="https://a.example/x.png"><img src="cid:logo@x"><p>a // b, src=//</p>"#
        XCTAssertTrue(MessageHTML.document(for: html).contains(html))
    }

    func testQuotedMailIsPutOutOfSightBehindALink() {
        let reply = "<div>Sounds good.</div><div class=\"gmail_quote\"><blockquote>Earlier mail</blockquote></div>"
        let document = MessageHTML.document(for: reply)
        XCTAssertTrue(document.contains("id=\"minus-quoted\""))
        XCTAssertTrue(document.contains("href=\"minus-quote:show\""))
        // The quoted mail is still in the page, only not shown.
        XCTAssertTrue(document.contains("Earlier mail"))
        // The style comes after the base style, inside the head.
        let style = document.range(of: "id=\"minus-quoted\"")!
        let head = document.range(of: "</head>")!
        XCTAssertTrue(style.lowerBound < head.lowerBound)
    }

    func testAppleMailAndOutlookQuotesAreFound() {
        XCTAssertTrue(MessageHTML.hasQuotedMail("<blockquote type=\"cite\">x</blockquote>"))
        XCTAssertTrue(MessageHTML.hasQuotedMail("<div id=\"divRplyFwdMsg\">From: a</div>"))
        XCTAssertFalse(MessageHTML.hasQuotedMail("<blockquote>a saying</blockquote>"))
    }

    func testAMessageWithNoQuoteIsLeftAlone() {
        let document = MessageHTML.document(for: "<p>Hello</p>")
        XCTAssertFalse(document.contains("minus-quoted"))
    }

    func testAForwardedMessageIsNotPutOutOfSight() {
        let forward = "<div class=\"gmail_quote\">---------- Forwarded message ---------<br>The mail</div>"
        XCTAssertFalse(MessageHTML.document(for: forward).contains("minus-quoted"))
    }

    func testQuotesCanBeLeftShowing() {
        let reply = "<div>Yes</div><div class=\"gmail_quote\">Earlier</div>"
        XCTAssertFalse(MessageHTML.document(for: reply, collapsingQuotes: false).contains("minus-quoted"))
    }

    func testPlainTextIsSplitFromTheMailItQuotes() {
        let text = "Sounds good.\n\nOn Mon, 1 Jan 2026 at 10:00, Ada <ada@example.org> wrote:\n> Shall we?\n> A.\n"
        let parts = MessageText.splitQuoted(text)
        XCTAssertEqual(parts.written, "Sounds good.")
        XCTAssertEqual(parts.quoted?.hasPrefix("On Mon"), true)
    }

    func testPlainTextWithNoQuoteOrOnlyAQuoteIsWhole() {
        XCTAssertNil(MessageText.splitQuoted("Just this.\nAnd this.").quoted)
        XCTAssertNil(MessageText.splitQuoted("> only\n> quoted").quoted)
        // A quote answered underneath is part of what was written.
        XCTAssertNil(MessageText.splitQuoted("> Shall we?\nYes.").quoted)
    }

    func testAMessageIsTurnedDarkWhenTheAppIs() {
        let document = MessageHTML.document(for: ##"<table bgcolor="#ffffff"><tr><td>Hi</td></tr></table>"##)
        XCTAssertTrue(document.contains("@media (prefers-color-scheme: dark)"))
        XCTAssertTrue(document.contains("html { background: #eeedeb; filter: invert(1) hue-rotate(180deg); }"))
        // Pictures are turned back, to look as they were made.
        XCTAssertTrue(document.contains("img, video, svg,"))
        // Without the app being dark nothing is different.
        XCTAssertTrue(document.contains("html, body { margin: 0; padding: 0; background: #ffffff; }"))
    }

    func testAMessageWithADarkFormOfItsOwnIsNotTurned() {
        let styled = "<html><head><style>@media (prefers-color-scheme: dark) { body { background: #000 } }</style></head><body>Hi</body></html>"
        let declared = #"<html><head><meta name="color-scheme" content="light dark"></head><body>Hi</body></html>"#
        for source in [styled, declared] {
            let document = MessageHTML.document(for: source)
            XCTAssertFalse(document.contains("invert(1)"), source)
            XCTAssertTrue(document.contains("color-scheme: light dark"), source)
            XCTAssertTrue(document.contains("background: #111214"), source)
        }
    }

    func testAMessageThatOnlyAsksForLightIsTurned() {
        let source = #"<html><head><meta name="color-scheme" content="light only"></head><body>Hi</body></html>"#
        XCTAssertFalse(MessageHTML.hasOwnDarkForm(source))
        XCTAssertTrue(MessageHTML.document(for: source).contains("invert(1)"))
    }

    func testTheBaseStyleStaysBeforeTheMessagesOwn() {
        let document = MessageHTML.document(for: "<html><head><style>body { color: red }</style></head><body>Hi</body></html>")
        let base = document.range(of: "invert(1)")!
        let own = document.range(of: "color: red")!
        XCTAssertLessThan(base.lowerBound, own.lowerBound)
    }
}
