import Foundation
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The edits the editor makes itself.
enum RichEdits {
    typealias Attributes = RichAttributed.Attributes

    static func has(_ trait: RichTrait, _ attributes: Attributes) -> Bool {
        let run = RichAttributed.run("", attributes)
        switch trait {
        case .bold: return run.bold
        case .italic: return run.italic
        case .underline: return run.underline
        case .strike: return run.strike
        }
    }

    static func setting(_ trait: RichTrait, _ on: Bool, in attributes: Attributes, style: RichStyle) -> Attributes {
        var next = attributes
        let run = RichAttributed.run("", attributes)
        switch trait {
        case .bold:
            next[.font] = style.font(bold: on, italic: run.italic, small: run.small)
        case .italic:
            next[.font] = style.font(bold: run.bold, italic: on, small: run.small)
        case .underline:
            if on {
                next[.underlineStyle] = NSUnderlineStyle.single.rawValue
            } else {
                next.removeValue(forKey: .underlineStyle)
            }
        case .strike:
            if on {
                next[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            } else {
                next.removeValue(forKey: .strikethroughStyle)
            }
        }
        return next
    }

    /// Bold, italic and the like over a selection: off when all of it has
    /// it, on otherwise.
    static func toggle(_ trait: RichTrait, in storage: NSTextStorage, range: NSRange, style: RichStyle) {
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return }
        var all = true
        storage.enumerateAttributes(in: range, options: []) { attributes, _, _ in
            if !has(trait, attributes) {
                all = false
            }
        }
        var changes: [(NSRange, Attributes)] = []
        storage.enumerateAttributes(in: range, options: []) { attributes, piece, _ in
            changes.append((piece, setting(trait, !all, in: attributes, style: style)))
        }
        storage.beginEditing()
        for (piece, attributes) in changes {
            storage.setAttributes(attributes, range: piece)
        }
        storage.endEditing()
    }

    private static func setQuote(_ on: Bool, line: NSRange, in storage: NSTextStorage) {
        let range = RichAttributed.whole(line, in: storage.length)
        guard range.length > 0 else { return }
        if on {
            storage.addAttribute(.minusQuote, value: true, range: range)
        } else {
            storage.removeAttribute(.minusQuote, range: range)
        }
    }

    /// Makes the lines of the selection a list or a quote, or plain lines
    /// again when they all are one already.
    static func toggle(_ kind: RichLine, in storage: NSTextStorage, selection: NSRange, style: RichStyle) -> RichChange {
        let string = storage.string as NSString
        let start = min(selection.location, string.length)
        let end = min(NSMaxRange(selection), string.length)
        let lines = RichAttributed.lines(of: string).filter {
            NSMaxRange($0) >= start && ($0.location < end || $0.location == start)
        }
        guard let last = lines.last else { return RichChange(selection: selection, quoteTyping: nil) }
        if kind == .quote {
            let all = lines.allSatisfy { RichAttributed.isQuote($0, in: storage) }
            for line in lines {
                setQuote(!all, line: line, in: storage)
            }
            return RichChange(selection: NSRange(location: NSMaxRange(last), length: 0), quoteTyping: !all)
        }
        let contents = lines.map { string.substring(with: $0) }
        let all = contents.allSatisfy {
            kind == .bullet ? $0.hasPrefix(RichAttributed.bullet) : RichAttributed.number(in: $0) != nil
        }
        var grown = 0
        for index in lines.indices.reversed() {
            let line = lines[index]
            let content = contents[index]
            let old = content.hasPrefix(RichAttributed.bullet)
                ? (RichAttributed.bullet as NSString).length
                : (RichAttributed.number(in: content)?.length ?? 0)
            let new = all ? "" : (kind == .bullet ? RichAttributed.bullet : "\(index + 1). ")
            let plain = RichAttributed.plain(quote: RichAttributed.isQuote(line, in: storage), style: style)
            storage.replaceCharacters(
                in: NSRange(location: line.location, length: old),
                with: NSAttributedString(string: new, attributes: plain)
            )
            grown += (new as NSString).length - old
        }
        return RichChange(selection: NSRange(location: NSMaxRange(last) + grown, length: 0), quoteTyping: nil)
    }

    /// The link the caret is in, or the selection begins in.
    static func link(in storage: NSTextStorage, at range: NSRange) -> (address: String, range: NSRange)? {
        guard storage.length > 0 else { return nil }
        let probe = min(range.location, storage.length - 1)
        var found = NSRange(location: 0, length: 0)
        let address = storage.attribute(
            .minusLink,
            at: probe,
            longestEffectiveRange: &found,
            in: NSRange(location: 0, length: storage.length)
        ) as? String
        guard let address else { return nil }
        return (address, found)
    }

    /// Links the range, or unlinks it with no address. With nothing
    /// selected the address itself is put in as a link.
    static func setLink(_ address: String?, in storage: NSTextStorage, range: NSRange, style: RichStyle) -> NSRange {
        let range = NSRange(
            location: min(range.location, storage.length),
            length: min(range.length, storage.length - min(range.location, storage.length))
        )
        if range.length == 0 {
            guard let address else { return range }
            let string = storage.string as NSString
            let quote = RichAttributed.isQuote(RichAttributed.line(at: range.location, in: string), in: storage)
            let attributes = RichAttributed.attributes(for: RichText.Run("", link: address), quote: quote, style: style)
            storage.replaceCharacters(in: range, with: NSAttributedString(string: address, attributes: attributes))
            return NSRange(location: range.location + (address as NSString).length, length: 0)
        }
        if let address {
            storage.addAttribute(.minusLink, value: address, range: range)
        } else {
            storage.removeAttribute(.minusLink, range: range)
            storage.removeAttribute(.link, range: range)
        }
        return NSRange(location: NSMaxRange(range), length: 0)
    }

    /// What typing does that the text view would not do by itself. Nil
    /// leaves the key to the text view.
    static func intercept(
        _ storage: NSTextStorage,
        range: NSRange,
        replacement: String,
        style: RichStyle
    ) -> RichChange? {
        let string = storage.string as NSString
        guard NSMaxRange(range) <= string.length else { return nil }
        if range.length > 0 {
            // An address pasted over a selection links it.
            guard RichText.isAddress(replacement), let address = RichText.linkAddress(replacement) else {
                return nil
            }
            storage.addAttribute(.minusLink, value: address, range: range)
            return RichChange(selection: NSRange(location: NSMaxRange(range), length: 0), quoteTyping: nil)
        }
        let line = RichAttributed.line(at: range.location, in: string)
        let content = string.substring(with: line)
        let before = string.substring(with: NSRange(location: line.location, length: range.location - line.location))
        let quote = RichAttributed.isQuote(line, in: storage)
        let plain = RichAttributed.plain(quote: quote, style: style)

        if replacement == " " {
            if before == "-" || before == "*" {
                storage.replaceCharacters(
                    in: NSRange(location: line.location, length: 1),
                    with: NSAttributedString(string: RichAttributed.bullet, attributes: plain)
                )
                return RichChange(
                    selection: NSRange(location: line.location + (RichAttributed.bullet as NSString).length, length: 0),
                    quoteTyping: nil
                )
            }
            if before == ">", !quote {
                storage.replaceCharacters(in: NSRange(location: line.location, length: 1), with: "")
                setQuote(true, line: NSRange(location: line.location, length: line.length - 1), in: storage)
                return RichChange(selection: NSRange(location: line.location, length: 0), quoteTyping: true)
            }
            return nil
        }
        guard replacement == "\n" else { return nil }

        if content.hasPrefix(RichAttributed.bullet) {
            let mark = (RichAttributed.bullet as NSString).length
            if content == RichAttributed.bullet {
                // Return on an empty item ends the list.
                storage.replaceCharacters(in: line, with: "")
                return RichChange(selection: NSRange(location: line.location, length: 0), quoteTyping: nil)
            }
            guard range.location >= line.location + mark else { return nil }
            storage.replaceCharacters(
                in: range,
                with: NSAttributedString(string: "\n" + RichAttributed.bullet, attributes: plain)
            )
            return RichChange(selection: NSRange(location: range.location + 1 + mark, length: 0), quoteTyping: nil)
        }
        if let number = RichAttributed.number(in: content) {
            if content.count == number.length {
                storage.replaceCharacters(in: line, with: "")
                return RichChange(selection: NSRange(location: line.location, length: 0), quoteTyping: nil)
            }
            guard range.location >= line.location + number.length else { return nil }
            let next = "\n\(number.value + 1). "
            storage.replaceCharacters(in: range, with: NSAttributedString(string: next, attributes: plain))
            return RichChange(
                selection: NSRange(location: range.location + (next as NSString).length, length: 0),
                quoteTyping: nil
            )
        }
        if quote, content.isEmpty {
            // Return on an empty quoted line ends the quote.
            setQuote(false, line: line, in: storage)
            return RichChange(selection: range, quoteTyping: false)
        }
        return nil
    }

    /// `**word**`, just finished at the caret, becomes the word in bold.
    /// Returns where the caret then is.
    static func boldShortcut(_ storage: NSTextStorage, caret: Int, style: RichStyle) -> Int? {
        let string = storage.string as NSString
        guard caret <= string.length, caret >= 5 else { return nil }
        let line = RichAttributed.line(at: caret, in: string)
        guard caret > line.location else { return nil }
        let before = string.substring(with: NSRange(location: line.location, length: caret - line.location)) as NSString
        guard before.length >= 5, before.hasSuffix("**") else { return nil }
        let body = before.substring(to: before.length - 2) as NSString
        let open = body.range(of: "**", options: .backwards)
        guard open.location != NSNotFound else { return nil }
        let inner = body.substring(from: NSMaxRange(open))
        guard let first = inner.first, let last = inner.last,
              !inner.contains("*"), !first.isWhitespace, !last.isWhitespace
        else { return nil }
        let start = line.location + open.location
        var attributes = storage.attributes(at: start + 2, effectiveRange: nil)
        attributes = setting(.bold, true, in: attributes, style: style)
        storage.replaceCharacters(
            in: NSRange(location: start, length: caret - start),
            with: NSAttributedString(string: inner, attributes: attributes)
        )
        return start + (inner as NSString).length
    }

    /// What is typed after a link is not part of the link. Returns the
    /// attributes to type with when they need changing.
    static func typing(_ attributes: Attributes, storage: NSTextStorage, caret: Int, style: RichStyle) -> Attributes? {
        guard attributes[.minusLink] != nil else { return nil }
        if caret < storage.length, storage.attribute(.minusLink, at: caret, effectiveRange: nil) != nil {
            return nil
        }
        var run = RichAttributed.run("", attributes)
        run.link = nil
        return RichAttributed.attributes(for: run, quote: attributes[.minusQuote] != nil, style: style)
    }
}

/// What the editor needs of a text view, the same on both systems.
@MainActor
protocol RichHost: AnyObject {
    var richStorage: NSTextStorage? { get }
    var richSelection: NSRange { get set }
    var richTyping: [NSAttributedString.Key: Any] { get set }
    /// A character is still being put together, as with accents and
    /// Chinese or Japanese input: the text is left alone until it is done.
    var richIsComposing: Bool { get }
    func richSet(_ text: NSAttributedString)
    /// After an edit the text view did not make itself, which its undo
    /// knows nothing of.
    func richForgetUndo()
}

#if canImport(UIKit)
extension UITextView: RichHost {
    var richStorage: NSTextStorage? { textStorage }
    var richSelection: NSRange {
        get { selectedRange }
        set { selectedRange = newValue }
    }
    var richTyping: [NSAttributedString.Key: Any] {
        get { typingAttributes }
        set { typingAttributes = newValue }
    }
    var richIsComposing: Bool { markedTextRange != nil }
    func richSet(_ text: NSAttributedString) { attributedText = text }
    func richForgetUndo() { undoManager?.removeAllActions() }
}
#elseif os(macOS)
extension NSTextView: RichHost {
    var richStorage: NSTextStorage? { textStorage }
    var richSelection: NSRange {
        get { selectedRange() }
        set { setSelectedRange(newValue) }
    }
    var richTyping: [NSAttributedString.Key: Any] {
        get { typingAttributes }
        set { typingAttributes = newValue }
    }
    var richIsComposing: Bool { hasMarkedText() }
    func richSet(_ text: NSAttributedString) { textStorage?.setAttributedString(text) }
    func richForgetUndo() { undoManager?.removeAllActions() }
}
#endif
