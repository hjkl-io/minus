import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class CombinedInboxTests: XCTestCase {
    private func thread(_ id: String, at seconds: TimeInterval) -> ThreadSummary {
        MobileFixtures.summary(
            id: id,
            lastMessageAt: GraphQLDateTime(Date(timeIntervalSince1970: 1_800_000_000 + seconds))
        )
    }

    func testTheInboxesAreOneListNewestFirst() {
        let combined = CombinedInbox([
            (account: "work", threads: [thread("w2", at: 40), thread("w1", at: 10)]),
            (account: "home", threads: [thread("h2", at: 30), thread("h1", at: 20)]),
        ])
        XCTAssertEqual(combined.threads.map(\.id), ["w2", "h2", "h1", "w1"])
        XCTAssertEqual(combined.owners["w1"], "work")
        XCTAssertEqual(combined.owners["h2"], "home")
    }

    func testThreadsOfTheSameMomentKeepTheirOrder() {
        let combined = CombinedInbox([
            (account: "work", threads: [thread("a", at: 5), thread("b", at: 5)]),
            (account: "home", threads: [thread("c", at: 5)]),
        ])
        XCTAssertEqual(combined.threads.map(\.id), ["a", "b", "c"])
    }

    func testAThreadTwoAccountsHaveIsListedOnce() {
        let combined = CombinedInbox([
            (account: "work", threads: [thread("same", at: 5)]),
            (account: "home", threads: [thread("same", at: 9), thread("other", at: 1)]),
        ])
        XCTAssertEqual(combined.threads.map(\.id), ["same", "other"])
        XCTAssertEqual(combined.owners["same"], "work")
    }

    func testIdsAreSortedIntoTheirAccounts() {
        let combined = CombinedInbox([
            (account: "work", threads: [thread("w1", at: 1), thread("w2", at: 2)]),
            (account: "home", threads: [thread("h1", at: 3)]),
        ])
        let groups = combined.byAccount(["h1", "w2", "gone", "w1"])
        XCTAssertEqual(groups.map(\.account), ["home", "work"])
        XCTAssertEqual(groups.map(\.ids), [["h1"], ["w2", "w1"]])
    }

    func testNoAccountsIsAnEmptyList() {
        XCTAssertEqual(CombinedInbox([]), .empty)
    }
}
