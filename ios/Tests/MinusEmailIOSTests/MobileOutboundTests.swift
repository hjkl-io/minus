import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileOutboundTests: XCTestCase {
    func testOnlyConfirmationsLeaveByThemselves() {
        func state(_ state: OutboxRecord.State) -> RetractBannerState {
            RetractBannerState(record: MobileFixtures.outbox(state: state), remaining: nil)
        }
        XCTAssertNotNil(state(.sent).autoDismissAfter)
        XCTAssertNotNil(state(.cancelled).autoDismissAfter)
        XCTAssertNotNil(state(.scheduled).autoDismissAfter)
        XCTAssertNil(state(.failed).autoDismissAfter)
        XCTAssertNil(state(.pendingRetract).autoDismissAfter)
        XCTAssertNil(state(.releasing).autoDismissAfter)
    }

    func testBannerSaysSentOnceAndOffersUndoOnlyWhileOpen() {
        let record = MobileFixtures.outbox(
            state: .pendingRetract,
            releaseAt: MobileFixtures.date(5)
        )
        let open = RetractBannerState(record: record, remaining: 3.2)
        XCTAssertEqual(open.tone, .pending)
        XCTAssertEqual(open.title, "Sent")
        XCTAssertTrue(open.isShown)
        XCTAssertEqual(open.actionTitle, "Undo")
        XCTAssertTrue(open.canRetract)
        XCTAssertFalse(open.canDismiss)
        XCTAssertEqual(open.progress, 0.36, accuracy: 0.001)

        let closed = RetractBannerState(record: record, remaining: 0)
        XCTAssertNil(closed.actionTitle)
        XCTAssertFalse(closed.canRetract)
        // Its time for Undo is up: the line goes, and nothing follows it
        // while the message leaves or once it has left.
        XCTAssertFalse(closed.isShown)
        func state(_ state: OutboxRecord.State) -> RetractBannerState {
            RetractBannerState(record: MobileFixtures.outbox(state: state), remaining: nil)
        }
        XCTAssertFalse(state(.releasing).isShown)
        XCTAssertFalse(state(.sent).isShown)
        XCTAssertTrue(state(.failed).isShown)
        XCTAssertTrue(state(.scheduled).isShown)
        XCTAssertTrue(state(.cancelled).isShown)
    }

    func testBannerTonesFollowTheRecordState() {
        XCTAssertEqual(
            RetractBannerState(record: MobileFixtures.outbox(state: .releasing), remaining: nil).tone,
            .sending
        )
        XCTAssertEqual(
            RetractBannerState(record: MobileFixtures.outbox(state: .sent), remaining: nil).tone,
            .sent
        )
        XCTAssertEqual(
            RetractBannerState(record: MobileFixtures.outbox(state: .cancelled), remaining: nil).tone,
            .cancelled
        )
        XCTAssertEqual(
            RetractBannerState(record: MobileFixtures.outbox(state: .failed), remaining: nil).tone,
            .failed
        )
        XCTAssertEqual(
            RetractBannerState(record: MobileFixtures.outbox(state: .scheduled), remaining: nil).tone,
            .scheduled
        )
    }

    func testTerminalBannersCanBeDismissed() {
        for state in [OutboxRecord.State.sent, .cancelled, .failed, .scheduled] {
            let banner = RetractBannerState(
                record: MobileFixtures.outbox(state: state),
                remaining: nil
            )
            XCTAssertTrue(banner.canDismiss, "\(state) should be dismissible")
        }
        XCTAssertFalse(
            RetractBannerState(
                record: MobileFixtures.outbox(state: .releasing),
                remaining: nil
            ).canDismiss
        )
    }

    func testFailedBannerShowsTheServerMessage() {
        let banner = RetractBannerState(
            record: MobileFixtures.outbox(state: .failed, lastError: "smtp 421"),
            remaining: nil
        )
        XCTAssertEqual(banner.failureNote, "smtp 421")
        XCTAssertEqual(banner.title, "Send failed — kept in Outbox")
    }

    func testScheduledBannerUsesTheScheduleLabel() {
        let banner = RetractBannerState(
            record: MobileFixtures.outbox(
                state: .scheduled,
                scheduledAt: MobileFixtures.base.addingTimeInterval(3_600)
            ),
            remaining: nil
        )
        XCTAssertTrue(banner.title.hasPrefix("Scheduled · "), banner.title)
    }

    func testQueueItemsDedupeByServerIDAndPutOpenRowsFirst() {
        let local = [
            MobileFixtures.outbox(
                id: "local-held",
                state: .pendingRetract,
                createdAt: MobileFixtures.date(-30),
                releaseAt: MobileFixtures.date(5)
            ),
            MobileFixtures.outbox(
                id: "local-scheduled",
                state: .scheduled,
                createdAt: MobileFixtures.date(-20),
                releaseAt: MobileFixtures.date(7_200),
                scheduledAt: MobileFixtures.date(7_200),
                serverId: "queue-known"
            ),
            MobileFixtures.outbox(
                id: "local-sent",
                state: .sent,
                createdAt: MobileFixtures.date(-10)
            ),
        ]
        let server = [
            MobileFixtures.queueRow(
                id: "queue-known",
                state: .scheduled,
                scheduledAt: MobileFixtures.stamp(7_200)
            ),
            MobileFixtures.queueRow(
                id: "queue-other",
                state: .scheduled,
                scheduledAt: MobileFixtures.stamp(3_600)
            ),
            MobileFixtures.queueRow(id: "queue-failed", state: .failed, subject: "Invoice", lastError: "boom"),
        ]

        let items = MobileOutbound.queueItems(local: local, server: server)

        XCTAssertEqual(items.filter { $0.id == "queue-known" }.count, 1)
        XCTAssertEqual(items.first?.state, .holding)
        XCTAssertEqual(items.filter { $0.state.isOpen }.count, 4)
        XCTAssertEqual(items.last?.state, .sent)

        let scheduled = items.filter { $0.state == .scheduled }.map(\.id)
        XCTAssertEqual(scheduled, ["queue-other", "queue-known"])

        let failed = items.first { $0.id == "queue-failed" }
        XCTAssertEqual(failed?.failureNote, "boom")
        XCTAssertFalse(failed?.canCancel == true)
    }

    func testServerRowStatesMapToQueueStates() {
        let cases: [(OutboundQueueState, MobileQueueItem.State)] = [
            (.held, .holding),
            (.queued, .sending),
            (.scheduled, .scheduled),
            (.sent, .sent),
            (.cancelled, .cancelled),
            (.failed, .failed),
        ]
        for (server, expected) in cases {
            let item = MobileOutbound.item(for: MobileFixtures.queueRow(id: "q", state: server))
            XCTAssertEqual(item?.state, expected, "\(server)")
        }
    }

    func testQueueItemsExposeTheIDEachActionNeeds() {
        let local = [
            MobileFixtures.outbox(
                id: "local-1",
                state: .scheduled,
                releaseAt: MobileFixtures.date(7_200),
                scheduledAt: MobileFixtures.date(7_200),
                serverId: "queue-9"
            ),
        ]
        let server = [MobileFixtures.queueRow(id: "queue-only")]

        let items = MobileOutbound.queueItems(local: local, server: server)
        let localItem = items.first { $0.localOutboxId != nil }
        XCTAssertEqual(localItem?.localOutboxId, "local-1")
        XCTAssertEqual(localItem?.queueId, "queue-9")
        XCTAssertEqual(localItem?.id, "queue-9")

        let serverItem = items.first { $0.queueId == "queue-only" }
        XCTAssertNil(serverItem?.localOutboxId)
        XCTAssertEqual(serverItem?.id, "queue-only")
    }

    func testQueueItemKeysAreStablePerRow() {
        XCTAssertEqual(MobileOutbound.cancelKey(queueId: "q1"), "cancel:q1")
        XCTAssertEqual(MobileOutbound.retractKey(queueId: "q1"), "retract:q1")
    }

    func testQueueItemDateLabelIsHonestForEachState() {
        let scheduled = MobileOutbound.item(
            for: MobileFixtures.outbox(
                state: .scheduled,
                scheduledAt: MobileFixtures.date(3_600)
            )
        )
        let label = scheduled?.dateLabel(
            now: MobileFixtures.base,
            calendar: MobileFixtures.calendar,
            locale: MobileFixtures.locale
        )
        XCTAssertTrue(label?.hasPrefix("Today ") == true)

        let failed = MobileOutbound.item(
            for: MobileFixtures.outbox(
                state: .failed,
                scheduledAt: MobileFixtures.date(3_600)
            )
        )
        let failedLabel = failed?.dateLabel(
            now: MobileFixtures.base,
            calendar: MobileFixtures.calendar,
            locale: MobileFixtures.locale
        )
        XCTAssertTrue(failedLabel?.hasPrefix("Was due ") == true)
    }
}
