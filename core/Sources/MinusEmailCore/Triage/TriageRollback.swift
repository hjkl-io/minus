import Foundation

/// One optimistic triage change plus the fields it touched. Rollback only
/// reverses those fields, and only when the cache still holds the optimistic
/// value, so a concurrent triage action is never clobbered by a failure in a
/// different action.
public struct TriageRollback: Sendable, Equatable {
    public struct Fields: OptionSet, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let location = Fields(rawValue: 1 << 0)
        public static let snoozedUntil = Fields(rawValue: 1 << 1)
        public static let unread = Fields(rawValue: 1 << 2)
        public static let starred = Fields(rawValue: 1 << 3)
        public static let labels = Fields(rawValue: 1 << 4)
    }

    public let threadId: String
    public let original: ThreadSnapshot
    public let optimistic: ThreadSnapshot
    public let fields: Fields
    public let labelIds: [String]

    public init(
        threadId: String,
        original: ThreadSnapshot,
        optimistic: ThreadSnapshot,
        fields: Fields,
        labelIds: [String] = []
    ) {
        self.threadId = threadId
        self.original = original
        self.optimistic = optimistic
        self.fields = fields
        self.labelIds = labelIds
    }
}

/// Raised when the server rejects triage and the local rollback also fails.
/// Both failures stay visible instead of the rollback error disappearing.
public struct TriageRollbackFailure: Error, Equatable, Sendable, CustomStringConvertible {
    public let serverError: String
    public let rollbackError: String

    public init(serverError: String, rollbackError: String) {
        self.serverError = serverError
        self.rollbackError = rollbackError
    }

    public var description: String {
        "Triage failed (\(serverError)) and the local rollback failed (\(rollbackError))."
    }
}
