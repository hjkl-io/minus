import Foundation

public struct KeyModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)
}

public struct KeyPress: Equatable, Sendable {
    /// Lowercase character, or a named key such as "return" or "escape".
    public let key: String
    public let modifiers: KeyModifiers

    public init(_ key: String, modifiers: KeyModifiers = []) {
        self.key = key.lowercased()
        self.modifiers = modifiers
    }
}

/// What each key does. Kept as data so every device's key handling and
/// the tests use one source.
public enum KeyboardMap {
    public static func action(for press: KeyPress) -> MailAction? {
        let key = press.key
        let modifiers = press.modifiers

        if modifiers == .command {
            switch key {
            case "k": return .openCommandPalette
            case "z": return .retractLastSend
            case "return": return .send
            case "r": return .refresh
            default: return nil
            }
        }
        if modifiers == [.command, .shift] {
            switch key {
            case "return": return .sendLater
            default: return nil
            }
        }
        if modifiers == [.shift] || modifiers.isEmpty {
            switch key {
            case "j": return .nextThread
            case "k": return .previousThread
            case "x": return .toggleSelection
            case "e": return .archive
            case "r": return .reply
            case "l": return .label
            case "s": return .star
            case "h": return .snooze
            case "u": return .toggleRead
            case "/": return .search
            case "c": return .compose
            case "escape": return .dismiss
            default: return nil
            }
        }
        return nil
    }

    /// The keys as a person reads them, for a list of shortcuts.
    public static let documentedShortcuts: [(String, String)] = [
        ("j / k", "Next / previous conversation"),
        ("x", "Select conversation"),
        ("e", "Archive"),
        ("r", "Reply"),
        ("l", "Label"),
        ("s", "Star"),
        ("h", "Snooze"),
        ("u", "Toggle read"),
        ("/", "Search"),
        ("c", "Compose"),
        ("⌘K", "Command palette"),
        ("⌘Z", "Retract last send"),
        ("⌘↵", "Send"),
        ("⌘⇧↵", "Send later"),
        ("esc", "Dismiss palette or compose"),
    ]
}
