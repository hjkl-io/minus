import Foundation

extension LocalStore {
    /// Keeps a message being written, in place of its earlier version.
    public func saveDraft(_ draft: SavedDraft) throws {
        let payload = String(decoding: try encoder.encode(draft), as: UTF8.self)
        let statement = try database.prepare("""
        INSERT INTO drafts(id, payload, updated_at)
        VALUES (?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            payload = excluded.payload,
            updated_at = excluded.updated_at
        """)
        try statement.bind([
            .text(draft.id),
            .text(payload),
            .double(draft.updatedAt.timeIntervalSince1970),
        ])
        _ = try statement.step()
    }

    public func draft(id: String) throws -> SavedDraft? {
        let statement = try database.prepare("SELECT payload FROM drafts WHERE id = ?")
        try statement.bind([.text(id)])
        guard try statement.step(), let payload = statement.text(0), let data = payload.data(using: .utf8) else {
            return nil
        }
        return try decoder.decode(SavedDraft.self, from: data)
    }

    /// Every draft, the one changed last first. A row this version cannot
    /// read is left out instead of hiding the others.
    public func drafts() throws -> [SavedDraft] {
        let statement = try database.prepare("SELECT payload FROM drafts ORDER BY updated_at DESC, id ASC")
        var saved: [SavedDraft] = []
        while try statement.step() {
            if let payload = statement.text(0), let data = payload.data(using: .utf8),
               let draft = try? decoder.decode(SavedDraft.self, from: data) {
                saved.append(draft)
            }
        }
        return saved
    }

    public func deleteDraft(id: String) throws {
        let statement = try database.prepare("DELETE FROM drafts WHERE id = ?")
        try statement.bind([.text(id)])
        _ = try statement.step()
    }

    /// Clears cached mailbox data while keeping the outbox and the drafts. A
    /// server that downgrades a delta to `resetRequired` needs a clean list
    /// snapshot, but the user's pending sends, scheduled mail and unfinished
    /// messages must survive.
    ///
    /// `keepingSnoozed` leaves the rows of snoozed threads, for a mailbox
    /// whose snoozes are kept nowhere but here.
    public func resetMailboxCache(keepingSnoozed: Bool = false) throws {
        for table in ["thread_body", "thread_fts", "thread_payload", "sync_state"] {
            try database.execute("DELETE FROM \(table)")
        }
        try database.execute(
            keepingSnoozed
                ? "DELETE FROM thread_summary WHERE snoozed_until IS NULL"
                : "DELETE FROM thread_summary"
        )
    }

    /// The snoozed threads whose time has come, the earliest first.
    public func dueSnoozes(now: Date = Date(), limit: Int = 100) throws -> [String] {
        let statement = try database.prepare("""
        SELECT id FROM thread_summary
        WHERE snoozed_until IS NOT NULL AND snoozed_until <= ? AND location != 'trashed'
        ORDER BY snoozed_until ASC
        LIMIT ?
        """)
        try statement.bind([.double(now.timeIntervalSince1970), .int(limit)])
        var ids: [String] = []
        while try statement.step() {
            if let id = statement.text(0) {
                ids.append(id)
            }
        }
        return ids
    }

    public func reset() throws {
        for table in ["thread_summary", "thread_body", "thread_fts", "thread_payload", "sync_state", "outbox", "drafts"] {
            try database.execute("DELETE FROM \(table)")
        }
    }
}
