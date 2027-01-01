import XCTest
@testable import MinusEmailCore

final class LocalStoreTests: XCTestCase {
    private func makeStore() throws -> LocalStore {
        try LocalStore.inMemory()
    }

    func testUpsertAndInboxOrdering() async throws {
        let store = try makeStore()
        try await store.upsert([
            Fixtures.summary(id: "old", subject: "Old", lastMessageAt: Fixtures.date(0)),
            Fixtures.summary(id: "new", subject: "New", lastMessageAt: Fixtures.date(60)),
            Fixtures.summary(id: "middle", subject: "Middle", lastMessageAt: Fixtures.date(30)),
        ])

        let summaries = try await store.summaries(in: .inbox)
        XCTAssertEqual(summaries.map(\.id), ["new", "middle", "old"])
        let count = try await store.threadCount()
        XCTAssertEqual(count, 3)
    }

    func testUpsertPreservesArchiveLocation() async throws {
        let store = try makeStore()
        try await store.upsert([Fixtures.summary(id: "one")])
        _ = try await store.applyTriage(.archive, threadIds: ["one"])
        try await store.upsert([Fixtures.summary(id: "one", subject: "Updated")])

        let inbox = try await store.summaries(in: .inbox)
        XCTAssertTrue(inbox.isEmpty)
        let archived = try await store.summaries(in: .archived)
        XCTAssertEqual(archived.first?.subject, "Updated")
    }

    func testSearchMatchesSubjectSnippetAndParticipant() async throws {
        let store = try makeStore()
        try await store.upsert([
            Fixtures.summary(
                id: "budget",
                subject: "Quarterly budget",
                snippet: "The numbers are attached",
                participants: [Fixtures.participant(name: "Ada Lovelace", email: "ada@example.com")]
            ),
            Fixtures.summary(
                id: "other",
                subject: "Lunch",
                snippet: "See you at noon",
                participants: [Fixtures.participant(name: "Grace Hopper", email: "grace@example.com")]
            ),
        ])

        let subject = try await store.search("budget")
        XCTAssertEqual(subject.map(\.id), ["budget"])

        let snippet = try await store.search("numbers")
        XCTAssertEqual(snippet.map(\.id), ["budget"])

        let participant = try await store.search("grace")
        XCTAssertEqual(participant.map(\.id), ["other"])

        let missing = try await store.search("nomatch")
        XCTAssertTrue(missing.isEmpty)
        let blank = try await store.search("   ")
        XCTAssertTrue(blank.isEmpty)
    }

    func testSearchIndexesCachedMessageBodies() async throws {
        let store = try makeStore()
        try await store.upsert([Fixtures.summary(id: "thread-1", subject: "Unrelated")])
        try await store.cacheThread(
            Fixtures.thread(
                id: "thread-1",
                messages: [Fixtures.message(threadId: "thread-1", bodyText: "Project Aurora launches Friday")]
            )
        )

        let results = try await store.search("aurora")
        XCTAssertEqual(results.map(\.id), ["thread-1"])
    }

    func testSearchRespectsInboxScope() async throws {
        let store = try makeStore()
        try await store.upsert([
            Fixtures.summary(id: "inbox", subject: "Budget one"),
            Fixtures.summary(id: "archived", subject: "Budget two"),
        ])
        _ = try await store.applyTriage(.archive, threadIds: ["archived"])

        let all = try await store.search("budget", scope: .all)
        XCTAssertEqual(all.count, 2)

        let inbox = try await store.search("budget", scope: .inbox)
        XCTAssertEqual(inbox.map(\.id), ["inbox"])

        let serverOnly = try await store.search("budget", scope: .scheduled)
        XCTAssertTrue(serverOnly.isEmpty)
    }

    func testSnapshotsFilterByLabelStarAndLocation() async throws {
        let store = try makeStore()
        let inbox = Fixtures.label(id: "l-inbox", name: "INBOX")
        let sent = Fixtures.label(id: "l-sent", name: "SENT")
        let spam = Fixtures.label(id: "l-spam", name: "SPAM")
        let work = Fixtures.label(id: "l-work", name: "Work/Invoices", kind: .user)
        // A user label may share a system label's name; it is not that label,
        // and with no system label the thread is taken to be in the inbox.
        let fake = Fixtures.label(id: "l-fake", name: "SENT", kind: .user)
        try await store.upsert([
            Fixtures.summary(id: "in", lastMessageAt: Fixtures.date(60), labels: [inbox]),
            Fixtures.summary(id: "sent", lastMessageAt: Fixtures.date(50), labels: [sent]),
            Fixtures.summary(id: "star", lastMessageAt: Fixtures.date(40), starred: true, labels: [sent]),
            Fixtures.summary(id: "work", lastMessageAt: Fixtures.date(30), labels: [work, inbox]),
            Fixtures.summary(id: "spam", lastMessageAt: Fixtures.date(20), labels: [spam]),
            Fixtures.summary(id: "fake", lastMessageAt: Fixtures.date(10), labels: [fake]),
            Fixtures.summary(id: "bin", lastMessageAt: Fixtures.date(0), starred: true, labels: [work, inbox]),
        ])
        _ = try await store.applyTriage(.trash, threadIds: ["bin"])

        func ids(_ filter: ThreadListFilter) async throws -> [String] {
            try await store.snapshots(matching: filter).map(\.summary.id)
        }
        let inboxIds = try await ids(.inbox)
        XCTAssertEqual(inboxIds, ["in", "work", "fake"])
        let starredIds = try await ids(.starred)
        XCTAssertEqual(starredIds, ["star"])
        let sentIds = try await ids(.systemLabel("SENT"))
        XCTAssertEqual(sentIds, ["sent", "star"])
        let workIds = try await ids(.label(id: "l-work"))
        XCTAssertEqual(workIds, ["work"])
        let allIds = try await ids(.allMail)
        XCTAssertEqual(allIds, ["in", "sent", "star", "work", "fake"])
        let trashIds = try await ids(.trash)
        XCTAssertEqual(trashIds, ["bin"])
    }

    func testSnapshotsReportLocationAndShowSnoozedOutsideTheInbox() async throws {
        let store = try makeStore()
        let now = Date()
        let work = Fixtures.label(id: "l-work", name: "Work", kind: .user)
        try await store.upsert([
            Fixtures.summary(id: "kept", lastMessageAt: Fixtures.date(30), labels: [work]),
            Fixtures.summary(id: "filed", lastMessageAt: Fixtures.date(20), labels: [work]),
            Fixtures.summary(id: "later", lastMessageAt: Fixtures.date(10), labels: [work]),
        ])
        _ = try await store.applyTriage(.archive, threadIds: ["filed"])
        _ = try await store.applyTriage(
            .snooze,
            threadIds: ["later"],
            snoozeUntil: now.addingTimeInterval(3_600)
        )

        let labelled = try await store.snapshots(matching: .label(id: "l-work"), now: now)
        XCTAssertEqual(labelled.map(\.summary.id), ["kept", "filed", "later"])
        XCTAssertEqual(labelled.map(\.location), [.inbox, .archived, .inbox])
        XCTAssertNil(labelled[0].snoozedUntil)
        XCTAssertNotNil(labelled[2].snoozedUntil)

        let inbox = try await store.snapshots(matching: .inbox, now: now)
        XCTAssertEqual(inbox.map(\.summary.id), ["kept"])
    }

    func testSnoozedListFollowsTheServerSoonestFirst() async throws {
        let store = try makeStore()
        let now = Date()
        let inbox = Fixtures.label(id: "l-inbox", name: "INBOX")
        let sent = Fixtures.label(id: "l-sent", name: "SENT")
        func until(_ seconds: TimeInterval) -> GraphQLDateTime {
            GraphQLDateTime(now.addingTimeInterval(seconds))
        }
        // The server files a snoozed thread out of the inbox and says when
        // it returns.
        try await store.upsert([
            Fixtures.summary(id: "later", lastMessageAt: Fixtures.date(30), labels: [sent], snoozedUntil: until(7_200)),
            Fixtures.summary(id: "sooner", lastMessageAt: Fixtures.date(10), labels: [sent], snoozedUntil: until(3_600)),
            Fixtures.summary(id: "plain", lastMessageAt: Fixtures.date(20), labels: [inbox]),
        ])
        let snoozed = try await store.snapshots(matching: .snoozed, now: now)
        XCTAssertEqual(snoozed.map(\.summary.id), ["sooner", "later"])
        XCTAssertNotNil(snoozed.first?.snoozedUntil)

        // One made on this phone is listed before the server has answered.
        _ = try await store.applyTriage(.snooze, threadIds: ["plain"], snoozeUntil: now.addingTimeInterval(60))
        let withLocal = try await store.snapshots(matching: .snoozed, now: now)
        XCTAssertEqual(withLocal.map(\.summary.id), ["plain", "sooner", "later"])

        // The server woke one: it is back in the inbox and off the list.
        try await store.upsert([
            Fixtures.summary(id: "sooner", lastMessageAt: Fixtures.date(10), labels: [inbox]),
        ])
        // A summary without labels says nothing about the snooze.
        try await store.upsert([Fixtures.summary(id: "later", lastMessageAt: Fixtures.date(30))])
        let after = try await store.snapshots(matching: .snoozed, now: now)
        XCTAssertEqual(after.map(\.summary.id), ["plain", "later"])
        let inboxIds = try await store.snapshots(matching: .inbox, now: now).map(\.summary.id)
        XCTAssertEqual(inboxIds, ["sooner"])

        // Archiving ends a snooze.
        _ = try await store.applyTriage(.archive, threadIds: ["later"])
        let last = try await store.snapshots(matching: .snoozed, now: now)
        XCTAssertEqual(last.map(\.summary.id), ["plain"])
    }

    func testSnoozeHidesUntilDue() async throws {
        let store = try makeStore()
        let now = Date()
        try await store.upsert([Fixtures.summary(id: "snoozed", lastMessageAt: Fixtures.date(0))])
        _ = try await store.applyTriage(
            .snooze,
            threadIds: ["snoozed"],
            snoozeUntil: now.addingTimeInterval(3_600)
        )

        let hidden = try await store.summaries(in: .inbox, now: now)
        XCTAssertTrue(hidden.isEmpty)

        let visible = try await store.summaries(in: .inbox, now: now.addingTimeInterval(7_200))
        XCTAssertEqual(visible.map(\.id), ["snoozed"])
    }

    func testOptimisticTriageRollsBackOnlyTouchedFields() async throws {
        let store = try makeStore()
        try await store.upsert([Fixtures.summary(id: "one", unread: true, starred: false)])
        let label = Fixtures.label(id: "label-work", name: "Work")

        let rollbacks = try await store.applyTriage(
            .archive,
            threadIds: ["one"],
            labels: [],
            snoozeUntil: nil
        )
        XCTAssertEqual(rollbacks.first?.original.location, .inbox)
        let inbox = try await store.summaries(in: .inbox)
        XCTAssertTrue(inbox.isEmpty)

        _ = try await store.applyTriage(.star, threadIds: ["one"])
        _ = try await store.applyTriage(.markRead, threadIds: ["one"])
        _ = try await store.applyTriage(.applyLabel, threadIds: ["one"], labels: [label])

        try await store.rollbackTriage(rollbacks)
        let restored = try await store.summaries(in: .inbox)
        XCTAssertEqual(restored.first?.unread, false)
        XCTAssertEqual(restored.first?.starred, true)
        XCTAssertEqual(restored.first?.labels.map(\.id), ["label-work"])
    }

    func testRollbackKeepsConcurrentChangeToTheSameField() async throws {
        let store = try makeStore()
        try await store.upsert([Fixtures.summary(id: "one", unread: true)])

        let rollbacks = try await store.applyTriage(.markRead, threadIds: ["one"])
        _ = try await store.applyTriage(.markUnread, threadIds: ["one"])

        try await store.rollbackTriage(rollbacks)
        let inbox = try await store.summaries(in: .inbox)
        XCTAssertEqual(inbox.first?.unread, true)
    }

    func testRollbackRestoresRemovedLabelButKeepsConcurrentAdd() async throws {
        let store = try makeStore()
        let work = Fixtures.label(id: "label-work", name: "Work")
        let home = Fixtures.label(id: "label-home", name: "Home")
        try await store.upsert([Fixtures.summary(id: "one", labels: [work])])

        let rollbacks = try await store.applyTriage(
            .removeLabel,
            threadIds: ["one"],
            labels: [work]
        )
        _ = try await store.applyTriage(.applyLabel, threadIds: ["one"], labels: [home])

        try await store.rollbackTriage(rollbacks)
        let inbox = try await store.summaries(in: .inbox)
        XCTAssertEqual(Set(inbox.first?.labels.map(\.id) ?? []), ["label-work", "label-home"])
    }

    func testRollbackRestoresRemovedLabelAtOriginalPosition() async throws {
        let store = try makeStore()
        let work = Fixtures.label(id: "label-work", name: "Work")
        let home = Fixtures.label(id: "label-home", name: "Home")
        let later = Fixtures.label(id: "label-later", name: "Later")
        try await store.upsert([Fixtures.summary(id: "one", labels: [work, home])])

        let rollbacks = try await store.applyTriage(
            .removeLabel,
            threadIds: ["one"],
            labels: [work]
        )
        _ = try await store.applyTriage(.applyLabel, threadIds: ["one"], labels: [later])

        try await store.rollbackTriage(rollbacks)
        let inbox = try await store.summaries(in: .inbox)
        XCTAssertEqual(inbox.first?.labels.map(\.id), ["label-work", "label-home", "label-later"])
    }

    func testOutboxTransitionIsCompareAndSet() async throws {
        let store = try makeStore()
        let record = OutboxRecord(
            id: "one",
            draft: ComposeDraft(to: ["ada@example.com"], subject: "Hi", bodyText: "Body"),
            state: .pendingRetract,
            releaseAt: Fixtures.baseDate,
            createdAt: Fixtures.baseDate,
            idempotencyKey: "send:one"
        )
        try await store.saveOutbox(record)

        let cancelled = try await store.transitionOutbox(
            id: "one",
            from: [.pendingRetract],
            to: .cancelled
        )
        XCTAssertEqual(cancelled?.state, .cancelled)
        let released = try await store.transitionOutbox(
            id: "one",
            from: [.pendingRetract, .releasing],
            to: .releasing
        )
        XCTAssertNil(released)
        let saved = try await store.outbox(id: "one")
        XCTAssertEqual(saved?.state, .cancelled)
    }

    func testRemoveLabel() async throws {
        let store = try makeStore()
        let work = Fixtures.label(id: "label-work", name: "Work")
        let home = Fixtures.label(id: "label-home", name: "Home")
        try await store.upsert([Fixtures.summary(id: "one", labels: [work, home])])

        _ = try await store.applyTriage(.removeLabel, threadIds: ["one"], labels: [work])
        let summaries = try await store.summaries(in: .inbox)
        XCTAssertEqual(summaries.first?.labels.map(\.id), ["label-home"])
    }

    func testThreadCacheRoundTrip() async throws {
        let store = try makeStore()
        try await store.upsert([Fixtures.summary(id: "thread-1")])
        let thread = Fixtures.thread(id: "thread-1", messages: [Fixtures.message(threadId: "thread-1")])
        try await store.cacheThread(thread)

        let cached = try await store.cachedThread(id: "thread-1")
        XCTAssertEqual(cached, thread)
        let missing = try await store.cachedThread(id: "missing")
        XCTAssertNil(missing)
    }

    func testSyncCursorRoundTrip() async throws {
        let store = try makeStore()
        let initial = try await store.syncCursor
        XCTAssertNil(initial)
        try await store.setSyncCursor("cursor-7")
        let first = try await store.syncCursor
        XCTAssertEqual(first, "cursor-7")
        try await store.setSyncCursor("cursor-8")
        let second = try await store.syncCursor
        XCTAssertEqual(second, "cursor-8")
    }

    func testDeleteThreadRemovesSearchHits() async throws {
        let store = try makeStore()
        try await store.upsert([Fixtures.summary(id: "gone", subject: "Disposable")])
        let before = try await store.search("disposable")
        XCTAssertEqual(before.count, 1)
        try await store.deleteThreads(ids: ["gone"])
        let after = try await store.search("disposable")
        XCTAssertTrue(after.isEmpty)
        let count = try await store.threadCount()
        XCTAssertEqual(count, 0)
    }

    func testResetMailboxCacheKeepsOutbox() async throws {
        let store = try makeStore()
        try await store.upsert([Fixtures.summary(id: "one")])
        try await store.setSyncCursor("cursor-1")
        let record = OutboxRecord(
            id: "outbox-1",
            draft: ComposeDraft(to: ["ada@example.com"], subject: "Hi", bodyText: "Body"),
            state: .scheduled,
            releaseAt: Fixtures.baseDate,
            createdAt: Fixtures.baseDate,
            idempotencyKey: "send:outbox-1",
            serverId: "server-1"
        )
        try await store.saveOutbox(record)

        try await store.resetMailboxCache()

        let count = try await store.threadCount()
        XCTAssertEqual(count, 0)
        let cursor = try await store.syncCursor
        XCTAssertNil(cursor)
        let outbox = try await store.outbox()
        XCTAssertEqual(outbox.map(\.id), ["outbox-1"])
    }

    func testOutboxPersistence() async throws {
        let store = try makeStore()
        let record = OutboxRecord(
            id: "send-1",
            draft: ComposeDraft(to: ["ada@example.com"], subject: "Hello", bodyText: "Body"),
            state: .pendingRetract,
            releaseAt: Fixtures.baseDate.addingTimeInterval(5),
            createdAt: Fixtures.baseDate,
            idempotencyKey: "send:send-1"
        )
        try await store.saveOutbox(record)

        let loaded = try await store.outbox(id: "send-1")
        XCTAssertEqual(loaded, record)
        let all = try await store.outbox()
        XCTAssertEqual(all.count, 1)

        var updated = record
        updated.state = .sent
        try await store.saveOutbox(updated)
        let reloaded = try await store.outbox(id: "send-1")
        XCTAssertEqual(reloaded?.state, .sent)

        try await store.deleteOutbox(id: "send-1")
        let deleted = try await store.outbox(id: "send-1")
        XCTAssertNil(deleted)
    }

    // MARK: - Drafts

    private func savedDraft(
        id: String,
        body: String = "Thanks, see you then.",
        updatedAt: Date = Fixtures.baseDate
    ) -> SavedDraft {
        let quote = "\n\nOn Nov 14, Ada Lovelace wrote:\n> Lunch on Friday?"
        return SavedDraft(
            id: id,
            draft: ComposeDraft(
                to: ["ada@example.com"],
                cc: ["grace@example.com"],
                bcc: ["archive@example.com"],
                subject: "Re: Lunch",
                bodyText: body + "\n\nMe" + quote,
                inReplyToMessageId: "message-1",
                sendAndArchive: false,
                from: "me@example.com"
            ),
            kind: .replyAll,
            threadId: "thread-1",
            messageId: "message-1",
            isInline: false,
            signature: "Me",
            opening: ComposeDraft(
                to: ["ada@example.com"],
                cc: ["grace@example.com"],
                subject: "Re: Lunch",
                bodyText: quote,
                inReplyToMessageId: "message-1",
                sendAndArchive: false
            ),
            updatedAt: updatedAt
        )
    }

    func testDraftPersistence() async throws {
        let store = try makeStore()
        let draft = savedDraft(id: "draft-1")
        try await store.saveDraft(draft)

        let loaded = try await store.draft(id: "draft-1")
        XCTAssertEqual(loaded, draft)
        XCTAssertEqual(loaded?.quote, "\n\nOn Nov 14, Ada Lovelace wrote:\n> Lunch on Friday?")

        var changed = draft
        changed.draft.subject = "Re: Lunch on Friday"
        changed.isInline = true
        changed.updatedAt = Fixtures.baseDate.addingTimeInterval(30)
        try await store.saveDraft(changed)
        let all = try await store.drafts()
        XCTAssertEqual(all, [changed])

        try await store.deleteDraft(id: "draft-1")
        let deleted = try await store.draft(id: "draft-1")
        XCTAssertNil(deleted)
        let none = try await store.drafts()
        XCTAssertTrue(none.isEmpty)
    }

    func testDraftsAreListedLastChangedFirst() async throws {
        let store = try makeStore()
        try await store.saveDraft(savedDraft(id: "old", updatedAt: Fixtures.baseDate))
        try await store.saveDraft(savedDraft(id: "new", updatedAt: Fixtures.baseDate.addingTimeInterval(120)))
        try await store.saveDraft(savedDraft(id: "middle", updatedAt: Fixtures.baseDate.addingTimeInterval(60)))

        let first = try await store.drafts()
        XCTAssertEqual(first.map(\.id), ["new", "middle", "old"])

        // Writing in an old draft again brings it to the top.
        try await store.saveDraft(savedDraft(id: "old", body: "More", updatedAt: Fixtures.baseDate.addingTimeInterval(180)))
        let second = try await store.drafts()
        XCTAssertEqual(second.map(\.id), ["old", "new", "middle"])
    }

    func testResetMailboxCacheKeepsDraftsAndResetRemovesThem() async throws {
        let store = try makeStore()
        try await store.upsert([Fixtures.summary(id: "one")])
        try await store.saveDraft(savedDraft(id: "draft-1"))

        try await store.resetMailboxCache()
        let kept = try await store.drafts()
        XCTAssertEqual(kept.map(\.id), ["draft-1"])

        try await store.reset()
        let cleared = try await store.drafts()
        XCTAssertTrue(cleared.isEmpty)
    }

    // MARK: - Snoozes kept only here

    func testArrivingMailCanLeaveASnoozeAlone() async throws {
        let store = try makeStore()
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        let inbox = Fixtures.label(id: "INBOX", name: "INBOX")
        try await store.upsert([Fixtures.summary(id: "kept", labels: [inbox]), Fixtures.summary(id: "lost", labels: [inbox])])
        _ = try await store.applyTriage(.snooze, threadIds: ["kept", "lost"], snoozeUntil: until)

        // The same threads arrive again, filed by their labels and with no
        // word of a snooze.
        try await store.upsert([Fixtures.summary(id: "kept", snippet: "New", labels: [inbox])], keepingSnoozes: true)
        try await store.upsert([Fixtures.summary(id: "lost", labels: [inbox])])

        let kept = try await store.snapshot(id: "kept")
        XCTAssertEqual(kept?.snoozedUntil, until)
        XCTAssertEqual(kept?.summary.snippet, "New")
        let lost = try await store.snapshot(id: "lost")
        XCTAssertNil(lost?.snoozedUntil)
    }

    func testDueSnoozesAreTheOnesWhoseTimeHasCome() async throws {
        let store = try makeStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.upsert(["soon", "sooner", "later", "binned", "plain"].map { Fixtures.summary(id: $0) })
        _ = try await store.applyTriage(.snooze, threadIds: ["soon"], snoozeUntil: now.addingTimeInterval(-60))
        _ = try await store.applyTriage(.snooze, threadIds: ["sooner"], snoozeUntil: now.addingTimeInterval(-600))
        _ = try await store.applyTriage(.snooze, threadIds: ["later"], snoozeUntil: now.addingTimeInterval(600))
        _ = try await store.applyTriage(.snooze, threadIds: ["binned"], snoozeUntil: now.addingTimeInterval(-60))
        _ = try await store.applyTriage(.trash, threadIds: ["binned"])

        let due = try await store.dueSnoozes(now: now)
        XCTAssertEqual(due, ["sooner", "soon"])
        let one = try await store.dueSnoozes(now: now, limit: 1)
        XCTAssertEqual(one, ["sooner"])
    }

    func testAResetCanKeepTheSnoozedThreads() async throws {
        let store = try makeStore()
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.upsert([Fixtures.summary(id: "snoozed"), Fixtures.summary(id: "plain")])
        _ = try await store.applyTriage(.snooze, threadIds: ["snoozed"], snoozeUntil: until)

        try await store.resetMailboxCache(keepingSnoozed: true)
        let kept = try await store.snapshot(id: "snoozed")
        XCTAssertEqual(kept?.snoozedUntil, until)
        let gone = try await store.snapshot(id: "plain")
        XCTAssertNil(gone)

        try await store.resetMailboxCache()
        let none = try await store.snapshot(id: "snoozed")
        XCTAssertNil(none)
    }
}
