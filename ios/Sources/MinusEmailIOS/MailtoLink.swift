import Foundation

/// A `mailto:` link taken apart: who the message is for, and what the link
/// says it should start with. The form is RFC 6068's:
/// `mailto:one@example.org,two@example.org?cc=three@example.org&subject=Hello&body=Text`.
public struct MailtoLink: Equatable, Sendable {
    public var to: [String] = []
    public var cc: [String] = []
    public var bcc: [String] = []
    public var subject = ""
    public var body = ""

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == "mailto" else { return nil }
        // After the colon: the addresses, then the fields behind a "?".
        let text = url.absoluteString
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let rest = text[text.index(after: colon)...]
        let parts = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)

        to = Self.addresses(Self.decoded(parts.first ?? ""))
        guard parts.count > 1 else { return }
        for field in parts[1].split(separator: "&") {
            let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let value = pair.count > 1 ? Self.decoded(pair[1]) : ""
            switch Self.decoded(pair[0]).lowercased() {
            case "to": to += Self.addresses(value)
            case "cc": cc += Self.addresses(value)
            case "bcc": bcc += Self.addresses(value)
            case "subject": subject = value
            case "body": body = value.replacingOccurrences(of: "\r\n", with: "\n")
            default: break
            }
        }
    }

    /// A "+" in one of these links is a plus sign, not a space.
    private static func decoded(_ text: Substring) -> String {
        String(text).removingPercentEncoding ?? String(text)
    }

    private static func addresses(_ list: String) -> [String] {
        list.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
