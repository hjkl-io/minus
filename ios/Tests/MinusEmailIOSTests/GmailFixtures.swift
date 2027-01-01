import MinusEmailCore
import Foundation
@testable import MinusEmailIOS
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Gmail's answers, built the way Gmail sends them.
enum GmailFixtures {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Content as Gmail encodes it.
    static func encoded(_ text: String, as encoding: String.Encoding = .utf8) -> String {
        (text.data(using: encoding) ?? Data())
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func headers(_ pairs: [(String, String)]) -> [[String: Any]] {
        pairs.map { pair -> [String: Any] in
            ["name": pair.0, "value": pair.1]
        }
    }

    static func part(
        _ id: String,
        _ type: String,
        filename: String = "",
        headers pairs: [(String, String)] = [],
        data: String? = nil,
        attachmentID: String? = nil,
        size: Int = 0,
        parts: [[String: Any]] = []
    ) -> [String: Any] {
        var body: [String: Any] = ["size": size]
        if let data {
            body["data"] = data
        }
        if let attachmentID {
            body["attachmentId"] = attachmentID
        }
        var part: [String: Any] = [
            "partId": id,
            "mimeType": type,
            "filename": filename,
            "body": body,
        ]
        part["headers"] = headers(pairs)
        if !parts.isEmpty {
            part["parts"] = parts
        }
        return part
    }

    static func message(
        _ id: String,
        thread: String,
        labels: [String],
        millis: Int,
        snippet: String = "",
        payload: [String: Any]
    ) -> [String: Any] {
        [
            "id": id,
            "threadId": thread,
            "labelIds": labels,
            "internalDate": String(millis),
            "snippet": snippet,
            "payload": payload,
        ]
    }

    /// A message with a text and an HTML body, a logo the HTML shows in
    /// place, and a PDF beside them.
    static func richMessage(_ id: String = "m1", thread: String = "t1") -> [String: Any] {
        let html = "<p>Hello <img src=\"cid:logo@mail\"></p>"
        let bodies = part("0", "multipart/alternative", parts: [
            part("0.0", "text/plain", headers: [("Content-Type", "text/plain; charset=\"UTF-8\"")], data: encoded("Hello"), size: 5),
            part("0.1", "text/html", headers: [("Content-Type", "text/html; charset=UTF-8")], data: encoded(html), size: html.utf8.count),
        ])
        let logo = part(
            "1",
            "image/png",
            filename: "logo.png",
            headers: [("Content-ID", "<LOGO@mail>"), ("Content-Disposition", "inline; filename=\"logo.png\"")],
            attachmentID: "att-logo",
            size: 900
        )
        let file = part(
            "2",
            "application/pdf",
            filename: "Report.pdf",
            headers: [("Content-Disposition", "attachment; filename=\"Report.pdf\"")],
            attachmentID: "att-report",
            size: 4_096
        )
        let top = part(
            "",
            "multipart/mixed",
            headers: [
                ("From", "\"Lovelace, Ada\" <ada@example.com>"),
                ("To", "me@example.com, Bob <bob@example.com>"),
                ("Cc", "carol@example.com"),
                ("Subject", "Quarterly report"),
            ],
            parts: [bodies, logo, file]
        )
        return message(
            id,
            thread: thread,
            labels: ["INBOX", "UNREAD", "Label_7"],
            millis: 1_800_000_000_000,
            snippet: "Here&#39;s the report &amp; more",
            payload: top
        )
    }

    /// A plain reply, later than `richMessage`.
    static func reply(_ id: String = "m2", thread: String = "t1") -> [String: Any] {
        let top = part(
            "",
            "text/plain",
            headers: [
                ("From", "me@example.com"),
                ("To", "ada@example.com"),
                ("Subject", "Re: Quarterly report"),
            ],
            data: encoded("Thanks"),
            size: 6
        )
        return message(id, thread: thread, labels: ["SENT", "STARRED"], millis: 1_800_000_060_000, snippet: "Thanks", payload: top)
    }

    /// A thread in the short form a list is read in: headers, no parts.
    static func listed(
        _ id: String,
        labels: [String] = ["INBOX"],
        subject: String = "Hello",
        from: String = "Ada <ada@example.com>",
        kind: String = "text/plain"
    ) -> [String: Any] {
        let top: [String: Any] = [
            "mimeType": kind,
            "headers": headers([("From", from), ("Subject", subject)]),
        ]
        let only = message("\(id)-m", thread: id, labels: labels, millis: 1_800_000_000_000, snippet: "Hi", payload: top)
        return ["id": id, "messages": [only]]
    }

    static func labelList() -> [String: Any] {
        let user: [String: Any] = [
            "id": "Label_7",
            "name": "Clients/Acme",
            "type": "user",
            "color": ["backgroundColor": "#16a765", "textColor": "#ffffff"] as [String: Any],
        ]
        let labels: [[String: Any]] = [
            ["id": "INBOX", "name": "INBOX", "type": "system"],
            ["id": "UNREAD", "name": "UNREAD", "type": "system"],
            ["id": "SENT", "name": "SENT", "type": "system"],
            ["id": "STARRED", "name": "STARRED", "type": "system"],
            user,
        ]
        return ["labels": labels]
    }

    static func notFound() -> GoogleHTTPResponse {
        let error: [String: Any] = ["code": 404, "message": "Requested entity was not found."]
        return ScriptedGoogle.json(["error": error], status: 404)
    }

    /// A Google sign-in that is good for another hour, so nothing asks
    /// Google for a new token unless `expired` says otherwise.
    static func tokens(
        expired: Bool = false,
        send: @escaping GoogleHTTPSend = { _ in GoogleHTTPResponse(status: 500, body: Data()) }
    ) async throws -> GoogleTokenSource {
        let source = GoogleTokenSource(
            client: GoogleClient(clientID: "1234-abc.apps.googleusercontent.com")!,
            secrets: InMemorySecretStore(),
            secretName: "google",
            send: send,
            now: { now }
        )
        try await source.save(
            GoogleGrant(
                refreshToken: "refresh-1",
                accessToken: "access-1",
                expiresAt: now.addingTimeInterval(expired ? -10 : 3_600),
                scopes: GoogleScope.phone,
                email: "me@example.com"
            )
        )
        return source
    }
}

/// Answers each request by what it asks for, in any order, and remembers
/// what was asked. Requests to Gmail are known by their path after
/// `users/me`; any other by its whole address.
final class RoutedGoogle: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    private var sent: [String] = []
    private let route: (String, String) -> GoogleHTTPResponse

    init(_ route: @escaping (String, String) -> GoogleHTTPResponse) {
        self.route = route
    }

    var send: GoogleHTTPSend {
        { [self] request in handle(request) }
    }

    private func handle(_ request: URLRequest) -> GoogleHTTPResponse {
        let method = request.httpMethod ?? "GET"
        let address = request.url?.absoluteString ?? ""
        let path = address.hasPrefix(GmailAPI.base)
            ? String(address.dropFirst(GmailAPI.base.count))
            : address
        lock.lock()
        asked.append("\(method) \(path)")
        sent.append(ScriptedGoogle.body(request))
        lock.unlock()
        return route(method, path)
    }

    /// What a request would be answered with, without it counting as asked.
    func answer(_ method: String, _ path: String) -> GoogleHTTPResponse {
        route(method, path)
    }

    /// Every request so far, as `GET /threads?…`.
    var requests: [String] {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }

    /// What was sent with the request that matches, if one did.
    func body(of request: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let index = asked.firstIndex(of: request) else { return nil }
        return sent[index]
    }
}
