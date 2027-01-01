import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileTriageTests: XCTestCase {
    func testToggleReadResolvesAgainstTheRow() {
        let unread = MobileFixtures.summary(unread: true)
        let read = MobileFixtures.summary(unread: false)
        XCTAssertEqual(MobileTriageIntent.toggleRead.action(for: unread), .markRead)
        XCTAssertEqual(MobileTriageIntent.toggleRead.action(for: read), .markUnread)
        XCTAssertEqual(MobileTriageIntent.toggleRead.action(for: nil), .markUnread)
    }

    func testToggleStarResolvesAgainstTheRow() {
        XCTAssertEqual(
            MobileTriageIntent.toggleStar.action(for: MobileFixtures.summary(starred: true)),
            .unstar
        )
        XCTAssertEqual(
            MobileTriageIntent.toggleStar.action(for: MobileFixtures.summary(starred: false)),
            .star
        )
    }

    func testArchiveAndTrashAndSnoozeMapToTheirActions() {
        XCTAssertEqual(MobileTriageIntent.archive.action(for: nil), .archive)
        XCTAssertEqual(MobileTriageIntent.trash.action(for: nil), .trash)
        XCTAssertEqual(
            MobileTriageIntent.snooze(until: MobileFixtures.date(3_600)).action(for: nil),
            .snooze
        )
    }

    func testArchiveTrashAndSnoozeRemoveTheRow() {
        XCTAssertTrue(MobileTriageIntent.archive.removesFromInbox)
        XCTAssertTrue(MobileTriageIntent.trash.removesFromInbox)
        XCTAssertFalse(MobileTriageIntent.toggleRead.removesFromInbox)
        XCTAssertFalse(MobileTriageIntent.toggleStar.removesFromInbox)
        XCTAssertTrue(MobileTriageIntent.snooze(until: MobileFixtures.date(60)).removesFromInbox)
    }

    func testProjectionDropsArchivedRowsAndKeepsOthers() {
        let threads = [
            MobileFixtures.summary(id: "a"),
            MobileFixtures.summary(id: "b"),
            MobileFixtures.summary(id: "c"),
        ]
        let projected = MobileTriageProjection.apply(
            .archive,
            to: threads,
            threadIds: ["a", "c"]
        )
        XCTAssertEqual(projected.map(\.id), ["b"])
    }

    func testProjectionTogglesOnlyTargetedRows() {
        let threads = [
            MobileFixtures.summary(id: "a", unread: true, starred: false),
            MobileFixtures.summary(id: "b", unread: true, starred: false),
        ]
        let read = MobileTriageProjection.apply(.toggleRead, to: threads, threadIds: ["a"])
        XCTAssertEqual(read.first(where: { $0.id == "a" })?.unread, false)
        XCTAssertEqual(read.first(where: { $0.id == "b" })?.unread, true)

        let starred = MobileTriageProjection.apply(.toggleStar, to: threads, threadIds: ["a"])
        XCTAssertEqual(starred.first(where: { $0.id == "a" })?.starred, true)
        XCTAssertEqual(starred.first(where: { $0.id == "b" })?.starred, false)
    }

    func testProjectionDropsSnoozedRows() {
        let threads = [MobileFixtures.summary(id: "a")]
        let projected = MobileTriageProjection.apply(
            .snooze(until: MobileFixtures.date(3_600)),
            to: threads,
            threadIds: ["a"]
        )
        XCTAssertTrue(projected.isEmpty)
    }


    // MARK: - Undo

    func testAnArchiveIsTakenBackByMovingToTheInbox() {
        let undo = MobileTriageUndo(intent: .archive, threadIds: ["a"], inInbox: ["a"])
        XCTAssertEqual(undo?.title, "Archived")
        XCTAssertEqual(undo?.steps, [MobileTriageUndo.Step(action: .moveToInbox, threadIds: ["a"])])
    }

    func testArchivingOnlyCountsWhatWasInTheInbox() {
        let undo = MobileTriageUndo(intent: .archive, threadIds: ["a", "b", "c"], inInbox: ["a", "c"])
        XCTAssertEqual(undo?.threadIds, ["a", "c"])
        XCTAssertEqual(undo?.title, "2 threads archived")
        XCTAssertEqual(undo?.steps, [MobileTriageUndo.Step(action: .moveToInbox, threadIds: ["a", "c"])])
        XCTAssertNil(MobileTriageUndo(intent: .archive, threadIds: ["b"], inInbox: []))
    }

    func testATrashedThreadLeavesTheTrashAndReturnsToTheInboxOnlyIfItWasThere() {
        let undo = MobileTriageUndo(intent: .trash, threadIds: ["inbox", "label"], inInbox: ["inbox"])
        XCTAssertEqual(undo?.title, "2 threads moved to trash")
        XCTAssertEqual(
            undo?.steps,
            [
                MobileTriageUndo.Step(action: .untrash, threadIds: ["inbox", "label"]),
                MobileTriageUndo.Step(action: .moveToInbox, threadIds: ["inbox"]),
            ]
        )
        let elsewhere = MobileTriageUndo(intent: .trash, threadIds: ["label"], inInbox: [])
        XCTAssertEqual(elsewhere?.title, "Moved to trash")
        XCTAssertEqual(elsewhere?.steps, [MobileTriageUndo.Step(action: .untrash, threadIds: ["label"])])
    }

    func testASnoozeEndsAndTheThreadGoesBackWhereItWas() {
        let until = MobileFixtures.date(86_400)
        let undo = MobileTriageUndo(
            intent: .snooze(until: until),
            threadIds: ["inbox", "archived"],
            inInbox: ["inbox"]
        )
        XCTAssertEqual(undo?.kind, .snooze(until: until))
        XCTAssertEqual(
            undo?.steps,
            [
                MobileTriageUndo.Step(action: .moveToInbox, threadIds: ["inbox"]),
                MobileTriageUndo.Step(action: .archive, threadIds: ["archived"]),
            ]
        )
        XCTAssertEqual(undo?.title.hasPrefix("2 threads snoozed until "), true)
    }

    func testReadMarksStarsAndMovesToTheInboxOfferNoUndo() {
        for intent in [MobileTriageIntent.markRead, .toggleRead, .toggleStar, .moveToInbox] {
            XCTAssertNil(MobileTriageUndo(intent: intent, threadIds: ["a"], inInbox: ["a"]))
        }
    }
}
