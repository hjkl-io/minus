import MinusEmailCore
import Foundation

/// Where a signature goes in a plain-text message: two lines under what is
/// typed, and above any quoted or forwarded mail. A signature is plain
/// text here, and an empty one means there is none.
public enum MobileSignature {
    private static let gap = "\n\n"

    /// What an address signs with until it is given a signature of its
    /// own, here or in Gmail.
    public static let standard = standardRule + "\n" + standardLead + standardName
    /// The line that sets the standard signature apart from the message.
    public static let standardRule = "---"
    static let standardLead = "Sent from "
    /// The part of the standard signature that is a link.
    static let standardName = "Minus"
    /// Where the standard signature leads, in a message sent with it.
    public static let standardLink = "https://minus.email"

    /// The signature of the address a message is sent from. An empty `from`
    /// is the default address.
    ///
    /// `own` is what each address's signature box holds, by address in
    /// lower case, once it has been changed. A box starts with the standard
    /// signature. Whatever is written in it is the signature. An emptied
    /// box hands over to the address's Gmail signature, and with none
    /// there the address signs with nothing.
    public static func text(
        from: String,
        addresses: [SendAsAddress],
        own: [String: String] = [:]
    ) -> String {
        let wanted = normalized(from)
        let address: SendAsAddress?
        if wanted.isEmpty {
            address = addresses.first(where: { $0.isDefault })
        } else {
            address = addresses.first(where: { normalized($0.email) == wanted })
        }
        let email = address.map { normalized($0.email) } ?? wanted
        let written = box(of: email, in: own)
        return written.isEmpty ? cleaned(address?.signature ?? "") : written
    }

    /// The address a message from `from` goes out as, in lower case: `from`
    /// itself, or the default address when it is empty.
    public static func address(from: String, addresses: [SendAsAddress]) -> String {
        let wanted = normalized(from)
        guard wanted.isEmpty else { return wanted }
        return addresses.first(where: { $0.isDefault }).map { normalized($0.email) } ?? ""
    }

    /// A signature's formatting, when it still belongs to the signature:
    /// HTML whose words are the signature's. Nil for any other.
    public static func formatting(_ html: String?, of signature: String) -> String? {
        guard let html, !html.isEmpty, !signature.isEmpty else { return nil }
        let document = RichText.document(html: html).trimmed
        return document.plainText == signature ? document.html : nil
    }

    /// What an address's signature box holds: what was written in it, or
    /// the standard signature while it has not been touched.
    public static func box(of email: String, in own: [String: String]) -> String {
        own[normalized(email)].map(cleaned) ?? standard
    }

    /// A message as HTML, when it still has the standard signature in it:
    /// the same words, line for line, with the signature as it is sent.
    /// Nil for every other message, which goes as the plain text it is.
    public static func html(for body: String) -> String? {
        // Line ends as any keyboard leaves them do not make it another
        // signature.
        let text = body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let document = RichText.document(plain: text, signature: standard, signatureHTML: nil)
        return document.hasFormatting ? document.html : nil
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The longest signature kept.
    public static let limit = 2000

    /// A signature as it is kept: without the space around it, and no
    /// longer than the limit.
    public static func cleaned(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    /// The signatures once one address's box is changed. `nil` puts the
    /// standard signature back in it.
    public static func setting(
        _ text: String?,
        for email: String,
        in own: [String: String]
    ) -> [String: String] {
        var next = own
        let key = normalized(email)
        guard !key.isEmpty else { return own }
        next[key] = text.map(cleaned)
        return next
    }

    /// A message body: what was typed, the signature, then the quoted or
    /// forwarded mail. Without a signature it is the typed text followed by
    /// the quoted mail, as it was before signatures.
    public static func body(typed: String, signature: String, quoted: String) -> String {
        guard !signature.isEmpty else { return typed + quoted }
        var body = typed + gap + signature
        if !quoted.isEmpty {
            body += quoted.hasPrefix("\n") ? quoted : gap + quoted
        }
        return body
    }

    /// The body after the sender changed from an address with one signature
    /// to an address with another. Nil when the old signature is no longer
    /// in the body as it was put there: the writer has made it theirs, and
    /// it is left alone. With no old signature the new one goes above
    /// `quoted`, the quoted mail the message began with, while that is
    /// still what the body ends with, and otherwise at the end.
    public static func swapping(
        _ old: String,
        for new: String,
        in body: String,
        quoted: String = ""
    ) -> String? {
        guard old != new else { return body }
        guard !old.isEmpty else {
            if !quoted.isEmpty, body.hasSuffix(quoted) {
                let typed = String(body.dropLast(quoted.count))
                return Self.body(typed: typed, signature: new, quoted: quoted)
            }
            return Self.body(typed: body, signature: new, quoted: "")
        }

        var lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        let oldLines = old.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= oldLines.count,
              let start = (0...(lines.count - oldLines.count)).first(where: {
                  lines[$0..<($0 + oldLines.count)].elementsEqual(oldLines)
              })
        else { return nil }

        if new.isEmpty {
            // The blank line that set the signature apart goes with it.
            let hasGap = start >= 2 && lines[start - 1].isEmpty
            lines.removeSubrange((hasGap ? start - 1 : start)..<(start + oldLines.count))
        } else {
            lines.replaceSubrange(
                start..<(start + oldLines.count),
                with: new.split(separator: "\n", omittingEmptySubsequences: false)
            )
        }
        return lines.joined(separator: "\n")
    }

    /// The body without the signature the app put in it: what is left is
    /// what the writer added.
    public static func removing(_ signature: String, from body: String) -> String {
        guard !signature.isEmpty else { return body }
        return swapping(signature, for: "", in: body) ?? body
    }

    private static func normalized(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
