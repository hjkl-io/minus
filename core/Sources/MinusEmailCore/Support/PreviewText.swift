import Foundation

/// The line of a message shown under its subject, and in an alert.
public enum PreviewText {
    /// Characters that draw nothing. Mass mail pads its preview with runs
    /// of them, so that a mail app shows no more than the line it chose.
    private static let invisible: Set<Unicode.Scalar> = [
        "\u{00AD}", "\u{034F}", "\u{061C}", "\u{180E}", "\u{200B}", "\u{200C}", "\u{200D}",
        "\u{200E}", "\u{200F}", "\u{2060}", "\u{2800}", "\u{FEFF}",
    ]

    /// A preview without its padding: words that are nothing but invisible
    /// characters are dropped, and the rest are a single space apart. One
    /// inside a word stays, where it joins an emoji or shapes a letter.
    public static func withoutFiller(_ text: String) -> String {
        // By scalar: an invisible one after a space is the same character
        // as the space to Swift, and would hide it.
        let words = text.unicodeScalars.split(whereSeparator: { $0.properties.isWhitespace })
        return words.compactMap { word -> String? in
            guard let first = word.firstIndex(where: { !invisible.contains($0) }),
                  let last = word.lastIndex(where: { !invisible.contains($0) })
            else { return nil }
            return String(String.UnicodeScalarView(word[first...last]))
        }
        .joined(separator: " ")
    }
}
