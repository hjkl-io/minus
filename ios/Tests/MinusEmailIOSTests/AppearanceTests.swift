import XCTest
@testable import MinusEmailIOS

final class AppearanceTests: XCTestCase {
    func testNothingKeptFollowsTheDevice() {
        XCTAssertEqual(Appearance(stored: nil), .system)
    }

    func testAnUnknownWordFollowsTheDevice() {
        XCTAssertEqual(Appearance(stored: "sepia"), .system)
    }

    func testEachChoiceIsReadBackAsItWasKept() {
        for choice in Appearance.allCases {
            XCTAssertEqual(Appearance(stored: choice.rawValue), choice)
        }
    }

    func testTheSettingsListTheDeviceFirst() {
        XCTAssertEqual(Appearance.allCases.map(\.title), ["System", "Light", "Dark"])
    }
}
