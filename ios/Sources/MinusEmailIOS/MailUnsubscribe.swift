import MinusEmailCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How to leave a mailing list, as the mail itself says it can be done.
///
/// Senders say it in two headers. `List-Unsubscribe` holds an address to
/// write to, a web address, or both; `List-Unsubscribe-Post` says the web
/// address can be told to unsubscribe outright, with no page to click
/// through (RFC 8058). Without the headers, a link in the message that
/// says "unsubscribe" is the next best thing.
public struct MailUnsubscribe: Equatable, Sendable {
    public enum Way: Equatable, Sendable {
        /// The sender's address is told directly. Nothing to look at.
        case oneClick(URL)
        /// A message is sent to the sender's unsubscribe address.
        case mail(MailtoLink)
        /// The sender only offers a page, which is opened in the browser.
        case page(URL)
    }

    public let way: Way

    public init(way: Way) {
        self.way = way
    }

    /// From the two headers. Nil when they offer nothing usable.
    public init?(listUnsubscribe: String?, listUnsubscribePost: String?) {
        guard let listUnsubscribe else { return nil }
        var web: URL?
        var mail: MailtoLink?
        for address in Self.addresses(in: listUnsubscribe) {
            guard let url = URL(string: address) else { continue }
            switch url.scheme?.lowercased() {
            case "https":
                web = web ?? url
            case "mailto":
                if mail == nil, let link = MailtoLink(url), !link.to.isEmpty {
                    mail = link
                }
            default:
                break
            }
        }
        let oneClick = listUnsubscribePost?
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
            .contains("list-unsubscribe=one-click") ?? false
        if oneClick, let web {
            way = .oneClick(web)
        } else if let mail {
            way = .mail(mail)
        } else if let web {
            way = .page(web)
        } else {
            return nil
        }
    }

    /// What sits between the angle brackets of the header, which may be
    /// folded over several lines.
    static func addresses(in header: String) -> [String] {
        var found: [String] = []
        var current: String?
        for character in header {
            if character == "<" {
                current = ""
            } else if character == ">" {
                if let address = current, !address.isEmpty {
                    found.append(address)
                }
                current = nil
            } else if !character.isWhitespace {
                current?.append(character)
            }
        }
        return found
    }

    /// The last link in a message's HTML that says it unsubscribes. Mail
    /// that carries no header nearly always has one at its foot.
    public static func page(inHTML html: String?) -> MailUnsubscribe? {
        guard let html, html.range(of: "unsubscribe", options: .caseInsensitive) != nil,
              let regex = try? NSRegularExpression(
                  pattern: #"<a\b[^>]*?\bhref\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#,
                  options: [.caseInsensitive, .dotMatchesLineSeparators]
              )
        else { return nil }
        let text = html as NSString
        var found: URL?
        for match in regex.matches(in: html, range: NSRange(location: 0, length: text.length)) {
            let href = text.substring(with: match.range(at: 1))
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let label = text.substring(with: match.range(at: 2))
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let says = label.range(of: "unsubscribe", options: .caseInsensitive) != nil
                || href.range(of: "unsubscribe", options: .caseInsensitive) != nil
            guard says, let url = URL(string: href),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? "")
            else { continue }
            found = url
        }
        return found.map { MailUnsubscribe(way: .page($0)) }
    }

    /// What tells a sender's address to unsubscribe outright.
    public static func oneClickRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        request.timeoutInterval = 20
        return request
    }

    /// The message that asks a sender's unsubscribe address to stop. It
    /// says what the link asks it to say, or the one word such addresses
    /// expect.
    public static func message(_ link: MailtoLink, from: String?) -> ComposeDraft {
        ComposeDraft(
            to: link.to,
            subject: link.subject.isEmpty ? "unsubscribe" : link.subject,
            bodyText: link.body.isEmpty ? "unsubscribe" : link.body,
            sendAndArchive: false,
            from: from
        )
    }
}
