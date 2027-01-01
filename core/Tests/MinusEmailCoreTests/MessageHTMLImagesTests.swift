import XCTest
@testable import MinusEmailCore

final class MessageHTMLImagesTests: XCTestCase {
    func testALinkAroundAPictureSaysWhichPicture() {
        XCTAssertEqual(MessageHTML.imageNumber(of: URL(string: "minus-image:3")!), 3)
        XCTAssertEqual(MessageHTML.imageNumber(of: URL(string: "MINUS-IMAGE:0")!), 0)
    }

    func testOtherLinksAreNotPictures() {
        XCTAssertNil(MessageHTML.imageNumber(of: URL(string: "https://example.com/3")!))
        XCTAssertNil(MessageHTML.imageNumber(of: URL(string: "minus-image:first")!))
        XCTAssertNil(MessageHTML.imageNumber(of: URL(string: "minus-image:-1")!))
        XCTAssertNil(MessageHTML.imageNumber(of: URL(string: "minus-quote:show")!))
    }

    func testAnIdIsReadAsTheMessageSpellsIt() {
        XCTAssertEqual(MessageHTML.contentID(ofImageAddress: "cid:photo%40example.com"), "photo@example.com")
        XCTAssertEqual(MessageHTML.contentID(ofImageAddress: "CID:ii_abc123"), "ii_abc123")
        XCTAssertNil(MessageHTML.contentID(ofImageAddress: "https://example.com/a.png"))
        XCTAssertNil(MessageHTML.contentID(ofImageAddress: "cid:"))
    }

    func testTheAnswerGivesThePicturesAndWhereToStart() {
        let answer: [Any] = [NSNumber(value: 1), ["cid:one", "cid:two", "cid:three"]]
        let images = MessageHTML.images(fromAnswer: answer)
        XCTAssertEqual(images?.contentIDs, ["one", "two", "three"])
        XCTAssertEqual(images?.start, 1)
    }

    /// A picture the app cannot fetch is left out, and the start still
    /// points at the picture that was chosen.
    func testAPictureFromElsewhereIsLeftOut() {
        let answer: [Any] = [NSNumber(value: 2), ["cid:one", "https://example.com/a.png", "cid:three"]]
        let images = MessageHTML.images(fromAnswer: answer)
        XCTAssertEqual(images?.contentIDs, ["one", "three"])
        XCTAssertEqual(images?.start, 1)
    }

    func testAnAnswerOfAnotherShapeIsNothing() {
        XCTAssertNil(MessageHTML.images(fromAnswer: nil))
        XCTAssertNil(MessageHTML.images(fromAnswer: "cid:one"))
        XCTAssertNil(MessageHTML.images(fromAnswer: [NSNumber(value: 0), [String]()] as [Any]))
        XCTAssertNil(MessageHTML.images(fromAnswer: [NSNumber(value: 0)] as [Any]))
    }

    func testTheScriptsNameTheSchemeAndThePicture() {
        XCTAssertTrue(MessageHTML.markImagesScript.contains("'minus-image:' + next"))
        XCTAssertTrue(MessageHTML.imagesScript(opening: 4).contains("=== '4'"))
    }
}
