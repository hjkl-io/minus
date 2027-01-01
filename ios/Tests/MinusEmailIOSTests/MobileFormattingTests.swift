import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileFormattingTests: XCTestCase {
    private let now = MobileFixtures.base
    private let calendar = MobileFixtures.calendar

    func testBucketsUseTheCalendarNotAFixedOffset() {
        XCTAssertEqual(
            MobileFormatting.bucket(for: now.addingTimeInterval(60), now: now, calendar: calendar),
            .today
        )
        XCTAssertEqual(
            MobileFormatting.bucket(for: now.addingTimeInterval(-86_400), now: now, calendar: calendar),
            .yesterday
        )
        XCTAssertEqual(
            MobileFormatting.bucket(for: now.addingTimeInterval(-3 * 86_400), now: now, calendar: calendar),
            .thisWeek
        )
        XCTAssertEqual(
            MobileFormatting.bucket(for: now.addingTimeInterval(-10 * 86_400), now: now, calendar: calendar),
            .older
        )
    }

    func testListRowDateIsShortForTodayAndDatedWhenOlder() {
        let today = MobileFormatting.listRowDate(
            now,
            now: now,
            calendar: calendar,
            locale: MobileFixtures.locale
        )
        let older = MobileFormatting.listRowDate(
            now.addingTimeInterval(-30 * 86_400),
            now: now,
            calendar: calendar,
            locale: MobileFixtures.locale
        )
        XCTAssertFalse(today.isEmpty)
        XCTAssertNotEqual(today, older)
    }

    func testScheduleLabelSaysTodayForToday() {
        let label = MobileFormatting.scheduleLabel(
            now.addingTimeInterval(3_600),
            now: now,
            calendar: calendar,
            locale: MobileFixtures.locale
        )
        XCTAssertTrue(label.hasPrefix("Today "), label)
    }

    func testSenderLineJoinsNamesAndCountsTheRest() {
        let participants = [
            MobileFixtures.participant("Maya Chen", "maya@example.com"),
            MobileFixtures.participant(nil, "grace@example.com"),
            MobileFixtures.participant("Alan Turing", "alan@example.com"),
        ]
        XCTAssertEqual(
            MobileFormatting.senderLine(participants),
            "Maya Chen, grace@example.com +1"
        )
        XCTAssertEqual(MobileFormatting.senderLine([]), "No sender")
        XCTAssertEqual(
            MobileFormatting.senderLine([MobileFixtures.participant(nil, "only@example.com")]),
            "only@example.com"
        )
    }

    func testTheAccountIsShownAsMe() {
        let me = MobileFixtures.participant("Reza Muhammad", " ME@example.com ")
        let ada = MobileFixtures.participant("Ada Lovelace", "ada@example.com")
        XCTAssertEqual(MobileFormatting.displayName(me, account: "me@example.com"), "Me")
        XCTAssertEqual(MobileFormatting.displayName(ada, account: "me@example.com"), "Ada Lovelace")
        XCTAssertEqual(MobileFormatting.displayName(me, account: nil), "Reza Muhammad")
    }

    func testSafeFilenameStaysInsideItsFolder() {
        XCTAssertEqual(MobileFormatting.safeFilename("report.pdf"), "report.pdf")
        XCTAssertEqual(MobileFormatting.safeFilename("../../etc/passwd"), "_.._etc_passwd")
        XCTAssertEqual(MobileFormatting.safeFilename(".hidden"), "hidden")
        XCTAssertEqual(MobileFormatting.safeFilename("  "), "attachment")
        XCTAssertEqual(MobileFormatting.safeFilename("a:b\\c.txt"), "a_b_c.txt")
        let long = MobileFormatting.safeFilename(String(repeating: "x", count: 300) + ".pdf")
        XCTAssertEqual(long.count, 120)
        XCTAssertTrue(long.hasSuffix(".pdf"))
    }

    func testAttachmentURL() {
        let endpoint = MobileEndpoint(rawValue: "mail.example.com")
        XCTAssertEqual(
            endpoint.attachmentURL(id: "abc-123")?.absoluteString,
            "https://mail.example.com/attachments/abc-123"
        )
        XCTAssertNil(endpoint.attachmentURL(id: "../graphql"))
        XCTAssertNil(endpoint.attachmentURL(id: ""))
    }

    func testAliasesAreAlsoMe() {
        let identity = MailIdentity(account: "me@example.com", aliases: [" Hello@Example.org "])
        let alias = MobileFixtures.participant("Reza", "hello@example.org")
        XCTAssertEqual(MobileFormatting.displayName(alias, account: identity), "Me")
        XCTAssertFalse(MailIdentity(account: nil).contains(""))
    }

    #if canImport(CryptoKit)
    func testGravatarURLHashesTheNormalizedAddress() {
        XCTAssertEqual(
            MobileFormatting.gravatarURL(for: " Ada@Example.com ", size: 80)?.absoluteString,
            "https://gravatar.com/avatar/"
                + "b5fc85e55755f9e0d030a10ab4429b6b2944855f9a0d60077fe832becbc41d72?s=80&d=404"
        )
        XCTAssertNil(MobileFormatting.gravatarURL(for: "not an address"))
    }
    #endif

    func testSenderLineCountsEachPersonOnce() {
        let me = MobileFixtures.participant(nil, "me@example.com")
        let ada = MobileFixtures.participant("Ada Lovelace", "ada@example.com")
        let grace = MobileFixtures.participant("Grace Hopper", "grace@example.com")
        XCTAssertEqual(
            MobileFormatting.senderLine([ada, me, ada, me], account: "me@example.com"),
            "Ada Lovelace, Me"
        )
        XCTAssertEqual(
            MobileFormatting.senderLine([me, ada, grace], account: "me@example.com"),
            "Me, Ada Lovelace +1"
        )
        XCTAssertEqual(MobileFormatting.senderLine([], account: "me@example.com"), "No sender")
    }

    func testRecipientSummaryUsesFirstNames() {
        let me = MobileFixtures.participant(nil, "me@example.com")
        let daniela = MobileFixtures.participant("Daniela Costa", "daniela@example.com")
        let bare = MobileFixtures.participant(nil, "info@example.com")
        let ada = MobileFixtures.participant("Ada Lovelace", "ada@example.com")
        XCTAssertEqual(MobileFormatting.recipientSummary([], account: "me@example.com"), "")
        XCTAssertEqual(MobileFormatting.recipientSummary([me], account: "me@example.com"), "Me")
        XCTAssertEqual(
            MobileFormatting.recipientSummary([me, daniela], account: "me@example.com"),
            "Me & Daniela"
        )
        XCTAssertEqual(
            MobileFormatting.recipientSummary([me, daniela, bare, ada], account: "me@example.com"),
            "Me, Daniela & 2 more"
        )
    }

    func testInitials() {
        XCTAssertEqual(
            MobileFormatting.initials(MobileFixtures.participant("Matheus Freitas", "m@example.com")),
            "MF"
        )
        XCTAssertEqual(
            MobileFormatting.initials(MobileFixtures.participant("ada", "ada@example.com")),
            "A"
        )
        XCTAssertEqual(
            MobileFormatting.initials(MobileFixtures.participant(nil, "support@example.com")),
            "S"
        )
    }

    func testCounterpartIsTheLatestOtherSender() {
        let thread = MobileFixtures.thread()
        XCTAssertEqual(
            MobileFormatting.counterpart(of: thread, account: "me@example.com")?.email,
            "ada@example.com"
        )
        XCTAssertEqual(
            MobileFormatting.counterpart(of: thread, account: "ada@example.com")?.email,
            "me@example.com"
        )
    }

    func testReplySubjectNeverStacksRe() {
        XCTAssertEqual(MobileFormatting.replySubject("Budget"), "Re: Budget")
        XCTAssertEqual(MobileFormatting.replySubject("Re: Budget"), "Re: Budget")
        XCTAssertEqual(MobileFormatting.replySubject("RE:  budget "), "RE:  budget")
        XCTAssertEqual(MobileFormatting.replySubject("   "), "Re:")
    }

    func testQuotedReplyQuotesEveryLineAndAttributesIt() {
        let message = MobileFixtures.message(body: "line one\nline two")
        let quoted = MobileFormatting.quotedReply(
            for: message,
            locale: MobileFixtures.locale,
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertTrue(quoted.contains("> line one"))
        XCTAssertTrue(quoted.contains("> line two"))
        XCTAssertTrue(quoted.contains("Ada Lovelace wrote:"))
        XCTAssertTrue(quoted.hasPrefix("\n\nOn "))
    }

    func testRetractCountdownRoundsUpAndDisappearsWhenClosed() {
        XCTAssertEqual(MobileFormatting.retractCountdown(4.2), "Retract 5s")
        XCTAssertEqual(MobileFormatting.retractCountdown(1), "Retract 1s")
        XCTAssertNil(MobileFormatting.retractCountdown(0))
        XCTAssertNil(MobileFormatting.retractCountdown(-2))
        XCTAssertNil(MobileFormatting.retractCountdown(nil))
    }

    func testUnreadCountLabelCapsAtNinetyNinePlus() {
        XCTAssertNil(MobileFormatting.unreadCountLabel(0))
        XCTAssertEqual(MobileFormatting.unreadCountLabel(7), "7")
        XCTAssertEqual(MobileFormatting.unreadCountLabel(99), "99")
        XCTAssertEqual(MobileFormatting.unreadCountLabel(120), "99+")
    }

    func testOutboxFormattingHasHonestFallbacks() {
        let empty = OutboxRecord(
            id: "id",
            draft: ComposeDraft(to: [], subject: "  ", bodyText: "x"),
            state: .scheduled,
            releaseAt: nil,
            createdAt: MobileFixtures.base,
            idempotencyKey: "schedule:id"
        )
        XCTAssertEqual(empty.minusEmailSubject, "(No subject)")
        XCTAssertEqual(empty.minusEmailRecipientLine, "")
        XCTAssertEqual(empty.minusEmailRetractWindowSeconds, 0)
    }


    // MARK: - A message's header in full

    func testHeaderLinesGiveNamesWithAddressesAndLeaveOutEmptyLists() {
        let message = MobileFixtures.message(
            from: MobileFixtures.participant("Ada Lovelace", "ada@example.com"),
            to: [
                MobileFixtures.participant("Reza Muhammad", "me@example.com"),
                MobileFixtures.participant(nil, "info@example.com"),
            ]
        )
        XCTAssertEqual(
            MobileFormatting.headerLines(of: message),
            [
                MessageHeaderLine(
                    label: "From",
                    people: [.init(name: "Ada Lovelace", email: "ada@example.com")]
                ),
                MessageHeaderLine(
                    label: "To",
                    people: [
                        .init(name: "Reza Muhammad", email: "me@example.com"),
                        .init(name: nil, email: "info@example.com"),
                    ]
                ),
            ]
        )
    }

    func testHeaderLinesListCopiesAndDoNotRepeatAnAddressGivenAsTheName() {
        let message = MobileFixtures.message(
            to: [MobileFixtures.participant("  ", "me@example.com")],
            cc: [MobileFixtures.participant("Team@Example.com", "team@example.com")]
        )
        let lines = MobileFormatting.headerLines(of: message)
        XCTAssertEqual(lines.map(\.label), ["From", "To", "Cc"])
        XCTAssertEqual(lines[1].people, [.init(name: nil, email: "me@example.com")])
        XCTAssertEqual(lines[2].people, [.init(name: nil, email: "team@example.com")])
    }

    func testFullDateHasTheDayTheYearAndTheTime() {
        let text = MobileFormatting.fullDate(
            Date(timeIntervalSince1970: 1_792_074_720),
            locale: Locale(identifier: "en_GB"),
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertTrue(text.contains("2026"), text)
        XCTAssertTrue(text.contains("15"), text)
        XCTAssertTrue(text.contains("Oct"), text)
        XCTAssertTrue(text.contains("32"), text)
    }
}
