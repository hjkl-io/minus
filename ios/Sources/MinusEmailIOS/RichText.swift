import Foundation

/// Text with the little formatting a message is written with: bold, italic,
/// underline, strikethrough, links, lists and quotes. The editor shows it,
/// a message carries it as HTML with the same words as plain text beside
/// it, and a draft keeps it as that HTML.
public enum RichText {
    public struct Run: Equatable, Sendable {
        public var text: String
        public var bold: Bool
        public var italic: Bool
        public var underline: Bool
        public var strike: Bool
        public var link: String?
        /// A size down, as the standard signature is written.
        public var small: Bool

        public init(
            _ text: String,
            bold: Bool = false,
            italic: Bool = false,
            underline: Bool = false,
            strike: Bool = false,
            link: String? = nil,
            small: Bool = false
        ) {
            self.text = text
            self.bold = bold
            self.italic = italic
            self.underline = underline
            self.strike = strike
            self.link = link
            self.small = small
        }

        var isPlain: Bool {
            !bold && !italic && !underline && !strike && link == nil && !small
        }

        func sameStyle(as other: Run) -> Bool {
            bold == other.bold && italic == other.italic && underline == other.underline
                && strike == other.strike && link == other.link && small == other.small
        }
    }

    public enum Kind: Equatable, Sendable {
        case paragraph
        case bullet
        /// With the number it shows.
        case numbered(Int)
        case quote
    }

    /// One line of the text: a paragraph, an item of a list, or a quoted
    /// line.
    public struct Block: Equatable, Sendable {
        public var kind: Kind
        public var runs: [Run]

        public init(_ kind: Kind = .paragraph, _ runs: [Run] = []) {
            self.kind = kind
            self.runs = Block.merged(runs)
        }

        public var text: String {
            runs.map(\.text).joined()
        }

        /// The line as plain text shows it.
        var plain: String {
            switch kind {
            case .paragraph: return text
            case .bullet: return "- " + text
            case .numbered(let number): return "\(number). " + text
            case .quote: return text.isEmpty ? ">" : "> " + text
            }
        }

        /// Neighbours with the same style are one run, and empty ones go.
        static func merged(_ runs: [Run]) -> [Run] {
            var merged: [Run] = []
            for run in runs where !run.text.isEmpty {
                if let last = merged.last, last.sameStyle(as: run) {
                    merged[merged.count - 1].text += run.text
                } else {
                    merged.append(run)
                }
            }
            return merged
        }
    }

    public struct Document: Equatable, Sendable {
        public var blocks: [Block]

        public init(_ blocks: [Block] = []) {
            self.blocks = blocks
        }

        /// The same words as plain text, a line for a line: lists with
        /// their marks and quotes with `>`.
        public var plainText: String {
            blocks.map(\.plain).joined(separator: "\n")
        }

        /// Whether anything in it is more than plain text can say. Quoted
        /// lines are not: plain text says them with `>`.
        public var hasFormatting: Bool {
            blocks.contains { block in
                switch block.kind {
                case .bullet, .numbered: return true
                case .paragraph, .quote: return block.runs.contains { !$0.isPlain }
                }
            }
        }

        public var html: String {
            RichText.html(of: blocks)
        }

        /// Without the empty lines and the space around it, as a signature
        /// is kept.
        public var trimmed: Document {
            var kept = blocks
            func isEmpty(_ block: Block) -> Bool {
                block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            while let first = kept.first, isEmpty(first) { kept.removeFirst() }
            while let last = kept.last, isEmpty(last) { kept.removeLast() }
            if var first = kept.first, var run = first.runs.first {
                run.text = String(run.text.drop(while: { $0.isWhitespace }))
                first.runs[0] = run
                kept[0] = Block(first.kind, first.runs)
            }
            if var last = kept.last, var run = last.runs.last {
                while let end = run.text.last, end.isWhitespace { run.text.removeLast() }
                last.runs[last.runs.count - 1] = run
                kept[kept.count - 1] = Block(last.kind, last.runs)
            }
            return Document(kept)
        }
    }

    // MARK: - From plain text

    /// Plain text as a document: a line for a line, with the lines a reply
    /// quotes (`>`) as quotes. Its plain text is the text it was made from.
    public static func document(plain: String) -> Document {
        let text = plain.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return Document(lines.map { line in
            if line == ">" {
                return Block(.quote, [])
            }
            if line.hasPrefix("> ") {
                return Block(.quote, [Run(String(line.dropFirst(2)))])
            }
            return Block(.paragraph, [Run(String(line))])
        })
    }

    /// Plain text as a document, with the signature in it as it is
    /// written with formatting: `signature` is the signature as the plain
    /// text has it, `signatureHTML` the same one formatted. A signature
    /// that is the standard one is the link it always is.
    public static func document(plain: String, signature: String, signatureHTML: String?) -> Document {
        let whole = document(plain: plain)
        guard !signature.isEmpty else { return whole }
        let formatted: Document
        if let signatureHTML, !signatureHTML.isEmpty {
            formatted = document(html: signatureHTML)
        } else if signature == MobileSignature.standard {
            formatted = standardSignature
        } else {
            return whole
        }
        return replacing(document(plain: signature), with: formatted, in: whole) ?? whole
    }

    /// The standard signature as it is sent: three dashes, then "Sent
    /// from Minus Email" with the name a link, all a size down.
    public static var standardSignature: Document {
        Document([
            Block(.paragraph, [Run(MobileSignature.standardRule, small: true)]),
            Block(.paragraph, [
                Run(MobileSignature.standardLead, small: true),
                Run(MobileSignature.standardName, link: MobileSignature.standardLink, small: true),
            ]),
        ])
    }

    /// The document with the first lines that read as `old` does replaced
    /// by `new`. Nil when no lines read so. Lines quoted from other mail
    /// are not looked at.
    public static func replacing(_ old: Document, with new: Document, in whole: Document) -> Document? {
        // A space left at the end of a line does not make it another line.
        func words(_ block: Block) -> String {
            var text = block.text
            while let last = text.last, last == " " || last == "\t" { text.removeLast() }
            return text
        }
        let wanted = old.blocks.map(words)
        guard !wanted.isEmpty, whole.blocks.count >= wanted.count else { return nil }
        for start in 0...(whole.blocks.count - wanted.count) {
            let slice = whole.blocks[start..<(start + wanted.count)]
            guard !slice.contains(where: { $0.kind == .quote }),
                  slice.map(words) == wanted
            else { continue }
            var blocks = whole.blocks
            blocks.replaceSubrange(start..<(start + wanted.count), with: new.blocks)
            return Document(blocks)
        }
        return nil
    }

    /// What was typed, formatted, followed by the rest of a message that
    /// is plain text: a reply written under a thread, with its signature
    /// and the mail it answers. `body` is the whole message as plain text,
    /// which begins with what was typed.
    public static func document(
        typedHTML: String,
        typed: String,
        body: String,
        signature: String,
        signatureHTML: String?
    ) -> Document {
        let first = document(html: typedHTML)
        guard body.hasPrefix(typed), body.count > typed.count else { return first }
        var rest = String(body.dropFirst(typed.count))
        // The line break that ended what was typed.
        if rest.hasPrefix("\n") {
            rest.removeFirst()
        }
        let after = document(plain: rest, signature: signature, signatureHTML: signatureHTML)
        return Document(first.blocks + after.blocks)
    }

    // MARK: - To HTML

    static func html(of blocks: [Block]) -> String {
        var out: [String] = []
        var index = 0
        while index < blocks.count {
            let block = blocks[index]
            switch block.kind {
            case .paragraph:
                let inner = html(of: block.runs)
                out.append("<div>" + (inner.isEmpty ? "<br>" : inner) + "</div>")
                index += 1
            case .bullet:
                var items: [String] = []
                while index < blocks.count, blocks[index].kind == .bullet {
                    items.append("<li>" + html(of: blocks[index].runs) + "</li>")
                    index += 1
                }
                out.append("<ul>" + items.joined() + "</ul>")
            case .numbered:
                var items: [String] = []
                while index < blocks.count, case .numbered(let number) = blocks[index].kind {
                    items.append("<li value=\"\(number)\">" + html(of: blocks[index].runs) + "</li>")
                    index += 1
                }
                out.append("<ol>" + items.joined() + "</ol>")
            case .quote:
                var lines: [String] = []
                while index < blocks.count, blocks[index].kind == .quote {
                    let inner = html(of: blocks[index].runs)
                    lines.append("<div>" + (inner.isEmpty ? "<br>" : inner) + "</div>")
                    index += 1
                }
                out.append(
                    "<blockquote style=\"margin:0 0 0 0.8ex;border-left:1px solid #ccc;padding-left:1ex\">"
                        + lines.joined() + "</blockquote>"
                )
            }
        }
        return out.joined(separator: "\n")
    }

    private static func html(of runs: [Run]) -> String {
        runs.map { run in
            var text = escaped(run.text)
            if run.strike { text = "<s>" + text + "</s>" }
            if run.underline { text = "<u>" + text + "</u>" }
            if run.italic { text = "<i>" + text + "</i>" }
            if run.bold { text = "<b>" + text + "</b>" }
            if run.small { text = "<small>" + text + "</small>" }
            if let link = run.link, !link.isEmpty {
                text = "<a href=\"" + escaped(link) + "\">" + text + "</a>"
            }
            return text
        }.joined()
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - From HTML

    /// HTML as a document. It reads what `html` writes, and the plain kind
    /// of HTML a signature is kept as: what it does not know it reads as
    /// the text inside.
    public static func document(html: String) -> Document {
        var reader = Reader()
        reader.read(html)
        return Document(reader.finished())
    }

    private struct Reader {
        private var blocks: [Block] = []
        private var runs: [Run] = []
        /// Whether the line being read has been begun, by text or a tag.
        private var open = false
        private var bold = 0
        private var italic = 0
        private var underline = 0
        private var strike = 0
        private var small = 0
        private var links: [String] = []
        private var quotes = 0
        /// The lists being read, innermost last: nil for bullets, the next
        /// number for a numbered one.
        private var lists: [Int?] = []
        private var item: Kind?
        private var skipping = 0

        mutating func read(_ html: String) {
            var rest = Substring(html)
            while let lt = rest.firstIndex(of: "<") {
                text(rest[rest.startIndex..<lt])
                guard let gt = rest[lt...].firstIndex(of: ">") else {
                    // A stray "<" is text.
                    text(rest[lt...])
                    rest = ""
                    break
                }
                tag(String(rest[rest.index(after: lt)..<gt]))
                rest = rest[rest.index(after: gt)...]
            }
            text(rest)
        }

        mutating func finished() -> [Block] {
            endLine(force: false)
            return blocks
        }

        private var kind: Kind {
            if let item { return item }
            return quotes > 0 ? .quote : .paragraph
        }

        private mutating func text(_ raw: Substring) {
            guard skipping == 0, !raw.isEmpty else { return }
            // HTML's own line breaks and runs of space are one space.
            var collapsed = ""
            var lastWasSpace = false
            for character in RichText.unescaped(String(raw)) {
                if character == "\n" || character == "\r" || character == "\t" || character == " " {
                    if !lastWasSpace { collapsed.append(" ") }
                    lastWasSpace = true
                } else {
                    collapsed.append(character == "\u{00A0}" ? " " : character)
                    lastWasSpace = false
                }
            }
            // Space between blocks is not text.
            if !open, collapsed.trimmingCharacters(in: .whitespaces).isEmpty { return }
            if !open, collapsed.hasPrefix(" ") { collapsed.removeFirst() }
            open = true
            runs.append(Run(
                collapsed,
                bold: bold > 0,
                italic: italic > 0,
                underline: underline > 0,
                strike: strike > 0,
                link: links.last,
                small: small > 0
            ))
        }

        /// Ends the line being read. An empty one counts only when a tag
        /// said there is a line (`force`).
        private mutating func endLine(force: Bool) {
            guard open || force else { return }
            blocks.append(Block(kind, runs))
            runs = []
            open = false
        }

        private mutating func tag(_ inside: String) {
            var body = inside.trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("!") || body.hasPrefix("?") { return }
            let closing = body.hasPrefix("/")
            if closing { body.removeFirst() }
            if body.hasSuffix("/") { body.removeLast() }
            let name = body.prefix { !$0.isWhitespace }.lowercased()
            if name == "style" || name == "script" || name == "head" || name == "title" {
                skipping = max(0, skipping + (closing ? -1 : 1))
                return
            }
            guard skipping == 0 else { return }
            switch name {
            case "br":
                // A break at the end of a block only keeps the block open.
                if open { endLine(force: true) } else { open = true }
            case "div", "p", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "table":
                endLine(force: false)
            case "blockquote":
                endLine(force: false)
                quotes = max(0, quotes + (closing ? -1 : 1))
            case "ul":
                endLine(force: false)
                if closing { if !lists.isEmpty { lists.removeLast() } } else { lists.append(nil) }
                item = nil
            case "ol":
                endLine(force: false)
                if closing {
                    if !lists.isEmpty { lists.removeLast() }
                } else {
                    lists.append(Int(RichText.attribute("start", in: body) ?? "") ?? 1)
                }
                item = nil
            case "li":
                endLine(force: false)
                if closing {
                    item = nil
                } else if let last = lists.last, let next = last {
                    let number = Int(RichText.attribute("value", in: body) ?? "") ?? next
                    item = .numbered(number)
                    lists[lists.count - 1] = number + 1
                } else {
                    item = .bullet
                }
                if !closing { open = true }
            case "b", "strong":
                bold = max(0, bold + (closing ? -1 : 1))
            case "i", "em":
                italic = max(0, italic + (closing ? -1 : 1))
            case "u":
                underline = max(0, underline + (closing ? -1 : 1))
            case "s", "strike", "del":
                strike = max(0, strike + (closing ? -1 : 1))
            case "small":
                small = max(0, small + (closing ? -1 : 1))
            case "a":
                if closing {
                    if !links.isEmpty { links.removeLast() }
                } else {
                    links.append(RichText.unescaped(RichText.attribute("href", in: body) ?? ""))
                }
            default:
                break
            }
        }
    }

    /// The value of an attribute in the inside of a tag.
    static func attribute(_ name: String, in tag: String) -> String? {
        let lower = tag.lowercased()
        var search = lower.startIndex
        while let found = lower.range(of: name + "=", range: search..<lower.endIndex) {
            // Not the tail of a longer name.
            if found.lowerBound > lower.startIndex,
               !lower[lower.index(before: found.lowerBound)].isWhitespace {
                search = found.upperBound
                continue
            }
            let offset = lower.distance(from: lower.startIndex, to: found.upperBound)
            let rest = tag[tag.index(tag.startIndex, offsetBy: offset)...]
            guard let first = rest.first else { return "" }
            if first == "\"" || first == "'" {
                let value = rest.dropFirst()
                return String(value.prefix { $0 != first })
            }
            return String(rest.prefix { !$0.isWhitespace })
        }
        return nil
    }

    static func unescaped(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[rest.startIndex..<amp]
            let tail = rest[amp...]
            guard let semi = tail.firstIndex(of: ";"),
                  tail.distance(from: tail.startIndex, to: semi) <= 10
            else {
                out += "&"
                rest = rest[rest.index(after: amp)...]
                continue
            }
            let name = String(tail[tail.index(after: tail.startIndex)..<semi])
            if let character = entity(name) {
                out.append(character)
                rest = rest[rest.index(after: semi)...]
            } else {
                out += "&"
                rest = rest[rest.index(after: amp)...]
            }
        }
        out += rest
        return out
    }

    private static func entity(_ name: String) -> Character? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return "\u{00A0}"
        default: break
        }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let code: UInt32?
        if digits.hasPrefix("x") || digits.hasPrefix("X") {
            code = UInt32(digits.dropFirst(), radix: 16)
        } else {
            code = UInt32(digits)
        }
        return code.flatMap(Unicode.Scalar.init).map(Character.init)
    }

    // MARK: - Links

    /// What was pasted or typed as a link's address, as an address: with
    /// `https://` when it names no scheme. Nil when it is not one.
    public static func linkAddress(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") {
            return trimmed
        }
        guard !trimmed.contains(":"), trimmed.contains("."), !trimmed.hasPrefix("."), !trimmed.hasSuffix(".")
        else { return nil }
        return trimmed.contains("@") && !trimmed.contains("/") ? "mailto:" + trimmed : "https://" + trimmed
    }

    /// Whether pasted text is an address on its own: pasted over a
    /// selection, it makes the selection a link.
    public static func isAddress(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (lower.hasPrefix("http://") || lower.hasPrefix("https://")) && linkAddress(text) != nil
    }
}
