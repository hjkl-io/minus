import Foundation

/// The words of a server's live feed of changes, which is GraphQL over a
/// WebSocket (`graphql-transport-ws`).
public enum ServerFeedWire {
    public static let subprotocol = "graphql-transport-ws"

    /// Where the feed is, given where the server answers GraphQL.
    public static func socketURL(graphQL: URL) -> URL? {
        guard var parts = URLComponents(url: graphQL.appendingPathComponent("ws"), resolvingAgainstBaseURL: false)
        else { return nil }
        switch parts.scheme {
        case "https": parts.scheme = "wss"
        case "http": parts.scheme = "ws"
        default: return nil
        }
        return parts.url
    }

    /// The first thing said: who is asking.
    public static func hello(token: String) -> String {
        text(["type": "connection_init", "payload": ["token": token]])
    }

    /// Asks to be told of every change to the account's list. Only that
    /// there was one is used: what changed is then read as it always is.
    public static let subscribe = text([
        "id": "list",
        "type": "subscribe",
        "payload": ["query": "subscription { listPatches { cursor } }"],
    ])

    public static let pong = text(["type": "pong"])

    /// What the server said.
    public enum Heard: Equatable, Sendable {
        /// It knows who is asking, and can be asked.
        case ready
        /// The list changed.
        case changed
        /// It asks whether anyone is there.
        case ping
        /// It will say no more on this connection.
        case ended
        case other
    }

    public static func heard(_ message: String) -> Heard {
        guard let object = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any],
              let type = object["type"] as? String
        else { return .other }
        switch type {
        case "connection_ack": return .ready
        case "next": return .changed
        case "ping": return .ping
        case "error", "complete": return .ended
        default: return .other
        }
    }

    /// How long to wait before connecting again, in seconds: longer after
    /// each failure in a row, and never more than a minute.
    public static func wait(afterFailures failures: Int) -> Int {
        min(60, 1 << min(max(failures, 1), 6))
    }

    private static func text(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// One connection to a server's feed. The app's is a WebSocket; a test's
/// is a script.
public protocol FeedSocket: Sendable {
    func send(_ text: String) async throws
    /// The next thing the server says. Throws when the connection is gone.
    func receive() async throws -> String
    func close()
}

/// Listens to a server for changes to an account's list for as long as it
/// is run, connecting again whenever the connection is lost.
///
/// A server tells of a change the moment it happens. Without this a device
/// learns of one from a silent notification, which the system delivers
/// when it sees fit, or by asking again.
public struct ServerFeed: Sendable {
    private let url: URL
    private let token: String
    private let connect: @Sendable (URL) -> FeedSocket
    private let pause: @Sendable (Int) async -> Void

    /// `pause` waits the given number of seconds.
    public init(
        url: URL,
        token: String,
        connect: @escaping @Sendable (URL) -> FeedSocket,
        pause: @escaping @Sendable (Int) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
        }
    ) {
        self.url = url
        self.token = token
        self.connect = connect
        self.pause = pause
    }

    /// Runs until the task is cancelled. `onLive` is told when the feed
    /// starts and stops being heard. `onChange` is told of each change, and
    /// once whenever the feed starts: what happened while it was not heard
    /// is not said again.
    public func run(
        onLive: @Sendable (Bool) async -> Void,
        onChange: @Sendable () async -> Void
    ) async {
        var failures = 0
        while !Task.isCancelled {
            let socket = connect(url)
            do {
                try await socket.send(ServerFeedWire.hello(token: token))
                while !Task.isCancelled {
                    switch ServerFeedWire.heard(try await socket.receive()) {
                    case .ready:
                        try await socket.send(ServerFeedWire.subscribe)
                        failures = 0
                        await onLive(true)
                        await onChange()
                    case .changed:
                        await onChange()
                    case .ping:
                        try await socket.send(ServerFeedWire.pong)
                    case .ended:
                        throw CancellationError()
                    case .other:
                        break
                    }
                }
            } catch {}
            socket.close()
            await onLive(false)
            guard !Task.isCancelled else { return }
            failures += 1
            await pause(ServerFeedWire.wait(afterFailures: failures))
        }
    }
}
