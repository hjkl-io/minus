import MinusEmailCore
import Foundation

extension MobileSampleMailbox {
    // MARK: - Mail

    static func person(_ name: String, _ email: String) -> Participant {
        Participant(name: name, email: email)
    }

    public static func threads(for account: Account, now: Date = Date()) -> [MailThread] {
        account.key == workKey ? workThreads(now: now) : personalThreads(now: now)
    }

    private static func personalThreads(now: Date) -> [MailThread] {
        let me = person(ownerName, personal.email)
        let mina = person("Mina Okafor", "mina@okafor.example")
        let books = person("Lakeside Books", "orders@lakesidebooks.example")
        let tomas = person("Tomás Rivera", "tomas@rivera.example")
        let harbor = person("Harbor Property Office", "office@harborproperty.example")
        let air = person("Skyline Air", "trips@skylineair.example")
        let dad = person("Peter Morgan", "peter@morgan.example")
        let bank = person("Brightwater Bank", "documents@brightwater.example")
        let home = personal.labels[0], travel = personal.labels[1], receipts = personal.labels[2]
        let to = personal.email

        return [
            thread(
                id: "sample-personal-1", subject: "Dinner on Friday?", participants: [mina, me],
                labels: [], unread: true, starred: false,
                messages: [
                    message("sample-personal-1a", "sample-personal-1", from: mina, to: to,
                            subject: "Dinner on Friday?",
                            body: """
                            Alex,

                            Are you free on Friday evening? There's a new place by the harbour, \
                            Olive & Thyme, and I managed to get a table for four at half past seven.

                            Mina
                            """,
                            at: now.addingTimeInterval(-26 * hour), unread: false),
                    message("sample-personal-1b", "sample-personal-1", from: me, to: mina.email,
                            subject: "Re: Dinner on Friday?",
                            body: "Yes, count me in. Shall I bring Sam along?",
                            at: now.addingTimeInterval(-25 * hour), unread: false),
                    message("sample-personal-1c", "sample-personal-1", from: mina, to: to,
                            subject: "Re: Dinner on Friday?",
                            body: """
                            Please do, that makes four. I'll send the address on the day.

                            Mina
                            """,
                            at: now.addingTimeInterval(-14 * minute), unread: true),
                ]
            ),
            thread(
                id: "sample-personal-2", subject: "Your order is on its way", participants: [books],
                labels: [receipts], unread: true, starred: false,
                messages: [
                    message("sample-personal-2a", "sample-personal-2", from: books, to: to,
                            subject: "Your order is on its way",
                            body: """
                            Your order 20417 has left our shop.

                            The Salt Path Atlas, 1 copy
                            A Field Guide to Quiet Mornings, 1 copy

                            It should reach you in two to three working days.
                            """,
                            html: orderHTML,
                            at: now.addingTimeInterval(-68 * minute), unread: true),
                ]
            ),
            thread(
                id: "sample-personal-3", subject: "Trail run on Sunday, 7am", participants: [tomas],
                labels: [], unread: false, starred: true,
                messages: [
                    message("sample-personal-3a", "sample-personal-3", from: tomas, to: to,
                            subject: "Trail run on Sunday, 7am",
                            body: """
                            Meeting at the north car park at seven. The loop is about twelve \
                            kilometres and mostly shaded. Bring water, the café doesn't open until nine.
                            """,
                            at: now.addingTimeInterval(-3 * hour - 20 * minute), unread: false),
                ]
            ),
            thread(
                id: "sample-personal-4", subject: "Lease renewal: signed copy attached",
                participants: [harbor], labels: [home], unread: false, starred: false,
                messages: [
                    message("sample-personal-4a", "sample-personal-4", from: harbor, to: to,
                            subject: "Lease renewal: signed copy attached",
                            body: """
                            Dear Alex,

                            The countersigned lease for the coming year is attached. The rent is \
                            unchanged and the new term starts on the first of next month.

                            Harbor Property Office
                            """,
                            at: now.addingTimeInterval(-22 * hour),
                            unread: false,
                            files: [file("sample-file-lease", "Lease 2027 signed.pdf", "application/pdf", 418_000)]),
                ]
            ),
            thread(
                id: "sample-personal-5", subject: "Your trip to Lisbon is confirmed",
                participants: [air], labels: [travel], unread: false, starred: true,
                messages: [
                    message("sample-personal-5a", "sample-personal-5", from: air, to: to,
                            subject: "Your trip to Lisbon is confirmed",
                            body: """
                            Booking reference K7QM2L

                            Outbound: departs 07:40, arrives 11:05
                            Return: departs 18:20, arrives 21:55

                            Check-in opens 24 hours before departure.
                            """,
                            html: tripHTML,
                            at: now.addingTimeInterval(-2 * day - 2 * hour), unread: false),
                ]
            ),
            thread(
                id: "sample-personal-6", subject: "Photos from the lake", participants: [dad],
                labels: [], unread: false, starred: false,
                messages: [
                    message("sample-personal-6a", "sample-personal-6", from: dad, to: to,
                            subject: "Photos from the lake",
                            body: """
                            A few from last weekend. The one of the heron is my favourite. \
                            Your mother says the second is out of focus, I say it's atmospheric.

                            Dad
                            """,
                            at: now.addingTimeInterval(-3 * day - 5 * hour),
                            unread: false,
                            files: [
                                file("sample-file-heron", "Heron.jpg", "image/jpeg", 2_310_000),
                                file("sample-file-jetty", "Jetty at dusk.jpg", "image/jpeg", 1_870_000),
                            ]),
                ]
            ),
            thread(
                id: "sample-personal-7", subject: "Your annual statement is ready",
                participants: [bank], labels: [home], unread: false, starred: false,
                messages: [
                    message("sample-personal-7a", "sample-personal-7", from: bank, to: to,
                            subject: "Your annual statement is ready",
                            body: """
                            Your statement for the year is ready to download from online banking. \
                            You may need it for your tax return.
                            """,
                            at: now.addingTimeInterval(-4 * day), unread: false),
                ]
            ),
        ]
    }

    private static func workThreads(now: Date) -> [MailThread] {
        let me = person(ownerName, work.email)
        let priya = person("Priya Raman", "priya@northwind.example")
        let jonas = person("Jonas Weber", "jonas@northwind.example")
        let studio = person("Fernhill Studio", "accounts@fernhill.example")
        let sofia = person("Sofia Alvarez", "sofia@northwind.example")
        let maya = person("Maya Chen", "maya@northwind.example")
        let reports = person("Northwind Reports", "reports@northwind.example")
        let daniel = person("Daniel Osei", "daniel@northwind.example")
        let launch = work.labels[0], finance = work.labels[1], customers = work.labels[2]
        let to = work.email

        return [
            thread(
                id: "sample-work-1", subject: "Launch plan: final review", participants: [priya, maya, me],
                labels: [launch], unread: true, starred: true,
                messages: [
                    message("sample-work-1a", "sample-work-1", from: priya, to: to,
                            subject: "Launch plan: final review",
                            body: """
                            Alex, Maya,

                            The plan is in good shape. Two things are still open before Tuesday: \
                            the wording of the announcement, and who is on call for the first weekend.

                            Priya
                            """,
                            at: now.addingTimeInterval(-5 * hour), unread: false),
                    message("sample-work-1b", "sample-work-1", from: maya, to: to,
                            subject: "Re: Launch plan: final review",
                            body: "I can take the first weekend. Jonas has offered to cover the second.",
                            at: now.addingTimeInterval(-2 * hour - 10 * minute), unread: false),
                    message("sample-work-1c", "sample-work-1", from: priya, to: to,
                            subject: "Re: Launch plan: final review",
                            body: """
                            Thank you, Maya. Alex, could you send the announcement for a last read \
                            before the review at eleven?

                            Priya
                            """,
                            at: now.addingTimeInterval(-6 * minute), unread: true),
                ]
            ),
            thread(
                id: "sample-work-2", subject: "Design review notes", participants: [jonas],
                labels: [launch], unread: true, starred: false,
                messages: [
                    message("sample-work-2a", "sample-work-2", from: jonas, to: to,
                            subject: "Design review notes",
                            body: """
                            Notes from this morning.

                            Agreed:
                            - the empty state says what to do next
                            - one accent colour, no shadows
                            - the settings page loses its second column

                            Still open: the icon for snoozed mail. I'll bring three options on Thursday.
                            """,
                            html: notesHTML,
                            at: now.addingTimeInterval(-41 * minute), unread: true),
                ]
            ),
            thread(
                id: "sample-work-3", subject: "Invoice 4471 from Fernhill Studio",
                participants: [studio], labels: [finance], unread: false, starred: false,
                messages: [
                    message("sample-work-3a", "sample-work-3", from: studio, to: to,
                            subject: "Invoice 4471 from Fernhill Studio",
                            body: """
                            Please find attached invoice 4471 for the illustration work delivered \
                            this month. Payment is due within thirty days.
                            """,
                            at: now.addingTimeInterval(-2 * hour - 35 * minute),
                            unread: false,
                            files: [file("sample-file-invoice", "Invoice 4471.pdf", "application/pdf", 96_000)]),
                ]
            ),
            thread(
                id: "sample-work-4", subject: "Can you join the customer call on Thursday?",
                participants: [sofia], labels: [customers], unread: true, starred: false,
                messages: [
                    message("sample-work-4a", "sample-work-4", from: sofia, to: to,
                            subject: "Can you join the customer call on Thursday?",
                            body: """
                            They have questions about the rollout that I'd rather you answered. \
                            It's at ten and should take no more than forty minutes.

                            Sofia
                            """,
                            at: now.addingTimeInterval(-4 * hour - 50 * minute), unread: true),
                ]
            ),
            thread(
                id: "sample-work-5", subject: "Offsite agenda, first draft", participants: [maya],
                labels: [], unread: false, starred: false,
                messages: [
                    message("sample-work-5a", "sample-work-5", from: maya, to: to,
                            subject: "Offsite agenda, first draft",
                            body: """
                            A first pass at the two days is attached. The afternoon of day one is \
                            deliberately empty: tell me what you'd put there.
                            """,
                            at: now.addingTimeInterval(-27 * hour),
                            unread: false,
                            files: [file(
                                "sample-file-agenda", "Offsite agenda.docx",
                                "application/vnd.openxmlformats-officedocument.wordprocessingml.document", 54_000
                            )]),
                ]
            ),
            thread(
                id: "sample-work-6", subject: "Weekly numbers", participants: [reports],
                labels: [], unread: false, starred: false,
                messages: [
                    message("sample-work-6a", "sample-work-6", from: reports, to: to,
                            subject: "Weekly numbers",
                            body: """
                            New sign-ups: 1,284 (up 9%)
                            Active teams: 412 (up 3%)
                            Support replies within a day: 97%
                            """,
                            html: numbersHTML,
                            at: now.addingTimeInterval(-2 * day - 6 * hour), unread: false),
                ]
            ),
            thread(
                id: "sample-work-7", subject: "Contract changes from legal", participants: [daniel],
                labels: [customers], unread: false, starred: false,
                messages: [
                    message("sample-work-7a", "sample-work-7", from: daniel, to: to,
                            subject: "Contract changes from legal",
                            body: """
                            Legal has three small changes to the renewal. None of them alters the \
                            price. Could you look before the call tomorrow?

                            Daniel
                            """,
                            at: now.addingTimeInterval(-20 * hour),
                            unread: false,
                            files: [file("sample-file-contract", "Renewal with changes.pdf", "application/pdf", 233_000)]),
                ]
            ),
        ]
    }

    // MARK: - Formatted mail

    private static func page(_ inner: String) -> String {
        "<div style=\"font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:15px;line-height:1.5\">"
            + inner + "</div>"
    }

    private static let orderHTML = page("""
    <div style="background:#1f3a5f;color:#ffffff;padding:18px 20px;border-radius:10px 10px 0 0">
    <div style="font-size:13px;letter-spacing:1px">LAKESIDE BOOKS</div>
    <div style="font-size:22px;font-weight:600;margin-top:4px">Your order is on its way</div></div>
    <div style="border:1px solid #d9dee5;border-top:0;padding:18px 20px;border-radius:0 0 10px 10px">
    <p style="margin:0 0 12px">Order 20417 has left our shop.</p>
    <table style="width:100%;border-collapse:collapse">
    <tr><td style="padding:8px 0;border-bottom:1px solid #e6e9ee">The Salt Path Atlas</td>
    <td style="padding:8px 0;border-bottom:1px solid #e6e9ee;text-align:right">1 copy</td></tr>
    <tr><td style="padding:8px 0">A Field Guide to Quiet Mornings</td>
    <td style="padding:8px 0;text-align:right">1 copy</td></tr></table>
    <p style="margin:14px 0 0;color:#5b6573">It should reach you in two to three working days.</p></div>
    """)

    private static let tripHTML = page("""
    <div style="background:#0d6b63;color:#ffffff;padding:18px 20px;border-radius:10px 10px 0 0">
    <div style="font-size:13px;letter-spacing:1px">SKYLINE AIR</div>
    <div style="font-size:22px;font-weight:600;margin-top:4px">You're going to Lisbon</div></div>
    <div style="border:1px solid #d9dee5;border-top:0;padding:18px 20px;border-radius:0 0 10px 10px">
    <p style="margin:0 0 12px">Booking reference <b>K7QM2L</b></p>
    <table style="width:100%;border-collapse:collapse">
    <tr><td style="padding:8px 0;border-bottom:1px solid #e6e9ee"><b>Outbound</b></td>
    <td style="padding:8px 0;border-bottom:1px solid #e6e9ee;text-align:right">departs 07:40, arrives 11:05</td></tr>
    <tr><td style="padding:8px 0"><b>Return</b></td>
    <td style="padding:8px 0;text-align:right">departs 18:20, arrives 21:55</td></tr></table>
    <p style="margin:14px 0 0;color:#5b6573">Check-in opens 24 hours before departure.</p></div>
    """)

    private static let notesHTML = page("""
    <p style="margin:0 0 10px">Notes from this morning.</p>
    <p style="margin:0 0 4px"><b>Agreed</b></p>
    <ul style="margin:0 0 12px;padding-left:22px">
    <li>the empty state says what to do next</li>
    <li>one accent colour, <i>no</i> shadows</li>
    <li>the settings page loses its second column</li></ul>
    <p style="margin:0"><b>Still open:</b> the icon for snoozed mail. I'll bring three options on Thursday.</p>
    """)

    private static let numbersHTML = page("""
    <div style="font-size:20px;font-weight:600;margin-bottom:10px">Weekly numbers</div>
    <table style="width:100%;border-collapse:collapse">
    <tr><td style="padding:9px 0;border-bottom:1px solid #e6e9ee">New sign-ups</td>
    <td style="padding:9px 0;border-bottom:1px solid #e6e9ee;text-align:right"><b>1,284</b>
    <span style="color:#1e8e4e">up 9%</span></td></tr>
    <tr><td style="padding:9px 0;border-bottom:1px solid #e6e9ee">Active teams</td>
    <td style="padding:9px 0;border-bottom:1px solid #e6e9ee;text-align:right"><b>412</b>
    <span style="color:#1e8e4e">up 3%</span></td></tr>
    <tr><td style="padding:9px 0">Support replies within a day</td>
    <td style="padding:9px 0;text-align:right"><b>97%</b></td></tr></table>
    """)
}
