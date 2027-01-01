import XCTest
@testable import MinusEmailIOS

final class PictureFilenameTests: XCTestCase {
    func testAPictureIsNamedByItsPlaceAndKind() {
        XCTAssertEqual(PictureFilename.name(number: 2, type: "image/png"), "Picture 2.png")
        XCTAssertEqual(PictureFilename.name(number: 1, type: "image/jpeg"), "Picture 1.jpg")
    }

    func testCountingStartsAtOne() {
        XCTAssertEqual(PictureFilename.name(number: 0, type: "image/gif"), "Picture 1.gif")
    }

    func testTheKindIsReadWhateverItsCaseAndExtras() {
        XCTAssertEqual(PictureFilename.fileExtension(forType: "IMAGE/JPEG"), "jpg")
        XCTAssertEqual(PictureFilename.fileExtension(forType: "image/png; name=\"a.png\""), "png")
        XCTAssertEqual(PictureFilename.fileExtension(forType: " image/webp "), "webp")
        XCTAssertEqual(PictureFilename.fileExtension(forType: "image/heic"), "heic")
        XCTAssertEqual(PictureFilename.fileExtension(forType: "image/svg+xml"), "svg")
    }

    /// The ending becomes part of a file's name, so a kind that is not
    /// plain letters is never used as one.
    func testAnOddKindIsTakenForAJPEG() {
        XCTAssertEqual(PictureFilename.fileExtension(forType: "image/../../x"), "jpg")
        XCTAssertEqual(PictureFilename.fileExtension(forType: "image/vnd.something-long"), "jpg")
        XCTAssertEqual(PictureFilename.fileExtension(forType: "application/octet-stream"), "jpg")
        XCTAssertEqual(PictureFilename.fileExtension(forType: ""), "jpg")
    }
}
