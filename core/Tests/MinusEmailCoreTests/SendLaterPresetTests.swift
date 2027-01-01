import XCTest
@testable import MinusEmailCore

final class SendLaterPresetTests: XCTestCase {
    func testPlusEightHours() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(
            SendLaterPreset.plus8Hours.date(from: now),
            now.addingTimeInterval(8 * 60 * 60)
        )
    }

    func testTomorrowNineAMInUTC() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(GraphQLDateTime(rawValue: "2026-11-11T15:00:00Z").date)

        let result = SendLaterPreset.tomorrow9AM.date(from: now, calendar: calendar)
        XCTAssertEqual(GraphQLDateTime.string(from: result), "2026-11-12T09:00:00.000Z")
    }

    func testTomorrowNineAMStaysAtNineAcrossDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        // 2026-03-08 is the US spring-forward day.
        let now = try XCTUnwrap(GraphQLDateTime(rawValue: "2026-03-07T17:00:00Z").date)

        let result = SendLaterPreset.tomorrow9AM.date(from: now, calendar: calendar)
        let components = calendar.dateComponents([.hour, .minute, .day], from: result)
        XCTAssertEqual(components.hour, 9)
        XCTAssertEqual(components.minute, 0)
        XCTAssertEqual(components.day, 8)
    }

    func testExactPresetReturnsGivenDate() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(SendLaterPreset.exact(date).date(from: Date()), date)
        XCTAssertEqual(SendLaterPreset.exact(date).label, "Pick a time")
    }

    func testPresetLabels() {
        XCTAssertEqual(SendLaterPreset.plus8Hours.label, "+8h")
        XCTAssertEqual(SendLaterPreset.tomorrow9AM.label, "Tomorrow 9:00")
    }
}
