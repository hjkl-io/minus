import MinusEmailCore
import Foundation

/// The client half of the APNs contract. A server sends
/// the payload described in `docs/ios-push-contract.md`; the app only acts on
/// events it understands and always falls back to a plain refresh.
public struct MinusEmailPushPayload: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// A specific thread changed; open or refresh it.
        case thread(String)
        /// The mailbox list changed; run a delta sync.
        case mailbox
        /// The outbound queue changed; refresh scheduled/retract state.
        case outbox(queueId: String?)
    }

    public let event: Event

    public init(event: Event) {
        self.event = event
    }
}

public enum MobilePush {
    public static let envelopeKey = "minus"
    public static let eventKey = "event"
    public static let threadKey = "threadId"
    public static let queueKey = "queueId"
    public static let threadEvent = "thread"
    public static let mailboxEvent = "mailbox"
    public static let outboxEvent = "outbox"

    /// Returns nil for a payload the client does not understand. Unknown
    /// events are not errors: dropping them is safer than guessing.
    public static func parse(userInfo: [String: Any]) -> MinusEmailPushPayload? {
        guard let envelope = userInfo[envelopeKey] as? [String: Any],
              let name = envelope[eventKey] as? String
        else { return nil }

        switch name {
        case threadEvent:
            guard let threadId = (envelope[threadKey] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !threadId.isEmpty
            else { return nil }
            return MinusEmailPushPayload(event: .thread(threadId))
        case mailboxEvent:
            return MinusEmailPushPayload(event: .mailbox)
        case outboxEvent:
            let queueId = (envelope[queueKey] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return MinusEmailPushPayload(
                event: .outbox(queueId: (queueId?.isEmpty ?? true) ? nil : queueId)
            )
        default:
            return nil
        }
    }

    /// Reads a notification from either contract: the app's own envelope, or
    /// the server's new-mail payload. A new-mail alert names its thread; a
    /// silent push only says the mailbox changed.
    public static func event(userInfo: [String: Any]) -> MinusEmailPushPayload? {
        if let own = parse(userInfo: userInfo) {
            return own
        }
        guard let server = PushPayload(remoteNotification: userInfo) else { return nil }
        if server.kind == .alert, let threadId = server.threadId {
            return MinusEmailPushPayload(event: .thread(threadId))
        }
        return MinusEmailPushPayload(event: .mailbox)
    }

    /// A notification that arrives while the app is open refreshes the list.
    /// Only a tap may move the reader to another thread.
    public static func withoutNavigation(_ payload: MinusEmailPushPayload) -> MinusEmailPushPayload {
        if case .thread = payload.event {
            return MinusEmailPushPayload(event: .mailbox)
        }
        return payload
    }

    /// Debug builds get sandbox device tokens; TestFlight and App Store
    /// builds get production ones.
    public static var environment: PushEnvironment {
        #if DEBUG
        return .sandbox
        #else
        return .production
        #endif
    }

    /// APNs device tokens arrive as raw bytes; the server stores the hex form.
    public static func deviceTokenHex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// The notification payload shape, so a notification action can deep-link
    /// without extra state and the tests can round-trip the contract.
    public static func userInfo(forEvent event: MinusEmailPushPayload.Event) -> [String: Any] {
        var envelope: [String: Any] = [:]
        switch event {
        case .thread(let id):
            envelope[eventKey] = threadEvent
            envelope[threadKey] = id
        case .mailbox:
            envelope[eventKey] = mailboxEvent
        case .outbox(let queueId):
            envelope[eventKey] = outboxEvent
            if let queueId {
                envelope[queueKey] = queueId
            }
        }
        return [envelopeKey: envelope]
    }
}
