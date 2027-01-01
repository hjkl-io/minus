import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileMailboxTests: XCTestCase {
    private func makeMailbox(
        store: LocalStore,
        source: MobileMailboxSource,
        queue: MobileQueueSource? = nil,
        triageSender: TriageSending = ScriptedTriageSender(),
        outboundSender: OutboundSending = ScriptedOutboundSender(),
        uploader: MobileAttachmentUploading? = nil,
        recorder: LatencyRecorder = LatencyRecorder(),
        clock: OutboundClock = ManualOutboundClock(),
        now: @escaping @Sendable () -> Date = { MobileFixtures.base },
        ownsSnoozes: Bool = false
    ) -> MobileMailbox {
        let triage = OptimisticTriageController(store: store, sender: triageSender, recorder: recorder)
        let outbound = OutboundController(
            store: store,
            sender: outboundSender,
            accountId: "account-1",
            clock: clock,
            retractWindow: 5,
            recorder: recorder
        )
        return MobileMailbox(
            store: store,
            source: source,
            queueSource: queue,
            triage: triage,
            outbound: outbound,
            uploader: uploader,
            recorder: recorder,
            clock: now,
            ownsSnoozes: ownsSnoozes
        )
    }

    private func delta(
        cursor: String,
        upserts: [ThreadSummary] = [],
        labels: [MailLabel] = [],
        deletes: [String] = [],
        hasMore: Bool = false,
        resetRequired: Bool = false
    ) -> MailboxDelta {
        MailboxDelta(
            nextCursor: cursor,
            hasMore: hasMore,
            resetRequired: resetRequired,
            upserts: upserts,
            labels: labels,
            deletedThreadIds: deletes
        )
    }

    // MARK: - Sync

    func testRefreshPagesUntilCaughtUpAndPersistsTheCursor() async throws {
        let store = try LocalStore.inMemory()
        let source = ScriptedMailboxSource(deltas: [
            delta(cursor: "c1", upserts: [MobileFixtures.summary(id: "a")], hasMore: true),
            delta(cursor: "c2", upserts: [MobileFixtures.summary(id: "b")]),
        ])
        let mailbox = makeMailbox(store: store, source: source)

        let snapshot = try await mailbox.refresh()
        XCTAssertEqual(snapshot.threads.map(\.id), ["a", "b"])
        XCTAssertEqual(source.requestedCursors.count, 2)
        XCTAssertNil(source.requestedCursors.first!)
        XCTAssertEqual(source.requestedCursors.last!, "c1")

        _ = try await mailbox.refresh()
        XCTAssertEqual(source.requestedCursors.last!, "c2")
    }

    /// A mailbox read for the first time comes in pages; a refresh can take
    /// one and say that there are more.
    func testARefreshCanStopAfterOnePageAndSayThereIsMore() async throws {
        let store = try LocalStore.inMemory()
        let source = ScriptedMailboxSource(deltas: [
            delta(cursor: "c1", upserts: [MobileFixtures.summary(id: "a")], hasMore: true),
            delta(cursor: "c2", upserts: [MobileFixtures.summary(id: "b")], hasMore: true),
            delta(cursor: "c3", upserts: [MobileFixtures.summary(id: "c")]),
        ])
        let mailbox = makeMailbox(store: store, source: source)

        let first = try await mailbox.refresh(pageLimit: 1)
        XCTAssertEqual(first.threads.map(\.id), ["a"])
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(source.requestedCursors.count, 1)

        let rest = try await mailbox.refresh()
        XCTAssertEqual(Set(rest.threads.map(\.id)), ["a", "b", "c"])
        XCTAssertFalse(rest.hasMore)
        XCTAssertEqual(source.requestedCursors.last!, "c2")
    }

    func testRefreshDeletesRowsAndHonorsReset() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "stale")])
        let source = ScriptedMailboxSource(deltas: [
            delta(
                cursor: "c1",
                upserts: [MobileFixtures.summary(id: "fresh")],
                deletes: ["stale"],
                resetRequired: true
            ),
        ])
        let mailbox = makeMailbox(store: store, source: source)

        let snapshot = try await mailbox.refresh()
        XCTAssertEqual(snapshot.threads.map(\.id), ["fresh"])
        let stale = try await store.snapshot(id: "stale")
        XCTAssertNil(stale)
    }

    func testRefreshReturnsLabelsAndUnreadCount() async throws {
        let store = try LocalStore.inMemory()
        let label = MailLabel(id: "l1", name: "Work", kind: .user, color: nil, unreadCount: 0)
        let source = ScriptedMailboxSource(deltas: [
            delta(
                cursor: "c1",
                upserts: [
                    MobileFixtures.summary(id: "a", unread: true),
                    MobileFixtures.summary(id: "b", unread: false),
                ],
                labels: [label]
            ),
        ])
        let mailbox = makeMailbox(store: store, source: source)

        let snapshot = try await mailbox.refresh()
        XCTAssertEqual(snapshot.labels, [label])
        XCTAssertEqual(snapshot.unreadCount, 1)
    }

    func testLabelsSurviveARefreshThatBringsNone() async throws {
        let store = try LocalStore.inMemory()
        let label = MailLabel(id: "l1", name: "Work", kind: .user, color: nil, unreadCount: 0)
        let source = ScriptedMailboxSource(deltas: [delta(cursor: "c1", labels: [label])])
        let mailbox = makeMailbox(store: store, source: source)

        let before = try await mailbox.cachedLabels()
        XCTAssertEqual(before, [])
        _ = try await mailbox.refresh()
        let cached = try await mailbox.cachedLabels()
        XCTAssertEqual(cached, [label])

        // The scripted source has run dry: the next delta carries no labels.
        let snapshot = try await mailbox.refresh()
        XCTAssertEqual(snapshot.labels, [label])
    }

    // MARK: - Contacts

    func testContactsAreReadOnceADayAndKeptForOffline() async throws {
        let store = try LocalStore.inMemory()
        let ada = Contact(name: "Ada Lovelace", email: "ada@example.com")
        let grace = Contact(name: nil, email: "grace@example.com")
        let source = ScriptedMailboxSource(deltas: [], contacts: [ada])
        let now = ManualNow()
        let mailbox = makeMailbox(store: store, source: source, now: { now.date })

        let before = try await mailbox.cachedContacts()
        XCTAssertEqual(before, [])
        let first = try await mailbox.refreshContacts()
        XCTAssertEqual(first, [ada])
        let cached = try await mailbox.cachedContacts()
        XCTAssertEqual(cached, [ada])

        // Within the day the phone's own list answers.
        source.setContacts([grace, ada])
        now.advance(MobileMailbox.contactsLifetime - 60)
        let sameDay = try await mailbox.refreshContacts()
        XCTAssertEqual(sameDay, [ada])
        XCTAssertEqual(source.contactRequests, 1)

        now.advance(120)
        let nextDay = try await mailbox.refreshContacts()
        XCTAssertEqual(nextDay, [grace, ada])
        XCTAssertEqual(source.contactRequests, 2)
        let kept = try await mailbox.cachedContacts()
        XCTAssertEqual(kept, [grace, ada])
    }

    func testAnEmptyAnswerDoesNotCountAsTheDaysContacts() async throws {
        let store = try LocalStore.inMemory()
        let ada = Contact(name: "Ada Lovelace", email: "ada@example.com")
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source)

        // A new account: the server has not read its mail yet.
        let early = try await mailbox.refreshContacts()
        XCTAssertEqual(early, [])
        source.setContacts([ada])
        let later = try await mailbox.refreshContacts()
        XCTAssertEqual(later, [ada])
        XCTAssertEqual(source.contactRequests, 2)
    }

    // MARK: - Views

    func testAViewListsItsThreadsAndWhichAreInTheInbox() async throws {
        let store = try LocalStore.inMemory()
        let inbox = MailLabel(id: "l-inbox", name: "INBOX", kind: .system, color: nil, unreadCount: 0)
        let sent = MailLabel(id: "l-sent", name: "SENT", kind: .system, color: nil, unreadCount: 0)
        let work = MailLabel(id: "l-work", name: "Work", kind: .user, color: nil, unreadCount: 0)
        try await store.upsert([
            MobileFixtures.summary(id: "new", lastMessageAt: MobileFixtures.stamp(30))
                .minusEmailReplacing(labels: [inbox, work]),
            MobileFixtures.summary(id: "filed", lastMessageAt: MobileFixtures.stamp(20))
                .minusEmailReplacing(labels: [sent, work]),
            MobileFixtures.summary(id: "later", lastMessageAt: MobileFixtures.stamp(10))
                .minusEmailReplacing(labels: [inbox, work]),
            MobileFixtures.summary(id: "other", lastMessageAt: MobileFixtures.stamp(0))
                .minusEmailReplacing(labels: [inbox]),
        ])
        let mailbox = makeMailbox(store: store, source: ScriptedMailboxSource(deltas: []))
        _ = try await mailbox.triage(.snooze(until: Date().addingTimeInterval(3_600)), threadIds: ["later"])

        let labelled = try await mailbox.threads(in: .label(id: "l-work", title: "Work"))
        XCTAssertEqual(labelled.threads.map(\.id), ["new", "filed", "later"])
        XCTAssertEqual(labelled.inboxIDs, ["new"])

        let sentMail = try await mailbox.threads(in: .sent)
        XCTAssertEqual(sentMail.threads.map(\.id), ["filed"])
        XCTAssertEqual(sentMail.inboxIDs, [])

        let inboxMail = try await mailbox.threads(in: .inbox)
        XCTAssertEqual(inboxMail.threads.map(\.id), ["new", "other"])
        XCTAssertEqual(inboxMail.inboxIDs, ["new", "other"])
    }

    func testMovingBackFromTheTrashLeavesTheTrashFirst() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([
            MobileFixtures.summary(id: "binned"),
            MobileFixtures.summary(id: "archived"),
        ])
        let sender = ScriptedTriageSender()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            triageSender: sender
        )
        _ = try await mailbox.triage(.trash, threadIds: ["binned"])
        _ = try await mailbox.triage(.archive, threadIds: ["archived"])
        let trash = try await mailbox.threads(in: .trash)
        XCTAssertEqual(trash.threads.map(\.id), ["binned"])

        _ = try await mailbox.triage(.moveToInbox, threadIds: ["binned", "archived"])

        let calls = sender.inputs.suffix(2)
        XCTAssertEqual(calls.map(\.action), [.untrash, .moveToInbox])
        XCTAssertEqual(calls.first?.threadIds, ["binned"])
        XCTAssertEqual(calls.last?.threadIds, ["binned", "archived"])
        let inbox = try await mailbox.threads(in: .inbox)
        XCTAssertEqual(Set(inbox.threads.map(\.id)), ["binned", "archived"])
        let emptied = try await mailbox.threads(in: .trash)
        XCTAssertTrue(emptied.threads.isEmpty)
    }

    func testApplyPushRecordsTheLiveUpdateBudget() async throws {
        let store = try LocalStore.inMemory()
        let recorder = LatencyRecorder()
        let source = ScriptedMailboxSource(deltas: [
            delta(cursor: "c1", upserts: [MobileFixtures.summary(id: "a")]),
        ])
        let mailbox = makeMailbox(store: store, source: source, recorder: recorder)

        _ = try await mailbox.applyPush(
            MinusEmailPushPayload(event: .mailbox),
            receivedAt: MobileFixtures.base.addingTimeInterval(-0.4)
        )

        let samples = await recorder.values(for: .liveUpdate)
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples[0], 400, accuracy: 1)
    }

    func testAPushAboutAThreadReplacesThePhonesCopyOfIt() async throws {
        let store = try LocalStore.inMemory()
        try await store.cacheThread(MobileFixtures.thread(subject: "Before the reply"))
        let source = ScriptedMailboxSource(
            deltas: [],
            threads: [MobileFixtures.thread(subject: "With the reply")]
        )
        let mailbox = makeMailbox(store: store, source: source)

        _ = try await mailbox.applyPush(
            MinusEmailPushPayload(event: .thread("thread-1")),
            receivedAt: MobileFixtures.base
        )

        let opened = try await mailbox.openThread(id: "thread-1")
        XCTAssertEqual(opened.thread.subject, "With the reply")
        XCTAssertEqual(opened.source, .cache)
    }

    // MARK: - Reading

    func testOpenThreadIsCacheFirst() async throws {
        let store = try LocalStore.inMemory()
        let thread = MobileFixtures.thread()
        try await store.upsert([MobileFixtures.summary(id: thread.id)])
        try await store.cacheThread(thread)
        let recorder = LatencyRecorder()
        let source = ScriptedMailboxSource(deltas: [], threads: [thread])
        let mailbox = makeMailbox(store: store, source: source, recorder: recorder)

        let opened = try await mailbox.openThread(id: thread.id)
        XCTAssertEqual(opened.source, .cache)
        XCTAssertEqual(opened.thread.id, thread.id)
        XCTAssertTrue(source.threadRequests.isEmpty)
        let samples = await recorder.values(for: .threadOpen)
        XCTAssertEqual(samples.count, 1)
    }

    func testOpenThreadFetchesAndCachesOnAMiss() async throws {
        let store = try LocalStore.inMemory()
        let thread = MobileFixtures.thread()
        let source = ScriptedMailboxSource(deltas: [], threads: [thread])
        let mailbox = makeMailbox(store: store, source: source)

        let first = try await mailbox.openThread(id: thread.id)
        XCTAssertEqual(first.source, .network)
        let second = try await mailbox.openThread(id: thread.id)
        XCTAssertEqual(second.source, .cache)
        XCTAssertEqual(source.threadRequests, [thread.id])
    }

    func testRefreshThreadReplacesTheCachedCopy() async throws {
        let store = try LocalStore.inMemory()
        try await store.cacheThread(MobileFixtures.thread(subject: "As first opened"))
        let source = ScriptedMailboxSource(
            deltas: [],
            threads: [MobileFixtures.thread(subject: "As the server has it now")]
        )
        let mailbox = makeMailbox(store: store, source: source)

        // Opening is cache-first, so the old copy would be served for ever.
        let opened = try await mailbox.openThread(id: "thread-1")
        XCTAssertEqual(opened.thread.subject, "As first opened")

        let fresh = try await mailbox.refreshThread(id: "thread-1")
        XCTAssertEqual(fresh?.subject, "As the server has it now")
        let reopened = try await mailbox.openThread(id: "thread-1")
        XCTAssertEqual(reopened.thread.subject, "As the server has it now")

        let gone = try await mailbox.refreshThread(id: "missing")
        XCTAssertNil(gone)
    }

    func testOpenThreadThrowsWhenNeitherCacheNorServerHasIt() async throws {
        let store = try LocalStore.inMemory()
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source)

        do {
            _ = try await mailbox.openThread(id: "missing")
            XCTFail("expected threadNotFound")
        } catch let error as MobileMailboxError {
            XCTAssertEqual(error, .threadNotFound("missing"))
        }
    }

    func testSearchUsesTheLocalFTSIndex() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([
            MobileFixtures.summary(id: "a", subject: "Quarterly budget review"),
            MobileFixtures.summary(id: "b", subject: "Flight change"),
        ])
        let recorder = LatencyRecorder()
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source, recorder: recorder)

        let results = try await mailbox.search("budget")
        XCTAssertEqual(results.map(\.id), ["a"])
        let empty = try await mailbox.search("   ")
        XCTAssertEqual(empty.count, 0)
        let samples = await recorder.values(for: .search)
        XCTAssertEqual(samples.count, 1)
    }

    // MARK: - Triage

    func testTriageAppliesOptimisticallyAndConfirmsWithTheServer() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "a", unread: true)])
        let sender = ScriptedTriageSender()
        let recorder = LatencyRecorder()
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(
            store: store,
            source: source,
            triageSender: sender,
            recorder: recorder
        )

        let confirmations = try await mailbox.triage(.toggleRead, threadIds: ["a"])

        XCTAssertEqual(confirmations.count, 1)
        XCTAssertEqual(sender.inputs.map(\.action), [.markRead])
        let snapshot = try await store.snapshot(id: "a")
        XCTAssertEqual(snapshot?.summary.unread, false)
        let samples = await recorder.values(for: .triageServerConfirm)
        XCTAssertEqual(samples.count, 1)
    }

    func testTriageRollsBackWhenTheServerRejects() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "a", unread: true)])
        let sender = ScriptedTriageSender(error: StubError())
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source, triageSender: sender)

        do {
            _ = try await mailbox.triage(.toggleRead, threadIds: ["a"])
            XCTFail("expected the server error")
        } catch {
            XCTAssertEqual(error as? StubError, StubError())
        }
        let snapshot = try await store.snapshot(id: "a")
        XCTAssertEqual(snapshot?.summary.unread, true)
    }

    func testTriageSplitsAMixedSelectionIntoOneCallPerAction() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([
            MobileFixtures.summary(id: "unread", unread: true),
            MobileFixtures.summary(id: "read", unread: false),
        ])
        let sender = ScriptedTriageSender()
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source, triageSender: sender)

        _ = try await mailbox.triage(.toggleRead, threadIds: ["unread", "read"])

        XCTAssertEqual(sender.inputs.count, 2)
        let actions = Dictionary(
            uniqueKeysWithValues: sender.inputs.map { ($0.threadIds.first!, $0.action) }
        )
        XCTAssertEqual(actions["unread"], .markRead)
        XCTAssertEqual(actions["read"], .markUnread)
    }

    func testArchiveRemovesTheThreadFromTheInbox() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "a")])
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source)

        _ = try await mailbox.triage(.archive, threadIds: ["a"])

        let snapshot = try await store.snapshot(id: "a")
        XCTAssertEqual(snapshot?.location, .archived)
        let inbox = try await mailbox.inbox()
        XCTAssertEqual(inbox.count, 0)
    }

    func testSnoozeCarriesTheDateToTheServer() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "a")])
        let sender = ScriptedTriageSender()
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source, triageSender: sender)

        let until = MobileFixtures.date(3_600)
        _ = try await mailbox.triage(.snooze(until: until), threadIds: ["a"])

        XCTAssertEqual(sender.inputs.first?.action, .snooze)
        XCTAssertEqual(sender.inputs.first?.snoozeUntil?.date, until)
    }

    // MARK: - Snoozes the phone keeps

    func testASnoozeThePhoneKeepsComesBackWhenItIsDue() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "a", unread: false)])
        let sender = ScriptedTriageSender()
        let now = ManualNow()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            triageSender: sender,
            now: { now.date },
            ownsSnoozes: true
        )
        _ = try await mailbox.triage(.snooze(until: now.date.addingTimeInterval(3_600)), threadIds: ["a"])

        let early = try await mailbox.wakeSnoozed()
        XCTAssertEqual(early, 0)

        now.advance(3_601)
        let woken = try await mailbox.wakeSnoozed()
        XCTAssertEqual(woken, 1)
        XCTAssertEqual(sender.inputs.map(\.action), [.snooze, .moveToInbox, .markUnread])
        let snapshot = try await store.snapshot(id: "a")
        XCTAssertEqual(snapshot?.location, .inbox)
        XCTAssertNil(snapshot?.snoozedUntil)
        XCTAssertEqual(snapshot?.summary.unread, true)

        // Once back it is not woken again.
        let again = try await mailbox.wakeSnoozed()
        XCTAssertEqual(again, 0)
    }

    func testAMailboxWhoseSnoozesAreTheServersWakesNothing() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "a")])
        let sender = ScriptedTriageSender()
        let now = ManualNow()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            triageSender: sender,
            now: { now.date }
        )
        _ = try await mailbox.triage(.snooze(until: now.date.addingTimeInterval(60)), threadIds: ["a"])
        now.advance(120)

        let woken = try await mailbox.wakeSnoozed()
        XCTAssertEqual(woken, 0)
        XCTAssertEqual(sender.inputs.map(\.action), [.snooze])
    }

    func testMailThatArrivesLeavesASnoozeThePhoneKeeps() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "a")])
        let now = ManualNow()
        // Gmail knows nothing of the snooze: the thread comes as any other,
        // and a mailbox read again from the start still has it.
        let source = ScriptedMailboxSource(deltas: [
            delta(cursor: "c1", upserts: [MobileFixtures.summary(id: "a", snippet: "Changed")]),
            delta(cursor: "c2", upserts: [MobileFixtures.summary(id: "b")], resetRequired: true),
        ])
        let mailbox = makeMailbox(store: store, source: source, now: { now.date }, ownsSnoozes: true)
        let until = now.date.addingTimeInterval(3_600)
        _ = try await mailbox.triage(.snooze(until: until), threadIds: ["a"])

        _ = try await mailbox.refresh()
        let first = try await store.snapshot(id: "a")
        XCTAssertEqual(first?.snoozedUntil, until)
        XCTAssertEqual(first?.summary.snippet, "Changed")

        _ = try await mailbox.refresh()
        let second = try await store.snapshot(id: "a")
        XCTAssertEqual(second?.snoozedUntil, until)
        let due = try await store.dueSnoozes(now: until.addingTimeInterval(1))
        XCTAssertEqual(due, ["a"])
    }

    // MARK: - Scheduled messages the phone keeps

    func testAScheduledMessageThePhoneSentIsMarkedSent() async throws {
        let store = try LocalStore.inMemory()
        try await store.saveOutbox(MobileFixtures.outbox(id: "one", state: .scheduled, serverId: "q1"))
        try await store.saveOutbox(MobileFixtures.outbox(id: "two", state: .scheduled, serverId: "q2"))
        try await store.saveOutbox(MobileFixtures.outbox(id: "three", state: .scheduled, serverId: "q3"))
        let queue = DueQueue(rows: [
            MobileFixtures.queueRow(id: "q1", state: .sent),
            MobileFixtures.queueRow(id: "q2", state: .failed, lastError: "Gmail said: no"),
        ])
        let mailbox = makeMailbox(store: store, source: ScriptedMailboxSource(deltas: []), queue: queue)

        let changed = await mailbox.releaseDue()
        XCTAssertEqual(changed, 2)

        let records = try await store.outbox()
        let state = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.state) })
        XCTAssertEqual(state["one"], .sent)
        XCTAssertEqual(state["two"], .failed)
        XCTAssertEqual(state["three"], .scheduled)
        XCTAssertEqual(records.first(where: { $0.id == "two" })?.lastError, "Gmail said: no")
    }

    // MARK: - Outbound

    func testSendStartsInTheRetractWindowAndRetractCancelsIt() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source, outboundSender: sender)

        let draft = ComposeDraft(to: ["ada@example.com"], subject: "Hi", bodyText: "Body")
        let record = try await mailbox.send(draft)
        XCTAssertEqual(record.state, .pendingRetract)
        XCTAssertEqual(record.releaseAt, MobileFixtures.base.addingTimeInterval(5))

        let banner = try await mailbox.banner()
        XCTAssertEqual(banner?.canRetract, true)
        XCTAssertEqual(banner?.title, "Sent")

        let items = try await mailbox.queueItems()
        XCTAssertEqual(items.first?.state, .holding)

        let cancelled = try await mailbox.retract(record.id)
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertTrue(sender.sent.isEmpty, "a retracted send never reaches the server")
        let after = try await mailbox.banner()
        XCTAssertEqual(after?.tone, .cancelled)
    }

    // MARK: - Attachments

    private func message(with attachments: [ComposeAttachment]) -> ComposeDraft {
        ComposeDraft(
            to: ["ada@example.com"],
            subject: "Files",
            bodyText: "Body",
            sendAndArchive: false,
            attachments: attachments
        )
    }

    private var forwardedInvoice: ComposeAttachment {
        MobileAttachments.forwarded(
            from: MobileFixtures.message(attachments: [MobileFixtures.attachment(id: "attachment-9")])
        )[0]
    }

    func testFilesAreUploadedOneAtATimeBeforeTheMessageEntersTheOutbox() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        let uploader = ScriptedAttachmentUploader()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            outboundSender: sender,
            uploader: uploader
        )
        let seen = ManualProgress()

        let record = try await mailbox.send(
            message(with: [
                MobileFixtures.file(id: "local-1"),
                MobileFixtures.file(id: "local-2", filename: "Photo 1.jpg", contentType: "image/jpeg"),
                MobileFixtures.file(id: "local-3", filename: "Notes.txt", contentType: "text/plain"),
            ]),
            progress: { seen.note($0) }
        )

        XCTAssertEqual(uploader.uploaded, ["local-1", "local-2", "local-3"])
        XCTAssertEqual(uploader.mostAtOnce, 1)
        XCTAssertEqual(
            seen.all,
            [
                MobileUploadProgress(file: 1, total: 3),
                MobileUploadProgress(file: 2, total: 3),
                MobileUploadProgress(file: 3, total: 3),
            ]
        )
        // The row a retry sends again holds the uploads' ids.
        XCTAssertEqual(record.state, .pendingRetract)
        XCTAssertEqual(
            record.draft.attachmentUploadIds,
            ["upload-local-1", "upload-local-2", "upload-local-3"]
        )
        let stored = try await store.outbox(id: record.id)
        XCTAssertEqual(stored?.draft.attachmentUploadIds, record.draft.attachmentUploadIds)
    }

    func testAScheduledMessageTellsTheServerItsUploadsAndItsForwards() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        let uploader = ScriptedAttachmentUploader()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            outboundSender: sender,
            uploader: uploader
        )

        _ = try await mailbox.schedule(
            message(with: [forwardedInvoice, MobileFixtures.file(id: "local-1")]),
            at: MobileFixtures.date(7_200)
        )

        XCTAssertEqual(uploader.uploaded, ["local-1"], "the server already has a forwarded attachment")
        XCTAssertEqual(sender.scheduled.count, 1)
        XCTAssertEqual(sender.scheduled.first?.attachmentIds, ["upload-local-1"])
        XCTAssertEqual(sender.scheduled.first?.forwardAttachmentIds, ["attachment-9"])
    }

    func testAForwardWithNoFilesOfItsOwnUploadsNothing() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        // No uploader at all: none is needed for what the server has.
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            outboundSender: sender
        )

        let record = try await mailbox.send(message(with: [forwardedInvoice]))

        XCTAssertNil(record.draft.attachmentUploadIds)
        XCTAssertEqual(record.draft.forwardAttachmentIds, ["attachment-9"])
    }

    func testAFailedUploadSendsNothing() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        let uploader = ScriptedAttachmentUploader()
        uploader.fail("local-2", with: MobileUploadError.refused("The file is larger than 18 MB."))
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            outboundSender: sender,
            uploader: uploader
        )
        let draft = message(with: [
            MobileFixtures.file(id: "local-1"),
            MobileFixtures.file(id: "local-2"),
            MobileFixtures.file(id: "local-3"),
        ])

        do {
            _ = try await mailbox.send(draft)
            XCTFail("a message whose file did not go up must not be sent")
        } catch let error as MobileUploadError {
            XCTAssertEqual(error, .refused("The file is larger than 18 MB."))
            XCTAssertEqual(error.description, "The file is larger than 18 MB.")
        }
        XCTAssertEqual(uploader.uploaded, ["local-1"], "the files after the failed one are not tried")
        let rows = try await mailbox.outboxRows()
        XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(sender.sent.isEmpty)

        // The second try has nothing in its way, and what went up the
        // first time is not sent again.
        _ = try await mailbox.schedule(draft, at: MobileFixtures.date(7_200))
        XCTAssertEqual(uploader.uploaded, ["local-1", "local-2", "local-3"])
        XCTAssertEqual(
            sender.scheduled.first?.attachmentIds,
            ["upload-local-1", "upload-local-2", "upload-local-3"]
        )
    }

    func testAMailboxWithNowhereToUploadSaysSoAndSendsNothing() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            outboundSender: sender
        )

        do {
            _ = try await mailbox.send(message(with: [MobileFixtures.file()]))
            XCTFail("there is no uploader")
        } catch let error as MobileUploadError {
            XCTAssertEqual(error, .unavailable)
        }
        let rows = try await mailbox.outboxRows()
        XCTAssertTrue(rows.isEmpty)
    }

    func testAFileAlreadyUploadedIsNotUploadedAgain() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        let uploader = ScriptedAttachmentUploader()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            outboundSender: sender,
            uploader: uploader
        )

        let record = try await mailbox.send(
            message(with: [MobileFixtures.file(id: "local-1", uploadId: "upload-earlier")])
        )

        XCTAssertTrue(uploader.uploaded.isEmpty)
        XCTAssertEqual(record.draft.attachmentUploadIds, ["upload-earlier"])
    }

    func testAMessageSentAgainAfterUndoUploadsItsFilesAgain() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        let uploader = ScriptedAttachmentUploader()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            outboundSender: sender,
            uploader: uploader
        )

        let first = try await mailbox.send(message(with: [MobileFixtures.file(id: "local-1")]))
        let undone = try await mailbox.retract(first.id)
        // As the composer gets it back: the uploads were for that one send.
        let again = MobileAttachments.withoutUploads(undone.draft)
        XCTAssertNil(again.attachmentUploadIds)
        XCTAssertEqual(again.attachments.map(\.id), ["local-1"])

        let second = try await mailbox.send(again)
        XCTAssertEqual(uploader.uploaded, ["local-1", "local-1"])
        XCTAssertEqual(second.draft.attachmentUploadIds, ["upload-local-1"])
    }

    func testScheduleSubmitsToTheServerAndReportsItInTheQueue() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source, outboundSender: sender)

        let when = MobileFixtures.date(7_200)
        let draft = ComposeDraft(to: ["ada@example.com"], subject: "Later", bodyText: "Body")
        let record = try await mailbox.schedule(draft, at: when)

        XCTAssertEqual(record.state, .scheduled)
        XCTAssertNotNil(record.serverId)
        XCTAssertEqual(sender.scheduled.count, 1)
        XCTAssertEqual(sender.scheduled.first?.subject, "Later")

        let items = try await mailbox.queueItems()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].state, .scheduled)
        XCTAssertTrue(items[0].canCancel)
        XCTAssertFalse(items[0].canRetract)
    }

    func testCancelLocalScheduledSendCallsTheServerAndUpdatesTheRow() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source, outboundSender: sender)

        let record = try await mailbox.schedule(
            ComposeDraft(to: ["ada@example.com"], subject: "Later", bodyText: "Body"),
            at: MobileFixtures.date(7_200)
        )
        let items = try await mailbox.queueItems()
        let cancelled = try await mailbox.cancel(item: items[0])

        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertEqual(sender.cancelled, [record.serverId!])
        let rows = try await mailbox.outboxRows()
        XCTAssertEqual(rows.first?.state, .cancelled)
    }

    func testServerOnlyRowsAreCancelableFromThePhone() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        sender.rows = [
            MobileFixtures.queueRow(
                id: "queue-mac",
                state: .scheduled,
                subject: "Scheduled on the Mac",
                scheduledAt: MobileFixtures.stamp(10_000)
            ),
        ]
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(
            store: store,
            source: source,
            queue: sender,
            outboundSender: sender
        )

        let items = try await mailbox.queueItems()
        XCTAssertEqual(items.map(\.id), ["queue-mac"])
        XCTAssertTrue(items[0].canCancel)

        _ = try await mailbox.cancel(item: items[0])
        XCTAssertEqual(sender.cancelled, ["queue-mac"])
    }

    func testServerRetractUsesTheRowIdempotencyKey() async throws {
        let store = try LocalStore.inMemory()
        let sender = ScriptedOutboundSender()
        sender.rows = [MobileFixtures.queueRow(id: "queue-held", state: .held)]
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(
            store: store,
            source: source,
            queue: sender,
            outboundSender: sender
        )

        let items = try await mailbox.queueItems()
        XCTAssertTrue(items[0].canRetract)
        _ = try await mailbox.retract(item: items[0])
        XCTAssertEqual(sender.retracted, ["queue-held"])
    }

    func testReplyDraftComesFromTheCachedThread() async throws {
        let store = try LocalStore.inMemory()
        let thread = MobileFixtures.thread()
        try await store.upsert([MobileFixtures.summary(id: thread.id)])
        try await store.cacheThread(thread)
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(store: store, source: source)

        let draft = try await mailbox.replyDraft(threadId: thread.id, accountEmail: "me@example.com")
        XCTAssertEqual(draft.subject, "Re: Quarterly budget")
        XCTAssertEqual(draft.to, ["ada@example.com"])
    }

    func testRetractWindowIsReportedAsItCloses() async throws {
        let store = try LocalStore.inMemory()
        let clock = ManualOutboundClock(now: MobileFixtures.base)
        let source = ScriptedMailboxSource(deltas: [])
        let mailbox = makeMailbox(
            store: store,
            source: source,
            outboundSender: ScriptedOutboundSender(),
            clock: clock
        )

        let record = try await mailbox.send(
            ComposeDraft(to: ["ada@example.com"], subject: "Hi", bodyText: "Body")
        )
        let full = await mailbox.remainingRetractWindow(record.id)
        XCTAssertEqual(full, 5)

        clock.advance(2)
        let partial = await mailbox.remainingRetractWindow(record.id)
        XCTAssertEqual(partial, 3)

        clock.advance(10)
        let closed = await mailbox.remainingRetractWindow(record.id)
        XCTAssertNil(closed)
        _ = try? await mailbox.retract(record.id)
    }

    func testUndoingATrashLeavesTheTrashAndReturnsToTheInbox() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "a")])
        let sender = ScriptedTriageSender()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            triageSender: sender
        )
        _ = try await mailbox.triage(.trash, threadIds: ["a"])
        let undo = try XCTUnwrap(MobileTriageUndo(intent: .trash, threadIds: ["a"], inInbox: ["a"]))

        try await mailbox.undo(undo)

        XCTAssertEqual(sender.inputs.map(\.action), [.trash, .untrash, .moveToInbox])
        let inbox = try await mailbox.threads(in: .inbox)
        XCTAssertEqual(inbox.threads.map(\.id), ["a"])
        let trash = try await mailbox.threads(in: .trash)
        XCTAssertTrue(trash.threads.isEmpty)
    }

    func testUndoingAnArchiveReturnsTheThreadToTheInbox() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([MobileFixtures.summary(id: "a")])
        let sender = ScriptedTriageSender()
        let mailbox = makeMailbox(
            store: store,
            source: ScriptedMailboxSource(deltas: []),
            triageSender: sender
        )
        _ = try await mailbox.triage(.archive, threadIds: ["a"])
        let emptied = try await mailbox.threads(in: .inbox)
        XCTAssertTrue(emptied.threads.isEmpty)
        let undo = try XCTUnwrap(MobileTriageUndo(intent: .archive, threadIds: ["a"], inInbox: ["a"]))

        try await mailbox.undo(undo)

        XCTAssertEqual(sender.inputs.map(\.action), [.archive, .moveToInbox])
        let inbox = try await mailbox.threads(in: .inbox)
        XCTAssertEqual(inbox.threads.map(\.id), ["a"])
    }

    // MARK: - Drafts

    private func savedDraft(
        id: String,
        typed: String = "Thanks!",
        isInline: Bool = false,
        updatedAt: Date = MobileFixtures.base
    ) -> SavedDraft {
        let opening = MobileReply.draft(for: MobileFixtures.thread(), accountEmail: "me@example.com")
        var draft = opening
        draft.bodyText = isInline
            ? typed
            : MobileSignature.body(typed: typed, signature: "Me", quoted: opening.bodyText)
        return SavedDraft(
            id: id,
            draft: draft,
            kind: .reply,
            threadId: "thread-1",
            messageId: "message-2",
            isInline: isInline,
            signature: "Me",
            opening: opening,
            updatedAt: updatedAt
        )
    }

    func testDraftsAreSavedListedLastChangedFirstAndDeleted() async throws {
        let store = try LocalStore.inMemory()
        let mailbox = makeMailbox(store: store, source: ScriptedMailboxSource(deltas: []))
        let none = try await mailbox.drafts()
        XCTAssertTrue(none.isEmpty)

        let first = savedDraft(id: "first", updatedAt: MobileFixtures.date(0))
        let inline = savedDraft(
            id: MobileDrafts.inlineID(threadID: "thread-1"),
            typed: "Sounds good",
            isInline: true,
            updatedAt: MobileFixtures.date(60)
        )
        try await mailbox.saveDraft(first)
        try await mailbox.saveDraft(inline)
        let saved = try await mailbox.drafts()
        XCTAssertEqual(saved, [inline, first])
        XCTAssertEqual(MobileDrafts.inlineReply(in: saved, threadID: "thread-1"), inline)
        XCTAssertEqual(MobileDraftRow(saved[1]).preview, "Thanks!")

        // Saved again, a draft takes the place of its earlier version.
        let changed = savedDraft(id: "first", typed: "Thanks, both.", updatedAt: MobileFixtures.date(120))
        try await mailbox.saveDraft(changed)
        let resaved = try await mailbox.drafts()
        XCTAssertEqual(resaved, [changed, inline])

        try await mailbox.deleteDraft(id: "first")
        let left = try await mailbox.drafts()
        XCTAssertEqual(left, [inline])
    }

    func testDraftsOutliveAResetOfTheMailCacheAndASend() async throws {
        let store = try LocalStore.inMemory()
        let source = ScriptedMailboxSource(deltas: [
            delta(cursor: "c1", upserts: [MobileFixtures.summary(id: "fresh")], resetRequired: true),
        ])
        let mailbox = makeMailbox(store: store, source: source)
        let draft = savedDraft(id: "draft-1")
        try await mailbox.saveDraft(draft)

        _ = try await mailbox.refresh()
        _ = try await mailbox.send(ComposeDraft(to: ["ada@example.com"], subject: "Hi", bodyText: "Body"))

        let kept = try await mailbox.drafts()
        XCTAssertEqual(kept, [draft])
        // A draft is not an unsent message: it is no row of the outbox.
        let rows = try await mailbox.outboxRows()
        XCTAssertEqual(rows.count, 1)
    }
}

/// A queue only the app can move along, which says what it just sent.
private struct DueQueue: MobileQueueSource {
    let rows: [OutboundQueueRow]

    func outboundQueue() async throws -> [OutboundQueueRow] { [] }

    func cancelScheduledSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        throw StubError()
    }

    func retractSend(id: String, idempotencyKey: String) async throws -> OutboundQueueRow {
        throw StubError()
    }

    func sendDue() async throws -> [OutboundQueueRow] { rows }
}
