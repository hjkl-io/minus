import Foundation

/// A message about to be sent, in the terms of its headers.
struct OutgoingMail: Equatable {
    /// A whole `From` header value. Gmail uses the account's default
    /// address when there is none.
    var from: String?
    var to: [String]
    var cc: [String]
    var bcc: [String]
    var subject: String
    var text: String
    var html: String?
    /// This message's own id, without angle brackets.
    var messageID: String
    /// The `Message-ID` of the message this one answers.
    var inReplyTo: String?
    /// The `References` of the message this one answers.
    var references: String?
    var date: Date
}

/// A message written out as Gmail's send takes it (RFC 5322 and MIME). The
/// same shape as the server's `gmail.rs` builds: a text body, or text and
/// HTML as alternatives, and with files a `multipart/mixed` around them.
enum GmailMIME {
    struct File: Equatable {
        var filename: String
        var contentType: String
        var data: Data
    }

    // MARK: - The whole message

    /// A message without files.
    static func message(_ mail: OutgoingMail, boundary: String) -> Data {
        Data((headers(mail) + body(mail, boundary: boundary)).utf8)
    }

    /// A message with files. Base64 has no `-` in its alphabet and file
    /// names lose their line breaks, so no line of content can be taken
    /// for a boundary.
    static func message(
        _ mail: OutgoingMail,
        files: [File],
        boundary: String,
        mixedBoundary: String
    ) -> Data {
        var raw = headers(mail)
        raw += "Content-Type: multipart/mixed; boundary=\"\(mixedBoundary)\"\r\n\r\n"
        raw += "--\(mixedBoundary)\r\n"
        raw += body(mail, boundary: boundary)
        var data = Data(raw.utf8)
        for file in files {
            var kind = safeContentType(file.contentType)
            // A message or multipart type may not be base64 encoded (RFC
            // 2046), so a file of one travels as plain bytes under its name.
            if kind.hasPrefix("message/") || kind.hasPrefix("multipart/") {
                kind = "application/octet-stream"
            }
            var part = "--\(mixedBoundary)\r\n"
            part += "Content-Type: \(kind)\r\n"
            part += "Content-Disposition: attachment;\r\n \(filenameParameters(attachmentFilename(file.filename)))\r\n"
            part += "Content-Transfer-Encoding: base64\r\n\r\n"
            data.append(Data(part.utf8))
            data.append(Data(wrapped(file.data).utf8))
            data.append(Data("\r\n".utf8))
        }
        data.append(Data("--\(mixedBoundary)--\r\n".utf8))
        return data
    }

    /// What Gmail's JSON send takes: the message in base64 with `-` and `_`.
    static func raw(_ message: Data) -> String {
        message.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Pieces

    /// The headers every message starts with, up to `MIME-Version`.
    static func headers(_ mail: OutgoingMail) -> String {
        var raw = ""
        if let from = mail.from, !from.isEmpty {
            raw += "From: \(line(from))\r\n"
        }
        raw += "To: \(line(mail.to.joined(separator: ", ")))\r\n"
        if !mail.cc.isEmpty {
            raw += "Cc: \(line(mail.cc.joined(separator: ", ")))\r\n"
        }
        if !mail.bcc.isEmpty {
            raw += "Bcc: \(line(mail.bcc.joined(separator: ", ")))\r\n"
        }
        raw += "Subject: \(encodedWord(mail.subject))\r\n"
        raw += "Date: \(date(mail.date))\r\n"
        raw += "Message-ID: <\(line(mail.messageID))>\r\n"
        // Gmail gives a sent message a Message-ID of its own, so the same
        // value rides in a header Gmail leaves alone: it is how a send whose
        // answer was lost is found again instead of sent twice.
        raw += "X-Minus-Message-ID: <\(line(mail.messageID))>\r\n"
        // The program the message was written in, as mail programs say it.
        raw += "X-Mailer: Minus\r\n"
        if let answered = mail.inReplyTo.map(line), !answered.isEmpty {
            raw += "In-Reply-To: \(answered)\r\n"
            let chain = [mail.references.map(line) ?? "", answered]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            raw += "References: \(chain)\r\n"
        }
        raw += "MIME-Version: 1.0\r\n"
        return raw
    }

    /// What the message says, as a MIME entity: `text/plain`, or
    /// `multipart/alternative` when there is HTML as well.
    static func body(_ mail: OutgoingMail, boundary: String) -> String {
        let text = wrapped(Data(mail.text.utf8))
        guard let html = mail.html, !html.isEmpty else {
            return "Content-Type: text/plain; charset=\"UTF-8\"\r\n"
                + "Content-Transfer-Encoding: base64\r\n\r\n"
                + text + "\r\n"
        }
        var raw = "Content-Type: multipart/alternative; boundary=\"\(boundary)\"\r\n\r\n"
        raw += "--\(boundary)\r\n"
        raw += "Content-Type: text/plain; charset=\"UTF-8\"\r\n"
        raw += "Content-Transfer-Encoding: base64\r\n\r\n"
        raw += text
        raw += "\r\n--\(boundary)\r\n"
        raw += "Content-Type: text/html; charset=\"UTF-8\"\r\n"
        raw += "Content-Transfer-Encoding: base64\r\n\r\n"
        raw += wrapped(Data(html.utf8))
        raw += "\r\n--\(boundary)--\r\n"
        return raw
    }

    /// Base64 in lines of 76 characters.
    static func wrapped(_ data: Data) -> String {
        let whole = data.base64EncodedString()
        var lines: [Substring] = []
        var rest = Substring(whole)
        while !rest.isEmpty {
            lines.append(rest.prefix(76))
            rest = rest.dropFirst(76)
        }
        return lines.joined(separator: "\r\n")
    }

    /// A header value on one line: nothing in it can start another header.
    static func line(_ value: String) -> String {
        String(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespaces)
    }

    /// Text for a header that takes only ASCII: as it is when it is ASCII,
    /// otherwise as an encoded word (RFC 2047).
    static func encodedWord(_ text: String) -> String {
        let plain = text.unicodeScalars.allSatisfy {
            $0.isASCII && !CharacterSet.controlCharacters.contains($0)
        }
        return plain ? text : "=?UTF-8?B?\(Data(text.utf8).base64EncodedString())?="
    }

    /// `Mon, 21 Dec 2026 10:00:00 +0000`.
    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss '+0000'"
        return formatter.string(from: date)
    }

    /// A `From` header value for one of the account's addresses. Both come
    /// from Gmail's own settings; anything that could break out of the
    /// header is still removed.
    static func fromHeader(name: String?, email: String) -> String {
        let address = String(line(email).filter { $0 != "<" && $0 != ">" && $0 != " " })
        let shown = line(name ?? "").filter { $0 != "\"" && $0 != "\\" }
        if shown.isEmpty {
            return address
        }
        let ascii = shown.unicodeScalars.allSatisfy { $0.isASCII }
        return ascii ? "\"\(shown)\" <\(address)>" : "\(encodedWord(shown)) <\(address)>"
    }

    // MARK: - Files

    /// A file name that is safe to write into a header: the last path
    /// component, without control or text-direction characters, of a
    /// bounded length with its ending kept, and `attachment` when nothing
    /// is left.
    static func attachmentFilename(_ raw: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let direction: Set<Unicode.Scalar> = [
            "\u{200E}", "\u{200F}", "\u{2028}", "\u{2029}", "\u{202A}", "\u{202B}",
            "\u{202C}", "\u{202D}", "\u{202E}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
        ]
        let kept = last.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !direction.contains($0)
        }
        let cleaned = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
        if cleaned.allSatisfy({ $0 == "." }) {
            return "attachment"
        }
        guard cleaned.count > maxFilenameLength else { return cleaned }
        if let dot = cleaned.lastIndex(of: "."), dot != cleaned.startIndex {
            let ending = cleaned[dot...]
            if ending.count <= 16 {
                return String(cleaned.prefix(maxFilenameLength - ending.count)) + ending
            }
        }
        return String(cleaned.prefix(maxFilenameLength))
    }

    static let maxFilenameLength = 120

    /// The `filename` parameters of a `Content-Disposition` header. A plain
    /// ASCII name is a quoted string. Any other name is given twice: in
    /// full as an RFC 2231 `filename*`, which current mail programs read,
    /// and before it as a quoted ASCII stand-in for those that do not.
    static func filenameParameters(_ filename: String) -> String {
        let plain = String(filename.map { character -> Character in
            character.isASCII && character != "\"" && character != "\\" ? character : "_"
        })
        if plain == filename {
            return "filename=\"\(plain)\""
        }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$&+-.^_`|~".utf8)
        var encoded = ""
        for byte in filename.utf8 {
            if allowed.contains(byte) {
                encoded.append(Character(Unicode.Scalar(byte)))
            } else {
                encoded += "%" + (byte < 16 ? "0" : "") + String(byte, radix: 16, uppercase: true)
            }
        }
        return "filename=\"\(plain)\";\r\n filename*=UTF-8''\(encoded)"
    }

    /// The sender chose the type, so only a plain `type/subtype` goes on.
    static func safeContentType(_ value: String) -> String {
        let plain = (value.split(separator: ";", omittingEmptySubsequences: false).first.map(String.init) ?? "")
            .trimmingCharacters(in: .whitespaces)
        let pieces = plain.split(separator: "/", omittingEmptySubsequences: false)
        let valid = pieces.count == 2
            && pieces.allSatisfy { !$0.isEmpty }
            && plain.unicodeScalars.allSatisfy { scalar in
                scalar.isASCII
                    && (CharacterSet.alphanumerics.contains(scalar) || "/-+._".unicodeScalars.contains(scalar))
            }
        return valid ? plain.lowercased() : "application/octet-stream"
    }
}
