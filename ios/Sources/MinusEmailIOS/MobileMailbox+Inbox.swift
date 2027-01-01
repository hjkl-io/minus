import MinusEmailCore
import Foundation

extension MobileMailbox {
    // MARK: - Inbox

    public func inbox() async throws -> [ThreadSummary] {
        try await store.summaries(in: .inbox, limit: Self.inboxLimit)
    }

    /// What the phone holds for a view. Only mail that has been synced or
    /// found by a search is here, so a label can be longer on the server.
    public func threads(
        in view: MobileMailboxView,
        limit: Int = MobileMailbox.inboxLimit
    ) async throws -> MobileThreadListing {
        let now = Date()
        let snapshots = try await store.snapshots(
            matching: view.filter,
            limit: limit,
            now: now
        )
        let inInbox = snapshots.filter {
            $0.location == .inbox && ($0.snoozedUntil ?? .distantPast) <= now
        }
        var snoozed: [String: Date] = [:]
        for snapshot in snapshots {
            if let until = snapshot.snoozedUntil, until > now {
                snoozed[snapshot.summary.id] = until
            }
        }
        return MobileThreadListing(
            threads: snapshots.map(\.summary),
            inboxIDs: Set(inInbox.map(\.summary.id)),
            snoozedUntil: snoozed
        )
    }

    /// The labels from the last sync, so the menu is whole before the next.
    public func cachedLabels() async throws -> [MailLabel] {
        guard let text = try await store.string(forKey: Self.labelsKey),
              let data = text.data(using: .utf8)
        else { return [] }
        return (try? JSONDecoder().decode([MailLabel].self, from: data)) ?? []
    }

    /// The people from the last read, so a recipient can be suggested with
    /// no request and with no network.
    public func cachedContacts() async throws -> [Contact] {
        guard let text = try await store.string(forKey: Self.contactsKey),
              let data = text.data(using: .utf8)
        else { return [] }
        return (try? JSONDecoder().decode([Contact].self, from: data)) ?? []
    }

    /// The people to suggest as recipients. They change slowly and are
    /// matched on the phone, so the server is asked at most once a day. An
    /// empty answer is not kept: a new account's mail is still being read,
    /// and the next call asks again.
    public func refreshContacts() async throws -> [Contact] {
        if let text = try await store.string(forKey: Self.contactsReadAtKey),
           let readAt = TimeInterval(text) {
            let age = clock().timeIntervalSince1970 - readAt
            if age >= 0, age < Self.contactsLifetime {
                return try await cachedContacts()
            }
        }
        let contacts = try await source.contacts(limit: Self.contactsLimit)
        guard !contacts.isEmpty else { return try await cachedContacts() }
        let data = try JSONEncoder().encode(contacts)
        try await store.setString(String(decoding: data, as: UTF8.self), forKey: Self.contactsKey)
        try await store.setString(
            String(clock().timeIntervalSince1970),
            forKey: Self.contactsReadAtKey
        )
        return contacts
    }

    public func unreadCount() async throws -> Int {
        let threads = try await store.summaries(in: .inbox, limit: Self.inboxLimit)
        return threads.filter(\.unread).count
    }

    /// Pages the mailbox delta into the cache until the server says it is
    /// caught up, capped so a pathological `hasMore` cannot spin. The
    /// snapshot says when the cap was what stopped it.
    public func refresh(pageLimit: Int = MobileMailbox.pageLimit) async throws -> MobileInboxSnapshot {
        if filesByLabels {
            try await store.refileUnlabelledOnce()
        }
        var cursor = try await store.syncCursor
        var labels: [MailLabel] = []
        var pages = 0
        var hasMore = true

        while hasMore && pages < max(1, pageLimit) {
            let delta = try await source.mailboxDelta(cursor: cursor)
            if delta.resetRequired {
                try await store.resetMailboxCache(keepingSnoozed: ownsSnoozes)
            }
            try await store.upsert(delta.upserts, keepingSnoozes: ownsSnoozes, fromService: filesByLabels)
            try await store.deleteThreads(ids: delta.deletedThreadIds)
            try await store.setSyncCursor(delta.nextCursor)
            cursor = delta.nextCursor
            hasMore = delta.hasMore
            pages += 1
            labels = mergeLabels(labels, delta.labels)
        }

        // The server sends every label each time; keep them for a cold start.
        if labels.isEmpty {
            labels = try await cachedLabels()
        } else if let data = try? JSONEncoder().encode(labels) {
            try await store.setString(String(decoding: data, as: UTF8.self), forKey: Self.labelsKey)
        }

        let threads = try await inbox()
        return MobileInboxSnapshot(
            threads: threads,
            labels: labels,
            unreadCount: threads.filter(\.unread).count,
            hasMore: hasMore
        )
    }

    /// A push-triggered refresh measures the live-update budget from the
    /// moment the notification arrived to the moment the cache is current.
    public func applyPush(
        _ payload: MinusEmailPushPayload,
        receivedAt: Date
    ) async throws -> MobileInboxSnapshot {
        let snapshot = try await refresh()
        let elapsed = clock().timeIntervalSince(receivedAt) * 1_000
        await recorder.record(.liveUpdate, milliseconds: max(0, elapsed))
        if case .thread(let threadId) = payload.event {
            // From the server, not the cache: the push is about something
            // the phone's copy of the thread cannot have.
            _ = try? await refreshThread(id: threadId)
        }
        return snapshot
    }

    // MARK: - Reading

    /// Cache-first. The pre-warmed path is the measured one; a network fetch
    /// is reported as `.network` so the reader can show an honest placeholder.
    public func openThread(id: String) async throws -> MobileThreadOpen {
        let clock = ContinuousClock()
        let start = clock.now
        if let cached = try await store.cachedThread(id: id) {
            let elapsed = clock.now - start
            await recorder.record(.threadOpen, duration: elapsed)
            return MobileThreadOpen(thread: cached, source: .cache)
        }

        guard let fetched = try await source.thread(id: id) else {
            throw MobileMailboxError.threadNotFound(id)
        }
        try await store.cacheThread(fetched)
        return MobileThreadOpen(thread: fetched, source: .network)
    }

    /// Reads a thread from the server again and replaces the cached copy,
    /// which is otherwise kept as it was when first opened. `nil` when the
    /// server no longer has the thread.
    public func refreshThread(id: String) async throws -> MailThread? {
        guard let fetched = try await source.thread(id: id) else { return nil }
        try await store.cacheThread(fetched)
        return fetched
    }

    /// Client-side FTS search, measured against the 300ms full-mailbox budget.
    public func search(_ query: String, limit: Int = 50) async throws -> [ThreadSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return try await recorder.measure(.search) {
            try await store.search(trimmed, scope: .inbox, limit: limit)
        }
    }

    /// Whole-mailbox search on the server. The matches are cached, so they
    /// open like any other thread and turn up in later local searches.
    public func searchEverywhere(_ query: String, limit: Int = 30) async throws -> [ThreadSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let results = try await source.search(query: trimmed, limit: limit)
        try await store.upsert(results, keepingSnoozes: ownsSnoozes, fromService: filesByLabels)
        return results
    }
}
