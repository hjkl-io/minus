import XCTest
@testable import MinusEmailIOS

/// Says what it is given to say, then is gone, and remembers what it heard.
private final class ScriptedSocket: FeedSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]
    private(set) var sent: [String] = []
    private(set) var closed = false

    init(_ lines: [String]) {
        self.lines = lines
    }

    func send(_ text: String) async throws {
        lock.withLock { sent.append(text) }
    }

    func receive() async throws -> String {
        try lock.withLock {
            guard !lines.isEmpty else { throw URLError(.networkConnectionLost) }
            return lines.removeFirst()
        }
    }

    func close() {
        lock.withLock { closed = true }
    }
}

private actor Heard {
    var changes = 0
    var live: [Bool] = []
    var waits: [Int] = []

    func change() { changes += 1 }
    func live(_ value: Bool) { live.append(value) }
    func wait(_ seconds: Int) { waits.append(seconds) }
}

final class ServerFeedTests: XCTestCase {
    func testTheFeedIsBesideTheGraphQLAddressOverASocket() {
        let secure = ServerFeedWire.socketURL(graphQL: URL(string: "https://sync.example.com/graphql")!)
        XCTAssertEqual(secure?.absoluteString, "wss://sync.example.com/graphql/ws")
        let plain = ServerFeedWire.socketURL(graphQL: URL(string: "http://127.0.0.1:8080/graphql")!)
        XCTAssertEqual(plain?.absoluteString, "ws://127.0.0.1:8080/graphql/ws")
    }

    func testWhatTheServerSaysIsUnderstood() {
        XCTAssertEqual(ServerFeedWire.heard(#"{"type":"connection_ack"}"#), .ready)
        XCTAssertEqual(ServerFeedWire.heard(#"{"type":"next","id":"list","payload":{}}"#), .changed)
        XCTAssertEqual(ServerFeedWire.heard(#"{"type":"ping"}"#), .ping)
        XCTAssertEqual(ServerFeedWire.heard(#"{"type":"complete","id":"list"}"#), .ended)
        XCTAssertEqual(ServerFeedWire.heard("not json"), .other)
    }

    func testTheWaitGrowsAndStopsAtAMinute() {
        XCTAssertEqual((1...7).map(ServerFeedWire.wait(afterFailures:)), [2, 4, 8, 16, 32, 60, 60])
    }

    /// Signs in, asks for the list's changes, answers a ping, and tells of
    /// the start and of each change. When the connection goes it says so,
    /// waits, and connects again.
    func testItListensAndConnectsAgain() async {
        let first = ScriptedSocket([
            #"{"type":"connection_ack"}"#,
            #"{"type":"ping"}"#,
            #"{"type":"next","id":"list","payload":{}}"#,
        ])
        let second = ScriptedSocket([#"{"type":"connection_ack"}"#])
        let sockets = [first, second]
        let made = Counter()
        let heard = Heard()
        let feed = ServerFeed(
            url: URL(string: "wss://sync.example.com/graphql/ws")!,
            token: "session-1",
            connect: { _ in sockets[min(made.next(), 1)] },
            pause: { seconds in
                await heard.wait(seconds)
                // Two connections are enough for the test.
                if await heard.waits.count == 2 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        )

        await feed.run(onLive: { await heard.live($0) }, onChange: { await heard.change() })

        XCTAssertEqual(first.sent.count, 3)
        XCTAssertTrue(first.sent[0].contains(#""token":"session-1""#))
        XCTAssertTrue(first.sent[1].contains("listPatches"))
        XCTAssertEqual(first.sent[2], ServerFeedWire.pong)
        XCTAssertTrue(first.closed)
        let changes = await heard.changes
        XCTAssertEqual(changes, 3)
        let live = await heard.live
        XCTAssertEqual(live, [true, false, true, false])
        // Each connection was heard, so each wait is the shortest.
        let waits = await heard.waits
        XCTAssertEqual(waits, [2, 2])
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = -1

    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}
