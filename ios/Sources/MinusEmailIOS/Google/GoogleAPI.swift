import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What came back from one request to Google.
public struct GoogleHTTPResponse: Sendable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

/// Makes one request. The app passes `URLSession`; tests pass a script.
public typealias GoogleHTTPSend = @Sendable (URLRequest) async throws -> GoogleHTTPResponse

/// Google refused a request, in its own words.
public struct GoogleAPIError: Error, Equatable, Sendable {
    public let status: Int
    public let message: String

    public init(status: Int, message: String) {
        self.status = status
        self.message = message
    }

    /// Google answers 403 for a token without the permission, and also for
    /// a quota or a disabled API; only the first means "ask the account again".
    public var lacksScope: Bool {
        status == 403 && message.lowercased().contains("insufficient")
    }
}

/// Reading Google's JSON, which is used as it comes: only a few fields of
/// each answer matter, and what is sent back keeps fields this app does not
/// know.
enum GoogleJSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func data(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    /// A text field, trimmed; nil when missing or empty.
    static func text(_ value: [String: Any]?, _ key: String) -> String? {
        guard let raw = value?[key] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func flag(_ value: [String: Any]?, _ key: String) -> Bool {
        (value?[key] as? Bool) ?? false
    }

    static func objects(_ value: [String: Any]?, _ key: String) -> [[String: Any]] {
        (value?[key] as? [[String: Any]]) ?? []
    }

    /// A value as part of a URL's path or query.
    static func encoded(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func form(_ fields: [(String, String)]) -> Data {
        Data(fields.map { "\(encoded($0.0))=\(encoded($0.1))" }.joined(separator: "&").utf8)
    }

    /// Why Google refused: the API's `error.message`, the sign-in service's
    /// `error_description` or `error`, or the body as text.
    static func errorMessage(_ body: Data) -> String {
        let object = object(body)
        if let error = object?["error"] as? [String: Any], let message = text(error, "message") {
            return message
        }
        if let description = text(object, "error_description") {
            return description
        }
        if let error = text(object, "error") {
            return error
        }
        return String(String(decoding: body, as: UTF8.self).prefix(200))
    }
}

/// Requests to Google's APIs on an account's behalf.
struct GoogleAPI: Sendable {
    let send: GoogleHTTPSend

    /// Sends one request and reads the answer as an object; an empty answer
    /// is an empty object.
    func call(
        _ method: String,
        _ url: String,
        token: String,
        body: [String: Any]? = nil
    ) async throws -> [String: Any] {
        guard let address = URL(string: url) else {
            throw GoogleAPIError(status: 0, message: "That is not an address.")
        }
        var request = URLRequest(url: address)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = GoogleJSON.data(body)
        }
        let response = try await send(request)
        guard (200..<300).contains(response.status) else {
            throw GoogleAPIError(status: response.status, message: GoogleJSON.errorMessage(response.body))
        }
        return GoogleJSON.object(response.body) ?? [:]
    }
}
