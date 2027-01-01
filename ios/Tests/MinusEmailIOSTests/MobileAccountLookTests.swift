import XCTest
@testable import MinusEmailIOS

final class MobileAccountLookTests: XCTestCase {
    func testAnAccountGoesByItsNameAndOtherwiseItsAddress() {
        XCTAssertEqual(MobileAccountLook.title(name: "Work", email: "ada@example.com"), "Work")
        XCTAssertEqual(MobileAccountLook.title(name: "  ", email: "ada@example.com"), "ada@example.com")
        XCTAssertEqual(MobileAccountLook.title(name: nil, email: nil), "Signed in")
        XCTAssertEqual(MobileAccountLook.cleaned("  Home\nmail "), "Home mail")
        XCTAssertNil(MobileAccountLook.cleaned(" \n "))
        XCTAssertEqual(MobileAccountLook.cleaned(String(repeating: "a", count: 90))?.count, 40)
        XCTAssertEqual(MobileAccountLook.initial(of: "work"), "W")
        XCTAssertEqual(MobileAccountLook.initial(of: "…"), "?")
    }

    func testTheFirstAccountsDifferInColour() {
        let first = (0..<MobileAccountColor.allCases.count).map(MobileAccountColor.usual(at:))
        XCTAssertEqual(Set(first).count, MobileAccountColor.allCases.count)
        XCTAssertEqual(MobileAccountColor.usual(at: 0), .blue)
        XCTAssertEqual(MobileAccountColor.usual(at: MobileAccountColor.allCases.count), .blue)
        XCTAssertEqual(MobileAccountColor.usual(at: -1), .graphite)
        XCTAssertEqual(MobileAccountColor.teal.title, "Teal")
    }

    func testOnlyASecureAddressIsTakenAsThePicture() {
        XCTAssertEqual(
            MobileAccountLook.picture(fromUserInfo: ["picture": "https://lh3.googleusercontent.com/a/x=s96-c"]),
            "https://lh3.googleusercontent.com/a/x=s96-c"
        )
        XCTAssertNil(MobileAccountLook.picture(fromUserInfo: ["picture": "http://example.com/a.png"]))
        XCTAssertNil(MobileAccountLook.picture(fromUserInfo: ["email": "ada@example.com"]))
    }

    func testAnAccountKeepsItsNameColourAndPictureForItself() {
        let defaults = UserDefaults(suiteName: "look-\(UUID().uuidString)")!
        let configuration = MobileConfiguration(defaults: defaults, secrets: InMemorySecretStore())
        let second = configuration.addAccount(key: "second")
        let one = configuration.tied(to: MobileConfiguration.primaryAccount)
        let two = configuration.tied(to: second)

        XCTAssertEqual(one.accountColor, .blue)
        XCTAssertEqual(two.accountColor, .green)
        XCTAssertNil(one.accountName)

        one.accountName = "  Work "
        two.accountColor = .pink
        two.accountPicture = "https://example.com/p.png"
        XCTAssertEqual(one.accountName, "Work")
        XCTAssertNil(two.accountName)
        XCTAssertEqual(two.accountColor, .pink)
        XCTAssertNil(one.accountPicture)

        one.accountName = " "
        XCTAssertNil(one.accountName)

        configuration.removeAccount(second)
        let again = configuration.addAccount(key: "second")
        XCTAssertEqual(configuration.tied(to: again).accountColor, .green)
        XCTAssertNil(configuration.tied(to: again).accountPicture)
    }

    func testAnEmptyListAfterSigningInIsMailOnItsWay() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(MobileFirstLoad.isWaiting(signedInAt: start, hasShownMail: false, now: start.addingTimeInterval(20)))
        XCTAssertFalse(MobileFirstLoad.isWaiting(signedInAt: start, hasShownMail: true, now: start.addingTimeInterval(20)))
        XCTAssertFalse(MobileFirstLoad.isWaiting(signedInAt: start, hasShownMail: false, now: start.addingTimeInterval(181)))
        XCTAssertFalse(MobileFirstLoad.isWaiting(signedInAt: nil, hasShownMail: false, now: start))

        let defaults = UserDefaults(suiteName: "first-\(UUID().uuidString)")!
        let configuration = MobileConfiguration(defaults: defaults, secrets: InMemorySecretStore())
        XCTAssertNil(configuration.signedInAt)
        configuration.hasShownMail = true
        try configuration.saveSession(token: "t", accountId: nil, email: nil)
        XCTAssertNotNil(configuration.signedInAt)
        XCTAssertFalse(configuration.hasShownMail)
    }

    func testThePhotoChangesOnMondayAndComesRound() {
        let monday = Date(timeIntervalSince1970: 1_704_067_200)
        XCTAssertEqual(MobileWeeklyPhoto.week(of: monday), 0)
        XCTAssertEqual(MobileWeeklyPhoto.week(of: monday.addingTimeInterval(-1)), -1)
        XCTAssertEqual(MobileWeeklyPhoto.id(for: monday), MobileWeeklyPhoto.ids[0])
        XCTAssertEqual(MobileWeeklyPhoto.id(for: monday.addingTimeInterval(6 * 86_400)), MobileWeeklyPhoto.ids[0])
        XCTAssertEqual(MobileWeeklyPhoto.id(for: monday.addingTimeInterval(7 * 86_400)), MobileWeeklyPhoto.ids[1])
        XCTAssertEqual(MobileWeeklyPhoto.id(for: monday.addingTimeInterval(-1)), MobileWeeklyPhoto.ids.last)
        let round = Double(MobileWeeklyPhoto.ids.count) * 7 * 86_400
        XCTAssertEqual(MobileWeeklyPhoto.id(for: monday.addingTimeInterval(round)), MobileWeeklyPhoto.ids[0])
        XCTAssertEqual(Set(MobileWeeklyPhoto.ids).count, MobileWeeklyPhoto.ids.count)
        XCTAssertEqual(
            MobileWeeklyPhoto.url(for: monday, side: 800)?.absoluteString,
            "https://picsum.photos/id/10/800/800.jpg"
        )
        XCTAssertEqual(MobileWeeklyPhoto.fileName(for: monday), "inbox-zero-10.jpg")
    }

    func testWhereAnAccountsMailIsKept() {
        XCTAssertEqual(MobileMailHome.of(setup: .phone, endpoint: "https://mail.example.com"), .device)
        XCTAssertEqual(
            MobileMailHome.of(setup: .server, endpoint: "sync.minus.email/graphql"),
            .minusSync
        )
        XCTAssertEqual(
            MobileMailHome.of(setup: .server, endpoint: "https://Mail.Example.com/"),
            .server("mail.example.com")
        )
        XCTAssertEqual(MobileMailHome.device.title(device: "iPad"), "On this iPad")
        XCTAssertEqual(MobileMailHome.minusSync.title(device: "Mac"), "Minus Sync")
        XCTAssertEqual(MobileMailHome.server("mail.example.com").title(device: "Mac"), "mail.example.com")
    }
}
