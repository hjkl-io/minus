import Foundation

/// Prepares a message's HTML body for display in a web view.
///
/// Mail HTML is untrusted. The policy below is the second lock: the reader
/// also turns page JavaScript off. Remote images load without asking.
///
/// When the app is dark the message is too: see `darkStyleInverting`.
public enum MessageHTML {
    /// No scripts, frames, plug-ins, forms or media; images, styles and fonts
    /// are allowed.
    public static let contentSecurityPolicy =
        "default-src 'none'; img-src https: http: data: cid:; "
        + "style-src 'unsafe-inline' https: http:; font-src https: http: data:"

    static let style = """
    :root { color-scheme: light; }
    html, body { margin: 0; padding: 0; background: #ffffff; }
    body { color: #1c1c1e; font: -apple-system-body; font-family: -apple-system, sans-serif; \
    padding: 12px; overflow-wrap: break-word; -webkit-text-size-adjust: 100%; }
    img { max-width: 100%; height: auto; }
    pre { white-space: pre-wrap; }
    a { color: #0a66d8; }
    """

    /// The page behind a message when the app is dark: the app's own dark
    /// background, and what turns into it when a page is inverted.
    static let darkBackground = "#111214"
    static let darkBackgroundInverted = "#eeedeb"

    /// For a message that says it has a dark form of its own: the base
    /// colours go dark and the message's own dark rules do the rest.
    static let darkStyleForOwnDark = """
    @media (prefers-color-scheme: dark) {
    :root { color-scheme: light dark; }
    html, body { background: \(darkBackground); }
    body { color: #e6e6e8; }
    a { color: #6aa9ff; }
    }
    """

    /// For every other message, which was written for a white page with
    /// colours of its own. The whole page is turned to its opposite, so
    /// dark text on white becomes light text on dark whatever the colours
    /// are, and then turned by half a circle of hue so a blue stays a blue.
    /// Pictures are turned back, to look as they were made. So is anything
    /// with a picture for a background, with what is in it, which then
    /// shows as its sender drew it.
    static let darkStyleInverting: String = {
        let turn = "filter: invert(1) hue-rotate(180deg);"
        let pictured = #":is([background], [style*="background-image"], [style*="url("])"#
        return """
        @media (prefers-color-scheme: dark) {
        html { background: \(darkBackgroundInverted); \(turn) }
        body { background: \(darkBackgroundInverted); }
        img, video, svg, \(pictured) { \(turn) }
        \(pictured) :is(img, video, svg, \(pictured)) { filter: none; }
        }
        """
    }()

    /// A message that has a dark form of its own says so in one of these
    /// ways.
    private static let ownDarkMarks = [
        #"prefers-color-scheme\s*:\s*dark"#,
        #"<meta\b[^>]*\bname\s*=\s*["']?(?:color-scheme|supported-color-schemes)\b[^>]*\bdark\b"#,
    ]

    static func hasOwnDarkForm(_ html: String) -> Bool {
        ownDarkMarks.contains { firstMatch($0, in: html) != nil }
    }

    static func headInjection(for source: String) -> String {
        let dark = hasOwnDarkForm(source) ? darkStyleForOwnDark : darkStyleInverting
        return """
        <meta name="viewport" content="width=device-width, initial-scale=1">\
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">\
        <style>\(style)\n\(dark)</style>
        """
    }

    /// The scheme of the link that shows the mail a message quotes.
    public static let quoteScheme = "minus-quote"

    /// What that link runs in the page: the quoted mail comes back and the
    /// link goes. The app runs it; a message's own scripts stay off.
    public static let showQuotedScript = """
    (function () {
      var style = document.getElementById('minus-quoted');
      if (style) { style.remove(); }
      var link = document.getElementById('minus-quoted-link');
      if (link) { link.remove(); }
    })();
    """

    /// How the mail programs mark the mail a reply quotes: Gmail, Apple
    /// Mail and Thunderbird, Yahoo, and Outlook on the web.
    private static let quoteMarks = [
        #"class\s*=\s*["'][^"']*\bgmail_quote\b"#,
        #"<blockquote\b[^>]*\btype\s*=\s*["']?cite"#,
        #"class\s*=\s*["'][^"']*\byahoo_quoted\b"#,
        #"id\s*=\s*["']?divRplyFwdMsg\b"#,
    ]

    /// A forwarded message is marked the same way as a quoted one, and
    /// there the marked part is the message.
    private static let forwardMarks = [
        "Forwarded message",
        "Begin forwarded message",
    ]

    private static let quoteStyle = """
    <style id="minus-quoted">\
    .gmail_quote, blockquote[type=cite], .yahoo_quoted, \
    #divRplyFwdMsg, #divRplyFwdMsg ~ * { display: none !important; }\
    </style>
    """

    private static let quoteLink = """
    <a id="minus-quoted-link" href="\(quoteScheme):show" \
    style="display:inline-block;margin:10px 0 2px;padding:0 10px 6px;border-radius:9px;\
    background:#eeeef0;color:#5b5b60;font:600 15px/18px -apple-system,sans-serif;\
    letter-spacing:1px;text-decoration:none" aria-label="Show quoted text">&#8226;&#8226;&#8226;</a>
    """

    /// Whether the message quotes earlier mail in a way that can be put
    /// out of sight: marked as a quote, and not a forward.
    static func hasQuotedMail(_ html: String) -> Bool {
        guard !forwardMarks.contains(where: { html.range(of: $0, options: .caseInsensitive) != nil }) else {
            return false
        }
        return quoteMarks.contains { firstMatch($0, in: html) != nil }
    }

    /// The message with the mail it quotes out of sight, and three dots at
    /// its end that bring it back. Unchanged when it quotes nothing.
    static func collapsingQuotes(_ html: String) -> String {
        guard hasQuotedMail(html) else { return html }
        var result = html
        if let end = result.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
            result.insert(contentsOf: quoteLink, at: end.lowerBound)
        } else {
            result += quoteLink
        }
        // After the message's own styles, so it wins over them.
        if let end = result.range(of: "</head>", options: .caseInsensitive) {
            result.insert(contentsOf: quoteStyle, at: end.lowerBound)
        } else {
            result = quoteStyle + result
        }
        return result
    }

    /// The body with the viewport, content policy and base style placed first
    /// in its head, so the message's own styles still win over the base style.
    /// The mail a reply quotes is out of sight until its three dots are used.
    public static func document(for source: String, collapsingQuotes: Bool = true) -> String {
        let prepared = document(prepared: withSchemes(source))
        return collapsingQuotes ? Self.collapsingQuotes(prepared) : prepared
    }

    private static func document(prepared html: String) -> String {
        let headInjection = headInjection(for: html)
        if let head = firstMatch(#"<head\b[^>]*>"#, in: html) {
            return insert(headInjection, into: html, at: head.upperBound)
        }
        if let root = firstMatch(#"<html\b[^>]*>"#, in: html) {
            return insert("<head>\(headInjection)</head>", into: html, at: root.upperBound)
        }
        return "<!DOCTYPE html><html><head>\(headInjection)</head><body>\(html)</body></html>"
    }

    /// Gives `//host/picture.png` addresses a scheme. They mean "the scheme
    /// of this page", and a message is not loaded from anywhere, so without
    /// this they point nowhere and the picture shows as broken.
    static func withSchemes(_ html: String) -> String {
        guard html.contains("//") else { return html }
        return html
            .replacingOccurrences(
                of: #"(\b(?:src|href|background|poster)\s*=\s*["']?)//(?=[a-z0-9])"#,
                with: "$1https://",
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(
                of: #"(\burl\(\s*["']?)//(?=[a-z0-9])"#,
                with: "$1https://",
                options: [.regularExpression, .caseInsensitive]
            )
    }

    private static func insert(_ addition: String, into html: String, at index: String.Index) -> String {
        var result = html
        result.insert(contentsOf: addition, at: index)
        return result
    }

    private static func firstMatch(_ pattern: String, in value: String) -> Range<String.Index>? {
        value.range(of: pattern, options: [.regularExpression, .caseInsensitive])
    }
}

public extension MailMessage {
    /// The HTML body, when the message has one worth rendering.
    var renderableHTML: String? {
        guard let bodyHtml,
              !bodyHtml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return bodyHtml
    }
}
