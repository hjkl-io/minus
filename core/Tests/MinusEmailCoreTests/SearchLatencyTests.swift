import XCTest
@testable import MinusEmailCore

/// The latency limits are requirements, not aims. These tests measure the
/// client core on a realistic full-mailbox cache size; the UI adds render time,
/// but a core that misses the budget cannot be rescued by the view layer.
final class SearchLatencyTests: XCTestCase {
    func testFullMailboxSearchUnder300ms() async throws {
        let store = try LocalStore.inMemory()
        let total = 20_000
        var summaries: [ThreadSummary] = []
        summaries.reserveCapacity(total)
        for index in 0..<total {
            summaries.append(
                Fixtures.summary(
                    id: "thread-\(index)",
                    subject: "MailMessage \(index) about topic\(index % 10)",
                    snippet: "Body text for message \(index) with project details",
                    participants: [Fixtures.participant(name: "Person \(index % 500)", email: "person\(index % 500)@example.com")],
                    lastMessageAt: Fixtures.date(Double(index))
                )
            )
        }
        try await store.upsert(summaries)

        let count = try await store.threadCount()
        XCTAssertEqual(count, total)

        _ = try await store.search("topic1")
        let clock = ContinuousClock()
        var samples: [Double] = []
        for index in 0..<30 {
            let start = clock.now
            let results = try await store.search("topic\(index % 10)")
            let elapsed = clock.now - start
            XCTAssertFalse(results.isEmpty)
            samples.append(milliseconds(elapsed))
        }

        let p95 = percentile(samples, 0.95)
        XCTAssertLessThan(p95, LatencyBudget.search.thresholdMilliseconds, "search p95 was \(p95)ms")
    }

    func testCachedThreadOpenUnder50ms() async throws {
        let store = try LocalStore.inMemory()
        try await store.upsert([Fixtures.summary(id: "thread-1")])
        let thread = Fixtures.thread(
            id: "thread-1",
            messages: (0..<12).map { index in
                Fixtures.message(
                    id: "message-\(index)",
                    threadId: "thread-1",
                    bodyText: String(repeating: "Long cached body line. ", count: 80)
                )
            }
        )
        try await store.cacheThread(thread)

        _ = try await store.cachedThread(id: "thread-1")
        let clock = ContinuousClock()
        var samples: [Double] = []
        for _ in 0..<50 {
            let start = clock.now
            let cached = try await store.cachedThread(id: "thread-1")
            samples.append(milliseconds(clock.now - start))
            XCTAssertEqual(cached?.messages.count, 12)
        }

        let p95 = percentile(samples, 0.95)
        XCTAssertLessThan(p95, LatencyBudget.threadOpen.thresholdMilliseconds, "thread open p95 was \(p95)ms")
    }

    func testBulkIndexStaysReasonable() async throws {
        let store = try LocalStore.inMemory()
        let summaries = (0..<5_000).map { index in
            Fixtures.summary(id: "thread-\(index)", subject: "Subject \(index)")
        }
        let clock = ContinuousClock()
        let start = clock.now
        try await store.upsert(summaries)
        let elapsed = milliseconds(clock.now - start)
        XCTAssertLessThan(elapsed, 10_000, "bulk index took \(elapsed)ms")
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
    }

    private func percentile(_ values: [Double], _ percentile: Double) -> Double {
        guard !values.isEmpty else { return .infinity }
        let sorted = values.sorted()
        let rank = Int((percentile * Double(sorted.count - 1)).rounded())
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }
}
