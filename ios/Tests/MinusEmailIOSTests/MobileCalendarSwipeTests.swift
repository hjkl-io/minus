import XCTest
@testable import MinusEmailIOS

final class MobileCalendarSwipeTests: XCTestCase {
    func testSwipeToTheLeftGoesOnAndToTheRightGoesBack() {
        XCTAssertEqual(MobileCalendarSwipe.step(dx: -120, dy: 8), 1)
        XCTAssertEqual(MobileCalendarSwipe.step(dx: 120, dy: -8), -1)
    }

    func testShortDragDoesNothing() {
        XCTAssertNil(MobileCalendarSwipe.step(dx: -30, dy: 0))
        XCTAssertNil(MobileCalendarSwipe.step(dx: 49, dy: 0))
        XCTAssertEqual(MobileCalendarSwipe.step(dx: 50, dy: 0), -1)
    }

    func testScrollingUpOrDownIsNotASwipe() {
        XCTAssertNil(MobileCalendarSwipe.step(dx: -60, dy: 300))
        XCTAssertNil(MobileCalendarSwipe.step(dx: 80, dy: -70))
        XCTAssertEqual(MobileCalendarSwipe.step(dx: -80, dy: 40), 1)
    }
}
