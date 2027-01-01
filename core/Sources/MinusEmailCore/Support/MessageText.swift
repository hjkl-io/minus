import Foundation

/// Picks the text a reader shows for a message.
///
/// Many messages are HTML-only. The server then sends an empty `bodyText`
/// next to a full `bodyHtml`, so an empty text body is treated as missing.
public enum MessageText {
    public static func readable(bodyText: String?, bodyHtml: String?, snippet: String) -> String {
        if let bodyText, !isBlank(bodyText) {
            return bodyText
        }
        if let bodyHtml {
            let converted = plainText(fromHTML: bodyHtml)
            if !converted.isEmpty {
                return converted
            }
        }
        return snippet
    }

    /// A plain-text reading of an HTML body: block tags become line breaks,
    /// every other tag is dropped, and entities are decoded.
    public static func plainText(fromHTML html: String) -> String {
        var text = html
        // Line breaks in HTML source carry no meaning.
        text = replace(#"\s+"#, in: text, with: " ")
        text = replace(#"<!--.*?-->"#, in: text, with: "")
        text = replace(#"<(head|style|script|title)\b[^>]*>.*?</\1\s*>"#, in: text, with: "")
        text = replace(#"<br\b[^>]*>"#, in: text, with: "\n")
        text = replace(#"<li\b[^>]*>"#, in: text, with: "\n• ")
        text = replace(#"</(p|div|tr|table|ul|ol|blockquote|h[1-6])\s*>"#, in: text, with: "\n\n")
        text = replace(#"<(p|div|tr|table|ul|ol|blockquote|h[1-6])\b[^>]*>"#, in: text, with: "\n")
        text = replace(#"</t[dh]\s*>"#, in: text, with: " ")
        text = replace(#"<[^>]*>"#, in: text, with: "")
        text = decodeEntities(text)
        var visible = String.UnicodeScalarView()
        visible.append(contentsOf: text.unicodeScalars.filter { !invisibleScalars.contains($0.value) })
        text = String(visible)
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")

        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                replace(#"[ \t]+"#, in: String(line), with: " ")
                    .trimmingCharacters(in: .whitespaces)
            }

        // At most one blank line in a row.
        var output: [String] = []
        for line in lines {
            if line.isEmpty, output.last?.isEmpty ?? true {
                continue
            }
            output.append(line)
        }
        while output.last?.isEmpty == true {
            output.removeLast()
        }
        return output.joined(separator: "\n")
    }

    private static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Zero-width and soft-hyphen characters that marketing mail uses as
    /// padding after the preview text.
    private static let invisibleScalars: Set<UInt32> = [
        0x00AD, 0x034F, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF,
    ]

    private static let namedEntities: [String: String] = [
        "nbsp": " ", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "zwnj": "", "zwj": "", "shy": "", "ndash": "–", "mdash": "—",
        "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™",
        "euro": "€", "pound": "£", "laquo": "«", "raquo": "»",
    ]

    private static func decodeEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        guard let regex = try? NSRegularExpression(
            pattern: #"&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});"#
        ) else { return value }

        let source = value as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: value, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let name = source.substring(with: match.range(at: 1))
            result += decoded(name) ?? source.substring(with: match.range)
            cursor = match.range.location + match.range.length
        }
        result += source.substring(from: cursor)
        // Last, so "&amp;lt;" reads as "&lt;" and not "<".
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func decoded(_ name: String) -> String? {
        if name.hasPrefix("#x") || name.hasPrefix("#X") {
            return scalar(UInt32(name.dropFirst(2), radix: 16))
        }
        if name.hasPrefix("#") {
            return scalar(UInt32(name.dropFirst(1), radix: 10))
        }
        if name == "amp" {
            return nil
        }
        return namedEntities[name]
    }

    private static func scalar(_ value: UInt32?) -> String? {
        guard let value, let scalar = Unicode.Scalar(value) else { return nil }
        return String(Character(scalar))
    }

    private static func replace(_ pattern: String, in value: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return value }
        return regex.stringByReplacingMatches(
            in: value,
            range: NSRange(location: 0, length: (value as NSString).length),
            withTemplate: NSRegularExpression.escapedTemplate(for: template)
        )
    }
}

public extension MessageText {
    /// A plain-text message apart from the mail it quotes at its end: the
    /// lines that begin with ">", and the line that introduces them ("On
    /// … wrote:"). `quoted` is nil when the message ends with no quote, or
    /// is nothing but one.
    static func splitQuoted(_ text: String) -> (written: String, quoted: String?) {
        let lines = text.components(separatedBy: "\n")
        func isBlank(_ line: String) -> Bool {
            line.trimmingCharacters(in: .whitespaces).isEmpty
        }
        func isQuoted(_ line: String) -> Bool {
            line.trimmingCharacters(in: .whitespaces).hasPrefix(">")
        }

        // Back from the end over quoted and empty lines.
        var start = lines.count
        var sawQuote = false
        while start > 0, isQuoted(lines[start - 1]) || isBlank(lines[start - 1]) {
            sawQuote = sawQuote || isQuoted(lines[start - 1])
            start -= 1
        }
        guard sawQuote else { return (text, nil) }
        // Forward again to the first quoted line: empty lines before it
        // belong to what was written.
        while start < lines.count, !isQuoted(lines[start]) {
            start += 1
        }
        // The line that says whose words follow goes with them. It may be
        // folded over two lines.
        var cut = start
        var before = cut - 1
        while before >= 0, isBlank(lines[before]) {
            before -= 1
        }
        if before >= 0 {
            let line = lines[before].trimmingCharacters(in: .whitespaces)
            if line.hasSuffix("wrote:") || line.hasSuffix("writes:") || line.hasPrefix("-----Original Message") {
                cut = before
                if !line.hasPrefix("On "), before > 0,
                   lines[before - 1].trimmingCharacters(in: .whitespaces).hasPrefix("On ") {
                    cut = before - 1
                }
            }
        }
        let written = lines[..<cut].joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !written.isEmpty else { return (text, nil) }
        return (written, lines[cut...].joined(separator: "\n"))
    }
}

public extension MailMessage {
    /// The message as readable text: the plain-text body, else the HTML body
    /// converted to text, else the snippet.
    var readableText: String {
        MessageText.readable(bodyText: bodyText, bodyHtml: bodyHtml, snippet: snippet)
    }
}
