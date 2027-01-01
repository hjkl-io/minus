import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileThreadOutlineTests: XCTestCase {
    private typealias Row = MobileThreadOutline.Row

    private func messages(_ unread: [Bool]) -> [MailMessage] {
        unread.enumerated().map { index, isUnread in
            MobileFixtures.message(id: "m\(index)", offset: TimeInterval(index * 60), unread: isUnread)
        }
    }

    func testAShortThreadIsListedWhole() {
        let rows = MobileThreadOutline.rows(count: 5, tailStart: nil, expanded: false, newestFirst: false)
        XCTAssertEqual(rows, (0..<5).map { Row.message($0) })
        XCTAssertEqual(
            MobileThreadOutline.rows(count: 0, tailStart: nil, expanded: false, newestFirst: false),
            []
        )
    }

    func testALongReadThreadKeepsItsFirstTwoAndItsLastTwo() {
        let rows = MobileThreadOutline.rows(count: 12, tailStart: nil, expanded: false, newestFirst: false)
        XCTAssertEqual(rows, [.message(0), .message(1), .hidden(8), .message(10), .message(11)])
        let six = MobileThreadOutline.rows(count: 6, tailStart: nil, expanded: false, newestFirst: false)
        XCTAssertEqual(six, [.message(0), .message(1), .hidden(2), .message(4), .message(5)])
    }

    func testOnlyTheEndOpensByItself() {
        // All read: the last message alone.
        XCTAssertEqual(
            (0..<4).map { MobileThreadOutline.opensByDefault($0, count: 4, tailStart: nil) },
            [false, false, false, true]
        )
        // Unread from the third on: every unread message.
        XCTAssertEqual(
            (0..<4).map { MobileThreadOutline.opensByDefault($0, count: 4, tailStart: 2) },
            [false, false, true, true]
        )
        XCTAssertTrue(MobileThreadOutline.opensByDefault(0, count: 1, tailStart: nil))
    }

    func testAskingForTheRestListsEverything() {
        let rows = MobileThreadOutline.rows(count: 12, tailStart: nil, expanded: true, newestFirst: false)
        XCTAssertEqual(rows, (0..<12).map { Row.message($0) })
    }

    func testNothingUnreadIsFoldedAway() {
        let thread = messages([false, false, false, false, false, false, false, true, true, true])
        let start = MobileThreadOutline.tailStart(of: thread)
        XCTAssertEqual(start, "m7")
        let rows = MobileThreadOutline.rows(
            count: thread.count,
            tailStart: thread.firstIndex { $0.id == start },
            expanded: false,
            newestFirst: false
        )
        XCTAssertEqual(
            rows,
[.message(0), .message(1), .hidden(4), .message(6), .message(7), .message(8), .message(9)]
        )
    }

    func testAReadThreadEndsAtItsLastMessage() {
        XCTAssertEqual(MobileThreadOutline.tailStart(of: messages([false, false, false])), "m2")
        XCTAssertNil(MobileThreadOutline.tailStart(of: []))
    }

    func testAThreadUnreadFromEarlyOnIsNotFolded() {
        // The end begins at the fourth message: only one would be hidden.
        let rows = MobileThreadOutline.rows(count: 9, tailStart: 4, expanded: false, newestFirst: false)
        XCTAssertEqual(rows, (0..<9).map { Row.message($0) })
        let unreadFromTheStart = MobileThreadOutline.rows(
            count: 9,
            tailStart: 0,
            expanded: false,
            newestFirst: false
        )
        XCTAssertEqual(unreadFromTheStart, (0..<9).map { Row.message($0) })
    }

    func testNewestFirstTurnsTheSameOutlineOver() {
        let rows = MobileThreadOutline.rows(count: 12, tailStart: nil, expanded: false, newestFirst: true)
        XCTAssertEqual(rows, [.message(11), .message(10), .hidden(8), .message(1), .message(0)])
    }

    func testMessagesThatArriveLaterJoinTheEnd() {
        // Shown first with ten messages, all read; two more then arrive.
        let rows = MobileThreadOutline.rows(count: 12, tailStart: 9, expanded: false, newestFirst: false)
        XCTAssertEqual(
            rows,
[.message(0), .message(1), .hidden(6), .message(8), .message(9), .message(10), .message(11)]
        )
    }
}
