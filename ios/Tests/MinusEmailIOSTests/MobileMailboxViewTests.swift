import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileMailboxViewTests: XCTestCase {
    private func label(_ id: String, _ name: String, kind: LabelKind = .user) -> MailLabel {
        MailLabel(id: id, name: name, kind: kind, color: nil, unreadCount: 0)
    }

    func testEachViewReadsItsOwnSliceOfTheCache() {
        XCTAssertEqual(MobileMailboxView.inbox.filter, .inbox)
        XCTAssertEqual(MobileMailboxView.starred.filter, .starred)
        XCTAssertEqual(MobileMailboxView.snoozed.filter, .snoozed)
        XCTAssertEqual(MobileMailboxView.sent.filter, .systemLabel("SENT"))
        XCTAssertEqual(MobileMailboxView.allMail.filter, .allMail)
        XCTAssertEqual(MobileMailboxView.trash.filter, .trash)
        XCTAssertEqual(MobileMailboxView.label(id: "l1", title: "Work").filter, .label(id: "l1"))
        XCTAssertEqual(MobileMailboxView.label(id: "l1", title: "Work").title, "Work")
    }

    func testArchiveOnlyEmptiesTheInbox() {
        let thread = MobileFixtures.summary(id: "a")
        let work = MobileMailboxView.label(id: "l1", title: "Work")
        XCTAssertTrue(MobileMailboxView.inbox.loses(thread, after: .archive))
        for view in [MobileMailboxView.starred, .sent, .allMail, work] {
            XCTAssertFalse(view.loses(thread, after: .archive), view.title)
            XCTAssertFalse(view.loses(thread, after: .moveToInbox), view.title)
            XCTAssertFalse(view.loses(thread, after: .snooze(until: MobileFixtures.date(60))), view.title)
            XCTAssertTrue(view.loses(thread, after: .trash), view.title)
        }
    }

    func testSnoozedKeepsARowSnoozedAgainAndLosesOneThatMoves() {
        let thread = MobileFixtures.summary(id: "a")
        let snoozed = MobileMailboxView.snoozed
        XCTAssertFalse(snoozed.loses(thread, after: .snooze(until: MobileFixtures.date(60))))
        XCTAssertFalse(snoozed.loses(thread, after: .toggleStar))
        XCTAssertTrue(snoozed.loses(thread, after: .moveToInbox))
        XCTAssertTrue(snoozed.loses(thread, after: .archive))
        XCTAssertTrue(snoozed.loses(thread, after: .trash))
    }

    func testTheServerIsAskedForEachListInGmailsWords() {
        XCTAssertEqual(ServerMailSearch.list(.inbox)?.query, "in:inbox")
        XCTAssertNil(ServerMailSearch.list(.inbox)?.labelId)
        XCTAssertEqual(ServerMailSearch.list(.sent)?.query, "in:sent")
        let work = ServerMailSearch.list(.label(id: "l1", title: "Work"))
        XCTAssertEqual(work?.query, "")
        XCTAssertEqual(work?.labelId, "l1")
        // Snoozes are the app's, not the mail service's.
        XCTAssertNil(ServerMailSearch.list(.snoozed))
        XCTAssertFalse(MobileMailboxView.snoozed.keepsOlderMail)
        XCTAssertTrue(MobileMailboxView.inbox.keepsOlderMail)
    }

    func testOlderMailIsAskedForFromTheSecondAfterTheOldestRow() {
        let oldest = Date(timeIntervalSince1970: 1_700_000_000.4)
        XCTAssertEqual(ServerMailSearch.older(in: .inbox, before: oldest)?.query, "in:inbox before:1700000001")
        let work = ServerMailSearch.older(in: .label(id: "l1", title: "Work"), before: oldest)
        XCTAssertEqual(work?.query, "before:1700000001")
        XCTAssertEqual(work?.labelId, "l1")
        XCTAssertEqual(ServerMailSearch.older(in: .inbox, before: nil)?.query, "in:inbox")
        XCTAssertNil(ServerMailSearch.older(in: .snoozed, before: oldest))
    }

    func testAnInlineImageIsAskedForByItsContentID() {
        let endpoint = MobileEndpoint(rawValue: "https://mail.example.com")
        let url = endpoint.inlineImageURL(messageID: "m1", contentID: "image001.png@01DB+A")
        XCTAssertEqual(
            url?.absoluteString,
            "https://mail.example.com/messages/m1/inline?cid=image001.png@01DB%2BA"
        )
        XCTAssertNil(endpoint.inlineImageURL(messageID: "a/b", contentID: "x"))
        XCTAssertNil(endpoint.inlineImageURL(messageID: "m1", contentID: ""))
    }

    func testTrashKeepsItsRowsUntilTheyAreMovedBack() {
        let thread = MobileFixtures.summary(id: "a")
        XCTAssertFalse(MobileMailboxView.trash.loses(thread, after: .trash))
        XCTAssertFalse(MobileMailboxView.trash.loses(thread, after: .toggleRead))
        XCTAssertTrue(MobileMailboxView.trash.loses(thread, after: .moveToInbox))
    }

    func testUnstarringLeavesTheStarredList() {
        let starred = MobileFixtures.summary(id: "a", starred: true)
        XCTAssertTrue(MobileMailboxView.starred.loses(starred, after: .toggleStar))
        XCTAssertFalse(MobileMailboxView.inbox.loses(starred, after: .toggleStar))

        let projected = MobileTriageProjection.apply(
            .toggleStar,
            to: [starred, MobileFixtures.summary(id: "b", starred: true)],
            threadIds: ["a"],
            in: .starred
        )
        XCTAssertEqual(projected.map(\.id), ["b"])
    }

    func testOpeningAThreadMarksItReadWhateverThePhoneThought() {
        let read = MobileFixtures.summary(id: "a", unread: false)
        let unread = MobileFixtures.summary(id: "b", unread: true)
        XCTAssertEqual(MobileTriageIntent.markRead.action(for: read), .markRead)
        XCTAssertEqual(MobileTriageIntent.markRead.action(for: unread), .markRead)
        XCTAssertEqual(MobileTriageIntent.markRead.action(for: nil), .markRead)
        XCTAssertFalse(MobileTriageIntent.markRead.removesFromInbox)

        let projected = MobileTriageProjection.apply(.markRead, to: [read, unread], threadIds: ["a", "b"])
        XCTAssertEqual(projected.map(\.unread), [false, false])
    }

    func testProjectionKeepsArchivedRowsUnderTheirLabel() {
        let threads = [MobileFixtures.summary(id: "a"), MobileFixtures.summary(id: "b")]
        let work = MobileMailboxView.label(id: "l1", title: "Work")

        let archived = MobileTriageProjection.apply(.archive, to: threads, threadIds: ["a"], in: work)
        XCTAssertEqual(archived.map(\.id), ["a", "b"])

        let trashed = MobileTriageProjection.apply(.trash, to: threads, threadIds: ["a"], in: work)
        XCTAssertEqual(trashed.map(\.id), ["b"])

        let restored = MobileTriageProjection.apply(.moveToInbox, to: threads, threadIds: ["a"], in: .trash)
        XCTAssertEqual(restored.map(\.id), ["b"])
    }

    func testLabelRowsNestUnderTheirParentsInNameOrder() {
        let rows = MobileLabelTree.rows(from: [
            label("1", "Work/Invoices/2026"),
            label("2", "travel"),
            label("3", "Work-old"),
            label("4", "Work"),
            label("5", "Work/Invoices"),
            label("6", "Receipts"),
            label("7", "INBOX", kind: .system),
        ])
        XCTAssertEqual(rows.map(\.id), ["6", "2", "4", "5", "1", "3"])
        XCTAssertEqual(rows.map(\.title), ["Receipts", "travel", "Work", "Invoices", "2026", "Work-old"])
        XCTAssertEqual(rows.map(\.depth), [0, 0, 0, 1, 2, 0])
    }

    func testASlashOnlyNestsUnderALabelThatExists() {
        let rows = MobileLabelTree.rows(from: [
            label("1", "Clients/Acme/Contracts"),
            label("2", "Clients"),
            label("3", "Either/Or"),
        ])
        XCTAssertEqual(rows.map(\.title), ["Clients", "Acme/Contracts", "Either/Or"])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 0])
        XCTAssertEqual(rows[1].view, .label(id: "1", title: "Acme/Contracts"))
    }
}
