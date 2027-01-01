import XCTest
@testable import MinusEmailIOS

/// A clock that only a wait moves, and the waits that moved it.
final class SteppedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_700_000_000)
    private var taken: [TimeInterval] = []

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return time
    }

    var waits: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return taken
    }

    func wait(_ seconds: TimeInterval) {
        lock.lock()
        time = time.addingTimeInterval(seconds)
        taken.append(seconds)
        lock.unlock()
    }

    func allowance() -> GmailAllowance {
        GmailAllowance(now: { self.now }, sleep: { self.wait($0) })
    }
}

final class GmailAllowanceTests: XCTestCase {
    func testReadsGoAtOnceWhileTheMinuteHasRoom() async {
        let clock = SteppedClock()
        let allowance = clock.allowance()

        for _ in 0..<100 {
            await allowance.take(GmailCost.threadHeaders, upTo: GmailReader.background.ceiling)
        }

        XCTAssertEqual(clock.waits, [])
        let inUse = await allowance.inUse
        XCTAssertEqual(inUse, 4_000)
    }

    func testAReadPastTheCeilingWaitsForTheOldestToBeAMinuteOld() async {
        let clock = SteppedClock()
        let allowance = clock.allowance()
        await allowance.take(3_000, upTo: 4_000)
        clock.wait(20)
        await allowance.take(1_000, upTo: 4_000)

        await allowance.take(40, upTo: 4_000)

        // The first 3,000 were spent twenty seconds ago.
        XCTAssertEqual(clock.waits, [20, 40])
        let inUse = await allowance.inUse
        XCTAssertEqual(inUse, 1_040)
    }

    func testAPersonMayGoWhereBackgroundReadingWaits() async {
        let clock = SteppedClock()
        let allowance = clock.allowance()
        await allowance.take(4_000, upTo: GmailReader.background.ceiling)

        await allowance.take(GmailCost.threadHeaders, upTo: GmailReader.person.ceiling)
        XCTAssertEqual(clock.waits, [])

        await allowance.take(GmailCost.threadHeaders, upTo: GmailReader.background.ceiling)
        XCTAssertEqual(clock.waits, [60])
    }

    func testWhatAPersonDidIsCountedAgainstBackgroundReading() async {
        let clock = SteppedClock()
        let allowance = clock.allowance()
        await allowance.note(GmailCost.wholeThread)
        await allowance.take(3_880, upTo: 4_000)
        XCTAssertEqual(clock.waits, [])

        await allowance.take(1, upTo: 4_000)
        XCTAssertEqual(clock.waits, [60])
    }

    func testMoreThanTheCeilingAtOnceGoesWhenTheMinuteIsEmpty() async {
        let clock = SteppedClock()
        let allowance = clock.allowance()
        await allowance.note(10)

        await allowance.take(5_000, upTo: 4_000)

        XCTAssertEqual(clock.waits, [60])
    }

    func testAnAccountHasOneCount() {
        XCTAssertTrue(GmailAllowance.of(account: "one@example.com") === GmailAllowance.of(account: "one@example.com"))
        XCTAssertFalse(GmailAllowance.of(account: "one@example.com") === GmailAllowance.of(account: "two@example.com"))
    }
}
