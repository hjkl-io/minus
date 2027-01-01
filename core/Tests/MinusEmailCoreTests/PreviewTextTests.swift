import XCTest
@testable import MinusEmailCore

final class PreviewTextTests: XCTestCase {
    func testPaddingAfterTheWordsIsDropped() {
        let padded = "Ready when you are. \u{034F} \u{200C}\u{00A0}\u{200C}\u{00A0}\u{FEFF} \u{00AD}"
        XCTAssertEqual(PreviewText.withoutFiller(padded), "Ready when you are.")
    }

    func testAPreviewOfNothingButPaddingIsEmpty() {
        XCTAssertEqual(PreviewText.withoutFiller("\u{200C} \u{034F}\u{00A0}\u{200B}"), "")
        XCTAssertEqual(PreviewText.withoutFiller(""), "")
    }

    func testWordsEndUpOneSpaceApart() {
        XCTAssertEqual(PreviewText.withoutFiller("Two  words\n here"), "Two words here")
    }

    func testAnInvisibleCharacterInsideAWordStays() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        XCTAssertEqual(PreviewText.withoutFiller(family), family)
        let persian = "\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}"
        XCTAssertEqual(PreviewText.withoutFiller(persian), persian)
    }
}
