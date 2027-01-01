import MinusEmailCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Something the phone cannot do yet when it does the mail work itself, in
/// words for the person.
public struct PhoneMailError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }

    public static let noSending = PhoneMailError("This account cannot send from here.")
}

/// Requests to Gmail with the account's own sign-in on this phone.
struct GmailAPI: Sendable {
    static let base = "https://gmail.googleapis.com/gmail/v1/users/me"
    /// How often a request Gmail was too busy for is made before its
    /// failure is passed on.
    static let attempts = 3

    let tokens: GoogleTokenSource
    let api: GoogleAPI
    /// What the account has asked of Gmail in the last minute.
    let allowance: GmailAllowance
    /// Waits this many seconds before another try.
    let pause: @Sendable (TimeInterval) async -> Void

    init(
        tokens: GoogleTokenSource,
        send: @escaping GoogleHTTPSend,
        allowance: GmailAllowance = GmailAllowance(),
        pause: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            _ = try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.tokens = tokens
        self.api = GoogleAPI(send: send)
        self.allowance = allowance
        self.pause = pause
    }

    /// Gmail is busy or the account asked too fast: worth another try.
    static func isBusy(_ error: GoogleAPIError) -> Bool {
        switch error.status {
        case 429, 500, 502, 503:
            return true
        case 403:
            let message = error.message.lowercased()
            return message.contains("rate limit") || message.contains("quota")
        default:
            return false
        }
    }

    /// The account has asked for more than Gmail allows it in a minute.
    /// Everything it asks is refused until the minute has room again.
    static func isOverAllowance(_ error: GoogleAPIError) -> Bool {
        error.status == 429 || (error.status == 403 && isBusy(error))
    }

    /// `once` is for a request that must not be made twice, such as a send:
    /// it is still made again for an account over its allowance, which
    /// Gmail refuses before doing anything. `patience` is how long such an
    /// account is waited for.
    func call(
        _ method: String,
        _ path: String,
        body: [String: Any]? = nil,
        once: Bool = false,
        patience: GmailPatience = .someoneWaiting
    ) async throws -> [String: Any] {
        var busy = 1
        var refused = 0
        while true {
            let token = try await tokens.accessToken()
            do {
                return try await api.call(method, Self.base + path, token: token, body: body)
            } catch let error as GoogleAPIError {
                if Self.isOverAllowance(error) {
                    guard refused < patience.waits.count else { throw error }
                    await pause(patience.waits[refused])
                    refused += 1
                } else {
                    guard !once, Self.isBusy(error), busy < Self.attempts else { throw error }
                    await pause(TimeInterval(busy))
                    busy += 1
                }
            }
        }
    }

    /// One of a run of reads, which waits its turn so the run stays within
    /// the account's allowance. Nil when Gmail has no such thing.
    func read(_ path: String, costing units: Int, for reader: GmailReader) async throws -> [String: Any]? {
        await allowance.take(units, upTo: reader.ceiling)
        do {
            return try await call("GET", path, patience: reader.patience)
        } catch let error as GoogleAPIError where error.status == 404 {
            return nil
        }
    }

    static let sendWholeURL = "https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/send?uploadType=media"

    /// Sends a whole written-out message, as it is. A message with files is
    /// too large for the JSON body the ordinary send puts it in. Asked once,
    /// and again only for an account over its allowance.
    func sendWhole(_ mime: Data) async throws -> [String: Any] {
        let token = try await tokens.accessToken()
        guard let address = URL(string: Self.sendWholeURL) else {
            throw GoogleAPIError(status: 0, message: "That is not an address.")
        }
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("message/rfc822", forHTTPHeaderField: "Content-Type")
        request.httpBody = mime
        var refused = 0
        while true {
            let response = try await api.send(request)
            if (200..<300).contains(response.status) {
                return GoogleJSON.object(response.body) ?? [:]
            }
            let error = GoogleAPIError(status: response.status, message: GoogleJSON.errorMessage(response.body))
            let waits = GmailPatience.alreadyShown.waits
            guard Self.isOverAllowance(error), refused < waits.count else { throw error }
            await pause(waits[refused])
            refused += 1
        }
    }

    func get(_ path: String) async throws -> [String: Any] {
        try await call("GET", path)
    }

    /// The same, with nil when Gmail has no such thing.
    func find(_ path: String) async throws -> [String: Any]? {
        do {
            return try await call("GET", path)
        } catch let error as GoogleAPIError where error.status == 404 {
            return nil
        }
    }

    /// `?a=1&b=2` from the fields that have a value.
    static func query(_ fields: [(String, String?)]) -> String {
        let pairs = fields.compactMap { field -> String? in
            guard let value = field.1, !value.isEmpty else { return nil }
            return "\(field.0)=\(GoogleJSON.encoded(value))"
        }
        return pairs.isEmpty ? "" : "?" + pairs.joined(separator: "&")
    }

    /// An id Gmail sends as text or as a number.
    static func idText(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty {
            return text
        }
        if let number = value as? Int {
            return String(number)
        }
        return nil
    }

    func labels() async throws -> [String: MailLabel] {
        GmailMapping.labels(try await get("/labels"))
    }

    /// One message whole, for its files and images.
    func message(_ id: String) async throws -> [String: Any]? {
        try await find("/messages/\(GoogleJSON.encoded(id))?format=full")
    }

    /// Content the message did not carry itself.
    func content(_ place: GmailContent, messageID: String) async throws -> Data? {
        switch place {
        case .here(let data):
            return data
        case .fetch(let attachmentID):
            let answer = try await get(
                "/messages/\(GoogleJSON.encoded(messageID))/attachments/\(GoogleJSON.encoded(attachmentID))"
            )
            return (answer["data"] as? String).flatMap(GmailMapping.bytes)
        }
    }
}

/// Where the phone is in reading a Gmail mailbox. It is kept as the sync
/// cursor, which nothing above this file reads.
///
/// A new mailbox is read in two stages, the inbox and then the rest, a page
/// at a time. `history` is Gmail's mark from before the first page, so what
/// changed while the pages were read is caught by the first ordinary sync.
struct GmailCursor: Codable, Equatable {
    enum Stage: String, Codable {
        case inbox
        case rest
    }

    /// Gmail's history id: everything up to it has been read.
    var history: String
    /// Nil once the first read is over.
    var stage: Stage?
    /// The next page of the stage; nil for its first.
    var page: String?
    /// Threads read in the stage so far.
    var seen: Int

    init(history: String, stage: Stage? = nil, page: String? = nil, seen: Int = 0) {
        self.history = history
        self.stage = stage
        self.page = page
        self.seen = seen
    }

    init?(text: String?) {
        guard let text, !text.isEmpty,
              let cursor = try? JSONDecoder().decode(GmailCursor.self, from: Data(text.utf8)),
              !cursor.history.isEmpty
        else { return nil }
        self = cursor
    }

    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// Gmail read by the phone itself: what changed, one thread, search and
/// older mail. Nothing is kept here; the mailbox above keeps what this
/// returns. The same shape of answers as the server gives, so the mailbox
/// does not know which of the two it is asking.
public struct GmailSource: MobileMailboxSource {
    /// Threads in one page of the first read.
    static let pageSize = 50
    /// Threads the first read takes from the inbox, and from everything else.
    static let inboxBudget = 500
    static let restBudget = 300
    /// Threads asked for at once.
    static let concurrent = 6
    /// Pages of Gmail's history read in one sync, 500 changes each.
    static let historyPages = 20
    /// More changed threads than this and the mailbox is read again instead.
    static let changedLimit = 400
    static let listHeaders = ["From", "To", "Cc", "Subject", "Date"]

    let gmail: GmailAPI

    init(gmail: GmailAPI) {
        self.gmail = gmail
    }

    // MARK: - What changed

    public func mailboxDelta(cursor: String?) async throws -> MailboxDelta {
        let labels = try await gmail.labels()
        let known = GmailCursor(text: cursor)
        if let known, known.stage == nil {
            if let delta = try await changes(since: known, labels: labels) {
                return delta
            }
            // Gmail no longer remembers that far back, or too much changed.
            let fresh = try await beginning()
            return try await firstRead(at: fresh, labels: labels, reset: true)
        }
        if let known {
            return try await firstRead(at: known, labels: labels, reset: false)
        }
        // A cursor this cannot read was written by something else: start clean.
        let unreadable = !(cursor ?? "").isEmpty
        let fresh = try await beginning()
        return try await firstRead(at: fresh, labels: labels, reset: unreadable)
    }

    /// Gmail's mark for now, and the first page of the inbox to read.
    private func beginning() async throws -> GmailCursor {
        let profile = try await gmail.get("/profile")
        guard let history = GmailAPI.idText(profile["historyId"]) else {
            throw GoogleAPIError(status: 0, message: "Gmail did not say where the mailbox is.")
        }
        return GmailCursor(history: history, stage: .inbox)
    }

    /// One page of a mailbox read for the first time.
    private func firstRead(
        at cursor: GmailCursor,
        labels: [String: MailLabel],
        reset: Bool
    ) async throws -> MailboxDelta {
        let stage = cursor.stage ?? .inbox
        let list = try await gmail.get(
            "/threads" + GmailAPI.query([
                ("maxResults", String(Self.pageSize)),
                ("labelIds", stage == .inbox ? "INBOX" : nil),
                // The inbox was the stage before. Gmail leaves spam and
                // trash out unless asked.
                ("q", stage == .rest ? "-in:inbox" : nil),
                ("pageToken", cursor.page),
            ])
        )
        let ids = Self.threadIDs(list)
        let read = try await summaries(of: ids, labels: labels, for: .background)

        var next = cursor
        next.stage = stage
        next.seen += ids.count
        let budget = stage == .inbox ? Self.inboxBudget : Self.restBudget
        if let page = GoogleJSON.text(list, "nextPageToken"), next.seen < budget {
            next.page = page
        } else if stage == .inbox {
            next = GmailCursor(history: cursor.history, stage: .rest)
        } else {
            next = GmailCursor(history: cursor.history)
        }
        return MailboxDelta(
            nextCursor: next.text,
            hasMore: next.stage != nil,
            resetRequired: reset,
            upserts: read.found,
            labels: GmailMapping.sorted(Array(labels.values)),
            deletedThreadIds: []
        )
    }

    /// What Gmail's history says changed since the cursor. Nil when the
    /// history does not reach back that far or is too long to follow.
    private func changes(
        since cursor: GmailCursor,
        labels: [String: MailLabel]
    ) async throws -> MailboxDelta? {
        var changed: [String] = []
        var seen = Set<String>()
        var newest = cursor.history
        var page: String?
        var pages = 0
        repeat {
            let found = try await gmail.find(
                "/history" + GmailAPI.query([
                    ("startHistoryId", cursor.history),
                    ("maxResults", "500"),
                    ("pageToken", page),
                ])
            )
            guard let answer = found else { return nil }
            if let id = GmailAPI.idText(answer["historyId"]) {
                newest = id
            }
            for record in GoogleJSON.objects(answer, "history") {
                for id in Self.threadIDs(inHistory: record) where seen.insert(id).inserted {
                    changed.append(id)
                }
            }
            page = GoogleJSON.text(answer, "nextPageToken")
            pages += 1
        } while page != nil && pages < Self.historyPages

        guard page == nil, changed.count <= Self.changedLimit else { return nil }
        let read = try await summaries(of: changed, labels: labels, for: .background)
        return MailboxDelta(
            nextCursor: GmailCursor(history: newest).text,
            hasMore: false,
            resetRequired: false,
            upserts: read.found,
            labels: GmailMapping.sorted(Array(labels.values)),
            deletedThreadIds: read.gone
        )
    }

    static func threadIDs(_ list: [String: Any]) -> [String] {
        GoogleJSON.objects(list, "threads").compactMap { GoogleJSON.text($0, "id") }
    }

    /// Every thread one record of Gmail's history touches: mail that came
    /// or went, and labels put on or taken off.
    static func threadIDs(inHistory record: [String: Any]) -> [String] {
        var ids: [String] = []
        for message in GoogleJSON.objects(record, "messages") {
            if let id = GoogleJSON.text(message, "threadId") {
                ids.append(id)
            }
        }
        for kind in ["messagesAdded", "messagesDeleted", "labelsAdded", "labelsRemoved"] {
            for entry in GoogleJSON.objects(record, kind) {
                if let id = GoogleJSON.text(entry["message"] as? [String: Any], "threadId") {
                    ids.append(id)
                }
            }
        }
        return ids
    }

    // MARK: - Threads

    /// The list rows of threads, a few asked for at a time, in the order
    /// given. `gone` are the ones Gmail no longer has.
    private func summaries(
        of ids: [String],
        labels: [String: MailLabel],
        for reader: GmailReader
    ) async throws -> (found: [ThreadSummary], gone: [String]) {
        guard !ids.isEmpty else { return ([], []) }
        var read: [String: ThreadSummary] = [:]
        try await withThrowingTaskGroup(of: (String, ThreadSummary?).self) { group in
            var waiting = ids.makeIterator()
            var running = 0
            while running < Self.concurrent, let id = waiting.next() {
                group.addTask {
                    let summary = try await self.summary(of: id, labels: labels, for: reader)
                    return (id, summary)
                }
                running += 1
            }
            while let done = try await group.next() {
                if let summary = done.1 {
                    read[done.0] = summary
                }
                if let id = waiting.next() {
                    group.addTask {
                        let summary = try await self.summary(of: id, labels: labels, for: reader)
                        return (id, summary)
                    }
                }
            }
        }
        return (ids.compactMap { read[$0] }, ids.filter { read[$0] == nil })
    }

    private func summary(
        of id: String,
        labels: [String: MailLabel],
        for reader: GmailReader
    ) async throws -> ThreadSummary? {
        let headers = Self.listHeaders.map { "&metadataHeaders=\($0)" }.joined()
        guard let thread = try await gmail.read(
            "/threads/\(GoogleJSON.encoded(id))?format=metadata\(headers)",
            costing: GmailCost.threadHeaders,
            for: reader
        ) else { return nil }
        return GmailMapping.summary(thread, labels: labels)
    }

    public func thread(id: String) async throws -> MailThread? {
        await gmail.allowance.note(GmailCost.wholeThread)
        guard let thread = try await gmail.find("/threads/\(GoogleJSON.encoded(id))?format=full") else {
            return nil
        }
        let labels = try await gmail.labels()
        return GmailMapping.thread(thread, labels: labels)
    }

    // MARK: - People

    /// How many of the newest sent messages are read for who was written to.
    static let contactsScan = 100

    /// The people the account writes to, read from its newest sent mail:
    /// most written to first.
    public func contacts(limit: Int) async throws -> [Contact] {
        let list = try await gmail.get(
            "/messages" + GmailAPI.query([("q", "in:sent"), ("maxResults", String(Self.contactsScan))])
        )
        let ids = GoogleJSON.objects(list, "messages").compactMap { GoogleJSON.text($0, "id") }
        guard !ids.isEmpty else { return [] }

        var read: [String: [Participant]] = [:]
        try await withThrowingTaskGroup(of: (String, [Participant]).self) { group in
            var waiting = ids.makeIterator()
            var running = 0
            while running < Self.concurrent, let id = waiting.next() {
                group.addTask {
                    let people = try await self.recipients(of: id)
                    return (id, people)
                }
                running += 1
            }
            while let done = try await group.next() {
                read[done.0] = done.1
                if let id = waiting.next() {
                    group.addTask {
                        let people = try await self.recipients(of: id)
                        return (id, people)
                    }
                }
            }
        }
        // Newest first, as Gmail listed them.
        return GmailMapping.contacts(ids.map { read[$0] ?? [] }, limit: limit)
    }

    private func recipients(of messageID: String) async throws -> [Participant] {
        guard let message = try await gmail.read(
            "/messages/\(GoogleJSON.encoded(messageID))?format=metadata"
                + "&metadataHeaders=To&metadataHeaders=Cc&metadataHeaders=Bcc",
            costing: GmailCost.messageHeaders,
            for: .background
        ) else { return [] }
        let top = GmailMapping.payload(message)
        return ["To", "Cc", "Bcc"].flatMap { name in
            GmailMapping.header(top, name).map(GmailMapping.addresses) ?? []
        }
    }

    // MARK: - Search and older mail

    public func search(query: String, limit: Int) async throws -> [ThreadSummary] {
        let list = try await gmail.get(
            "/threads" + GmailAPI.query([("q", query), ("maxResults", String(limit))])
        )
        let labels = try await gmail.labels()
        return try await summaries(of: Self.threadIDs(list), labels: labels, for: .person).found
    }

    public func olderThreads(
        in view: MobileMailboxView,
        before: Date?,
        cursor: String?,
        limit: Int
    ) async throws -> MobileThreadPage {
        // The same words the server passes to Gmail's search.
        guard let ask = ServerMailSearch.older(in: view, before: before) else {
            return MobileThreadPage(threads: [], nextCursor: nil)
        }
        let list = try await gmail.get(
            "/threads" + GmailAPI.query([
                ("q", ask.query),
                ("labelIds", ask.labelId),
                ("maxResults", String(limit)),
                ("pageToken", cursor),
            ])
        )
        let labels = try await gmail.labels()
        let read = try await summaries(of: Self.threadIDs(list), labels: labels, for: .person)
        return MobileThreadPage(threads: read.found, nextCursor: GoogleJSON.text(list, "nextPageToken"))
    }
}

/// Archive, read, star, trash, labels and snoozing, changed in Gmail by the
/// phone itself. The mailbox above has already changed its own copy and puts it
/// back if this throws.
public struct GmailTriage: TriageSending {
    let gmail: GmailAPI
    let now: @Sendable () -> Date

    init(gmail: GmailAPI, now: @escaping @Sendable () -> Date = { Date() }) {
        self.gmail = gmail
        self.now = now
    }

    enum Change: Equatable {
        case labels(add: [String], remove: [String])
        case trash
        case untrash
    }

    /// What an action is in Gmail's terms. Gmail has no word for snoozing:
    /// a snoozed thread is out of the inbox until the phone, which keeps
    /// the time, brings it back.
    static func change(for input: TriageInput) -> Change {
        switch input.action {
        case .archive, .snooze: return .labels(add: [], remove: ["INBOX"])
        case .moveToInbox, .unsnooze: return .labels(add: ["INBOX"], remove: [])
        case .markRead: return .labels(add: [], remove: ["UNREAD"])
        case .markUnread: return .labels(add: ["UNREAD"], remove: [])
        case .star: return .labels(add: ["STARRED"], remove: [])
        case .unstar: return .labels(add: [], remove: ["STARRED"])
        case .trash: return .trash
        case .untrash: return .untrash
        case .applyLabel: return .labels(add: input.labelIds ?? [], remove: [])
        case .removeLabel: return .labels(add: [], remove: input.labelIds ?? [])
        }
    }

    public func triage(_ input: TriageInput) async throws -> TriagePayload {
        let change = Self.change(for: input)
        if case .labels(let add, let remove) = change, add.isEmpty, remove.isEmpty {
            throw PhoneMailError("There is no label to change.")
        }
        for id in input.threadIds {
            let thread = "/threads/\(GoogleJSON.encoded(id))"
            await gmail.allowance.note(GmailCost.threadChange)
            do {
                switch change {
                case .labels(let add, let remove):
                    let body: [String: Any] = ["addLabelIds": add, "removeLabelIds": remove]
                    _ = try await gmail.call("POST", thread + "/modify", body: body, patience: .alreadyShown)
                case .trash:
                    _ = try await gmail.call("POST", thread + "/trash", patience: .alreadyShown)
                case .untrash:
                    _ = try await gmail.call("POST", thread + "/untrash", patience: .alreadyShown)
                }
            } catch let error as GoogleAPIError where error.status == 404 {
                // The thread is gone from Gmail; the next sync removes it here.
                continue
            }
        }
        return TriagePayload(
            threadIds: input.threadIds,
            action: input.action,
            appliedAt: GraphQLDateTime(now()),
            undoToken: ""
        )
    }
}
