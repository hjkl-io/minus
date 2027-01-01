import Foundation

extension LocalStore {
    // MARK: - Thread summaries

    /// `keepingSnoozes` is for a mailbox whose snoozes are the phone's own:
    /// what arrives says nothing about them, so a row keeps the one it has.
    ///
    /// `fromService` is for summaries a mail service sent: its labels say
    /// everything about where a thread is, so one without the inbox's label
    /// is archived, even when it has no label at all. Without it, a summary
    /// that carries no Gmail label (sample data) starts in the inbox and
    /// later leaves its row where it is.
    public func upsert(
        _ summaries: [ThreadSummary],
        keepingSnoozes: Bool = false,
        fromService: Bool = false
    ) throws {
        guard !summaries.isEmpty else { return }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let summarySQL = """
            INSERT INTO thread_summary(id, payload, location, snoozed_until, last_message_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                payload = excluded.payload,
                last_message_at = excluded.last_message_at,
                location = COALESCE(?, thread_summary.location),
                snoozed_until = CASE WHEN ? IS NULL
                    THEN thread_summary.snoozed_until
                    ELSE excluded.snoozed_until END
            """
            let summaryStatement = try database.prepare(summarySQL)
            let rowidStatement = try database.prepare("SELECT rowid FROM thread_summary WHERE id = ?")
            let deleteFTS = try database.prepare("DELETE FROM thread_fts WHERE rowid = ?")
            let bodyStatement = try database.prepare("SELECT body FROM thread_body WHERE thread_id = ?")
            let insertFTS = try database.prepare("""
            INSERT INTO thread_fts(rowid, thread_id, subject, snippet, participants, body)
            VALUES (?, ?, ?, ?, ?, ?)
            """)

            for summary in summaries {
                let payload = String(decoding: try encoder.encode(summary), as: UTF8.self)
                let seconds = summary.lastMessageAt.date?.timeIntervalSince1970 ?? 0
                // The labels file the thread; a summary without them, that
                // no mail service sent, starts in the inbox and later
                // leaves the row alone.
                let location = summary.serverLocation ?? (fromService ? .archived : nil)
                // The server owns snoozes: a summary it filed says whether
                // the thread is snoozed. One without labels says nothing.
                let filed = location.map { SQLiteValue.text($0.rawValue) } ?? .null
                let snoozed = summary.snoozedUntil?.date
                    .map { SQLiteValue.double($0.timeIntervalSince1970) } ?? .null
                try summaryStatement.bind([
                    .text(summary.id),
                    .text(payload),
                    .text((location ?? .inbox).rawValue),
                    snoozed,
                    .double(seconds),
                    filed,
                    keepingSnoozes ? .null : filed,
                ])
                _ = try summaryStatement.step()
                summaryStatement.reset()

                let rowid = try self.rowid(for: summary.id, statement: rowidStatement)
                let body = try existingBody(summary.id, statement: bodyStatement)
                try deleteFTS.bind([.int(Int(rowid))])
                _ = try deleteFTS.step()
                deleteFTS.reset()
                try insertFTS.bind([
                    .int(Int(rowid)),
                    .text(summary.id),
                    .text(summary.subject),
                    .text(summary.snippet),
                    .text(participantsText(summary.participants)),
                    .text(body),
                ])
                _ = try insertFTS.step()
                insertFTS.reset()
            }
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    public func deleteThreads(ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let rowidStatement = try database.prepare("SELECT rowid FROM thread_summary WHERE id = ?")
            let deleteSummary = try database.prepare("DELETE FROM thread_summary WHERE id = ?")
            let deleteFTS = try database.prepare("DELETE FROM thread_fts WHERE rowid = ?")
            let deleteBody = try database.prepare("DELETE FROM thread_body WHERE thread_id = ?")
            let deletePayload = try database.prepare("DELETE FROM thread_payload WHERE id = ?")
            for id in ids {
                if let rowid = try? self.rowid(for: id, statement: rowidStatement) {
                    try deleteFTS.bind([.int(Int(rowid))])
                    _ = try deleteFTS.step()
                    deleteFTS.reset()
                }
                for statement in [deleteSummary, deleteBody, deletePayload] {
                    try statement.bind([.text(id)])
                    _ = try statement.step()
                    statement.reset()
                }
            }
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    public func summaries(
        in location: ThreadLocation = .inbox,
        limit: Int = 100,
        now: Date = Date()
    ) throws -> [ThreadSummary] {
        let statement = try database.prepare("""
        SELECT payload FROM thread_summary
        WHERE location = ?
          AND (snoozed_until IS NULL OR snoozed_until <= ?)
        ORDER BY last_message_at DESC
        LIMIT ?
        """)
        try statement.bind([
            .text(location.rawValue),
            .double(now.timeIntervalSince1970),
            .int(limit),
        ])
        var results: [ThreadSummary] = []
        while try statement.step() {
            if let payload = statement.text(0), let data = payload.data(using: .utf8) {
                results.append(try decoder.decode(ThreadSummary.self, from: data))
            }
        }
        return results
    }

    /// The cached threads a list shows, newest first, each with where it is
    /// filed. Only the inbox hides snoozed threads; every other list shows
    /// what carries the label, in the inbox or out of it.
    public func snapshots(
        matching filter: ThreadListFilter,
        limit: Int = 100,
        now: Date = Date()
    ) throws -> [ThreadSnapshot] {
        let hasLabel = """
        EXISTS (
            SELECT 1 FROM json_each(thread_summary.payload, '$.labels') AS l
            WHERE %@
        )
        """
        let systemLabel = "json_extract(l.value, '$.kind') = 'SYSTEM' AND json_extract(l.value, '$.name') = ?"
        let condition: String
        var order = "last_message_at DESC"
        var bindings: [SQLiteValue] = []
        switch filter {
        case .inbox:
            condition = "location = 'inbox' AND (snoozed_until IS NULL OR snoozed_until <= ?)"
            bindings.append(.double(now.timeIntervalSince1970))
        case .starred:
            condition = "location != 'trashed' AND json_extract(payload, '$.starred') = 1"
        case .snoozed:
            condition = "location != 'trashed' AND snoozed_until > ?"
            order = "snoozed_until ASC"
            bindings.append(.double(now.timeIntervalSince1970))
        case .systemLabel(let name):
            condition = "location != 'trashed' AND "
                + hasLabel.replacingOccurrences(of: "%@", with: systemLabel)
            bindings.append(.text(name))
        case .label(let id):
            condition = "location != 'trashed' AND "
                + hasLabel.replacingOccurrences(of: "%@", with: "json_extract(l.value, '$.id') = ?")
            bindings.append(.text(id))
        case .allMail:
            condition = "location != 'trashed' AND NOT "
                + hasLabel.replacingOccurrences(of: "%@", with: systemLabel)
            bindings.append(.text("SPAM"))
        case .trash:
            condition = "location = 'trashed'"
        }
        bindings.append(.int(limit))

        let statement = try database.prepare("""
        SELECT payload, location, snoozed_until FROM thread_summary
        WHERE \(condition)
        ORDER BY \(order)
        LIMIT ?
        """)
        try statement.bind(bindings)
        var results: [ThreadSnapshot] = []
        while try statement.step() {
            guard let payload = statement.text(0),
                  let data = payload.data(using: .utf8),
                  let location = ThreadLocation(rawValue: statement.text(1) ?? "")
            else { continue }
            let snoozed = statement.int(2) == 0 && statement.text(2) == nil
                ? nil
                : Date(timeIntervalSince1970: statement.double(2))
            let summary = try decoder.decode(ThreadSummary.self, from: data)
            results.append(ThreadSnapshot(summary: summary, location: location, snoozedUntil: snoozed))
        }
        return results
    }

    public func snapshot(id: String) throws -> ThreadSnapshot? {
        let statement = try database.prepare("""
        SELECT payload, location, snoozed_until FROM thread_summary WHERE id = ?
        """)
        try statement.bind([.text(id)])
        guard try statement.step(),
              let payload = statement.text(0),
              let data = payload.data(using: .utf8),
              let location = ThreadLocation(rawValue: statement.text(1) ?? "")
        else { return nil }
        let snoozed = statement.int(2) == 0 && statement.text(2) == nil
            ? nil
            : Date(timeIntervalSince1970: statement.double(2))
        let summary = try decoder.decode(ThreadSummary.self, from: data)
        return ThreadSnapshot(summary: summary, location: location, snoozedUntil: snoozed)
    }

    public func threadCount() throws -> Int {
        let statement = try database.prepare("SELECT COUNT(*) FROM thread_summary")
        guard try statement.step() else { return 0 }
        return statement.int(0)
    }

    // MARK: - Search

    /// Client-side search over the cached mailbox (subject, snippet,
    /// participants, and any cached message bodies). Returns in FTS rank order.
    public func search(
        _ query: String,
        scope: SearchScope = .all,
        limit: Int = 50,
        now: Date = Date()
    ) throws -> [ThreadSummary] {
        guard let match = Self.ftsQuery(query) else { return [] }

        var filter = "AND s.location != 'trashed'"
        var bindings: [SQLiteValue] = [.text(match)]
        switch scope {
        case .inbox:
            filter = "AND s.location = 'inbox' AND (s.snoozed_until IS NULL OR s.snoozed_until <= ?)"
            bindings.append(.double(now.timeIntervalSince1970))
        case .all:
            break
        case .sent, .drafts, .scheduled:
            // These scopes are not held in the local cache; the caller should
            // query the server instead of returning misleading local results.
            return []
        }
        bindings.append(.int(limit))

        let statement = try database.prepare("""
        SELECT s.payload
        FROM thread_fts f
        JOIN thread_summary s ON s.rowid = f.rowid
        WHERE thread_fts MATCH ? \(filter)
        ORDER BY f.rank
        LIMIT ?
        """)
        try statement.bind(bindings)
        var results: [ThreadSummary] = []
        while try statement.step() {
            if let payload = statement.text(0), let data = payload.data(using: .utf8) {
                results.append(try decoder.decode(ThreadSummary.self, from: data))
            }
        }
        return results
    }

    // MARK: - Thread cache

    public func cacheThread(_ thread: MailThread, at date: Date = Date()) throws {
        let data = try encoder.encode(thread)
        let statement = try database.prepare("""
        INSERT INTO thread_payload(id, payload, cached_at) VALUES (?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET payload = excluded.payload, cached_at = excluded.cached_at
        """)
        try statement.bind([
            .text(thread.id),
            .text(String(decoding: data, as: UTF8.self)),
            .double(date.timeIntervalSince1970),
        ])
        _ = try statement.step()

        let body = thread.messages.map(\.readableText).joined(separator: "\n")
        let bodyStatement = try database.prepare("""
        INSERT INTO thread_body(thread_id, body) VALUES (?, ?)
        ON CONFLICT(thread_id) DO UPDATE SET body = excluded.body
        """)
        try bodyStatement.bind([.text(thread.id), .text(body)])
        _ = try bodyStatement.step()

        let rowidStatement = try database.prepare("SELECT rowid FROM thread_summary WHERE id = ?")
        if let rowid = try? self.rowid(for: thread.id, statement: rowidStatement) {
            let update = try database.prepare("UPDATE thread_fts SET body = ? WHERE rowid = ?")
            try update.bind([.text(body), .int(Int(rowid))])
            _ = try update.step()
        }
    }

    public func cachedThread(id: String) throws -> MailThread? {
        let statement = try database.prepare("SELECT payload FROM thread_payload WHERE id = ?")
        try statement.bind([.text(id)])
        guard try statement.step(),
              let payload = statement.text(0),
              let data = payload.data(using: .utf8)
        else { return nil }
        return try decoder.decode(MailThread.self, from: data)
    }
}
