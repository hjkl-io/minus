import Foundation

extension GraphQLClient {
    /// Erases the signed-in account from the server: its mail, its keys and
    /// its sign-ins, and the server gives its permission back to Google.
    /// The session that asked is gone with it.
    public func deleteAccount() async throws {
        _ = try await execute(DeleteAccountMutation.self)
    }
}

/// The owner of an account asks the server to forget it.
public enum DeleteAccountMutation: GraphQLOperation {
    public typealias Variables = EmptyVariables

    public struct Response: Decodable, Sendable {
        public let deleteAccount: Bool
    }

    public static let operationName = "DeleteAccount"
    public static let document = """
    mutation DeleteAccount {
      deleteAccount
    }
    """
}
