import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum GraphQLClientError: Error, Equatable, Sendable {
    case transport(String)
    case httpStatus(Int)
    case graphQL(messages: [String])
    case decoding(String)
}

public struct EmptyVariables: Encodable, Sendable {
    public init() {}
}

public protocol GraphQLOperation: Sendable {
    associatedtype Variables: Encodable & Sendable
    associatedtype Response: Decodable & Sendable
    static var operationName: String { get }
    static var document: String { get }
}

public struct GraphQLTransportRequest: Sendable {
    public let operationName: String
    public let query: String
    /// JSON-encoded variables object.
    public let variables: Data

    public init(operationName: String, query: String, variables: Data) {
        self.operationName = operationName
        self.query = query
        self.variables = variables
    }
}

public protocol GraphQLTransport: Sendable {
    func send(_ request: GraphQLTransportRequest) async throws -> Data
}

public struct HTTPGraphQLTransport: GraphQLTransport {
    public let endpoint: URL
    public let tokenProvider: @Sendable () async -> String?
    public let timeout: TimeInterval
    private let session: URLSession

    public init(
        endpoint: URL,
        tokenProvider: @escaping @Sendable () async -> String?,
        timeout: TimeInterval = 15,
        session: URLSession = .shared
    ) {
        self.endpoint = endpoint
        self.tokenProvider = tokenProvider
        self.timeout = timeout
        self.session = session
    }

    public init(endpoint: URL, token: String?, timeout: TimeInterval = 15) {
        self.init(
            endpoint: endpoint,
            tokenProvider: { token },
            timeout: timeout
        )
    }

    public func send(_ request: GraphQLTransportRequest) async throws -> Data {
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeout
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = await tokenProvider() {
            urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let variables = try JSONSerialization.jsonObject(with: request.variables)
        let body: [String: Any] = [
            "operationName": request.operationName,
            "query": request.query,
            "variables": variables,
        ]
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw GraphQLClientError.transport("response was not HTTP")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw GraphQLClientError.httpStatus(http.statusCode)
            }
            return data
        } catch let error as GraphQLClientError {
            throw error
        } catch {
            throw GraphQLClientError.transport(error.localizedDescription)
        }
    }
}

public struct GraphQLClient: Sendable {
    private let transport: GraphQLTransport

    public init(transport: GraphQLTransport) {
        self.transport = transport
    }

    public init(endpoint: URL, token: String?) {
        self.init(transport: HTTPGraphQLTransport(endpoint: endpoint, token: token))
    }

    public func execute<Operation: GraphQLOperation>(
        _ operation: Operation.Type,
        variables: Operation.Variables
    ) async throws -> Operation.Response {
        let variablesData: Data
        do {
            variablesData = try JSONEncoder().encode(variables)
        } catch {
            throw GraphQLClientError.decoding("could not encode variables: \(error)")
        }

        let request = GraphQLTransportRequest(
            operationName: operation.operationName,
            query: operation.document,
            variables: variablesData
        )
        let data = try await transport.send(request)

        let envelope: Envelope<Operation.Response>
        do {
            envelope = try JSONDecoder().decode(Envelope<Operation.Response>.self, from: data)
        } catch {
            throw GraphQLClientError.decoding(String(describing: error))
        }

        if let errors = envelope.errors, !errors.isEmpty {
            throw GraphQLClientError.graphQL(messages: errors.map(\.message))
        }
        guard let payload = envelope.data else {
            throw GraphQLClientError.decoding("response contained neither data nor errors")
        }
        return payload
    }

    public func execute<Operation: GraphQLOperation>(
        _ operation: Operation.Type
    ) async throws -> Operation.Response where Operation.Variables == EmptyVariables {
        try await execute(operation, variables: EmptyVariables())
    }
}

private struct Envelope<Payload: Decodable>: Decodable {
    let data: Payload?
    let errors: [ServerError]?
}

private struct ServerError: Decodable {
    let message: String
}
