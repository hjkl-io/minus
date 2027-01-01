import Foundation

extension LocalStore {
    public func saveOutbox(_ record: OutboxRecord) throws {
        let payload = String(decoding: try encoder.encode(record), as: UTF8.self)
        let statement = try database.prepare("""
        INSERT INTO outbox(id, payload, state, release_at, created_at, idempotency_key)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            payload = excluded.payload,
            state = excluded.state,
            release_at = excluded.release_at
        """)
        try statement.bind([
            .text(record.id),
            .text(payload),
            .text(record.state.rawValue),
            record.releaseAt.map { SQLiteValue.double($0.timeIntervalSince1970) } ?? .null,
            .double(record.createdAt.timeIntervalSince1970),
            .text(record.idempotencyKey),
        ])
        _ = try statement.step()
    }

    public func outbox(id: String) throws -> OutboxRecord? {
        let statement = try database.prepare("SELECT payload FROM outbox WHERE id = ?")
        try statement.bind([.text(id)])
        guard try statement.step(), let payload = statement.text(0), let data = payload.data(using: .utf8) else {
            return nil
        }
        return try decoder.decode(OutboxRecord.self, from: data)
    }

    /// Compare-and-set for outbox state transitions. The read, check, and
    /// write run in one actor-isolated call with no suspension, so a retract
    /// and a release cannot both claim the same `pendingRetract` row.
    @discardableResult
    public func transitionOutbox(
        id: String,
        from states: [OutboxRecord.State],
        to state: OutboxRecord.State,
        update: (inout OutboxRecord) -> Void = { _ in }
    ) throws -> OutboxRecord? {
        guard let current = try outbox(id: id) else { return nil }
        guard states.contains(current.state) else { return nil }
        var next = current
        update(&next)
        next.state = state
        try saveOutbox(next)
        return next
    }

    public func outbox() throws -> [OutboxRecord] {
        let statement = try database.prepare("SELECT payload FROM outbox ORDER BY created_at ASC")
        var records: [OutboxRecord] = []
        while try statement.step() {
            if let payload = statement.text(0), let data = payload.data(using: .utf8) {
                records.append(try decoder.decode(OutboxRecord.self, from: data))
            }
        }
        return records
    }

    public func deleteOutbox(id: String) throws {
        let statement = try database.prepare("DELETE FROM outbox WHERE id = ?")
        try statement.bind([.text(id)])
        _ = try statement.step()
    }
}
