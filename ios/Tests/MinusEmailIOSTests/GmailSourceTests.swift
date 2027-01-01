import MinusEmailCore
import XCTest
@testable import MinusEmailIOS
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Counts the waits between tries of a request, and how long each was.
private final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var lengths: [TimeInterval] = []

    func note(_ seconds: TimeInterval = 0) {
        lock.lock()
        count += 1
        lengths.append(seconds)
        lock.unlock()
    }

    var taken: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var seconds: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return lengths
    }
}

final class GmailSourceTests: XCTestCase {
    private func gmail(_ google: RoutedGoogle, pauses: Pauses = Pauses()) async throws -> GmailAPI {
        GmailAPI(
            tokens: try await GmailFixtures.tokens(),
            send: google.send,
            pause: { pauses.note($0) }
        )
    }

    private func json(_ object: [String: Any]) -> GoogleHTTPResponse {
        ScriptedGoogle.json(object)
    }

    private func threadList(_ ids: [String], next: String? = nil) -> [String: Any] {
        var list: [String: Any] = [
            "threads": ids.map { id -> [String: Any] in ["id": id] },
        ]
        if let next {
            list["nextPageToken"] = next
        }
        return list
    }

    /// A mailbox with three threads in the inbox, on two pages, and one
    /// outside it.
    private func mailbox() -> RoutedGoogle {
        RoutedGoogle { [self] _, path in
            if path == "/labels" {
                return json(GmailFixtures.labelList())
            }
            if path == "/profile" {
                return json(["emailAddress": "me@example.com", "historyId": "1000"])
            }
            if path.hasPrefix("/threads?") {
                if path.contains("labelIds=INBOX") {
                    return path.contains("pageToken=p2")
                        ? json(threadList(["t3"]))
                        : json(threadList(["t1", "t2"], next: "p2"))
                }
                if path.contains("q=-in%3Ainbox") {
                    return json(threadList(["t4"]))
                }
                return json(threadList([]))
            }
            for id in ["t1", "t2", "t3"] where path.hasPrefix("/threads/\(id)?format=metadata") {
                return json(GmailFixtures.listed(id))
            }
            if path.hasPrefix("/threads/t4?format=metadata") {
                return json(GmailFixtures.listed("t4", labels: ["SENT"]))
            }
            return GmailFixtures.notFound()
        }
    }

    // MARK: - The first read

    func testANewMailboxIsReadInboxFirstAPageAtATime() async throws {
        let google = mailbox()
        let source = GmailSource(gmail: try await gmail(google))

        let first = try await source.mailboxDelta(cursor: nil)
        XCTAssertEqual(first.upserts.map(\.id), ["t1", "t2"])
        XCTAssertTrue(first.hasMore)
        XCTAssertFalse(first.resetRequired)
        XCTAssertEqual(first.labels.map(\.id), ["Label_7", "INBOX", "SENT", "STARRED", "UNREAD"])
        XCTAssertEqual(
            GmailCursor(text: first.nextCursor),
            GmailCursor(history: "1000", stage: .inbox, page: "p2", seen: 2)
        )

        let second = try await source.mailboxDelta(cursor: first.nextCursor)
        XCTAssertEqual(second.upserts.map(\.id), ["t3"])
        XCTAssertTrue(second.hasMore)
        XCTAssertEqual(GmailCursor(text: second.nextCursor), GmailCursor(history: "1000", stage: .rest))

        let third = try await source.mailboxDelta(cursor: second.nextCursor)
        XCTAssertEqual(third.upserts.map(\.id), ["t4"])
        XCTAssertEqual(third.upserts.first?.serverLocation, .archived)
        XCTAssertFalse(third.hasMore)
        // Gmail's mark from before the first page: what changed while the
        // pages were read is caught by the next sync.
        XCTAssertEqual(GmailCursor(text: third.nextCursor), GmailCursor(history: "1000"))

        // Gmail was asked where the mailbox is once, not on every page.
        XCTAssertEqual(google.requests.filter { $0 == "GET /profile" }.count, 1)
    }

    func testACursorWrittenBySomethingElseStartsClean() async throws {
        let source = GmailSource(gmail: try await gmail(mailbox()))
        let delta = try await source.mailboxDelta(cursor: "2026-12-21T10:00:00Z")
        XCTAssertTrue(delta.resetRequired)
        XCTAssertEqual(delta.upserts.map(\.id), ["t1", "t2"])
    }

    // MARK: - What changed

    private func history() -> [String: Any] {
        let arrived: [String: Any] = [
            "id": "1001",
            "messages": [["id": "m1", "threadId": "t1"] as [String: Any]],
            "messagesAdded": [["message": ["id": "m1", "threadId": "t1"] as [String: Any]] as [String: Any]],
        ]
        let archived: [String: Any] = [
            "id": "1002",
            "labelsRemoved": [
                ["message": ["id": "m2", "threadId": "t2"] as [String: Any], "labelIds": ["INBOX"]] as [String: Any],
            ],
        ]
        let deleted: [String: Any] = [
            "id": "1003",
            "messagesDeleted": [["message": ["id": "m3", "threadId": "t9"] as [String: Any]] as [String: Any]],
        ]
        return ["historyId": "1100", "history": [arrived, archived, deleted]]
    }

    func testASyncAsksOnlyForTheThreadsThatChanged() async throws {
        let google = RoutedGoogle { [self] _, path in
            if path == "/labels" {
                return json(GmailFixtures.labelList())
            }
            if path.hasPrefix("/history?startHistoryId=1000") {
                return json(history())
            }
            if path.hasPrefix("/threads/t1?") {
                return json(GmailFixtures.listed("t1", labels: ["INBOX", "UNREAD"]))
            }
            if path.hasPrefix("/threads/t2?") {
                return json(GmailFixtures.listed("t2", labels: ["SENT"]))
            }
            return GmailFixtures.notFound()
        }
        let source = GmailSource(gmail: try await gmail(google))

        let delta = try await source.mailboxDelta(cursor: GmailCursor(history: "1000").text)
        XCTAssertEqual(delta.upserts.map(\.id), ["t1", "t2"])
        XCTAssertEqual(delta.upserts.last?.serverLocation, .archived)
        // Gmail no longer has the thread whose last message was deleted.
        XCTAssertEqual(delta.deletedThreadIds, ["t9"])
        XCTAssertFalse(delta.hasMore)
        XCTAssertFalse(delta.resetRequired)
        XCTAssertEqual(GmailCursor(text: delta.nextCursor), GmailCursor(history: "1100"))
        XCTAssertFalse(google.requests.contains("GET /profile"))
    }

    func testHistoryThatNoLongerReachesBackReadsTheMailboxAgain() async throws {
        let whole = mailbox()
        let google = RoutedGoogle { [self] method, path in
            if path.hasPrefix("/history") {
                return GmailFixtures.notFound()
            }
            if path == "/profile" {
                return json(["emailAddress": "me@example.com", "historyId": "2000"])
            }
            return whole.answer(method, path)
        }
        let source = GmailSource(gmail: try await gmail(google))

        let delta = try await source.mailboxDelta(cursor: GmailCursor(history: "5").text)
        XCTAssertTrue(delta.resetRequired)
        XCTAssertTrue(delta.hasMore)
        XCTAssertEqual(delta.upserts.map(\.id), ["t1", "t2"])
        XCTAssertEqual(GmailCursor(text: delta.nextCursor)?.history, "2000")
    }

    func testACursorSurvivesBeingWrittenAndRead() {
        let cursor = GmailCursor(history: "42", stage: .rest, page: "next page/+=", seen: 150)
        XCTAssertEqual(GmailCursor(text: cursor.text), cursor)
        XCTAssertNil(GmailCursor(text: nil))
        XCTAssertNil(GmailCursor(text: ""))
        XCTAssertNil(GmailCursor(text: "c1"))
    }

    // MARK: - One thread, search, older mail

    func testAThreadIsFetchedWholeAndAMissingOneIsNil() async throws {
        let google = RoutedGoogle { [self] _, path in
            if path == "/labels" {
                return json(GmailFixtures.labelList())
            }
            if path == "/threads/t1?format=full" {
                return json(["id": "t1", "messages": [GmailFixtures.richMessage(), GmailFixtures.reply()]])
            }
            return GmailFixtures.notFound()
        }
        let source = GmailSource(gmail: try await gmail(google))

        let thread = try await source.thread(id: "t1")
        XCTAssertEqual(thread?.messages.count, 2)
        XCTAssertEqual(thread?.messages.first?.bodyText, "Hello")
        let missing = try await source.thread(id: "gone")
        XCTAssertNil(missing)
    }

    func testSearchAndOlderMailAskGmailInItsOwnWords() async throws {
        let google = mailbox()
        let source = GmailSource(gmail: try await gmail(google))

        let found = try await source.search(query: "from:ada report", limit: 20)
        XCTAssertEqual(found.map(\.id), [])
        XCTAssertTrue(google.requests.contains("GET /threads?q=from%3Aada%20report&maxResults=20"))

        let before = Date(timeIntervalSince1970: 1_700_000_000)
        let page = try await source.olderThreads(
            in: .label(id: "Label_7", title: "Acme"),
            before: before,
            cursor: "p9",
            limit: 30
        )
        XCTAssertEqual(page.threads, [])
        XCTAssertTrue(
            google.requests.contains("GET /threads?q=before%3A1700000001&labelIds=Label_7&maxResults=30&pageToken=p9")
        )

        let snoozed = try await source.olderThreads(in: .snoozed, before: nil, cursor: nil, limit: 30)
        XCTAssertEqual(snoozed, MobileThreadPage(threads: [], nextCursor: nil))
    }

    // MARK: - Trying again

    func testABusyAnswerIsAskedAgain() async throws {
        let pauses = Pauses()
        let tries = Pauses()
        let google = RoutedGoogle { [self] _, _ in
            tries.note()
            if tries.taken == 1 {
                let error: [String: Any] = ["code": 429, "message": "Too many requests"]
                return ScriptedGoogle.json(["error": error], status: 429)
            }
            return json(GmailFixtures.labelList())
        }
        let api = try await gmail(google, pauses: pauses)

        let labels = try await api.labels()
        XCTAssertEqual(labels.count, 5)
        XCTAssertEqual(pauses.taken, 1)
        XCTAssertEqual(google.requests.count, 2)
    }

    func testARefusalIsNotAskedAgain() async throws {
        let pauses = Pauses()
        let google = RoutedGoogle { _, _ in
            let error: [String: Any] = ["code": 403, "message": "Request had insufficient authentication scopes."]
            return ScriptedGoogle.json(["error": error], status: 403)
        }
        let api = try await gmail(google, pauses: pauses)

        do {
            _ = try await api.labels()
            XCTFail("a refusal is an error")
        } catch let error as GoogleAPIError {
            XCTAssertTrue(error.lacksScope)
        }
        XCTAssertEqual(pauses.taken, 0)
        XCTAssertEqual(google.requests.count, 1)
        XCTAssertTrue(GmailAPI.isBusy(GoogleAPIError(status: 403, message: "User Rate Limit Exceeded")))
        XCTAssertTrue(GmailAPI.isBusy(GoogleAPIError(status: 503, message: "Backend Error")))
        XCTAssertFalse(GmailAPI.isBusy(GoogleAPIError(status: 404, message: "Not Found")))
    }

    // MARK: - The account's allowance

    private func overAllowance() -> GoogleHTTPResponse {
        let error: [String: Any] = ["code": 403, "message": "User Rate Limit Exceeded"]
        return ScriptedGoogle.json(["error": error], status: 403)
    }

    func testTheFirstReadCountsWhatItAsksOfGmail() async throws {
        let api = try await gmail(mailbox())

        _ = try await GmailSource(gmail: api).mailboxDelta(cursor: nil)

        let inUse = await api.allowance.inUse
        XCTAssertEqual(inUse, 2 * GmailCost.threadHeaders)
    }

    func testAReadNobodyWatchesWaitsOutARefusalForAMinuteAndMore() async throws {
        let pauses = Pauses()
        let tries = Pauses()
        let google = RoutedGoogle { [self] _, path in
            guard path.hasPrefix("/threads/t1?") else { return mailbox().answer("GET", path) }
            tries.note()
            return tries.taken <= 5 ? overAllowance() : json(GmailFixtures.listed("t1"))
        }
        let source = GmailSource(gmail: try await gmail(google, pauses: pauses))

        let first = try await source.mailboxDelta(cursor: nil)

        XCTAssertEqual(first.upserts.map(\.id), ["t1", "t2"])
        XCTAssertEqual(pauses.seconds, [4, 8, 16, 32, 64])
    }

    func testASearchSaysItFailedAfterAFewSeconds() async throws {
        let pauses = Pauses()
        let google = RoutedGoogle { [self] _, path in
            if path.hasPrefix("/threads?") {
                return json(threadList(["t1"]))
            }
            return path == "/labels" ? json(GmailFixtures.labelList()) : overAllowance()
        }
        let source = GmailSource(gmail: try await gmail(google, pauses: pauses))

        do {
            _ = try await source.search(query: "invoice", limit: 20)
            XCTFail("a refusal that lasts is an error")
        } catch let error as GoogleAPIError {
            XCTAssertTrue(GmailAPI.isOverAllowance(error))
        }
        XCTAssertEqual(pauses.seconds, [1, 2, 4])
    }

    func testAnArchiveAlreadyShownWaitsOutARefusal() async throws {
        let pauses = Pauses()
        let tries = Pauses()
        let google = RoutedGoogle { [self] _, _ in
            tries.note()
            return tries.taken <= 4 ? overAllowance() : json(["id": "t1"])
        }
        let api = try await gmail(google, pauses: pauses)
        let triage = GmailTriage(gmail: api, now: { GmailFixtures.now })

        let archived = try await triage.triage(input(.archive, ["t1"]))

        XCTAssertEqual(archived.threadIds, ["t1"])
        XCTAssertEqual(pauses.seconds, [2, 4, 8, 16])
        let inUse = await api.allowance.inUse
        XCTAssertEqual(inUse, GmailCost.threadChange)
    }

    func testASendIsAskedAgainOnlyForAnAccountOverItsAllowance() async throws {
        let pauses = Pauses()
        let tries = Pauses()
        let refusedOnce = RoutedGoogle { [self] _, _ in
            tries.note()
            return tries.taken == 1 ? overAllowance() : json(["id": "m9"])
        }
        let sent = try await gmail(refusedOnce, pauses: pauses)
            .call("POST", "/messages/send", body: [:], once: true, patience: .alreadyShown)
        XCTAssertEqual(GoogleJSON.text(sent, "id"), "m9")
        XCTAssertEqual(pauses.seconds, [2])

        // Gmail may have sent it before it failed: not asked again.
        let busy = RoutedGoogle { _, _ in
            let error: [String: Any] = ["code": 503, "message": "Backend Error"]
            return ScriptedGoogle.json(["error": error], status: 503)
        }
        do {
            _ = try await gmail(busy).call("POST", "/messages/send", body: [:], once: true)
            XCTFail("a failed send is an error")
        } catch is GoogleAPIError {
            XCTAssertEqual(busy.requests.count, 1)
        }
    }

    func testABusyGmailIsNotWaitedForAsLong() async throws {
        let pauses = Pauses()
        let google = RoutedGoogle { _, _ in
            let error: [String: Any] = ["code": 503, "message": "Backend Error"]
            return ScriptedGoogle.json(["error": error], status: 503)
        }
        let api = try await gmail(google, pauses: pauses)

        do {
            _ = try await api.call("GET", "/labels", patience: .unwatched)
            XCTFail("a busy answer that lasts is an error")
        } catch let error as GoogleAPIError {
            XCTAssertFalse(GmailAPI.isOverAllowance(error))
        }
        XCTAssertEqual(pauses.seconds, [1, 2])
    }

    // MARK: - Triage

    private func input(_ action: TriageAction, _ ids: [String], labels: [String]? = nil) -> TriageInput {
        TriageInput(threadIds: ids, action: action, labelIds: labels, snoozeUntil: nil, idempotencyKey: "k")
    }

    func testTriageChangesGmailsLabels() async throws {
        let google = RoutedGoogle { [self] _, path in
            path.hasPrefix("/threads/gone/") ? GmailFixtures.notFound() : json(["id": "t1"])
        }
        let triage = GmailTriage(gmail: try await gmail(google), now: { GmailFixtures.now })

        let archived = try await triage.triage(input(.archive, ["t1", "gone", "t2"]))
        XCTAssertEqual(archived.threadIds, ["t1", "gone", "t2"])
        XCTAssertEqual(archived.action, .archive)
        XCTAssertEqual(archived.appliedAt.date, GmailFixtures.now)
        // A thread Gmail no longer has does not stop the others.
        XCTAssertEqual(google.requests, [
            "POST /threads/t1/modify",
            "POST /threads/gone/modify",
            "POST /threads/t2/modify",
        ])
        let sent = try XCTUnwrap(google.body(of: "POST /threads/t1/modify"))
        XCTAssertTrue(sent.contains("\"removeLabelIds\":[\"INBOX\"]"))
        XCTAssertTrue(sent.contains("\"addLabelIds\":[]"))

        _ = try await triage.triage(input(.trash, ["t3"]))
        _ = try await triage.triage(input(.untrash, ["t3"]))
        XCTAssertEqual(Array(google.requests.suffix(2)), ["POST /threads/t3/trash", "POST /threads/t3/untrash"])
    }

    func testEachActionHasItsGmailWords() {
        func change(_ action: TriageAction, labels: [String]? = nil) -> GmailTriage.Change {
            GmailTriage.change(for: input(action, ["t1"], labels: labels))
        }
        XCTAssertEqual(change(.moveToInbox), .labels(add: ["INBOX"], remove: []))
        XCTAssertEqual(change(.markRead), .labels(add: [], remove: ["UNREAD"]))
        XCTAssertEqual(change(.markUnread), .labels(add: ["UNREAD"], remove: []))
        XCTAssertEqual(change(.star), .labels(add: ["STARRED"], remove: []))
        XCTAssertEqual(change(.unstar), .labels(add: [], remove: ["STARRED"]))
        XCTAssertEqual(change(.applyLabel, labels: ["Label_7"]), .labels(add: ["Label_7"], remove: []))
        XCTAssertEqual(change(.removeLabel, labels: ["Label_7"]), .labels(add: [], remove: ["Label_7"]))
        XCTAssertEqual(change(.trash), .trash)
        XCTAssertEqual(change(.untrash), .untrash)
        // Gmail has no word for snoozing: out of the inbox, and back in.
        XCTAssertEqual(change(.snooze), .labels(add: [], remove: ["INBOX"]))
        XCTAssertEqual(change(.unsnooze), .labels(add: ["INBOX"], remove: []))
    }

    func testAChangeOfNoLabelAsksGmailNothing() async throws {
        let google = RoutedGoogle { [self] _, _ in json([:]) }
        let triage = GmailTriage(gmail: try await gmail(google))

        do {
            _ = try await triage.triage(input(.applyLabel, ["t1"]))
            XCTFail("there is no label to put on")
        } catch is PhoneMailError {}
        XCTAssertEqual(google.requests, [])
    }

    // MARK: - People

    func testThePeopleWrittenToMostComeFirst() async throws {
        func sent(_ to: String, cc: String? = nil) -> [String: Any] {
            var pairs = [("To", to)]
            if let cc {
                pairs.append(("Cc", cc))
            }
            let top: [String: Any] = ["headers": GmailFixtures.headers(pairs)]
            return ["id": "m", "payload": top]
        }
        let google = RoutedGoogle { [self] _, path in
            if path.hasPrefix("/messages?q=in") {
                let listed: [[String: Any]] = [["id": "s1"], ["id": "s2"], ["id": "s3"]]
                return json(["messages": listed])
            }
            if path.hasPrefix("/messages/s1?") {
                return json(sent("bob@example.com"))
            }
            if path.hasPrefix("/messages/s2?") {
                return json(sent("Ada Lovelace <ada@example.com>", cc: "Bob <BOB@example.com>"))
            }
            if path.hasPrefix("/messages/s3?") {
                return json(sent("ada@example.com, carol@example.com"))
            }
            return GmailFixtures.notFound()
        }
        let source = GmailSource(gmail: try await gmail(google))

        let people = try await source.contacts(limit: 2)
        // Bob and Ada were both written to twice; Bob latest.
        XCTAssertEqual(people, [
            Contact(name: "Bob", email: "bob@example.com"),
            Contact(name: "Ada Lovelace", email: "ada@example.com"),
        ])
    }
}
