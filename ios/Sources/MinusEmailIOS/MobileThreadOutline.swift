import MinusEmailCore
import Foundation

/// Which messages of a long thread the reader lists before it is asked for
/// the rest: how the conversation began, the last message already read, then
/// what is new. The middle is folded into one row that opens it.
public enum MobileThreadOutline {
    public enum Row: Hashable, Sendable {
        /// A message, by its place in the thread, oldest first.
        case message(Int)
        /// This many messages are folded away here.
        case hidden(Int)
    }

    /// How many opening messages stay in view.
    public static let lead = 2

    /// Where the end of the outline begins in a thread as it is first shown:
    /// at its first unread message, so nothing new is folded away, or at its
    /// last message when all of it has been read.
    public static func tailStart(of messages: [MailMessage]) -> String? {
        (messages.first(where: \.unread) ?? messages.last)?.id
    }

    /// The rows for a thread of `count` messages. `tailStart` is the place of
    /// the message the end begins at; without one it is the last message.
    public static func rows(
        count: Int,
        tailStart: Int?,
        expanded: Bool,
        newestFirst: Bool
    ) -> [Row] {
        let all = (0..<count).map { Row.message($0) }
        var rows = all
        let tail = min(max(tailStart ?? count - 1, 0), max(count - 1, 0))
        // The message before the end stays in view: where reading left off.
        let resume = max(tail - 1, 0)
        let folded = resume - lead
        // Folding a single message away would save nothing.
        if !expanded, folded >= 2 {
            rows = Array(all[..<lead]) + [.hidden(folded)] + Array(all[resume...])
        }
        return newestFirst ? Array(rows.reversed()) : rows
    }

    /// Whether a message is shown in full before the reader touches it: the
    /// end of the thread is, so everything unread is open; what came before
    /// is one line each.
    public static func opensByDefault(_ index: Int, count: Int, tailStart: Int?) -> Bool {
        index >= min(max(tailStart ?? count - 1, 0), max(count - 1, 0))
    }
}
