import XCTest
@testable import MinusEmailIOS

final class SnoozePresetTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        )!
    }

    // 2026-12-17 is a Thursday.
    func testPresetsFromAThursdayAfternoon() {
        let now = date(2026, 12, 17, 15, 30)
        XCTAssertEqual(SnoozePreset.inThreeHours.date(from: now, calendar: calendar), date(2026, 12, 17, 18, 30))
        XCTAssertEqual(SnoozePreset.tomorrowMorning.date(from: now, calendar: calendar), date(2026, 12, 18, 8))
        XCTAssertEqual(SnoozePreset.nextWeek.date(from: now, calendar: calendar), date(2026, 12, 21, 8))
    }

    /// On a Monday, even before the morning hour, next week is the Monday
    /// after and not the same day.
    func testNextWeekChosenOnAMondayIsTheMondayAfter() {
        let early = date(2026, 12, 21, 6)
        XCTAssertEqual(SnoozePreset.nextWeek.date(from: early, calendar: calendar), date(2026, 12, 28, 8))
        let late = date(2026, 12, 21, 23, 59)
        XCTAssertEqual(SnoozePreset.nextWeek.date(from: late, calendar: calendar), date(2026, 12, 28, 8))
    }

    func testNextWeekFromTheWeekendIsTheComingMonday() {
        let sunday = date(2026, 12, 20, 21)
        XCTAssertEqual(SnoozePreset.nextWeek.date(from: sunday, calendar: calendar), date(2026, 12, 21, 8))
    }

    func testTheChoicesAreThreeAndInOrder() {
        XCTAssertEqual(SnoozePreset.allCases.map(\.label), ["In 3 hours", "Tomorrow morning", "Next week"])
    }

    func testEveryPresetIsInTheFuture() {
        let now = date(2026, 12, 31, 23, 59)
        for preset in SnoozePreset.allCases {
            XCTAssertGreaterThan(preset.date(from: now, calendar: calendar), now, preset.label)
        }
    }
}
