import Foundation
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

extension NSAttributedString.Key {
    /// A link's address. Not the system's own link attribute, which the
    /// text views draw and follow in their own way.
    static let minusLink = NSAttributedString.Key("minus.link")
    /// Set on every character of a quoted line, its line break included.
    static let minusQuote = NSAttributedString.Key("minus.quote")
    /// Set on text written a size down.
    static let minusSmall = NSAttributedString.Key("minus.small")
}

/// How the editor's text looks.
struct RichStyle: Equatable {
    let size: CGFloat
    let primary: RichColor
    let secondary: RichColor
    let accent: RichColor

    init(_ palette: MinusEmailPalette) {
        size = MinusEmailTypography.body.size(onMac: Platform.isMac)
        primary = RichStyle.color(palette.textPrimary)
        secondary = RichStyle.color(palette.textSecondary)
        accent = RichStyle.color(palette.accent)
    }

    private static func color(_ rgb: MinusEmailRGB) -> RichColor {
        RichColor(
            red: CGFloat(rgb.red),
            green: CGFloat(rgb.green),
            blue: CGFloat(rgb.blue),
            alpha: CGFloat(rgb.alpha)
        )
    }

    func font(bold: Bool, italic: Bool, small: Bool = false) -> RichFont {
        let size = small ? (self.size * 0.85).rounded() : self.size
        let base = bold ? RichFont.boldSystemFont(ofSize: size) : RichFont.systemFont(ofSize: size)
        guard italic else { return base }
        #if canImport(UIKit)
        let traits: UIFontDescriptor.SymbolicTraits = bold ? [.traitItalic, .traitBold] : [.traitItalic]
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return UIFont(descriptor: descriptor, size: size)
        #else
        let traits: NSFontDescriptor.SymbolicTraits = bold ? [.italic, .bold] : [.italic]
        return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: size) ?? base
        #endif
    }

    static func traits(of font: RichFont?) -> (bold: Bool, italic: Bool) {
        guard let font else { return (false, false) }
        let traits = font.fontDescriptor.symbolicTraits
        #if canImport(UIKit)
        return (traits.contains(.traitBold), traits.contains(.traitItalic))
        #else
        return (traits.contains(.bold), traits.contains(.italic))
        #endif
    }

    func paragraph(quote: Bool) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        if quote {
            style.firstLineHeadIndent = 14
            style.headIndent = 14
        }
        return style
    }
}

/// Between the editor's text and the document a message is made of.
enum RichAttributed {
    typealias Attributes = [NSAttributedString.Key: Any]

    static let bullet = "\u{2022} "

    static func attributes(for run: RichText.Run, quote: Bool, style: RichStyle) -> Attributes {
        var attributes: Attributes = [
            .font: style.font(bold: run.bold, italic: run.italic, small: run.small),
            .foregroundColor: run.link != nil ? style.accent : (quote ? style.secondary : style.primary),
            .paragraphStyle: style.paragraph(quote: quote),
        ]
        if run.underline {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if run.strike {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if let link = run.link {
            attributes[.minusLink] = link
        }
        if quote {
            attributes[.minusQuote] = true
        }
        if run.small {
            attributes[.minusSmall] = true
        }
        return attributes
    }

    static func plain(quote: Bool, style: RichStyle) -> Attributes {
        attributes(for: RichText.Run(""), quote: quote, style: style)
    }

    /// What a piece of the editor's text says about itself.
    static func run(_ text: String, _ attributes: Attributes) -> RichText.Run {
        let traits = RichStyle.traits(of: attributes[.font] as? RichFont)
        var link = attributes[.minusLink] as? String
        if link == nil {
            // Pasted from somewhere that marks links the system's way.
            if let url = attributes[.link] as? URL {
                link = url.absoluteString
            } else if let text = attributes[.link] as? String {
                link = text
            }
        }
        return RichText.Run(
            text,
            bold: traits.bold,
            italic: traits.italic,
            underline: ((attributes[.underlineStyle] as? Int) ?? 0) != 0,
            strike: ((attributes[.strikethroughStyle] as? Int) ?? 0) != 0,
            link: link,
            small: attributes[.minusSmall] != nil
        )
    }

    static func attributed(_ document: RichText.Document, style: RichStyle) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (index, block) in document.blocks.enumerated() {
            let quote = block.kind == .quote
            let base = plain(quote: quote, style: style)
            switch block.kind {
            case .bullet:
                out.append(NSAttributedString(string: bullet, attributes: base))
            case .numbered(let number):
                out.append(NSAttributedString(string: "\(number). ", attributes: base))
            case .paragraph, .quote:
                break
            }
            for run in block.runs {
                out.append(NSAttributedString(
                    string: run.text,
                    attributes: attributes(for: run, quote: quote, style: style)
                ))
            }
            if index < document.blocks.count - 1 {
                out.append(NSAttributedString(string: "\n", attributes: base))
            }
        }
        return out
    }

    /// Each line's range, without the line break that ends it.
    static func lines(of string: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var location = 0
        while true {
            let found = string.range(
                of: "\n",
                options: [],
                range: NSRange(location: location, length: string.length - location)
            )
            if found.location == NSNotFound {
                ranges.append(NSRange(location: location, length: string.length - location))
                return ranges
            }
            ranges.append(NSRange(location: location, length: found.location - location))
            location = found.location + 1
        }
    }

    /// The line a place in the text is on, without its line break.
    static func line(at location: Int, in string: NSString) -> NSRange {
        let place = max(0, min(location, string.length))
        let before = string.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: place))
        let start = before.location == NSNotFound ? 0 : before.location + 1
        let after = string.range(of: "\n", options: [], range: NSRange(location: place, length: string.length - place))
        let end = after.location == NSNotFound ? string.length : after.location
        return NSRange(location: start, length: end - start)
    }

    /// A line with its line break, which is what carries an empty line's
    /// kind.
    static func whole(_ line: NSRange, in length: Int) -> NSRange {
        NSRange(location: line.location, length: min(line.length + 1, length - line.location))
    }

    static func isQuote(_ line: NSRange, in text: NSAttributedString) -> Bool {
        guard line.location < text.length else { return false }
        return text.attribute(.minusQuote, at: line.location, effectiveRange: nil) != nil
    }

    /// A number a line begins with as a list's item does: "3. ".
    static func number(in text: String) -> (value: Int, length: Int)? {
        let digits = text.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(digits.count),
              text.dropFirst(digits.count).hasPrefix(". "),
              let value = Int(digits)
        else { return nil }
        return (value, digits.count + 2)
    }

    private static func dropping(_ count: Int, from runs: [RichText.Run]) -> [RichText.Run] {
        var left = count
        var out: [RichText.Run] = []
        for var run in runs {
            if left > 0 {
                let taken = min(left, run.text.count)
                run.text = String(run.text.dropFirst(taken))
                left -= taken
            }
            out.append(run)
        }
        return out
    }

    static func document(_ text: NSAttributedString) -> RichText.Document {
        let string = text.string as NSString
        var blocks: [RichText.Block] = []
        for line in lines(of: string) {
            var runs: [RichText.Run] = []
            if line.length > 0 {
                text.enumerateAttributes(in: line, options: []) { attributes, range, _ in
                    let piece = string.substring(with: range)
                        .replacingOccurrences(of: "\u{FFFC}", with: "")
                        .replacingOccurrences(of: "\r", with: "")
                    runs.append(run(piece, attributes))
                }
            }
            if isQuote(line, in: text) {
                blocks.append(RichText.Block(.quote, runs))
                continue
            }
            let words = runs.map(\.text).joined()
            if words.hasPrefix(bullet) {
                blocks.append(RichText.Block(.bullet, dropping(bullet.count, from: runs)))
            } else if let number = number(in: words) {
                blocks.append(RichText.Block(.numbered(number.value), dropping(number.length, from: runs)))
            } else {
                blocks.append(RichText.Block(.paragraph, runs))
            }
        }
        return RichText.Document(blocks)
    }

    /// Gives every piece of the text the look its meaning has, and nothing
    /// else: text pasted from elsewhere loses its own fonts and colours.
    static func normalize(_ storage: NSTextStorage, style: RichStyle) {
        let string = storage.string as NSString
        var changes: [(NSRange, Attributes)] = []
        for line in lines(of: string) {
            let quote = isQuote(line, in: storage)
            let range = whole(line, in: string.length)
            guard range.length > 0 else { continue }
            storage.enumerateAttributes(in: range, options: []) { attributes, piece, _ in
                var wanted = self.attributes(for: run("", attributes), quote: quote, style: style)
                if let attachment = attributes[.attachment] {
                    wanted[.attachment] = attachment
                }
                if !(attributes as NSDictionary).isEqual(to: wanted) {
                    changes.append((piece, wanted))
                }
            }
        }
        guard !changes.isEmpty else { return }
        storage.beginEditing()
        for (range, attributes) in changes {
            storage.setAttributes(attributes, range: range)
        }
        storage.endEditing()
    }
}

enum RichTrait {
    case bold
    case italic
    case underline
    case strike
}

enum RichLine {
    case bullet
    case numbered
    case quote
}

/// What an edit the editor made itself leaves behind.
struct RichChange {
    var selection: NSRange
    /// Set when what is typed next is, or is no longer, quoted.
    var quoteTyping: Bool?
}
