import Foundation

/// The colours an account can have: on its badge among the accounts, and
/// down the edge of its rows where every account's inbox is one list.
public enum MobileAccountColor: String, CaseIterable, Sendable {
    case blue
    case green
    case orange
    case red
    case purple
    case teal
    case pink
    case graphite

    /// Strong enough to carry white letters, on a light screen or a dark one.
    public var hex: UInt32 {
        switch self {
        case .blue: return 0x2F5BEA
        case .green: return 0x2E9E5B
        case .orange: return 0xE07A1F
        case .red: return 0xD64545
        case .purple: return 0x8A4FD6
        case .teal: return 0x1F9AA8
        case .pink: return 0xD6478F
        case .graphite: return 0x5C6470
        }
    }

    public var title: String {
        rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }

    /// The colour an account has before one is chosen, from its place among
    /// the accounts: the first few all differ.
    public static func usual(at index: Int) -> MobileAccountColor {
        let all = allCases
        return all[((index % all.count) + all.count) % all.count]
    }
}

/// What an account goes by on this device.
public enum MobileAccountLook {
    /// The longest name kept.
    public static let nameLimit = 40

    /// A typed name as it is kept: trimmed, on one line, and nil when
    /// nothing is left.
    public static func cleaned(_ name: String) -> String? {
        let line = name
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(nameLimit))
    }

    /// The account's name when it has one, its address otherwise.
    public static func title(name: String?, email: String?) -> String {
        if let name = name.flatMap(cleaned) {
            return name
        }
        return email ?? "Signed in"
    }

    /// The letter on a badge without a picture.
    public static func initial(of title: String) -> String {
        title.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "?"
    }

    /// The picture in Google's answer about who is signed in: an address
    /// over HTTPS, or nothing.
    public static func picture(fromUserInfo answer: [String: Any]) -> String? {
        guard let text = answer["picture"] as? String,
              let url = URL(string: text), url.scheme == "https", url.host != nil
        else { return nil }
        return text
    }
}

/// Where an account's mail is kept and who asks the mail service for it:
/// this device alone, the Minus Sync server, or a server somebody runs
/// themselves.
public enum MobileMailHome: Equatable, Sendable {
    case device
    case minusSync
    /// A server of the account's own, by its host.
    case server(String)

    /// The address of Minus Sync, the server Minus itself runs.
    public static let minusSyncAddress = "https://sync.minus.email"

    public static func of(setup: MobileSetup, endpoint: String) -> MobileMailHome {
        if setup == .phone {
            return .device
        }
        let address = MobileEndpoint.normalized(endpoint)
        if address.caseInsensitiveCompare(minusSyncAddress) == .orderedSame {
            return .minusSync
        }
        let host = (URL(string: address)?.host ?? address).lowercased()
        return .server(host.isEmpty ? "a server" : host)
    }

    /// A few words for a list of accounts. `device` is what this device is
    /// called: "iPhone", "Mac".
    public func title(device: String) -> String {
        switch self {
        case .device: return "On this \(device)"
        case .minusSync: return "Minus Sync"
        case .server(let host): return host
        }
    }

    /// One sentence for an account's own page.
    public func explanation(device: String) -> String {
        switch self {
        case .device:
            return "Mail is kept on this \(device), which talks to Gmail itself. No server takes part."
        case .minusSync:
            return "Minus Sync keeps this account's mail in step and sends it, so alerts and scheduled messages work with every device off."
        case .server(let host):
            return "The server at \(host) keeps this account's mail in step and sends it."
        }
    }
}

/// A mailbox that has just been signed in to is still being read: a server
/// takes a while to bring the mail in, and until some has been seen an empty
/// list is not an empty inbox.
public enum MobileFirstLoad {
    /// How long an empty list is taken to be mail on its way.
    public static let patience: TimeInterval = 180
    /// How long between one look for the mail and the next.
    public static let pause: TimeInterval = 4

    public static func isWaiting(signedInAt: Date?, hasShownMail: Bool, now: Date) -> Bool {
        guard !hasShownMail, let signedInAt else { return false }
        let waited = now.timeIntervalSince(signedInAt)
        return waited >= 0 && waited < patience
    }
}

/// The photo behind an empty inbox: one a week, the same for everybody, from
/// a list chosen by hand. They are Unsplash photos, free to use, served by
/// Lorem Picsum by their number.
public enum MobileWeeklyPhoto {
    /// Landscapes with room for a line of text: no people, no screens.
    public static let ids = [
        10, 11, 13, 15, 16, 17, 28, 29, 37, 46, 54, 62,
        66, 71, 74, 77, 83, 93, 110, 116, 124, 128, 141, 162,
        165, 170, 176, 179, 184, 190, 191, 196, 198, 199, 202, 206,
    ]

    /// Monday 1 January 2024, 00:00 UTC: the weeks are counted from here.
    private static let firstMonday: TimeInterval = 1_704_067_200
    private static let week: TimeInterval = 7 * 24 * 60 * 60

    /// Which week a moment is in; it changes at midnight UTC on Monday.
    public static func week(of date: Date) -> Int {
        Int(((date.timeIntervalSince1970 - firstMonday) / week).rounded(.down))
    }

    public static func id(for date: Date) -> Int {
        let index = week(of: date) % ids.count
        return ids[(index + ids.count) % ids.count]
    }

    /// Where the week's photo is, as a square of `side` pixels.
    public static func url(for date: Date, side: Int = 1400) -> URL? {
        URL(string: "https://picsum.photos/id/\(id(for: date))/\(side)/\(side).jpg")
    }

    /// The name the week's photo is kept under on the device.
    public static func fileName(for date: Date) -> String {
        "inbox-zero-\(id(for: date)).jpg"
    }
}
