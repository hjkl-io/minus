import MinusEmailCore
import XCTest
@testable import MinusEmailIOS

final class MobileDraftsTests: XCTestCase {
    private let quote = "\n\nOn Oct 9, Ada Lovelace wrote:\n> Hello"
    private let signature = "Me\nExample Ltd"

    private var blank: ComposeDraft {
        ComposeDraft(to: [], sendAndArchive: false)
    }

    private var reply: ComposeDraft {
        ComposeDraft(
            to: ["ada@example.com"],
            subject: "Re: Quarterly budget",
            bodyText: quote,
            inReplyToMessageId: "message-2",
            sendAndArchive: false
        )
    }

    /// The reply as the composer shows it before anything is typed.
    private func untouchedReply(signature: String) -> ComposeDraft {
        var draft = reply
        draft.bodyText = MobileSignature.body(typed: "", signature: signature, quoted: quote)
        return draft
    }

    private func saved(
        id: String = "draft-1",
        draft: ComposeDraft? = nil,
        kind: SavedDraft.Kind = .reply,
        threadId: String? = "thread-1",
        messageId: String? = "message-2",
        isInline: Bool = false,
        signature: String = "",
        opening: ComposeDraft? = nil,
        updatedAt: Date = MobileFixtures.base
    ) -> SavedDraft {
        SavedDraft(
            id: id,
            draft: draft ?? untouchedReply(signature: signature),
            kind: kind,
            threadId: threadId,
            messageId: messageId,
            isInline: isInline,
            signature: signature,
            opening: opening ?? reply,
            updatedAt: updatedAt
        )
    }

    // MARK: - What is worth saving

    func testAnUntouchedNewMessageIsNotADraft() {
        XCTAssertFalse(MobileDrafts.isWorthSaving(blank, opening: blank))

        var signed = blank
        signed.bodyText = MobileSignature.body(typed: "", signature: signature, quoted: "")
        XCTAssertFalse(MobileDrafts.isWorthSaving(signed, opening: blank, signature: signature))

        // A blank line more or less is not writing.
        signed.bodyText = "\n\n\n" + signature + "\n"
        XCTAssertFalse(MobileDrafts.isWorthSaving(signed, opening: blank, signature: signature))
        var spaces = blank
        spaces.subject = "  "
        spaces.bodyText = " \n"
        XCTAssertFalse(MobileDrafts.isWorthSaving(spaces, opening: blank))
    }

    func testANewMessageWithAnythingInItIsADraft() {
        var to = blank
        to.to = ["ada@example.com"]
        XCTAssertTrue(MobileDrafts.isWorthSaving(to, opening: blank))

        var cc = blank
        cc.cc = ["ada@example.com"]
        XCTAssertTrue(MobileDrafts.isWorthSaving(cc, opening: blank))

        var bcc = blank
        bcc.bcc = ["ada@example.com"]
        XCTAssertTrue(MobileDrafts.isWorthSaving(bcc, opening: blank))

        var subject = blank
        subject.subject = "Lunch"
        XCTAssertTrue(MobileDrafts.isWorthSaving(subject, opening: blank))

        var body = blank
        body.bodyText = MobileSignature.body(typed: "Hello", signature: signature, quoted: "")
        XCTAssertTrue(MobileDrafts.isWorthSaving(body, opening: blank, signature: signature))
    }

    func testAReplyAsTheComposerOpenedItIsNotADraft() {
        XCTAssertFalse(MobileDrafts.isWorthSaving(untouchedReply(signature: ""), opening: reply))
        XCTAssertFalse(
            MobileDrafts.isWorthSaving(
                untouchedReply(signature: signature),
                opening: reply,
                signature: signature
            )
        )
    }

    func testAReplyTheWriterChangedIsADraft() {
        var typed = reply
        typed.bodyText = MobileSignature.body(typed: "Thanks!", signature: signature, quoted: quote)
        XCTAssertTrue(MobileDrafts.isWorthSaving(typed, opening: reply, signature: signature))

        var copied = untouchedReply(signature: signature)
        copied.cc = ["grace@example.com"]
        XCTAssertTrue(MobileDrafts.isWorthSaving(copied, opening: reply, signature: signature))

        var retitled = untouchedReply(signature: signature)
        retitled.subject = "Re: Budget"
        XCTAssertTrue(MobileDrafts.isWorthSaving(retitled, opening: reply, signature: signature))

        var trimmedQuote = untouchedReply(signature: signature)
        trimmedQuote.bodyText = String(trimmedQuote.bodyText.dropLast(3))
        XCTAssertTrue(MobileDrafts.isWorthSaving(trimmedQuote, opening: reply, signature: signature))

        var unsigned = untouchedReply(signature: signature)
        unsigned.bodyText = quote
        XCTAssertTrue(MobileDrafts.isWorthSaving(unsigned, opening: reply, signature: signature))
    }

    func testAttachingAFileMakesADraft() {
        var attached = blank
        attached.attachments = [MobileFixtures.file()]
        XCTAssertTrue(MobileDrafts.isWorthSaving(attached, opening: blank))

        var signedAndAttached = untouchedReply(signature: signature)
        signedAndAttached.attachments = [MobileFixtures.file()]
        XCTAssertTrue(MobileDrafts.isWorthSaving(signedAndAttached, opening: reply, signature: signature))
    }

    func testAForwardIsADraftOnceAnAttachmentIsTakenOff() {
        let thread = MobileFixtures.thread(messages: [
            MobileFixtures.message(attachments: [
                MobileFixtures.attachment(id: "attachment-1"),
                MobileFixtures.attachment(id: "attachment-2", filename: "Chart.png"),
            ]),
        ])
        let forward = MobileReply.forwardDraft(for: thread)
        XCTAssertFalse(MobileDrafts.isWorthSaving(forward, opening: forward))

        var fewer = forward
        fewer.attachments.removeLast()
        XCTAssertTrue(MobileDrafts.isWorthSaving(fewer, opening: forward))
    }

    func testUploadingAFileIsNotWriting() {
        var opening = blank
        opening.attachments = [MobileFixtures.file()]
        var uploaded = opening
        uploaded.attachments[0].uploadId = "upload-1"
        XCTAssertFalse(MobileDrafts.isWorthSaving(uploaded, opening: opening))
    }

    func testChoosingAnotherSenderIsNotWriting() throws {
        var draft = untouchedReply(signature: signature)
        draft.from = "hello@example.org"
        draft.bodyText = try XCTUnwrap(
            MobileSignature.swapping(signature, for: "The team", in: draft.bodyText, quoted: quote)
        )
        XCTAssertFalse(MobileDrafts.isWorthSaving(draft, opening: reply, signature: "The team"))

        draft.bodyText = MobileSignature.body(typed: "Thanks!", signature: "The team", quoted: quote)
        XCTAssertTrue(MobileDrafts.isWorthSaving(draft, opening: reply, signature: "The team"))
    }

    func testTheRepliesAndForwardsTheAppMakesAreNotDraftsUntilChanged() {
        let thread = MobileFixtures.thread()
        let openings = [
            MobileReply.draft(for: thread, accountEmail: "me@example.com"),
            MobileReply.replyAllDraft(for: thread, accountEmail: "me@example.com"),
            MobileReply.forwardDraft(for: thread),
        ]
        for opening in openings {
            // The composer's fields and back, as when it is closed untouched.
            var fields = MobileComposerFields(opening)
            fields.body = MobileSignature.body(typed: "", signature: signature, quoted: opening.bodyText)
            let untouched = fields.draft(inReplyToMessageId: opening.inReplyToMessageId)
            XCTAssertFalse(MobileDrafts.isWorthSaving(untouched, opening: opening, signature: signature))

            fields.to = MobileRecipients.applying(
                Contact(name: "Grace Hopper", email: "grace@example.com"),
                to: fields.to
            )
            let addressed = fields.draft(inReplyToMessageId: opening.inReplyToMessageId)
            XCTAssertTrue(MobileDrafts.isWorthSaving(addressed, opening: opening, signature: signature))
        }
    }

    // MARK: - What was typed

    func testTypedTextLeavesOutTheQuotedMailAndTheSignature() {
        XCTAssertEqual(
            MobileDrafts.typedText(
                in: MobileSignature.body(typed: "Thanks!", signature: signature, quoted: quote),
                signature: signature,
                quote: quote
            ),
            "Thanks!"
        )
        XCTAssertEqual(
            MobileDrafts.typedText(in: "Thanks!" + quote, signature: "", quote: quote),
            "Thanks!"
        )
        XCTAssertEqual(
            MobileDrafts.typedText(
                in: MobileSignature.body(typed: "", signature: signature, quoted: quote),
                signature: signature,
                quote: quote
            ),
            ""
        )
        XCTAssertEqual(
            MobileDrafts.typedText(
                in: MobileSignature.body(typed: "Hello", signature: signature, quoted: ""),
                signature: signature,
                quote: ""
            ),
            "Hello"
        )
    }

    func testQuotedMailTheWriterEditedCountsAsTyped() {
        let body = MobileSignature.body(typed: "Thanks!", signature: signature, quoted: quote)
        XCTAssertEqual(
            MobileDrafts.typedText(in: String(body.dropLast(1)), signature: signature, quote: quote),
            "Thanks!\n\nOn Oct 9, Ada Lovelace wrote:\n> Hell"
        )
    }

    // MARK: - The Drafts list

    func testARowSaysWhoTheDraftIsToItsSubjectAndWhatWasTyped() {
        var draft = reply
        draft.cc = ["grace@example.com"]
        draft.bcc = ["boss@example.com"]
        draft.bodyText = MobileSignature.body(
            typed: "Thanks!\nSee you   on Friday.",
            signature: signature,
            quoted: quote
        )
        let row = MobileDraftRow(saved(draft: draft, signature: signature))

        XCTAssertEqual(row.id, "draft-1")
        XCTAssertEqual(row.recipients, "ada@example.com, grace@example.com, boss@example.com")
        XCTAssertEqual(row.subject, "Re: Quarterly budget")
        XCTAssertEqual(row.preview, "Thanks! See you on Friday.")
        XCTAssertFalse(row.isInline)
        XCTAssertFalse(row.hasAttachments)
    }

    func testARowSaysThatTheDraftHasAttachments() {
        var draft = reply
        draft.attachments = [MobileFixtures.file()]
        XCTAssertTrue(MobileDraftRow(saved(draft: draft)).hasAttachments)
    }

    func testARowSaysSoWhenThereAreNoRecipientsAndNoSubject() {
        var draft = blank
        draft.subject = "  "
        draft.bodyText = MobileSignature.body(typed: "Hello", signature: signature, quoted: "")
        let row = MobileDraftRow(
            saved(draft: draft, kind: .new, threadId: nil, messageId: nil, signature: signature, opening: blank)
        )

        XCTAssertEqual(row.recipients, "No recipients")
        XCTAssertEqual(row.subject, "(No subject)")
        XCTAssertEqual(row.preview, "Hello")
    }

    func testARowWithOnlyRecipientsHasNoPreview() {
        var draft = untouchedReply(signature: signature)
        draft.cc = ["grace@example.com"]
        let row = MobileDraftRow(saved(draft: draft, signature: signature))
        XCTAssertEqual(row.preview, "")
    }

    func testAPreviewIsOnlyTheStartOfALongMessage() {
        var draft = blank
        draft.bodyText = String(repeating: "a", count: 400)
        let row = MobileDraftRow(saved(draft: draft, kind: .new, threadId: nil, messageId: nil, opening: blank))
        XCTAssertEqual(row.preview.count, MobileDraftRow.previewLimit)
    }

    func testARowDatesTheDraftAsTheMailListDoes() {
        let changed = MobileFixtures.date(-3 * 86_400)
        let row = MobileDraftRow(saved(updatedAt: changed))
        XCTAssertEqual(row.updatedAt, changed)
        XCTAssertEqual(
            row.dateLabel(
                now: MobileFixtures.base,
                calendar: MobileFixtures.calendar,
                locale: MobileFixtures.locale
            ),
            MobileFormatting.listRowDate(
                changed,
                now: MobileFixtures.base,
                calendar: MobileFixtures.calendar,
                locale: MobileFixtures.locale
            )
        )
    }

    func testSavingPutsTheDraftChangedLastFirst() {
        let first = saved(id: "a", updatedAt: MobileFixtures.date(0))
        let second = saved(id: "b", updatedAt: MobileFixtures.date(60))

        let one = MobileDrafts.list([], saving: first)
        XCTAssertEqual(one, [first])
        let two = MobileDrafts.list(one, saving: second)
        XCTAssertEqual(two.map(\.id), ["b", "a"])

        var changed = first
        changed.draft.subject = "Re: Budget"
        changed.updatedAt = MobileFixtures.date(120)
        let three = MobileDrafts.list(two, saving: changed)
        XCTAssertEqual(three, [changed, second])
    }

    func testSavingADraftAgainWithNothingChangedKeepsItsTime() {
        let first = saved(id: "a", updatedAt: MobileFixtures.date(0))
        let second = saved(id: "b", updatedAt: MobileFixtures.date(60))
        var again = first
        again.updatedAt = MobileFixtures.date(300)

        XCTAssertEqual(MobileDrafts.list([second, first], saving: again), [second, first])
    }

    // MARK: - Taking a draft up again

    func testAThreadsReplyPicksUpTheComposerDraftForTheSameMessageAndKind() {
        let inline = MobileDrafts.savedInlineReply(
            "Sounds good",
            reply: reply,
            all: false,
            threadID: "thread-1",
            messageID: "message-2",
            signature: "",
            updatedAt: MobileFixtures.date(200)
        )
        let drafts = [
            inline,
            saved(id: "reply-new", kind: .reply, messageId: "message-2", updatedAt: MobileFixtures.date(120)),
            saved(id: "forward", kind: .forward, messageId: "message-2", updatedAt: MobileFixtures.date(60)),
            saved(id: "reply-old", kind: .reply, messageId: "message-1"),
            saved(id: "elsewhere", kind: .replyAll, threadId: "thread-2", messageId: "message-2"),
            saved(id: "new", kind: .new, threadId: nil, messageId: nil, opening: blank),
        ]

        func found(_ kind: SavedDraft.Kind, _ threadID: String, _ messageID: String?) -> String? {
            MobileDrafts.composerDraft(in: drafts, kind: kind, threadID: threadID, messageID: messageID)?.id
        }
        XCTAssertEqual(found(.reply, "thread-1", "message-2"), "reply-new")
        XCTAssertEqual(found(.forward, "thread-1", "message-2"), "forward")
        XCTAssertEqual(found(.reply, "thread-1", "message-1"), "reply-old")
        XCTAssertNil(found(.replyAll, "thread-1", "message-2"))
        // A newer message in the thread starts a new reply.
        XCTAssertNil(found(.reply, "thread-1", "message-3"))
        XCTAssertNil(found(.reply, "thread-2", "message-2"))

        XCTAssertEqual(MobileDrafts.inlineReply(in: drafts, threadID: "thread-1"), inline)
        XCTAssertNil(MobileDrafts.inlineReply(in: drafts, threadID: "thread-2"))
    }

    func testAnInlineReplyIsSavedWithItsThreadAndOnlyTheTypedText() {
        var all = reply
        all.cc = ["grace@example.com"]
        let inline = MobileDrafts.savedInlineReply(
            "Sounds good",
            reply: all,
            all: true,
            threadID: "thread-1",
            messageID: "message-2",
            signature: signature,
            updatedAt: MobileFixtures.base
        )

        XCTAssertEqual(inline.id, MobileDrafts.inlineID(threadID: "thread-1"))
        XCTAssertTrue(inline.isInline)
        XCTAssertEqual(inline.kind, .replyAll)
        XCTAssertEqual(inline.threadId, "thread-1")
        XCTAssertEqual(inline.messageId, "message-2")
        XCTAssertEqual(inline.draft.bodyText, "Sounds good")
        XCTAssertEqual(inline.draft.inReplyToMessageId, "message-2")
        XCTAssertEqual(inline.quote, quote)
        XCTAssertEqual(inline.signature, signature)

        let row = MobileDraftRow(inline)
        XCTAssertTrue(row.isInline)
        XCTAssertEqual(row.recipients, "ada@example.com, grace@example.com")
        XCTAssertEqual(row.subject, "Re: Quarterly budget")
        XCTAssertEqual(row.preview, "Sounds good")
    }

    func testOnlyTextMakesAnInlineReplyWorthKeeping() {
        XCTAssertTrue(MobileDrafts.isBlank(""))
        XCTAssertTrue(MobileDrafts.isBlank(" \n"))
        XCTAssertFalse(MobileDrafts.isBlank("ok"))
    }

    func testADraftGoesBackIntoTheComposerAsItWasLeft() {
        let draft = ComposeDraft(
            to: ["ada@example.com", "grace@example.com"],
            cc: ["team@example.com"],
            bcc: ["boss@example.com"],
            subject: "Re: Quarterly budget",
            bodyText: MobileSignature.body(typed: "Thanks!", signature: signature, quoted: quote),
            inReplyToMessageId: "message-2",
            sendAndArchive: false,
            from: "hello@example.org",
            attachments: [
                MobileFixtures.file(id: "local-1"),
                MobileFixtures.file(id: "local-2", filename: "Photo 1.jpg", contentType: "image/jpeg"),
            ]
        )
        let fields = MobileComposerFields(draft)

        XCTAssertEqual(fields.to, "ada@example.com, grace@example.com")
        XCTAssertEqual(fields.cc, "team@example.com")
        XCTAssertEqual(fields.bcc, "boss@example.com")
        XCTAssertEqual(fields.from, "hello@example.org")
        XCTAssertEqual(fields.subject, "Re: Quarterly budget")
        XCTAssertEqual(fields.body, draft.bodyText)
        XCTAssertEqual(fields.attachments.map(\.id), ["local-1", "local-2"])
        // Read back, the fields are the message that was saved.
        XCTAssertEqual(fields.draft(inReplyToMessageId: "message-2"), draft)
    }

    func testTheComposersFieldsAreReadAsAddressesBetweenCommasOrSemicolons() {
        let fields = MobileComposerFields(
            to: "ada@example.com; grace@example.com, ",
            cc: " ",
            subject: "Lunch",
            body: "Friday?"
        )
        let draft = fields.draft()

        XCTAssertEqual(draft.to, ["ada@example.com", "grace@example.com"])
        XCTAssertTrue(draft.cc.isEmpty)
        XCTAssertTrue(draft.bcc.isEmpty)
        XCTAssertNil(draft.from)
        XCTAssertNil(draft.inReplyToMessageId)
        XCTAssertFalse(draft.sendAndArchive)
    }

    func testEachKindOfMessageHasTheComposersTitle() {
        XCTAssertEqual(MobileDrafts.title(for: .new), "New message")
        XCTAssertEqual(MobileDrafts.title(for: .reply), "Reply")
        XCTAssertEqual(MobileDrafts.title(for: .replyAll), "Reply all")
        XCTAssertEqual(MobileDrafts.title(for: .forward), "Forward")
    }

    // MARK: - Drafts kept with the mail service

    private func theirs(
        id: String,
        messageId: String = "m-1",
        threadId: String? = nil,
        to: [String] = ["ada@example.com"],
        subject: String = "Lunch",
        body: String = "Shall we?",
        hasAttachments: Bool = false,
        at seconds: TimeInterval = 600
    ) -> MailDraft {
        MailDraft(
            id: id,
            messageId: messageId,
            threadId: threadId,
            inReplyToMessageId: threadId == nil ? nil : "message-7",
            to: to,
            cc: [],
            bcc: [],
            from: nil,
            subject: subject,
            bodyText: body,
            hasAttachments: hasAttachments,
            updatedAt: GraphQLDateTime(MobileFixtures.base.addingTimeInterval(seconds))
        )
    }

    func testADraftGoesToTheServiceAsItsText() {
        var draft = saved(draft: reply)
        draft.remoteId = "r-1"
        draft.draft.to = [" ada@example.com ", ""]
        let input = MobileDrafts.upload(of: draft)
        XCTAssertEqual(input.id, "r-1")
        XCTAssertEqual(input.to, ["ada@example.com"])
        XCTAssertEqual(input.subject, "Re: Quarterly budget")
        XCTAssertEqual(input.threadId, "thread-1")
        XCTAssertEqual(input.inReplyToMessageId, "message-2")
    }

    func testADraftWrittenElsewhereIsAdded() {
        let mine = saved(id: "mine", draft: blank, kind: .new, threadId: nil, messageId: nil)
        let result = MobileDrafts.reconciled(
            local: [mine],
            remote: [theirs(id: "r-1"), theirs(id: "r-2", threadId: "thread-9", at: 900)],
            complete: true
        )
        XCTAssertEqual(result.drafts.map(\.id), ["gmail:r-2", "gmail:r-1", "mine"])
        XCTAssertEqual(result.saved.map(\.id).sorted(), ["gmail:r-1", "gmail:r-2"])
        XCTAssertTrue(result.removed.isEmpty)
        let added = result.drafts[1]
        XCTAssertEqual(added.kind, .new)
        XCTAssertEqual(added.remoteId, "r-1")
        XCTAssertEqual(added.remoteMessageId, "m-1")
        XCTAssertEqual(added.draft.bodyText, "Shall we?")
        XCTAssertEqual(result.drafts[0].kind, .reply)
        XCTAssertEqual(result.drafts[0].threadId, "thread-9")
        XCTAssertEqual(result.drafts[0].draft.inReplyToMessageId, "message-7")

        // Read again with nothing new, nothing changes.
        let again = MobileDrafts.reconciled(
            local: result.drafts,
            remote: [theirs(id: "r-1"), theirs(id: "r-2", threadId: "thread-9", at: 900)],
            complete: true
        )
        XCTAssertTrue(again.isUnchanged)
        XCTAssertEqual(again.drafts, result.drafts)
    }

    func testADraftRewrittenElsewhereTakesThatTextAndKeepsItsFiles() {
        var mine = saved(id: "mine", draft: reply, signature: signature)
        mine.remoteId = "r-1"
        mine.remoteMessageId = "m-1"
        mine.draft.attachments = [ComposeAttachment(id: "file-1", filename: "a.txt", contentType: "text/plain", sizeBytes: 1)]
        let result = MobileDrafts.reconciled(
            local: [mine],
            remote: [theirs(id: "r-1", messageId: "m-2", subject: "Lunch on Friday", body: "Noon?")],
            complete: true
        )
        XCTAssertEqual(result.saved.count, 1)
        let changed = result.drafts[0]
        XCTAssertEqual(changed.id, "mine")
        XCTAssertEqual(changed.draft.subject, "Lunch on Friday")
        XCTAssertEqual(changed.draft.bodyText, "Noon?")
        XCTAssertEqual(changed.draft.attachments.map(\.id), ["file-1"])
        XCTAssertEqual(changed.remoteMessageId, "m-2")
        XCTAssertEqual(changed.signature, "")
        XCTAssertEqual(changed.threadId, "thread-1")
    }

    func testADraftTheServiceNoLongerHasGoesButOnlyWhenTheWholeListWasRead() {
        var mine = saved(id: "mine", draft: reply)
        mine.remoteId = "r-1"
        mine.remoteMessageId = "m-1"
        let never = saved(id: "local-only", draft: blank, kind: .new, threadId: nil, messageId: nil)

        let cut = MobileDrafts.reconciled(local: [mine, never], remote: [], complete: false)
        XCTAssertTrue(cut.isUnchanged)

        // Just written, the list may be behind.
        let soon = MobileDrafts.reconciled(
            local: [mine, never], remote: [], complete: true, now: MobileFixtures.base.addingTimeInterval(30)
        )
        XCTAssertTrue(soon.isUnchanged)

        let whole = MobileDrafts.reconciled(local: [mine, never], remote: [], complete: true)
        XCTAssertEqual(whole.removed, ["mine"])
        XCTAssertEqual(whole.drafts.map(\.id), ["local-only"])

        // Not while it is being written here.
        let busy = MobileDrafts.reconciled(local: [mine, never], remote: [], complete: true, busy: ["mine"])
        XCTAssertTrue(busy.isUnchanged)
    }

    func testADraftWithFilesFromElsewhereAndOneJustDeletedHereAreNotAdded() {
        let result = MobileDrafts.reconciled(
            local: [],
            remote: [theirs(id: "r-1", hasAttachments: true), theirs(id: "r-2")],
            complete: true,
            doomed: ["r-2"]
        )
        XCTAssertTrue(result.drafts.isEmpty)
        XCTAssertTrue(result.isUnchanged)

        // Files added elsewhere to one this device has: it is theirs now.
        var mine = saved(id: "mine", draft: reply)
        mine.remoteId = "r-1"
        mine.remoteMessageId = "m-1"
        let taken = MobileDrafts.reconciled(
            local: [mine],
            remote: [theirs(id: "r-1", messageId: "m-2", hasAttachments: true)],
            complete: true
        )
        XCTAssertEqual(taken.removed, ["mine"])
    }
}
