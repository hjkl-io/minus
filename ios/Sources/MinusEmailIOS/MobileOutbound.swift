import MinusEmailCore
import Foundation

/// The retract/send line that stays visible above the tab bar. It mirrors the
/// Mac banner: an honest countdown, a progress line, and one action while the
/// window is open.
public struct RetractBannerState: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        case pending
        case sending
        case sent
        case scheduled
        case cancelled
        case failed
    }

    public let record: OutboxRecord
    public let remaining: TimeInterval?

    public init(record: OutboxRecord, remaining: TimeInterval?) {
        self.record = record
        self.remaining = remaining
    }

    public var tone: Tone {
        switch record.state {
        case .pendingRetract: return .pending
        case .releasing: return .sending
        case .sent: return .sent
        case .scheduled: return .scheduled
        case .cancelled: return .cancelled
        case .failed: return .failed
        }
    }

    public var progress: Double {
        switch record.state {
        case .pendingRetract:
            let total = max(0.001, record.minusEmailRetractWindowSeconds)
            let remaining = max(0, self.remaining ?? 0)
            return min(1, max(0, 1 - remaining / total))
        case .releasing, .sent, .scheduled, .cancelled, .failed:
            return 1
        }
    }

    public var title: String {
        switch record.state {
        case .pendingRetract, .releasing, .sent:
            // One word for the whole of it. While it can still be taken
            // back, Undo is beside it; after that there is nothing to say.
            return "Sent"
        case .scheduled:
            if let date = record.scheduledAt ?? record.releaseAt {
                return "Scheduled · \(MobileFormatting.scheduleLabel(date))"
            }
            return "Scheduled"
        case .cancelled:
            return "Send cancelled — nothing was delivered"
        case .failed:
            return "Send failed — kept in Outbox"
        }
    }

    public var canRetract: Bool {
        record.state == .pendingRetract && (remaining ?? 0) > 0
    }

    /// Pending and in-flight rows stay on screen until they resolve; terminal
    /// rows may be dismissed by the person reading them.
    public var canDismiss: Bool {
        switch record.state {
        case .pendingRetract, .releasing: return false
        case .sent, .scheduled, .cancelled, .failed: return true
        }
    }

    /// A confirmation needs no answer, so it leaves by itself. A failure
    /// stays until it is dismissed.
    public var autoDismissAfter: TimeInterval? {
        switch record.state {
        case .sent, .scheduled, .cancelled: return 3
        case .pendingRetract, .releasing, .failed: return nil
        }
    }

    /// Whether there is anything to show. A message says "Sent" once, with
    /// Undo while it can be taken back. When that time is up the line
    /// goes, and the message leaving, and having left, bring nothing back.
    /// A failure is still shown.
    public var isShown: Bool {
        switch record.state {
        case .pendingRetract: return canRetract
        case .releasing, .sent: return false
        case .scheduled, .cancelled, .failed: return true
        }
    }

    public var actionTitle: String? {
        canRetract ? "Undo" : nil
    }

    public var failureNote: String? {
        record.state == .failed ? record.lastError : nil
    }
}

/// One row in the Scheduled view. It can come from the local outbox (this
/// device) or from the server queue (another device, or a restarted app), and
/// the view treats both the same so a schedule is never invisible.
public struct MobileQueueItem: Identifiable, Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        case local
        case server
    }

    public enum State: Equatable, Sendable {
        case holding
        case scheduled
        case sending
        case sent
        case cancelled
        case failed

        public var label: String {
            switch self {
            case .holding: return "Holding"
            case .scheduled: return "Scheduled"
            case .sending: return "Sending"
            case .sent: return "Sent"
            case .cancelled: return "Cancelled"
            case .failed: return "Needs attention"
            }
        }

        public var isOpen: Bool {
            switch self {
            case .holding, .scheduled, .sending, .failed: return true
            case .sent, .cancelled: return false
            }
        }
    }

    public let id: String
    public let origin: Origin
    public let subject: String
    public let recipients: String
    public let state: State
    public let fireAt: Date?
    public let failureNote: String?
    /// The local outbox row id, when this device owns the send.
    public let localOutboxId: String?
    /// The server queue row id, when the server has accepted the send.
    public let queueId: String?

    public init(
        id: String,
        origin: Origin,
        subject: String,
        recipients: String,
        state: State,
        fireAt: Date?,
        failureNote: String?,
        localOutboxId: String? = nil,
        queueId: String? = nil
    ) {
        self.id = id
        self.origin = origin
        self.subject = subject
        self.recipients = recipients
        self.state = state
        self.fireAt = fireAt
        self.failureNote = failureNote
        self.localOutboxId = localOutboxId
        self.queueId = queueId
    }

    public var canCancel: Bool {
        state == .scheduled || state == .holding
    }

    public var canRetract: Bool {
        state == .holding
    }

    public func dateLabel(
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String? {
        guard let fireAt else { return nil }
        let label = MobileFormatting.scheduleLabel(
            fireAt,
            now: now,
            calendar: calendar,
            locale: locale
        )
        return state == .failed ? "Was due \(label)" : label
    }
}

public enum MobileOutbound {
    /// Local rows first (this device owns their retract window), then server
    /// rows the local outbox has not seen yet, deduplicated by server id.
    public static func queueItems(
        local: [OutboxRecord],
        server: [OutboundQueueRow],
        now: Date = Date()
    ) -> [MobileQueueItem] {
        _ = now
        var seenServerIds = Set<String>()
        var items: [MobileQueueItem] = []

        for record in local.sorted(by: { $0.createdAt > $1.createdAt }) {
            if let serverId = record.serverId {
                seenServerIds.insert(serverId)
            }
            if let item = item(for: record) {
                items.append(item)
            }
        }

        for row in server where !seenServerIds.contains(row.id) {
            if let item = item(for: row) {
                items.append(item)
            }
        }

        return items.sorted { lhs, rhs in
            if lhs.state.isOpen != rhs.state.isOpen {
                return lhs.state.isOpen
            }
            switch (lhs.fireAt, rhs.fireAt) {
            case let (left?, right?):
                return left < right
            case (nil, .some):
                return false
            case (.some, nil):
                return true
            case (nil, nil):
                return lhs.subject.localizedCaseInsensitiveCompare(rhs.subject) == .orderedAscending
            }
        }
    }

    public static func item(for record: OutboxRecord) -> MobileQueueItem? {
        let state: MobileQueueItem.State
        switch record.state {
        case .pendingRetract: state = .holding
        case .releasing: state = .sending
        case .sent: state = .sent
        case .scheduled: state = .scheduled
        case .cancelled: state = .cancelled
        case .failed: state = .failed
        }
        return MobileQueueItem(
            id: record.serverId ?? "local:\(record.id)",
            origin: .local,
            subject: record.minusEmailSubject,
            recipients: record.minusEmailRecipientLine,
            state: state,
            fireAt: record.scheduledAt ?? record.retractDeadline,
            failureNote: record.lastError,
            localOutboxId: record.id,
            queueId: record.serverId
        )
    }

    public static func item(for row: OutboundQueueRow) -> MobileQueueItem? {
        let state: MobileQueueItem.State
        switch row.state {
        case .held: state = .holding
        case .queued: state = .sending
        case .scheduled: state = .scheduled
        case .sent: state = .sent
        case .cancelled: state = .cancelled
        case .failed: state = .failed
        }
        let fireAt = (row.scheduledAt ?? row.holdUntil ?? row.retractUntil)?.date
        return MobileQueueItem(
            id: row.id,
            origin: .server,
            subject: row.subject.isEmpty ? "(No subject)" : row.subject,
            recipients: row.to.joined(separator: ", "),
            state: state,
            fireAt: fireAt,
            failureNote: row.lastError,
            localOutboxId: nil,
            queueId: row.id
        )
    }

    /// The idempotency key for a cancellation or retract is derived from the
    /// queue row, so a double tap cannot stack two server decisions.
    public static func cancelKey(queueId: String) -> String {
        "cancel:\(queueId)"
    }

    public static func retractKey(queueId: String) -> String {
        "retract:\(queueId)"
    }
}
