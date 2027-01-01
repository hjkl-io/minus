import Foundation

/// The two push kinds a server sends. A silent push carries the new sync
/// cursor; a visible alert also carries the thread and message identifiers so
/// a tap can open the referenced thread.
public enum PushPayloadKind: String, Codable, Sendable {
    case alert
    case silent
}

/// Decoded APNs payload. The server adds `cursor`, `accountId`, and `eventAt`
/// to both kinds; alerts add `threadId` and `messageId`.
public struct PushPayload: Equatable, Sendable {
    public let kind: PushPayloadKind
    public let cursor: String?
    public let accountId: String?
    public let eventAt: Date?
    public let threadId: String?
    public let messageId: String?

    public init(
        kind: PushPayloadKind,
        cursor: String? = nil,
        accountId: String? = nil,
        eventAt: Date? = nil,
        threadId: String? = nil,
        messageId: String? = nil
    ) {
        self.kind = kind
        self.cursor = cursor
        self.accountId = accountId
        self.eventAt = eventAt
        self.threadId = threadId
        self.messageId = messageId
    }

    /// AppKit hands the silent-push dictionary over as `[String: Any]`; bridge
    /// it without forcing the caller to rewrite the dictionary.
    public init?(remoteNotification userInfo: [String: Any]) {
        var bridged: [AnyHashable: Any] = [:]
        for (key, value) in userInfo {
            bridged[key] = value
        }
        self.init(userInfo: bridged)
    }

    /// Decodes the APNs `userInfo` dictionary. Unknown payloads return nil so
    /// the app ignores pushes it does not understand instead of crashing.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let aps = Self.dictionary(userInfo["aps"]) else { return nil }

        let kind: PushPayloadKind
        if aps["alert"] != nil {
            kind = .alert
        } else if Self.intValue(aps["content-available"]) == 1 {
            kind = .silent
        } else {
            return nil
        }

        self.init(
            kind: kind,
            cursor: Self.string(userInfo["cursor"]),
            accountId: Self.string(userInfo["accountId"]),
            eventAt: Self.string(userInfo["eventAt"]).flatMap(GraphQLDateTime.parse),
            threadId: Self.string(userInfo["threadId"]),
            messageId: Self.string(userInfo["messageId"])
        )
    }

    /// Milliseconds from the server's Gmail delivery event to the moment the
    /// notification was visible. Negative values from clock skew clamp to 0 so
    /// a skewed result cannot hide a real miss.
    public func deliveryMilliseconds(deliveredAt: Date) -> Double? {
        guard let eventAt else { return nil }
        return max(0, deliveredAt.timeIntervalSince(eventAt) * 1_000)
    }

    /// The server sends its *new* cursor in the push payload. It is a
    /// watermark, not the cursor to pass to `mailboxDelta`: fetching from the
    /// pushed cursor would skip mail this device has not seen. Fetch unless the
    /// local cursor already matches the watermark.
    public func shouldFetchMailbox(localCursor: String?) -> Bool {
        guard let cursor else { return true }
        return cursor != localCursor
    }

    private static func dictionary(_ value: Any?) -> [AnyHashable: Any]? {
        if let value = value as? [AnyHashable: Any] { return value }
        if let value = value as? [String: Any] { return value }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }
}

/// A registered APNs device token plus the build and account it belongs to.
/// Persisting it lets a relaunch re-register without waiting for the system
/// callback, and lets sign out unregister the right token.
public struct PushDeviceRegistration: Codable, Equatable, Sendable {
    public let token: String
    public let platform: DevicePlatform
    public let environment: PushEnvironment
    public let bundleId: String
    public let accountId: String?

    public init(
        token: String,
        platform: DevicePlatform,
        environment: PushEnvironment,
        bundleId: String,
        accountId: String?
    ) {
        self.token = token
        self.platform = platform
        self.environment = environment
        self.bundleId = bundleId
        self.accountId = accountId
    }
}

public enum PushToken {
    /// APNs hands the app raw bytes; the server expects the lowercase hex
    /// string that every APNs client library uses.
    public static func hexString(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
