import Foundation

/// Drafts kept with the mail service, so a message begun on one device can
/// be finished on another. A server answers these through GraphQL; a device
/// that does its own mail work asks the mail service itself.
public protocol DraftSyncing: Sendable {
    /// The drafts the mail service holds, the newest first.
    func remoteDrafts() async throws -> [MailDraft]
    /// Writes a draft: a new one, or in place of the one `input.id` names.
    func saveRemoteDraft(_ input: SaveDraftInput) async throws -> SavedDraftRef
    /// Deletes a draft. One already gone is no error.
    func deleteRemoteDraft(id: String) async throws
}

extension GraphQLClient: DraftSyncing {
    public func remoteDrafts() async throws -> [MailDraft] {
        try await execute(DraftsQuery.self).drafts
    }

    public func saveRemoteDraft(_ input: SaveDraftInput) async throws -> SavedDraftRef {
        try await execute(SaveDraftMutation.self, variables: .init(input: input)).saveDraft
    }

    public func deleteRemoteDraft(id: String) async throws {
        _ = try await execute(DeleteDraftMutation.self, variables: .init(id: id))
    }
}

public enum DraftsQuery: GraphQLOperation {
    public typealias Variables = EmptyVariables

    public struct Response: Decodable, Sendable {
        public let drafts: [MailDraft]
    }

    public static let operationName = "Drafts"
    public static let document = """
    query Drafts {
      drafts {
        id
        messageId
        threadId
        inReplyToMessageId
        to
        cc
        bcc
        from
        subject
        bodyText
        hasAttachments
        updatedAt
      }
    }
    """
}

public enum SaveDraftMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let input: SaveDraftInput

        public init(input: SaveDraftInput) {
            self.input = input
        }
    }

    public struct Response: Decodable, Sendable {
        public let saveDraft: SavedDraftRef
    }

    public static let operationName = "SaveDraft"
    public static let document = """
    mutation SaveDraft($input: SaveDraftInput!) {
      saveDraft(input: $input) {
        id
        messageId
      }
    }
    """
}

public enum DeleteDraftMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let id: String

        public init(id: String) {
            self.id = id
        }
    }

    public struct Response: Decodable, Sendable {
        public let deleteDraft: Bool
    }

    public static let operationName = "DeleteDraft"
    public static let document = """
    mutation DeleteDraft($id: ID!) {
      deleteDraft(id: $id)
    }
    """
}
