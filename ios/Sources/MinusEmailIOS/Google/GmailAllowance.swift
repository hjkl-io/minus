import Foundation

/// What Gmail charges an account for one request, in its own units. Google
/// lists them under "Usage limits" in the Gmail API's reference.
enum GmailCost {
    /// One thread's headers, however many messages it has.
    static let threadHeaders = 40
    /// One thread whole.
    static let wholeThread = 120
    /// One message's headers.
    static let messageHeaders = 20
    /// One message sent.
    static let send = 100
    /// One draft whole.
    static let wholeDraft = 60
    /// A label put on or taken off a thread; trashing one costs the most.
    static let threadChange = 20
}

/// Who is asking for a run of reads, which decides how much of the minute's
/// allowance they may use and how long a refusal is waited out.
enum GmailReader: Sendable {
    /// Nobody is watching: a new mailbox being read, what changed since the
    /// last look, the people written to.
    case background
    /// A person asked and is looking at the screen: a search, older mail.
    case person

    /// Units of one minute this reader may take the total up to. Background
    /// reading leaves a third to the person; the person's own reads stop
    /// short of all of it, since another device may share the allowance.
    var ceiling: Int {
        switch self {
        case .background: return 4_000
        case .person: return 5_600
        }
    }

    var patience: GmailPatience {
        switch self {
        case .background: return .unwatched
        case .person: return .someoneWaiting
        }
    }
}

/// The waits, in seconds, before asking again after Gmail says the account
/// is over its allowance.
struct GmailPatience: Sendable, Equatable {
    let waits: [TimeInterval]

    /// The allowance is counted by the minute, so the last waits each
    /// outlast it, as Google advises.
    static let unwatched = GmailPatience(waits: [4, 8, 16, 32, 64, 64])
    /// A few seconds may free enough; longer is worse than saying it failed.
    static let someoneWaiting = GmailPatience(waits: [1, 2, 4])
    /// The app already shows the change as made, so nobody is kept waiting
    /// while it reaches Gmail: a minute in all, which the allowance refills in.
    static let alreadyShown = GmailPatience(waits: [2, 4, 8, 16, 32])
}

/// Keeps a run of reads within what Gmail allows one account in a minute
/// (6,000 units). Google refuses every request of an account that is over,
/// the person's archive and send among them, so reading many threads waits
/// here instead. One of these is shared by everything that asks Gmail for
/// an account.
actor GmailAllowance {
    /// The span Gmail counts over, in seconds.
    static let span: TimeInterval = 60

    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var spent: [(at: Date, units: Int)] = []

    init(
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            _ = try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// Units spent in the last minute.
    var inUse: Int {
        forget()
        return spent.reduce(0) { $0 + $1.units }
    }

    /// Counts a request that is made at once, whatever has been spent.
    func note(_ units: Int) {
        spent.append((now(), units))
    }

    /// Waits until the minute has room for `units` under `ceiling`, then
    /// counts them.
    func take(_ units: Int, upTo ceiling: Int) async {
        while let wait = wait(for: units, upTo: ceiling) {
            await sleep(wait)
        }
        note(units)
    }

    /// How long until enough of what was spent is a minute old; nil when
    /// there is room now.
    private func wait(for units: Int, upTo ceiling: Int) -> TimeInterval? {
        forget()
        var over = spent.reduce(0) { $0 + $1.units } + units - ceiling
        guard over > 0 else { return nil }
        for entry in spent {
            over -= entry.units
            if over <= 0 {
                return max(0.05, entry.at.addingTimeInterval(Self.span).timeIntervalSince(now()))
            }
        }
        // More is asked at once than the ceiling holds: it goes when the
        // minute is empty.
        return spent.last.map { max(0.05, $0.at.addingTimeInterval(Self.span).timeIntervalSince(now())) }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: GmailAllowance] = [:]

    /// The one count for an account, whichever part of the app asks: Gmail
    /// keeps one for the account, so the app cannot keep several.
    static func of(account: String) -> GmailAllowance {
        lock.lock()
        defer { lock.unlock() }
        if let allowance = known[account] {
            return allowance
        }
        let allowance = GmailAllowance()
        known[account] = allowance
        return allowance
    }

    private func forget() {
        let cutoff = now().addingTimeInterval(-Self.span)
        spent.removeAll { $0.at <= cutoff }
    }
}
