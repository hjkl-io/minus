import MinusEmailCore
import Foundation

/// The lists the app can show: the inbox, the other Gmail views, and
/// one list for each label.
public enum MobileMailboxView: Hashable, Sendable {
    case inbox
    case starred
    case snoozed
    case sent
    case allMail
    case spam
    case trash
    case label(id: String, title: String)

    /// The fixed rows of the mailbox menu, in order.
    public static let systemViews: [MobileMailboxView] = [.inbox, .starred, .snoozed, .sent, .allMail, .spam, .trash]

    public var title: String {
        switch self {
        case .inbox: return "Inbox"
        case .starred: return "Starred"
        // What comes back later and what goes out later, as two lists.
        case .snoozed: return "Later"
        case .sent: return "Sent"
        case .allMail: return "All Mail"
        case .spam: return "Spam"
        case .trash: return "Trash"
        case .label(_, let title): return title
        }
    }

    /// The SF Symbol beside the title.
    public var systemImage: String {
        switch self {
        case .inbox: return "tray"
        case .starred: return "star"
        case .snoozed: return "clock"
        case .sent: return "paperplane"
        case .allMail: return "tray.2"
        case .spam: return "exclamationmark.octagon"
        case .trash: return "trash"
        case .label: return "tag"
        }
    }

    public var filter: ThreadListFilter {
        switch self {
        case .inbox: return .inbox
        case .starred: return .starred
        case .snoozed: return .snoozed
        case .sent: return .systemLabel("SENT")
        case .allMail: return .allMail
        case .spam: return .systemLabel("SPAM")
        case .trash: return .trash
        case .label(let id, _): return .label(id: id)
        }
    }

    /// Whether the mail service keeps this list, so it can go further back
    /// than the phone holds. Snoozing is the app's own, so that list cannot.
    public var keepsOlderMail: Bool {
        self != .snoozed
    }

    /// Whether the thread drops out of this list once the intent is applied.
    /// Archiving only empties the inbox: a labelled thread keeps its label.
    public func loses(_ thread: ThreadSummary, after intent: MobileTriageIntent) -> Bool {
        switch self {
        case .inbox:
            return intent.removesFromInbox
        case .trash:
            return intent == .moveToInbox
        case .starred:
            return intent == .trash || (intent == .toggleStar && thread.starred)
        case .snoozed:
            // Any move ends the snooze; snoozing again only changes the time.
            return intent == .trash || intent == .moveToInbox || intent == .archive
        case .sent, .allMail, .label, .spam:
            return intent == .trash
        }
    }
}

/// One label in the mailbox menu: the last part of its name, indented under
/// the label it is nested in.
public struct MobileLabelRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let depth: Int

    public init(id: String, title: String, depth: Int) {
        self.id = id
        self.title = title
        self.depth = depth
    }

    public var view: MobileMailboxView {
        .label(id: id, title: title)
    }
}

public enum MobileLabelTree {
    /// The user's labels in menu order, children under their parents. Gmail
    /// nests with a slash (`Work/Invoices`), but a slash only nests when the
    /// label before it exists.
    public static func rows(from labels: [MailLabel]) -> [MobileLabelRow] {
        let user = labels.filter { $0.kind == .user }
        let names = Set(user.map(\.name))
        return user
            .map { (label: $0, path: path(for: $0.name, among: names)) }
            .sorted { precedes($0.path, $1.path) }
            .map { MobileLabelRow(id: $0.label.id, title: $0.path.last ?? $0.label.name, depth: $0.path.count - 1) }
    }

    /// The titles from the outermost parent down to the label itself.
    private static func path(for name: String, among names: Set<String>) -> [String] {
        let parts = name.components(separatedBy: "/")
        var cut = parts.count - 1
        while cut > 0 {
            let parent = parts[..<cut].joined(separator: "/")
            if names.contains(parent) {
                return path(for: parent, among: names) + [parts[cut...].joined(separator: "/")]
            }
            cut -= 1
        }
        return [name]
    }

    private static func precedes(_ first: [String], _ second: [String]) -> Bool {
        for (a, b) in zip(first, second) {
            switch a.caseInsensitiveCompare(b) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: continue
            }
        }
        return first.count < second.count
    }
}
