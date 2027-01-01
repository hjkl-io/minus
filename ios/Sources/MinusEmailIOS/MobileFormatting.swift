import MinusEmailCore
import Foundation

/// The addresses that are the signed-in person: the account and its
/// send-as aliases.
public struct MailIdentity: Equatable, Sendable, ExpressibleByStringLiteral, ExpressibleByNilLiteral {
    public let addresses: Set<String>

    public init(account: String?, aliases: [String] = []) {
        addresses = Set(
            ([account ?? ""] + aliases)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
    }

    public init(stringLiteral value: String) {
        self.init(account: value)
    }

    public init(nilLiteral: ()) {
        self.init(account: nil)
    }

    public func contains(_ email: String) -> Bool {
        addresses.contains(email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

/// Localized, deterministic-where-it-matters formatting for the app: short dates
/// in the list, a sentence in the reader, and a countdown on the retract line.
public enum MobileFormatting {
    public enum DateBucket: Equatable, Sendable {
        case today
        case yesterday
        case thisWeek
        case older
    }

    /// Classifies a list timestamp without relying on locale. Today and
    /// yesterday get a clock time, the rest of the week gets a weekday, and
    /// anything older gets a date.
    public static func bucket(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> DateBucket {
        if calendar.isDate(date, inSameDayAs: now) {
            return .today
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return .yesterday
        }
        let startOfNow = calendar.startOfDay(for: now)
        guard let weekStart = calendar.date(byAdding: .day, value: -6, to: startOfNow) else {
            return .older
        }
        return date >= weekStart ? .thisWeek : .older
    }

    public static func listRowDate(
        _ date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let time = formatter(template: "j:mm", calendar: calendar, locale: locale)
        let weekday = formatter(template: "EEE", calendar: calendar, locale: locale)
        let day = formatter(template: "MMM d", calendar: calendar, locale: locale)
        switch bucket(for: date, now: now, calendar: calendar) {
        case .today, .yesterday:
            return time.string(from: date)
        case .thisWeek:
            return weekday.string(from: date)
        case .older:
            return day.string(from: date)
        }
    }

    public static func scheduleLabel(
        _ date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        switch bucket(for: date, now: now, calendar: calendar) {
        case .today, .yesterday:
            let time = formatter(template: "j:mm", calendar: calendar, locale: locale)
            return "Today \(time.string(from: date))"
        case .thisWeek:
            let weekday = formatter(template: "EEE j:mm", calendar: calendar, locale: locale)
            return weekday.string(from: date)
        case .older:
            let full = formatter(template: "MMM d, j:mm", calendar: calendar, locale: locale)
            return full.string(from: date)
        }
    }

    public static func readerDate(
        _ date: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return formatter(template: "MMM d, j:mm", calendar: calendar, locale: locale)
            .string(from: date)
    }

    /// "Ada Lovelace, Grace Hopper +2", falling back to the address when a
    /// participant has no display name.
    public static func senderLine(_ participants: [Participant], limit: Int = 2) -> String {
        guard !participants.isEmpty else { return "No sender" }
        let names = participants.prefix(limit).map(\.minusEmailDisplayName)
        let joined = names.joined(separator: ", ")
        let remaining = participants.count - min(limit, participants.count)
        return remaining > 0 ? "\(joined) +\(remaining)" : joined
    }

    // MARK: - People, as the signed-in account sees them

    public static func isAccount(_ email: String, account: MailIdentity) -> Bool {
        account.contains(email)
    }

    /// "Me" for the signed-in account, otherwise the name or the address.
    public static func displayName(_ participant: Participant, account: MailIdentity) -> String {
        isAccount(participant.email, account: account) ? "Me" : participant.minusEmailDisplayName
    }

    /// The inbox row's sender line: each person once, the account as "Me".
    public static func senderLine(
        _ participants: [Participant],
        account: MailIdentity,
        limit: Int = 2
    ) -> String {
        var seen = Set<String>()
        let people = participants.filter {
            seen.insert($0.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).inserted
        }
        guard !people.isEmpty else { return "No sender" }
        let names = people.prefix(limit).map { displayName($0, account: account) }
        let remaining = people.count - names.count
        let joined = names.joined(separator: ", ")
        return remaining > 0 ? "\(joined) +\(remaining)" : joined
    }

    /// "Me & Daniela" or "Me, Daniela & 2 more": first names, so the line
    /// under a message stays short.
    public static func recipientSummary(_ participants: [Participant], account: MailIdentity) -> String {
        var seen = Set<String>()
        let names = participants
            .filter {
                seen.insert($0.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).inserted
            }
            .map { participant -> String in
                let name = displayName(participant, account: account)
                guard !name.contains("@") else { return name }
                return name.split(separator: " ").first.map(String.init) ?? name
            }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) & \(names[1])"
        case 3: return "\(names[0]), \(names[1]) & \(names[2])"
        default: return "\(names[0]), \(names[1]) & \(names.count - 2) more"
        }
    }

    // MARK: - A message's header in full

    /// Who a message is from and each list of people it went to, with real
    /// names and addresses rather than "Me". A list with nobody in it is
    /// left out.
    public static func headerLines(of message: MailMessage) -> [MessageHeaderLine] {
        let lines = [
            MessageHeaderLine(label: "From", people: [headerPerson(message.from)]),
            MessageHeaderLine(label: "To", people: message.to.map(headerPerson)),
            MessageHeaderLine(label: "Cc", people: message.cc.map(headerPerson)),
        ]
        return lines.filter { !$0.people.isEmpty }
    }

    private static func headerPerson(_ participant: Participant) -> MessageHeaderLine.Person {
        let email = participant.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (participant.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Some senders give the address as the name; once is enough.
        let named = !name.isEmpty && name.lowercased() != email.lowercased()
        return MessageHeaderLine.Person(name: named ? name : nil, email: email)
    }

    /// The day, date and time a message arrived, in full.
    public static func fullDate(
        _ date: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return formatter(template: "EEE d MMM yyyy j:mm", calendar: calendar, locale: locale)
            .string(from: date)
    }

    /// A sender chose the attachment's name, so it is reduced to something
    /// that can only ever be a file inside the folder it is saved in.
    public static func safeFilename(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-()"))
        var cleaned = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        guard !cleaned.isEmpty else { return "attachment" }
        guard cleaned.count > 120 else { return cleaned }
        // Keep the extension: it is how the preview knows what the file is.
        let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1, let ext = parts.last, ext.count <= 10 else {
            return String(cleaned.prefix(120))
        }
        return String(cleaned.prefix(120 - ext.count - 1)) + "." + ext
    }

    /// "240 KB", for the attachment chip.
    public static func fileSize(_ bytes: Int) -> String {
        guard bytes > 0 else { return "" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }

    /// Up to two letters for an avatar: "Matheus Freitas" gives "MF".
    public static func initials(_ participant: Participant) -> String {
        let source = participant.minusEmailDisplayName
        let words = source.contains("@")
            ? [Substring(source)]
            : source.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }

    /// The person a thread is "with": the latest sender who is not the
    /// account, or the latest sender when the account wrote every message.
    public static func counterpart(of thread: MailThread, account: MailIdentity) -> Participant? {
        thread.messages.last(where: { !isAccount($0.from.email, account: account) })?.from
            ?? thread.messages.last?.from
            ?? thread.participants.first
    }

    public static func recipientLine(_ participants: [Participant]) -> String {
        participants.map(\.minusEmailDisplayName).joined(separator: ", ")
    }

    /// Reply subjects never stack: "Re: Re: x" collapses to "Re: x".
    public static func replySubject(_ subject: String) -> String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Re:" }
        return trimmed.lowercased().hasPrefix("re:") ? trimmed : "Re: \(trimmed)"
    }

    /// A quoted reply body with one attribution line, as plain text.
    public static func quotedReply(
        for message: MailMessage,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let body = message.readableText
        let quoted = body
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }
            .joined(separator: "\n")
        let when = readerDate(message.minusEmailDate, locale: locale, timeZone: timeZone)
        return "\n\nOn \(when), \(message.from.minusEmailDisplayName) wrote:\n\(quoted)"
    }

    /// The retract line counts down in whole seconds and disappears when the
    /// window is closed. Never shows a negative or a fabricated window.
    public static func retractCountdown(_ remaining: TimeInterval?) -> String? {
        guard let remaining, remaining > 0 else { return nil }
        let seconds = Int(ceil(remaining))
        return seconds > 0 ? "Retract \(seconds)s" : nil
    }

    public static func unreadCountLabel(_ count: Int) -> String? {
        switch count {
        case ..<1: return nil
        case 1...99: return "\(count)"
        default: return "99+"
        }
    }
}

/// One line of a message's full header: the sender, or one of the lists of
/// people it went to.
public struct MessageHeaderLine: Equatable, Sendable {
    public struct Person: Equatable, Sendable {
        /// Nil when no name came with the address.
        public let name: String?
        public let email: String

        public init(name: String?, email: String) {
            self.name = name
            self.email = email
        }
    }

    public let label: String
    public let people: [Person]

    public init(label: String, people: [Person]) {
        self.label = label
        self.people = people
    }
}

private func formatter(template: String, calendar: Calendar, locale: Locale) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.locale = locale
    formatter.setLocalizedDateFormatFromTemplate(template)
    return formatter
}

extension Participant {
    public var minusEmailDisplayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            return name
        }
        return email
    }
}

extension ThreadSummary {
    public var minusEmailSenderLine: String {
        MobileFormatting.senderLine(participants)
    }

    public var minusEmailDate: Date {
        lastMessageAt.date ?? Date(timeIntervalSince1970: 0)
    }
}

extension MailMessage {
    public var minusEmailDate: Date {
        receivedAt.date ?? Date(timeIntervalSince1970: 0)
    }
}

extension OutboxRecord {
    public var minusEmailRecipientLine: String {
        draft.to.joined(separator: ", ")
    }

    public var minusEmailSubject: String {
        let subject = draft.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return subject.isEmpty ? "(No subject)" : subject
    }

    public var minusEmailRetractWindowSeconds: TimeInterval {
        guard let releaseAt else { return 0 }
        return max(0, releaseAt.timeIntervalSince(createdAt))
    }
}
