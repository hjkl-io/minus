import XCTest
@testable import MinusEmailIOS

final class WidgetSnapshotNewsTests: XCTestCase {
    private let then = Date(timeIntervalSince1970: 1_800_000_000)

    private func mail(_ id: String, unread: Bool = false, minutesAgo: Double = 60) -> WidgetSnapshot.Mail {
        WidgetSnapshot.Mail(
            id: id, sender: "Li Wei", subject: id, date: then.addingTimeInterval(-minutesAgo * 60), unread: unread
        )
    }

    private func snapshot(_ mail: [WidgetSnapshot.Mail], unread: Int = 0, signedIn: Bool = true) -> WidgetSnapshot {
        WidgetSnapshot(
            savedAt: then.addingTimeInterval(-3600), signedIn: signedIn, unread: unread, mail: mail, events: [],
            hasCalendar: false
        )
    }

    func testMailAnAlertToldOfGoesFirstAndIsCounted() {
        let news = mail("new", unread: true, minutesAgo: 0)
        let next = snapshot([mail("a"), mail("b")], unread: 2).announcing(news)
        XCTAssertEqual(next.mail.map(\.id), ["new", "a", "b"])
        XCTAssertEqual(next.unread, 3)
        XCTAssertEqual(next.savedAt, then)
    }

    func testAThreadAlreadyUnreadIsNotCountedTwice() {
        let news = mail("a", unread: true, minutesAgo: 0)
        let next = snapshot([mail("b"), mail("a", unread: true)], unread: 1).announcing(news)
        XCTAssertEqual(next.mail.map(\.id), ["a", "b"])
        XCTAssertEqual(next.unread, 1)
    }

    func testAThreadThatWasReadCountsAgain() {
        let news = mail("a", unread: true, minutesAgo: 0)
        XCTAssertEqual(snapshot([mail("a")], unread: 0).announcing(news).unread, 1)
    }

    func testNoMoreIsKeptThanAWidgetShows() {
        let full = (0..<WidgetSnapshot.mailLimit).map { mail("m\($0)") }
        let next = snapshot(full).announcing(mail("new", unread: true, minutesAgo: 0))
        XCTAssertEqual(next.mail.count, WidgetSnapshot.mailLimit)
        XCTAssertEqual(next.mail.first?.id, "new")
        XCTAssertFalse(next.mail.contains { $0.id == "m\(WidgetSnapshot.mailLimit - 1)" })
    }

    func testASignedOutWidgetStaysSignedOut() {
        let before = snapshot([], signedIn: false)
        XCTAssertEqual(before.announcing(mail("new", unread: true)), before)
    }

    func testWhenItWasSavedIsNotWhatItShows() throws {
        let one = snapshot([mail("a")], unread: 1)
        var later = one
        later.savedAt = then
        XCTAssertTrue(one.showsTheSame(as: later))
        later.unread = 2
        XCTAssertFalse(one.showsTheSame(as: later))
    }

    func testWhatWasLeftIsReadBack() throws {
        let one = snapshot([mail("a")], unread: 1)
        XCTAssertEqual(WidgetSnapshot.decoded(try JSONEncoder().encode(one)), one)
        XCTAssertNil(WidgetSnapshot.decoded(nil))
        XCTAssertNil(WidgetSnapshot.decoded(Data("no".utf8)))
    }
}
