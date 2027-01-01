import XCTest
@testable import MinusEmailIOS

final class MobileKeyboardTests: XCTestCase {
    private let ids = ["a", "b", "c"]

    func testStepMovesOneRowAndStopsAtTheEnds() {
        XCTAssertEqual(MobileKeyboard.step(from: "a", in: ids, by: 1), "b")
        XCTAssertEqual(MobileKeyboard.step(from: "b", in: ids, by: -1), "a")
        XCTAssertEqual(MobileKeyboard.step(from: "c", in: ids, by: 1), "c")
        XCTAssertEqual(MobileKeyboard.step(from: "a", in: ids, by: -1), "a")
    }

    func testStepStartsAtTheFirstRow() {
        XCTAssertEqual(MobileKeyboard.step(from: nil, in: ids, by: 1), "a")
        XCTAssertEqual(MobileKeyboard.step(from: "gone", in: ids, by: -1), "a")
        XCTAssertNil(MobileKeyboard.step(from: "a", in: [], by: 1))
    }

    func testNeighbourIsTheRowUnderOrElseTheRowOver() {
        XCTAssertEqual(MobileKeyboard.neighbour(of: "a", in: ids), "b")
        XCTAssertEqual(MobileKeyboard.neighbour(of: "c", in: ids), "b")
        XCTAssertNil(MobileKeyboard.neighbour(of: "a", in: ["a"]))
        XCTAssertNil(MobileKeyboard.neighbour(of: "gone", in: ids))
    }
}
