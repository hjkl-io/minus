import MinusEmailCore
import Foundation

/// The inboxes of several accounts as one list: every thread once, newest
/// first, with the account each belongs to.
public struct CombinedInbox: Equatable, Sendable {
    public let threads: [ThreadSummary]
    /// The account each thread belongs to, by the thread's id.
    public let owners: [String: String]

    public static let empty = CombinedInbox(threads: [], owners: [:])

    public init(threads: [ThreadSummary], owners: [String: String]) {
        self.threads = threads
        self.owners = owners
    }

    /// `inboxes` are the accounts in the order they are listed, each with
    /// its inbox as it stands. A thread id that two accounts both have
    /// stays with the account listed first.
    public init(_ inboxes: [(account: String, threads: [ThreadSummary])]) {
        var owners: [String: String] = [:]
        var all: [(order: Int, thread: ThreadSummary)] = []
        for inbox in inboxes {
            for thread in inbox.threads where owners[thread.id] == nil {
                owners[thread.id] = inbox.account
                all.append((all.count, thread))
            }
        }
        // Newest first; threads of the same moment keep the order they
        // were given in, so the list does not shuffle between two looks.
        all.sort { left, right in
            let a = left.thread.minusEmailDate
            let b = right.thread.minusEmailDate
            return a == b ? left.order < right.order : a > b
        }
        self.threads = all.map(\.thread)
        self.owners = owners
    }

    /// The ids sorted into the accounts they belong to, in the accounts'
    /// order of first appearance. An id no account has is left out.
    public func byAccount(_ ids: [String]) -> [(account: String, ids: [String])] {
        var order: [String] = []
        var groups: [String: [String]] = [:]
        for id in ids {
            guard let account = owners[id] else { continue }
            if groups[account] == nil {
                order.append(account)
            }
            groups[account, default: []].append(id)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }
}
