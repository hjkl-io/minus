import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileReplyTests: XCTestCase {
    func testReplyComesFromTheAliasTheMailWasSentTo() {
        let thread = MobileFixtures.thread(messages: [
            MobileFixtures.message(to: [MobileFixtures.participant(nil, "Hello@Example.org")]),
        ])
        let aliases = ["me@example.com", "hello@example.org"]
        XCTAssertEqual(MobileReply.replySender(for: thread, aliases: aliases), "hello@example.org")
        XCTAssertNil(MobileReply.replySender(for: thread, aliases: []))
        XCTAssertNil(MobileReply.replySender(for: thread, aliases: ["other@example.org"]))

        let reply = MobileReply.replyAllDraft(
            for: thread,
            accountEmail: "me@example.com",
            aliases: aliases
        )
        XCTAssertEqual(reply.from, "hello@example.org")
        XCTAssertEqual(reply.to, ["ada@example.com"])
        XCTAssertEqual(reply.cc, [], "an alias is not copied on its own reply")
    }

    private let timeZone = TimeZone(identifier: "UTC")!

    func testReplyTargetsTheLastOtherSender() {
        let thread = MobileFixtures.thread()
        let draft = MobileReply.draft(
            for: thread,
            accountEmail: "me@example.com",
            locale: MobileFixtures.locale,
            timeZone: timeZone
        )
        XCTAssertEqual(draft.to, ["ada@example.com"])
        XCTAssertEqual(draft.subject, "Re: Quarterly budget")
        XCTAssertEqual(draft.inReplyToMessageId, "message-2")
        XCTAssertFalse(draft.sendAndArchive)
        XCTAssertTrue(draft.bodyText.contains("> Thanks, looking now."))
    }

    func testReplyAllKeepsTheOtherRecipientsInCc() {
        let thread = MobileFixtures.thread(
            messages: [
                MobileFixtures.message(
                    from: MobileFixtures.participant("Ada Lovelace", "ada@example.com"),
                    to: [
                        MobileFixtures.participant(nil, "me@example.com"),
                        MobileFixtures.participant("Grace", "grace@example.com"),
                        MobileFixtures.participant(nil, " ADA@example.com "),
                    ]
                ),
            ]
        )
        let draft = MobileReply.replyAllDraft(
            for: thread,
            accountEmail: "me@example.com",
            locale: MobileFixtures.locale,
            timeZone: timeZone
        )
        XCTAssertEqual(draft.to, ["ada@example.com"])
        XCTAssertEqual(draft.cc, ["grace@example.com"])
        XCTAssertEqual(draft.inReplyToMessageId, "message-1")
    }

    func testForwardHasNoRecipientsAndTheOriginalBelow() {
        let thread = MobileFixtures.thread()
        let draft = MobileReply.forwardDraft(
            for: thread,
            locale: MobileFixtures.locale,
            timeZone: timeZone
        )
        XCTAssertTrue(draft.to.isEmpty)
        // Sent as following the last message, so it joins the thread.
        XCTAssertEqual(draft.inReplyToMessageId, thread.messages.last?.id)
        XCTAssertEqual(draft.subject, "Fwd: Quarterly budget")
        XCTAssertTrue(draft.bodyText.contains("---------- Forwarded message ----------"))
        XCTAssertTrue(draft.bodyText.contains("From: me@example.com"))
        XCTAssertTrue(draft.bodyText.contains("To: Ada Lovelace <ada@example.com>"))
        XCTAssertTrue(draft.bodyText.hasSuffix("Thanks, looking now."))
        XCTAssertFalse(MobileReply.isSendable(draft))
    }

    func testForwardCarriesTheAttachmentsOfTheMessageItQuotes() {
        let thread = MobileFixtures.thread(messages: [
            MobileFixtures.message(
                attachments: [MobileFixtures.attachment(id: "attachment-old", filename: "Old.pdf")]
            ),
            MobileFixtures.message(
                id: "message-2",
                body: "The numbers are attached.",
                offset: 60,
                attachments: [
                    MobileFixtures.attachment(id: "attachment-1", filename: "Budget.xlsx", sizeBytes: 52_000),
                    MobileFixtures.attachment(
                        id: "attachment-2",
                        filename: "Chart.png",
                        contentType: "image/png",
                        sizeBytes: 9_000
                    ),
                ]
            ),
        ])
        let draft = MobileReply.forwardDraft(for: thread, locale: MobileFixtures.locale, timeZone: timeZone)

        // The last message is the one quoted, so it is the one whose files go along.
        XCTAssertTrue(draft.bodyText.hasSuffix("The numbers are attached."))
        XCTAssertEqual(draft.attachments.map(\.filename), ["Budget.xlsx", "Chart.png"])
        XCTAssertEqual(draft.attachments.map(\.sizeBytes), [52_000, 9_000])
        XCTAssertEqual(draft.attachments.map(\.contentType), ["application/pdf", "image/png"])
        XCTAssertEqual(draft.forwardAttachmentIds, ["attachment-1", "attachment-2"])
        XCTAssertNil(draft.attachmentUploadIds)
        XCTAssertTrue(MobileAttachments.fileIDs(of: draft.attachments).isEmpty, "the phone keeps no file for these")
        XCTAssertEqual(Set(draft.attachments.map(\.id)).count, 2)
    }

    func testRepliesDoNotCarryTheAttachments() {
        let thread = MobileFixtures.thread(messages: [
            MobileFixtures.message(attachments: [MobileFixtures.attachment()]),
        ])
        XCTAssertTrue(MobileReply.draft(for: thread, accountEmail: "me@example.com").attachments.isEmpty)
        XCTAssertTrue(MobileReply.replyAllDraft(for: thread, accountEmail: "me@example.com").attachments.isEmpty)
    }

    func testForwardSubjectDoesNotDoublePrefix() {
        XCTAssertEqual(MobileReply.forwardSubject("Fwd: Plans"), "Fwd: Plans")
        XCTAssertEqual(MobileReply.forwardSubject("FW: Plans"), "FW: Plans")
        XCTAssertEqual(MobileReply.forwardSubject("  Plans "), "Fwd: Plans")
        XCTAssertEqual(MobileReply.forwardSubject(""), "Fwd:")
    }

    func testReplyFallsBackToAParticipantWhenTheThreadEndsWithYou() {
        let thread = MobileFixtures.thread(
            messages: [
                MobileFixtures.message(),
                MobileFixtures.message(
                    id: "message-2",
                    from: MobileFixtures.participant(nil, "me@example.com"),
                    to: [MobileFixtures.participant("Ada Lovelace", "ada@example.com")],
                    offset: 60
                ),
            ]
        )
        XCTAssertEqual(
            MobileReply.replyRecipient(for: thread, accountEmail: "me@example.com"),
            "ada@example.com"
        )
    }

    func testReplyIgnoresAccountCasingAndWhitespace() {
        let thread = MobileFixtures.thread(
            messages: [
                MobileFixtures.message(
                    from: MobileFixtures.participant(nil, " ME@Example.com ")
                ),
                MobileFixtures.message(
                    id: "message-2",
                    from: MobileFixtures.participant("Grace", "grace@example.com"),
                    offset: 30
                ),
            ]
        )
        XCTAssertEqual(
            MobileReply.replyRecipient(for: thread, accountEmail: "me@example.com"),
            "grace@example.com"
        )
    }

    func testReplySubjectDoesNotDoublePrefix() {
        let thread = MobileFixtures.thread(subject: "Re: Quarterly budget")
        let draft = MobileReply.draft(for: thread, accountEmail: "me@example.com")
        XCTAssertEqual(draft.subject, "Re: Quarterly budget")
    }

    func testDraftIsSendableOnlyWithAnAddressAndABody() {
        XCTAssertFalse(MobileReply.isSendable(ComposeDraft(to: [], bodyText: "hi")))
        XCTAssertEqual(MobileReply.missing(from: ComposeDraft(to: [], bodyText: "hi")), .recipient)
        XCTAssertEqual(MobileReply.missing(from: ComposeDraft(to: ["ada@"], bodyText: "hi")), .address)
        XCTAssertEqual(MobileReply.missing(from: ComposeDraft(to: ["ada@example.com"], bodyText: " ")), .message)
        XCTAssertNil(MobileReply.missing(from: ComposeDraft(to: ["ada@example.com"], bodyText: "hi")))
        XCTAssertFalse(MobileReply.isSendable(ComposeDraft(to: ["ada@example.com"], bodyText: "   ")))
        XCTAssertFalse(MobileReply.isSendable(ComposeDraft(to: ["ada"], bodyText: "hi")))
        XCTAssertFalse(MobileReply.isSendable(ComposeDraft(to: ["@example.com"], bodyText: "hi")))
        XCTAssertTrue(
            MobileReply.isSendable(ComposeDraft(to: [" ada@example.com "], bodyText: "hi"))
        )
    }

    func testAnAttachmentIsEnoughOfAMessageToSend() {
        let file = MobileFixtures.file()
        let signature = "Me\nExample Ltd"
        let signed = MobileSignature.body(typed: "", signature: signature, quoted: "")

        XCTAssertTrue(
            MobileReply.isSendable(ComposeDraft(to: ["ada@example.com"], attachments: [file]))
        )
        XCTAssertTrue(
            MobileReply.isSendable(
                ComposeDraft(to: ["ada@example.com"], bodyText: signed, attachments: [file]),
                signature: signature
            )
        )
        // Untouched and with nothing attached, there is still no message.
        XCTAssertFalse(
            MobileReply.isSendable(
                ComposeDraft(to: ["ada@example.com"], bodyText: signed),
                signature: signature
            )
        )
        XCTAssertFalse(MobileReply.isSendable(ComposeDraft(to: ["ada@example.com"])))
        // An attachment does not stand in for a recipient.
        XCTAssertFalse(MobileReply.isSendable(ComposeDraft(to: [], attachments: [file])))
        XCTAssertFalse(MobileReply.isSendable(ComposeDraft(to: ["ada"], attachments: [file])))
    }

    func testEmptyThreadStillProducesAUsableDraft() {
        let thread = MailThread(
            id: "t",
            subject: "",
            participants: [],
            labels: [],
            lastMessageAt: MobileFixtures.stamp(),
            unread: false,
            starred: false,
            messages: []
        )
        let draft = MobileReply.draft(for: thread, accountEmail: nil)
        XCTAssertEqual(draft.to, [])
        XCTAssertEqual(draft.subject, "Re:")
        XCTAssertEqual(draft.bodyText, "")
        XCTAssertNil(draft.inReplyToMessageId)
    }
}
