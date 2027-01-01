import Foundation

/// Local cache and outbox. Everything the UI shows first lives here: thread
/// summaries for a warm list, an FTS5 index for client-side search, cached
/// thread payloads for a <50ms open, durable outbox rows so a send or
/// scheduled send survives a restart, and the messages still being written.
public actor LocalStore {
    let database: SQLiteDatabase
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()

    public init(path: String) throws {
        database = try SQLiteDatabase(path: path)
        try Self.createSchema(database)
    }

    public static func inMemory() throws -> LocalStore {
        try LocalStore(path: ":memory:")
    }

    private static func createSchema(_ database: SQLiteDatabase) throws {
        try database.execute("""
        CREATE TABLE IF NOT EXISTS thread_summary (
            id TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            location TEXT NOT NULL DEFAULT 'inbox',
            snoozed_until REAL,
            last_message_at REAL NOT NULL
        );
        """)
        try database.execute("""
        CREATE TABLE IF NOT EXISTS thread_body (
            thread_id TEXT PRIMARY KEY,
            body TEXT NOT NULL
        );
        """)
        try database.execute("""
        CREATE VIRTUAL TABLE IF NOT EXISTS thread_fts USING fts5(
            thread_id UNINDEXED,
            subject,
            snippet,
            participants,
            body,
            tokenize = 'unicode61 remove_diacritics 2'
        );
        """)
        try database.execute("""
        CREATE TABLE IF NOT EXISTS thread_payload (
            id TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            cached_at REAL NOT NULL
        );
        """)
        try database.execute("""
        CREATE TABLE IF NOT EXISTS sync_state (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """)
        try database.execute("""
        CREATE TABLE IF NOT EXISTS outbox (
            id TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            state TEXT NOT NULL,
            release_at REAL,
            created_at REAL NOT NULL,
            idempotency_key TEXT NOT NULL UNIQUE
        );
        """)
        try database.execute("""
        CREATE TABLE IF NOT EXISTS drafts (
            id TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        """)
        try database.execute("""
        CREATE INDEX IF NOT EXISTS thread_summary_location
        ON thread_summary(location, snoozed_until, last_message_at DESC);
        """)
    }

    // MARK: - Sync cursor

    public func string(forKey key: String) throws -> String? {
        let statement = try database.prepare("SELECT value FROM sync_state WHERE key = ?")
        try statement.bind([.text(key)])
        guard try statement.step() else { return nil }
        return statement.text(0)
    }

    public func setString(_ value: String, forKey key: String) throws {
        let statement = try database.prepare("""
        INSERT INTO sync_state(key, value) VALUES (?, ?)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        """)
        try statement.bind([.text(key), .text(value)])
        _ = try statement.step()
    }

    public var syncCursor: String? {
        get throws { try string(forKey: "mailboxCursor") }
    }

    /// Puts right what an earlier version filed wrongly: mail a service
    /// sent with none of its own labels was put in the inbox, when it is
    /// archived mail. Done once for a store; answers how many rows moved.
    @discardableResult
    public func refileUnlabelledOnce() throws -> Int {
        let key = "refiledUnlabelled"
        guard try string(forKey: key) == nil else { return 0 }
        try database.execute("""
        UPDATE thread_summary SET location = 'archived'
        WHERE location = 'inbox' AND NOT EXISTS (
            SELECT 1 FROM json_each(thread_summary.payload, '$.labels') AS label
            WHERE json_extract(label.value, '$.kind') = 'SYSTEM'
        )
        """)
        let moved = try database.prepare("SELECT changes()")
        let count = try moved.step() ? moved.int(0) : 0
        try setString("1", forKey: key)
        return count
    }

    public func setSyncCursor(_ cursor: String) throws {
        try setString(cursor, forKey: "mailboxCursor")
    }

    // MARK: - Helpers

    func write(_ snapshot: ThreadSnapshot) throws {
        let payload = String(decoding: try encoder.encode(snapshot.summary), as: UTF8.self)
        let seconds = snapshot.summary.lastMessageAt.date?.timeIntervalSince1970 ?? 0
        let statement = try database.prepare("""
        INSERT INTO thread_summary(id, payload, location, snoozed_until, last_message_at)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            payload = excluded.payload,
            location = excluded.location,
            snoozed_until = excluded.snoozed_until,
            last_message_at = excluded.last_message_at
        """)
        try statement.bind([
            .text(snapshot.summary.id),
            .text(payload),
            .text(snapshot.location.rawValue),
            snapshot.snoozedUntil.map { SQLiteValue.double($0.timeIntervalSince1970) } ?? .null,
            .double(seconds),
        ])
        _ = try statement.step()

        let rowidStatement = try database.prepare("SELECT rowid FROM thread_summary WHERE id = ?")
        let rowid = try self.rowid(for: snapshot.summary.id, statement: rowidStatement)
        let deleteFTS = try database.prepare("DELETE FROM thread_fts WHERE rowid = ?")
        try deleteFTS.bind([.int(Int(rowid))])
        _ = try deleteFTS.step()
        let bodyStatement = try database.prepare("SELECT body FROM thread_body WHERE thread_id = ?")
        let body = try existingBody(snapshot.summary.id, statement: bodyStatement)
        let insertFTS = try database.prepare("""
        INSERT INTO thread_fts(rowid, thread_id, subject, snippet, participants, body)
        VALUES (?, ?, ?, ?, ?, ?)
        """)
        try insertFTS.bind([
            .int(Int(rowid)),
            .text(snapshot.summary.id),
            .text(snapshot.summary.subject),
            .text(snapshot.summary.snippet),
            .text(participantsText(snapshot.summary.participants)),
            .text(body),
        ])
        _ = try insertFTS.step()
    }

    func rowid(for id: String, statement: SQLiteStatement) throws -> Int {
        try statement.bind([.text(id)])
        guard try statement.step() else {
            statement.reset()
            throw SQLiteError(code: 0, message: "missing thread summary \(id)")
        }
        let rowid = statement.int(0)
        statement.reset()
        return rowid
    }

    func existingBody(_ id: String, statement: SQLiteStatement) throws -> String {
        try statement.bind([.text(id)])
        let body = try statement.step() ? (statement.text(0) ?? "") : ""
        statement.reset()
        return body
    }

    func participantsText(_ participants: [Participant]) -> String {
        participants.map { participant in
            if let name = participant.name, !name.isEmpty {
                return "\(name) \(participant.email)"
            }
            return participant.email
        }.joined(separator: " ")
    }

    static func ftsQuery(_ raw: String) -> String? {
        let tokens = raw
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }
}

extension ThreadSummary {
    func replacing(unread: Bool? = nil, starred: Bool? = nil) -> ThreadSummary {
        ThreadSummary(
            id: id,
            subject: subject,
            snippet: snippet,
            participants: participants,
            lastMessageAt: lastMessageAt,
            unread: unread ?? self.unread,
            starred: starred ?? self.starred,
            labels: labels,
            messageCount: messageCount,
            hasAttachments: hasAttachments
        )
    }

    func adding(labels newLabels: [MailLabel]) -> ThreadSummary {
        let existingIds = Set(labels.map(\.id))
        return ThreadSummary(
            id: id,
            subject: subject,
            snippet: snippet,
            participants: participants,
            lastMessageAt: lastMessageAt,
            unread: unread,
            starred: starred,
            labels: labels + newLabels.filter { !existingIds.contains($0.id) },
            messageCount: messageCount,
            hasAttachments: hasAttachments
        )
    }

    func removingLabelIds(_ ids: [String]) -> ThreadSummary {
        let removed = Set(ids)
        return ThreadSummary(
            id: id,
            subject: subject,
            snippet: snippet,
            participants: participants,
            lastMessageAt: lastMessageAt,
            unread: unread,
            starred: starred,
            labels: labels.filter { !removed.contains($0.id) },
            messageCount: messageCount,
            hasAttachments: hasAttachments
        )
    }

    func rollingBack(
        labelIds: [String],
        original: [MailLabel],
        optimistic: [MailLabel]
    ) -> ThreadSummary {
        let touched = Set(labelIds)
        guard !touched.isEmpty else { return self }
        let optimisticById = Dictionary(optimistic.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let originalById = Dictionary(original.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var restored: [MailLabel] = []
        for label in labels {
            guard touched.contains(label.id),
                  label == optimisticById[label.id]
            else {
                restored.append(label)
                continue
            }
            if let originalLabel = originalById[label.id] {
                restored.append(originalLabel)
            }
        }

        // An optimistic remove left the label absent. Put the original label
        // back at its original position, and only when nothing else re-added
        // it in the meantime.
        let currentIds = Set(restored.map(\.id))
        for (index, originalLabel) in original.enumerated()
        where touched.contains(originalLabel.id) {
            guard !currentIds.contains(originalLabel.id),
                  optimisticById[originalLabel.id] == nil
            else { continue }
            restored.insert(originalLabel, at: min(index, restored.count))
        }

        return ThreadSummary(
            id: id,
            subject: subject,
            snippet: snippet,
            participants: participants,
            lastMessageAt: lastMessageAt,
            unread: unread,
            starred: starred,
            labels: restored,
            messageCount: messageCount,
            hasAttachments: hasAttachments
        )
    }
}
