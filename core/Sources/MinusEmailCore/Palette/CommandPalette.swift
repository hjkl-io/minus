import Foundation

public enum MailAction: String, Equatable, Sendable, CaseIterable {
    case nextThread
    case previousThread
    case toggleSelection
    case archive
    case toggleRead
    case star
    case snooze
    case label
    case reply
    case search
    case compose
    case send
    case sendLater
    case retractLastSend
    case openCommandPalette
    case dismiss
    case goToInbox
    case refresh
}

public struct PaletteCommand: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let keywords: [String]
    public let shortcut: String?
    public let action: MailAction

    public init(
        id: String,
        title: String,
        keywords: [String] = [],
        shortcut: String? = nil,
        action: MailAction
    ) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.shortcut = shortcut
        self.action = action
    }
}

public struct PaletteMatch: Equatable, Sendable {
    public let command: PaletteCommand
    public let score: Int

    public init(command: PaletteCommand, score: Int) {
        self.command = command
        self.score = score
    }
}

/// ⌘K palette model. Opening is a view concern (target: <100ms); filtering is
/// pure and measured here against the <50ms budget.
public struct CommandPalette: Sendable {
    public let commands: [PaletteCommand]
    private let entries: [Entry]

    private struct Entry: Sendable {
        let command: PaletteCommand
        let candidates: [String]
    }

    public init(commands: [PaletteCommand] = CommandPalette.defaultCommands) {
        self.commands = commands
        self.entries = commands.map { command in
            Entry(
                command: command,
                candidates: ([command.title, command.id] + command.keywords).map { $0.lowercased() }
            )
        }
    }

    public func filter(_ query: String, limit: Int = 20) -> [PaletteMatch] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else {
            return commands.prefix(limit).map { PaletteMatch(command: $0, score: 0) }
        }

        var matches: [PaletteMatch] = []
        matches.reserveCapacity(entries.count)
        for entry in entries {
            var best: Int?
            for candidate in entry.candidates {
                if let score = Self.score(needle: needle, candidate: candidate) {
                    if score > (best ?? Int.min) { best = score }
                }
            }
            if let best {
                matches.append(PaletteMatch(command: entry.command, score: best))
            }
        }
        matches.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.command.title < $1.command.title
        }
        return Array(matches.prefix(limit))
    }

    static func score(needle: String, command: PaletteCommand) -> Int? {
        let candidates = [command.title, command.id] + command.keywords
        return candidates.compactMap { candidate in
            score(needle: needle, candidate: candidate.lowercased())
        }.max()
    }

    private static func score(needle: String, candidate: String) -> Int? {
        if candidate == needle { return 1_000 }
        if candidate.hasPrefix(needle) { return 900 - min(candidate.count - needle.count, 100) }
        if let range = candidate.range(of: needle) {
            let offset = candidate.distance(from: candidate.startIndex, to: range.lowerBound)
            let boundaryBonus = offset == 0 || candidate[candidate.index(before: range.lowerBound)] == " "
                ? 100 : 0
            return 600 + boundaryBonus - min(offset, 100)
        }

        // Subsequence fallback ("sndl" -> "Send later"). Contiguous matches and
        // earlier positions score higher, so the intended command stays first.
        var searchStart = candidate.startIndex
        var previousWasMatch = false
        var score = 300
        for character in needle {
            guard let index = candidate[searchStart...].firstIndex(of: character) else {
                return nil
            }
            if index == searchStart { score += 20 }
            if previousWasMatch { score += 10 }
            previousWasMatch = candidate.distance(from: searchStart, to: index) == 1
            score -= min(candidate.distance(from: candidate.startIndex, to: index), 50)
            searchStart = candidate.index(after: index)
        }
        return score
    }

    public static let defaultCommands: [PaletteCommand] = [
        PaletteCommand(id: "archive", title: "Archive", keywords: ["remove", "done"], shortcut: "e", action: .archive),
        PaletteCommand(id: "reply", title: "Reply", keywords: ["respond", "answer"], shortcut: "r", action: .reply),
        PaletteCommand(id: "star", title: "Star", keywords: ["favourite", "favorite"], shortcut: "s", action: .star),
        PaletteCommand(id: "snooze", title: "Snooze", keywords: ["later", "defer"], shortcut: "h", action: .snooze),
        PaletteCommand(id: "label", title: "Label", keywords: ["tag", "folder"], shortcut: "l", action: .label),
        PaletteCommand(id: "mark-read", title: "Mark read", keywords: ["unread", "read"], shortcut: "u", action: .toggleRead),
        PaletteCommand(id: "search", title: "Search mail", keywords: ["find", "query"], shortcut: "/", action: .search),
        PaletteCommand(id: "compose", title: "Compose", keywords: ["new", "message", "write"], shortcut: "c", action: .compose),
        PaletteCommand(id: "send", title: "Send", keywords: ["deliver"], shortcut: "⌘↵", action: .send),
        PaletteCommand(id: "send-later", title: "Send later", keywords: ["schedule", "tomorrow", "+8h"], shortcut: "⌘⇧↵", action: .sendLater),
        PaletteCommand(id: "retract", title: "Retract send", keywords: ["undo", "cancel send"], shortcut: "⌘Z", action: .retractLastSend),
        PaletteCommand(id: "inbox", title: "Go to Inbox", keywords: ["mailbox", "home"], shortcut: "g i", action: .goToInbox),
        PaletteCommand(id: "refresh", title: "Refresh", keywords: ["sync", "reload"], shortcut: "⌘R", action: .refresh),
        PaletteCommand(id: "next", title: "Next conversation", keywords: ["down", "j"], shortcut: "j", action: .nextThread),
        PaletteCommand(id: "previous", title: "Previous conversation", keywords: ["up", "k"], shortcut: "k", action: .previousThread),
        PaletteCommand(id: "select", title: "Select conversation", keywords: ["check", "x"], shortcut: "x", action: .toggleSelection),
    ]
}
