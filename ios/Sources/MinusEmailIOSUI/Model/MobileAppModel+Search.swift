import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    // MARK: - The combined inbox

    /// What ties an account to the others while the combined inbox is on.
    /// The accounts model gives the same one to every account.
    struct CombinedLink {
        /// The inboxes as one list, and whose each thread is.
        let inbox: () -> CombinedInbox
        /// An account's model, by the account's key.
        let model: (String) -> MobileAppModel?
        /// Every account's model.
        let everyone: () -> [MobileAppModel]
        /// Puts an account on screen without leaving the combined inbox.
        let focus: (MobileAppModel) -> Void
    }

    /// The list on screen is every account's inbox, not this one's alone.
    public var showsAllInboxes: Bool {
        combined != nil && mailboxView == .inbox && !isSearching
    }

    /// What the list on screen is called.
    public var listTitle: String {
        if isDraftsPresented {
            return "Drafts"
        }
        return showsAllInboxes ? "All Inboxes" : mailboxView.title
    }

    /// The list on screen is the messages set to go out later.
    public var showsQueue: Bool {
        showsScheduled && mailboxView == .snoozed && !isSearching && !isDraftsPresented
    }

    /// The colour of the account a row belongs to, for the combined inbox
    /// to draw down the row's edge.
    public func accountColor(of threadID: String) -> MobileAccountColor? {
        everyAccountsList != nil ? owner(of: threadID).accountColor : nil
    }

    // MARK: - Searching every account

    /// A search made from the combined inbox looks in every account.
    private var searchesEveryAccount: Bool {
        combined != nil && mailboxView == .inbox && isSearching
    }

    /// What the search found: this account's mail, or from the combined
    /// inbox every account's as one list, newest first.
    public var foundThreads: [ThreadSummary] {
        searchesEveryAccount ? (everyAccountsList?.threads ?? searchResults) : searchResults
    }

    /// The list on screen when it holds mail of every account, with whose
    /// each thread is: the combined inbox, or a search made from it. Nil
    /// when the list is this account's alone.
    private var everyAccountsList: CombinedInbox? {
        guard let combined else { return nil }
        if showsAllInboxes {
            return combined.inbox()
        }
        guard searchesEveryAccount else { return nil }
        if let foundEverywhere {
            return foundEverywhere
        }
        // This account's first: an id two accounts both have stays here.
        let others = combined.everyone().filter { $0 !== self && $0.query == query }
        let found = CombinedInbox(
            [(accountKey, searchResults)] + others.map { ($0.accountKey, $0.searchResults) }
        )
        foundEverywhere = found
        return found
    }

    /// Another account's search found something: the list is put together
    /// again.
    func otherAccountFound() {
        guard searchesEveryAccount else { return }
        objectWillChange.send()
        foundEverywhere = nil
    }

    /// From the combined inbox, what is typed is looked for in every
    /// account: each is given the same words and searches its own mail.
    func searchOtherAccounts() {
        guard let combined, mailboxView == .inbox else { return }
        for other in combined.everyone() where other !== self && other.phase == .ready && other.query != query {
            other.query = query
        }
    }

    /// The other account a listed thread belongs to; nil when it is this
    /// account's own, or the combined inbox is off.
    ///
    /// Only while the list on screen is every account's: the combined
    /// inbox, or a search made from it. What another mailbox lists is this
    /// account's own, even when another account has mail under the same
    /// id, as two accounts that wrote to each other do.
    func elsewhere(_ threadID: String) -> MobileAppModel? {
        guard let combined,
              let key = everyAccountsList?.owners[threadID], key != accountKey
        else {
            return nil
        }
        return combined.model(key)
    }

    /// The account a listed thread belongs to.
    public func owner(of threadID: String) -> MobileAppModel {
        elsewhere(threadID) ?? self
    }

    /// Whose a row is, for the combined inbox to say on the row.
    public func accountTag(of threadID: String) -> String? {
        everyAccountsList != nil ? owner(of: threadID).accountTitle : nil
    }

    /// Hands the threads of other accounts to them and answers with this
    /// account's own. When they are all one other account's, that account
    /// comes on screen first, so what it did, and the way to undo it, show.
    func keepingOwn(
        _ ids: [String],
        _ theirs: (MobileAppModel, [String]) async -> Void
    ) async -> [String] {
        guard let combined, let inbox = everyAccountsList else { return ids }
        let foreign = ids.filter { id in inbox.owners[id].map { $0 != accountKey } ?? false }
        guard !foreign.isEmpty else { return ids }
        let own = ids.filter { !foreign.contains($0) }
        let groups = inbox.byAccount(foreign)
        if own.isEmpty, groups.count == 1, let other = combined.model(groups[0].account) {
            combined.focus(other)
        }
        for group in groups {
            if let other = combined.model(group.account) {
                await theirs(other, group.ids)
            }
        }
        return own
    }

    /// Fetches new mail for the list on screen: every account's, in the
    /// combined inbox.
    public func refreshList() async {
        let others = showsAllInboxes ? (combined?.everyone() ?? []).filter { $0 !== self } : []
        await refresh()
        for other in others where other.phase == .ready {
            await other.refresh(quietly: true)
        }
    }

    /// Goes further back in the list on screen: in every account, in the
    /// combined inbox.
    public func loadOlderList(quietly: Bool = false) async {
        let others = showsAllInboxes ? (combined?.everyone() ?? []).filter { $0 !== self } : []
        await loadOlder(quietly: quietly)
        for other in others where other.phase == .ready {
            await other.loadOlder(quietly: true)
        }
    }
}
