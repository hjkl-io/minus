import XCTest
@testable import MinusEmailIOS

final class WidgetSnapshotTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    /// 30 December 2026, a Wednesday, at the given time.
    private func at(_ hour: Int, _ minute: Int = 0, day offset: Int = 0) -> Date {
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30)) ?? Date()
        return calendar.date(byAdding: DateComponents(day: offset, hour: hour, minute: minute), to: day) ?? day
    }

    private func event(_ id: String, _ start: Date, _ end: Date, allDay: Bool = false) -> WidgetSnapshot.Event {
        WidgetSnapshot.Event(id: id, title: id, start: start, end: end, allDay: allDay, colorHex: nil)
    }

    private func snapshot(_ events: [WidgetSnapshot.Event]) -> WidgetSnapshot {
        WidgetSnapshot(savedAt: at(8), signedIn: true, unread: 0, mail: [], events: events, hasCalendar: true)
    }

    func testTodayIsWhatHasNotEndedEarliestFirst() {
        let kept = snapshot([
            event("late", at(16), at(17)),
            event("over", at(9), at(10)),
            event("running", at(11), at(13)),
            event("tomorrow", at(9, day: 1), at(10, day: 1)),
        ])
        XCTAssertEqual(kept.today(now: at(12), calendar: calendar).map(\.id), ["running", "late"])
        XCTAssertTrue(kept.hadEarlier(now: at(12), calendar: calendar))
    }

    func testAnEmptyDayHadNothingEarlier() {
        let kept = snapshot([event("tomorrow", at(9, day: 1), at(10, day: 1))])
        XCTAssertEqual(kept.today(now: at(12), calendar: calendar), [])
        XCTAssertFalse(kept.hadEarlier(now: at(12), calendar: calendar))
    }

    func testAnAllDayEventOfTodayCountsUntilMidnight() {
        let kept = snapshot([event("holiday", at(0), at(0, day: 1), allDay: true)])
        XCTAssertEqual(kept.today(now: at(23, 30), calendar: calendar).map(\.id), ["holiday"])
        XCTAssertEqual(kept.today(now: at(0, 30, day: 1), calendar: calendar), [])
    }

    func testTheComingDaysSkipDaysWithNothingOn() {
        let kept = snapshot([
            event("friday", at(9, day: 2), at(10, day: 2)),
            event("friday-late", at(15, day: 2), at(16, day: 2)),
            event("sunday", at(9, day: 4), at(10, day: 4)),
            event("far", at(9, day: 30), at(10, day: 30)),
        ])
        let days = kept.comingDays(now: at(12), calendar: calendar, count: 2)
        XCTAssertEqual(days.map(\.date), [at(0, day: 2), at(0, day: 4)])
        XCTAssertEqual(days.first?.events.map(\.id), ["friday", "friday-late"])
        XCTAssertEqual(kept.comingDays(now: at(12), calendar: calendar, count: 1).count, 1)
        XCTAssertEqual(snapshot([]).comingDays(now: at(12), calendar: calendar, count: 2), [])
    }

    func testAWidgetTurnsAsEachEventEndsAndAtMidnight() {
        let kept = snapshot([
            event("over", at(9), at(10)),
            event("one", at(11), at(13)),
            event("two", at(16), at(17)),
        ])
        XCTAssertEqual(kept.turningPoints(now: at(12), calendar: calendar), [at(13), at(17), at(0, day: 1)])
    }

    func testItIsReadBackAsItWasWritten() throws {
        let kept = WidgetSnapshot.sample(now: at(12), calendar: calendar)
        let read = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(kept))
        XCTAssertEqual(read, kept)
    }
}
