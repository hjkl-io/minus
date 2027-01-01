import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    // MARK: - Inbox

    public func loadCachedMail() async {
        await showCachedMail()
        await refreshQueue()
    }

    /// Puts what the phone holds on screen. No request is made, so nothing
    /// slow stands between opening the app and seeing the list.
    func showCachedMail() async {
        guard let mailbox else { return }
        if labels.isEmpty, let cached = try? await mailbox.cachedLabels() {
            labels = cached
        }
        if contacts.isEmpty, let cached = try? await mailbox.cachedContacts() {
            contacts = cached
        }
        do {
            try await reloadThreads()
        } catch {
            errorMessage = friendlyMessage(error)
        }
        await loadDrafts()
    }

    /// Reads the list on screen from the cache. The unread count is always
    /// the inbox's, whichever list is showing.
    private func reloadThreads() async throws {
        guard let mailbox else { return }
        let view = mailboxView
        let listing = try await mailbox.threads(in: view, limit: listLimit)
        let unread = try await mailbox.unreadCount()
        // Another list was chosen while this one was being read.
        guard view == mailboxView else { return }
        threads = listing.threads
        inboxThreadIDs = listing.inboxIDs
        snoozeTimes = listing.snoozedUntil
        unreadCount = unread
    }

    /// Switches the list to another mailbox or label and closes the menu.
    public func show(_ view: MobileMailboxView) async {
        isMailboxMenuPresented = false
        isDraftsPresented = false
        showsScheduled = false
        guard view != mailboxView else { return }
        mailboxView = view
        resetOlder()
        unreadOnly = false
        if !query.isEmpty {
            query = ""
        }
        do {
            try await reloadThreads()
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    /// For an account the phone does the mail work for: brings back the
    /// snoozed threads that are due and sends the scheduled messages that
    /// are due. A server does both by itself.
    private func runDueWork(reload: Bool) async {
        guard mailOnPhone, let mailbox else { return }
        let woken = (try? await mailbox.wakeSnoozed()) ?? 0
        let sent = await mailbox.releaseDue()
        guard reload, woken + sent > 0, self.mailbox === mailbox else { return }
        try? await reloadThreads()
        await refreshQueue()
        await refreshBanner()
    }

    /// While the app is open, looks once a minute for what has come due.
    /// On the Mac, where the app stays open and nothing pulls the list, the
    /// same look also asks for new mail.
    func startDueClock() {
        dueTask?.cancel()
        guard mailOnPhone else { return }
        dueTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.phase == .ready, !self.isSyncing else { continue }
                if Platform.isMac {
                    await self.refresh(quietly: true)
                } else {
                    await self.runDueWork(reload: true)
                }
            }
        }
    }

    /// How many times one refresh goes back for more.
    private static let refreshRounds = 20

    /// `quietly` is for a refresh nobody asked for: a failure says nothing.
    public func refresh(quietly: Bool = false) async {
        guard let mailbox, phase == .ready, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        // What only this phone can move along: snoozed mail whose time has
        // come, and messages scheduled for a time that has passed.
        await runDueWork(reload: false)

        do {
            // A mailbox being read for the first time comes in pages: the
            // first is shown on its own, and the rest follow while there
            // is more.
            var rounds = 0
            var more = true
            while more, rounds < Self.refreshRounds, self.mailbox === mailbox {
                let snapshot = try await mailbox.refresh(
                    pageLimit: threads.isEmpty ? 1 : MobileMailbox.pageLimit
                )
                labels = snapshot.labels
                try await reloadThreads()
                more = snapshot.hasMore
                rounds += 1
            }
            await refreshOpenThread()
            syncDrafts()
            lastSyncAt = Date()
            configuration.lastSyncAt = lastSyncAt
            if !quietly {
                errorMessage = nil
            }
        } catch {
            // Cached mail stays on screen; the failure is a quiet note.
            if !quietly {
                errorMessage = friendlyMessage(error)
            }
            if mailOnPhone, let refusal = error as? GoogleSignInError,
               refusal == .refused || refusal == .signedOut {
                needsReconnect = true
            }
        }
        refreshContacts()
        await refreshQueue()
        await refreshBanner()
        // Mail anywhere in the account shows it has been read, whether or
        // not any of it is in the inbox.
        let arrived = !((try? await mailbox.threads(in: .allMail, limit: 1))?.threads.isEmpty ?? true)
        noteFirstLoad(mailArrived: arrived)
    }

    /// After a look for mail: an account that has just signed in and has
    /// none yet is still being read, most of all by a server, which takes
    /// a while over a mailbox. The look is then made again shortly, with
    /// nobody having to ask, until mail comes or it has been long enough to
    /// call the inbox empty. An account whose mail has come, with none of
    /// it in the inbox, has an empty inbox and is not kept waiting.
    private func noteFirstLoad(mailArrived: Bool = false) {
        guard !isDemo, phase == .ready, !configuration.hasShownMail else {
            if isFirstLoad {
                isFirstLoad = false
            }
            return
        }
        if !threads.isEmpty || unreadCount > 0 || mailArrived {
            configuration.hasShownMail = true
            isFirstLoad = false
            return
        }
        let waiting = MobileFirstLoad.isWaiting(
            signedInAt: configuration.signedInAt,
            hasShownMail: false,
            now: Date()
        )
        if isFirstLoad != waiting {
            isFirstLoad = waiting
        }
        guard waiting, firstLoadTask == nil else { return }
        firstLoadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(MobileFirstLoad.pause * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.firstLoadTask = nil
            await self.refresh(quietly: true)
        }
    }

    /// Brings the people suggested as recipients up to date, on the side:
    /// nothing waits for it, and a failure leaves the list the phone has.
    /// The mailbox asks the server at most once a day.
    private func refreshContacts() {
        guard let mailbox else { return }
        Task { [weak self] in
            guard let people = try? await mailbox.refreshContacts(),
                  let self, self.mailbox === mailbox, self.contacts != people
            else { return }
            self.contacts = people
        }
    }

    /// The app came forward. Fetch what changed, unless it was fetched a
    /// moment ago, as it is when a notification brought the app forward.
    func refreshOnReturn() async {
        if let lastSyncAt, Date().timeIntervalSince(lastSyncAt) < 5 {
            await refreshBanner()
            await refreshQueue()
            return
        }
        await refresh()
        // Also learns whether Google still accepts the sign-in.
        await loadViewer(quietly: true)
    }

    public func queryChanged(_ query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        isSearching = !trimmed.isEmpty
        isSearchingServer = false
        guard isSearching else {
            searchResults = []
            return
        }

        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self, let mailbox = self.mailbox else { return }
            let results = (try? await mailbox.search(trimmed)) ?? []
            guard !Task.isCancelled else { return }
            self.searchResults = results

            // Then the whole mailbox on the server, once typing has paused.
            guard !self.isDemo else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self.isSearchingServer = true
            var remote: [ThreadSummary] = []
            do {
                remote = try await mailbox.searchEverywhere(trimmed)
            } catch {
                // Only the mail on the device was searched: say so, and
                // not that nothing matches.
                if !Task.isCancelled {
                    self.errorMessage = "Couldn't search all your mail: " + self.friendlyMessage(error)
                }
            }
            guard !Task.isCancelled else { return }
            self.isSearchingServer = false
            let known = Set(results.map(\.id))
            self.searchResults = results + remote.filter { !known.contains($0.id) }
        }
    }

    // MARK: - Further back

    /// Whether the list on screen can go further back than it shows.
    public var canLoadOlder: Bool {
        !isDemo && !isSearching && !unreadOnly && !reachedOldest
            && !threads.isEmpty && mailboxView.keepsOlderMail
    }

    /// Shows more of the list on screen: first what the phone holds beyond
    /// the rows listed, then older mail from Gmail, a page at a time.
    public func loadOlder(quietly: Bool = false) async {
        guard let mailbox, canLoadOlder, !isLoadingOlder else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        let view = mailboxView
        let had = threads.count
        do {
            if had >= listLimit {
                listLimit = had + 200
                try await reloadThreads()
                if threads.count > had { return }
            }
            // A page can hold only messages of threads already listed.
            for _ in 0..<3 {
                if !olderStarted {
                    olderStarted = true
                    olderBefore = threads.last?.lastMessageAt.date
                    olderCursor = nil
                }
                let next = try await mailbox.fetchOlder(in: view, before: olderBefore, cursor: olderCursor)
                guard view == mailboxView else { return }
                olderCursor = next
                listLimit = max(listLimit, had + 200)
                try await reloadThreads()
                if next == nil {
                    reachedOldest = true
                    return
                }
                if threads.count > had { return }
            }
        } catch {
            if !quietly {
                errorMessage = friendlyMessage(error)
            }
        }
    }

    /// A list just chosen starts from what the phone holds.
    func resetOlder() {
        listLimit = MobileMailbox.inboxLimit
        olderBefore = nil
        olderCursor = nil
        olderStarted = false
        reachedOldest = false
    }
}
