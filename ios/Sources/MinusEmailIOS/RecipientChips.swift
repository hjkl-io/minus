import MinusEmailCore
import Foundation

/// An address field shown as chips. The field is still one line of text,
/// addresses separated by commas, as it is sent and saved: every address
/// that a separator has ended is a chip, and what follows the last
/// separator is the one being typed.
public enum RecipientChips {
    /// The addresses that are chips, in the order written.
    public static func entered(in field: String) -> [String] {
        guard let last = field.lastIndex(where: isSeparator) else { return [] }
        return field[..<last]
            .split(whereSeparator: isSeparator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// What is being typed after the chips. A space typed inside it is
    /// kept: a name is typed with one, to find a person by it.
    public static func typing(in field: String) -> String {
        let tail: Substring
        if let last = field.lastIndex(where: isSeparator) {
            tail = field[field.index(after: last)...]
        } else {
            tail = field[...]
        }
        return String(tail.drop(while: \.isWhitespace))
    }

    /// The field that holds these chips and this text.
    public static func field(entered: [String], typing: String) -> String {
        entered.isEmpty ? typing : entered.joined(separator: ", ") + ", " + typing
    }

    /// The field after its text has been typed in. A separator ends an
    /// address by being part of the text. A space ends one too, once it
    /// is a whole address: nobody types a space into an address.
    public static func field(_ field: String, typed text: String) -> String {
        let chips = entered(in: field)
        if text.last?.isWhitespace == true, let whole = address(text) {
            return self.field(entered: chips + [whole], typing: "")
        }
        return self.field(entered: chips, typing: text)
    }

    /// The field when it is left: an address typed out in full becomes a
    /// chip. Anything else is left as it was typed.
    public static func settled(_ field: String) -> String {
        guard let whole = address(typing(in: field)) else { return field }
        return self.field(entered: entered(in: field) + [whole], typing: "")
    }

    /// The field without one of its chips.
    public static func removing(at index: Int, from field: String) -> String {
        var chips = entered(in: field)
        guard chips.indices.contains(index) else { return field }
        chips.remove(at: index)
        return self.field(entered: chips, typing: typing(in: field))
    }

    /// The field without its last chip, for a backspace with nothing typed.
    public static func removingLast(from field: String) -> String {
        removing(at: entered(in: field).count - 1, from: field)
    }

    /// A chip turned back into text to be corrected. An address being
    /// typed at that moment becomes a chip if it is whole, and gives way
    /// if it is not.
    public static func editing(at index: Int, in field: String) -> String {
        let settledField = settled(field)
        var chips = entered(in: settledField)
        guard chips.indices.contains(index) else { return field }
        let picked = chips.remove(at: index)
        return self.field(entered: chips, typing: picked)
    }

    /// What a chip says: the person's name when the address is known, and
    /// the address when it is not.
    public static func label(for address: String, among contacts: [Contact]) -> String {
        let wanted = address.lowercased()
        let known = contacts.first { $0.email.lowercased() == wanted }
        guard let name = known?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return address
        }
        return name
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character == "," || character == ";"
    }

    /// The text as an address, when it is a whole one and nothing else.
    private static func address(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.firstIndex(of: "@"), at != trimmed.startIndex,
              trimmed.index(after: at) != trimmed.endIndex,
              !trimmed.contains(where: \.isWhitespace)
        else { return nil }
        return trimmed
    }
}
