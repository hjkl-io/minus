import MinusEmailCore
import Foundation

/// Suggestions for an address field. The field holds addresses separated by
/// commas, and only the one being typed, after the last comma, is matched.
/// Matching is done on the phone so it is instant and works offline.
public enum MobileRecipients {
    public static let suggestionLimit = 5

    /// The contacts the text being typed could mean, in the order given: the
    /// server sends them best first. It can be the start of the address, of
    /// its domain, or of any word of the name, whatever the case or accents.
    /// Addresses already in the field are not offered again, nor is one that
    /// has been typed out in full.
    public static func suggestions(
        for field: String,
        among contacts: [Contact],
        limit: Int = suggestionLimit
    ) -> [Contact] {
        let typed = folded(String(field[typingStart(in: field)...]))
        guard !typed.isEmpty, limit > 0 else { return [] }
        let entered = Set(
            field[..<typingStart(in: field)]
                .split(whereSeparator: isSeparator)
                .map { folded(String($0)) }
        )

        var matches: [Contact] = []
        for contact in contacts {
            let email = folded(contact.email)
            guard !email.isEmpty, email != typed, !entered.contains(email) else { continue }
            let domain = email.firstIndex(of: "@").map { email[email.index(after: $0)...] } ?? ""
            guard email.hasPrefix(typed)
                || domain.hasPrefix(typed)
                || startsAWord(typed, in: folded(contact.name ?? ""))
            else { continue }
            matches.append(contact)
            if matches.count == limit { break }
        }
        return matches
    }

    /// The field once a suggestion is chosen: the address takes the place of
    /// the text being typed, with a comma after it so the next one can be
    /// typed at once. Only the bare address goes in: the field is split on
    /// commas when the message is sent, and a name may hold one.
    public static func applying(_ contact: Contact, to field: String) -> String {
        var text = String(field[..<typingStart(in: field)])
        if !text.isEmpty, !text.hasSuffix(" ") {
            text += " "
        }
        return text + contact.email.trimmingCharacters(in: .whitespacesAndNewlines) + ", "
    }

    /// What is being typed in the field, after the last separator.
    public static func typing(in field: String) -> String {
        String(field[typingStart(in: field)...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where in a suggestion's name or address the typed text is, to set
    /// it apart: at the start of a word, as suggestions are matched. Nil
    /// when it is not there.
    public static func match(of typed: String, in text: String) -> Range<String.Index>? {
        guard !typed.isEmpty else { return nil }
        var atWordStart = true
        var index = text.startIndex
        while index < text.endIndex {
            let inWord = text[index].isLetter || text[index].isNumber
            if inWord, atWordStart,
               let found = text.range(
                   of: typed,
                   options: [.caseInsensitive, .diacriticInsensitive, .anchored],
                   range: index..<text.endIndex
               ) {
                return found
            }
            atWordStart = !inWord
            index = text.index(after: index)
        }
        return nil
    }

    /// A semicolon ends an address too, as it does when the field is read.
    private static func isSeparator(_ character: Character) -> Bool {
        character == "," || character == ";"
    }

    /// Where the address being typed begins: after the last separator.
    private static func typingStart(in field: String) -> String.Index {
        guard let separator = field.lastIndex(where: isSeparator) else {
            return field.startIndex
        }
        return field.index(after: separator)
    }

    private static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func startsAWord(_ typed: String, in name: String) -> Bool {
        var atWordStart = true
        var index = name.startIndex
        while index < name.endIndex {
            let inWord = name[index].isLetter || name[index].isNumber
            if inWord, atWordStart, name[index...].hasPrefix(typed) {
                return true
            }
            atWordStart = !inWord
            index = name.index(after: index)
        }
        return false
    }
}
