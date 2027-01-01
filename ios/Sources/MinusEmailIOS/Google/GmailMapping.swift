import MinusEmailCore
import Foundation

/// Where an attachment's or an image's content is in a message Gmail sent
/// whole: the content itself when Gmail put it in the message, or the id to
/// fetch it by. Gmail gives a new id on every read, so it is never kept.
enum GmailContent: Equatable {
    case here(Data)
    case fetch(attachmentID: String)
}

/// Gmail's JSON read into the app's own mail types. The same rules as the
/// server's `gmail.rs`, which this mirrors, so a thread reads the same
/// whichever of the two fetched it.
///
/// Ids are Gmail's own: a thread's and a message's are used as they come, a
/// label's is its Gmail id, and an attachment's is its message's id and the
/// part's place in the message, which do not change between reads.
enum GmailMapping {
    // MARK: - Labels

    /// Every label of the account, by its Gmail id. A system label's name
    /// is its id (`INBOX`), which is how the phone files a thread.
    static func labels(_ list: [String: Any]) -> [String: MailLabel] {
        var table: [String: MailLabel] = [:]
        for label in GoogleJSON.objects(list, "labels") {
            guard let id = GoogleJSON.text(label, "id") else { continue }
            let system = (label["type"] as? String) == "system"
            let color = label["color"] as? [String: Any]
            table[id] = MailLabel(
                id: id,
                name: system ? id : (GoogleJSON.text(label, "name") ?? id),
                kind: system ? .system : .user,
                color: GoogleJSON.text(color, "backgroundColor"),
                unreadCount: (label["messagesUnread"] as? Int) ?? 0
            )
        }
        return table
    }

    /// Labels in the order they are handed on: by name, so two reads of the
    /// same mailbox give the same list.
    static func sorted(_ labels: [MailLabel]) -> [MailLabel] {
        labels.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// The labels a message or thread carries. An id Gmail's list did not
    /// name is kept when it reads as one of Gmail's own (`CATEGORY_FORUMS`),
    /// and dropped otherwise: the label was deleted a moment ago.
    static func labels(ids: [String], table: [String: MailLabel]) -> [MailLabel] {
        var found: [MailLabel] = []
        var seen = Set<String>()
        for id in ids where seen.insert(id).inserted {
            if let label = table[id] {
                found.append(label)
            } else if id == id.uppercased(), !id.hasPrefix("LABEL_") {
                found.append(MailLabel(id: id, name: id, kind: .system, color: nil, unreadCount: 0))
            }
        }
        return sorted(found)
    }

    // MARK: - Addresses

    /// The people in a header such as `To`. Commas inside quotes or angle
    /// brackets are part of a name, not the end of an address.
    static func addresses(_ value: String) -> [Participant] {
        var output: [Participant] = []
        var current = ""
        var inQuotes = false
        var inAngle = false
        for character in value {
            switch character {
            case "\"":
                inQuotes.toggle()
                current.append(character)
            case "<" where !inQuotes:
                inAngle = true
                current.append(character)
            case ">" where !inQuotes:
                inAngle = false
                current.append(character)
            case "," where !inQuotes && !inAngle:
                if let one = address(current) {
                    output.append(one)
                }
                current = ""
            default:
                current.append(character)
            }
        }
        if let one = address(current) {
            output.append(one)
        }
        return output.filter { !$0.email.isEmpty }
    }

    private static func address(_ raw: String) -> Participant? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if let start = value.firstIndex(of: "<"),
           let end = value.lastIndex(of: ">"),
           start < end {
            let email = value[value.index(after: start)..<end]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = value[..<start]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Participant(name: name.isEmpty ? nil : name, email: email)
        }
        return Participant(name: nil, email: value)
    }

    // MARK: - Parts of a message

    static func payload(_ message: [String: Any]) -> [String: Any]? {
        message["payload"] as? [String: Any]
    }

    static func parts(_ part: [String: Any]) -> [[String: Any]] {
        GoogleJSON.objects(part, "parts")
    }

    /// A header of a message or of one of its parts, whatever its case.
    static func header(_ part: [String: Any]?, _ name: String) -> String? {
        for header in GoogleJSON.objects(part, "headers") {
            if let found = header["name"] as? String,
               found.caseInsensitiveCompare(name) == .orderedSame {
                return header["value"] as? String
            }
        }
        return nil
    }

    static func labelIDs(_ message: [String: Any]) -> [String] {
        (message["labelIds"] as? [String]) ?? []
    }

    /// When Gmail took the message in. Gmail sends the milliseconds as text.
    static func receivedAt(_ message: [String: Any]) -> Date? {
        if let text = message["internalDate"] as? String, let millis = Double(text) {
            return Date(timeIntervalSince1970: millis / 1_000)
        }
        if let millis = message["internalDate"] as? Double {
            return Date(timeIntervalSince1970: millis / 1_000)
        }
        return nil
    }

    /// A message's preview line as plain text. Gmail HTML-escapes its
    /// snippets (`shouldn&#39;t`), and a list row shows text, not HTML.
    static func snippet(_ message: [String: Any]) -> String {
        unescaped((message["snippet"] as? String) ?? "")
    }

    /// Undoes HTML escaping of text. The ampersand goes last, so
    /// `&amp;lt;` comes out as the text `&lt;`.
    static func unescaped(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Content as Gmail sends it: base64 with `-` and `_`, often unpadded.
    static func bytes(_ encoded: String) -> Data? {
        var text = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 {
            text.append("=")
        }
        return Data(base64Encoded: text)
    }

    /// The character set a part says its text is in; nil when it says none
    /// or one this does not know, which is then read as UTF-8.
    static func encoding(contentType: String?) -> String.Encoding? {
        guard let lower = contentType?.lowercased(),
              let marker = lower.range(of: "charset=")
        else { return nil }
        var name = String(lower[marker.upperBound...])
        if let end = name.firstIndex(of: ";") {
            name = String(name[..<end])
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t\r\n"))
        switch name {
        case "utf-8", "utf8": return .utf8
        case "us-ascii", "ascii": return .ascii
        case "iso-8859-1", "latin1": return .isoLatin1
        case "iso-8859-2", "latin2": return .isoLatin2
        case "windows-1250", "cp1250": return .windowsCP1250
        case "windows-1251", "cp1251": return .windowsCP1251
        case "windows-1252", "cp1252": return .windowsCP1252
        case "windows-1253", "cp1253": return .windowsCP1253
        case "windows-1254", "cp1254": return .windowsCP1254
        case "shift_jis", "shift-jis": return .shiftJIS
        case "euc-jp": return .japaneseEUC
        case "iso-2022-jp": return .iso2022JP
        default: return nil
        }
    }

    static func text(_ data: Data, contentType: String?) -> String {
        if let named = encoding(contentType: contentType), named != .utf8,
           let read = String(data: data, encoding: named) {
            return read
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The first plain-text and the first HTML body of a message. A text
    /// file that came with the message is a file, not the body.
    static func bodies(_ message: [String: Any]) -> (text: String?, html: String?) {
        var text: String?
        var html: String?
        func walk(_ part: [String: Any]) {
            let kind = ((part["mimeType"] as? String) ?? "").lowercased()
            let filename = (part["filename"] as? String) ?? ""
            if filename.isEmpty,
               let body = part["body"] as? [String: Any],
               let encoded = body["data"] as? String,
               let data = bytes(encoded) {
                let content = Self.text(data, contentType: header(part, "Content-Type"))
                if kind == "text/plain", text == nil {
                    text = content
                } else if kind == "text/html", html == nil {
                    html = content
                }
            }
            for child in parts(part) {
                walk(child)
            }
        }
        if let top = payload(message) {
            walk(top)
        }
        return (text, html)
    }

    // MARK: - Images and files

    /// The image type a file name's ending stands for.
    static func imageType(ofName name: String) -> String? {
        guard let dot = name.lastIndex(of: ".") else { return nil }
        switch name[name.index(after: dot)...].lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "heic": return "image/heic"
        default: return nil
        }
    }

    /// The image type of a part. Some senders label an image as a plain
    /// file (`application/octet-stream`); its name then says what it is.
    static func imageType(_ part: [String: Any]) -> String? {
        let kind = ((part["mimeType"] as? String) ?? "").lowercased()
        if kind.hasPrefix("image/") {
            return kind
        }
        guard kind == "application/octet-stream",
              let name = part["filename"] as? String
        else { return nil }
        return imageType(ofName: name)
    }

    /// The id an image part is referred to by from the HTML (`cid:` + this),
    /// without the angle brackets of its `Content-ID` header.
    static func contentID(_ part: [String: Any]) -> String? {
        guard imageType(part) != nil, let raw = header(part, "Content-ID") else { return nil }
        let id = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n<>"))
        return id.isEmpty ? nil : id
    }

    /// Where a part's content is; nil when the part has none.
    static func content(_ part: [String: Any]) -> GmailContent? {
        let body = part["body"] as? [String: Any]
        if let id = GoogleJSON.text(body, "attachmentId") {
            return .fetch(attachmentID: id)
        }
        if let encoded = body?["data"] as? String, let data = bytes(encoded) {
            return .here(data)
        }
        return nil
    }

    /// The image a message's HTML shows in place by `cid:<wanted>`: its
    /// type and where its content is.
    static func inlineImage(_ message: [String: Any], contentID wanted: String) -> (type: String, content: GmailContent)? {
        func find(_ part: [String: Any]) -> [String: Any]? {
            if let id = contentID(part), id.caseInsensitiveCompare(wanted) == .orderedSame {
                return part
            }
            for child in parts(part) {
                if let found = find(child) {
                    return found
                }
            }
            return nil
        }
        guard let top = payload(message),
              let found = find(top),
              let type = imageType(found),
              let place = content(found)
        else { return nil }
        return (type, place)
    }

    /// An attachment's id: its message and the part's place in it.
    static func attachmentID(messageID: String, partID: String) -> String {
        "\(messageID)_\(partID)"
    }

    /// The message and the part an attachment id names.
    static func split(attachmentID: String) -> (messageID: String, partID: String)? {
        guard let mark = attachmentID.firstIndex(of: "_") else { return nil }
        let messageID = String(attachmentID[..<mark])
        guard !messageID.isEmpty else { return nil }
        return (messageID, String(attachmentID[attachmentID.index(after: mark)...]))
    }

    /// The part of a message at a place Gmail numbered (`0.1`); the whole
    /// message is the part with no number.
    static func part(_ message: [String: Any], partID wanted: String) -> [String: Any]? {
        func find(_ part: [String: Any]) -> [String: Any]? {
            if ((part["partId"] as? String) ?? "") == wanted {
                return part
            }
            for child in parts(part) {
                if let found = find(child) {
                    return found
                }
            }
            return nil
        }
        return payload(message).flatMap(find)
    }

    /// The files that came with a message. An image the HTML shows in place
    /// (a logo in a signature, a pasted screenshot) is part of the body, not
    /// a file beside it, and is left out.
    static func attachments(_ message: [String: Any], html: String?) -> [MailAttachment] {
        guard let messageID = GoogleJSON.text(message, "id"), let top = payload(message) else {
            return []
        }
        // Senders do not always write the id in the case they declared it.
        let shown = (html ?? "").lowercased()
        var output: [MailAttachment] = []
        func walk(_ part: [String: Any]) {
            let filename = (part["filename"] as? String) ?? ""
            let inPlace = contentID(part).map { shown.contains("cid:\($0.lowercased())") } ?? false
            if !filename.isEmpty, !inPlace {
                let body = part["body"] as? [String: Any]
                output.append(
                    MailAttachment(
                        id: attachmentID(messageID: messageID, partID: (part["partId"] as? String) ?? ""),
                        filename: filename,
                        contentType: (part["mimeType"] as? String) ?? "application/octet-stream",
                        sizeBytes: (body?["size"] as? Int) ?? 0,
                        sha256: nil
                    )
                )
            }
            for child in parts(part) {
                walk(child)
            }
        }
        walk(top)
        return output
    }

    // MARK: - Messages and threads

    static func message(_ value: [String: Any], threadID: String) -> MailMessage? {
        guard let id = GoogleJSON.text(value, "id") else { return nil }
        let top = payload(value)
        let body = bodies(value)
        let files = attachments(value, html: body.html)
        let from = header(top, "From").flatMap { addresses($0).first }
            ?? Participant(name: nil, email: "")
        return MailMessage(
            id: id,
            threadId: threadID,
            from: from,
            to: header(top, "To").map(addresses) ?? [],
            cc: header(top, "Cc").map(addresses) ?? [],
            subject: header(top, "Subject") ?? "",
            snippet: snippet(value),
            bodyText: body.text,
            bodyHtml: body.html,
            bodySha256: nil,
            receivedAt: GraphQLDateTime(receivedAt(value) ?? Date(timeIntervalSince1970: 0)),
            unread: labelIDs(value).contains("UNREAD"),
            hasAttachments: !files.isEmpty,
            attachments: files
        )
    }

    /// A thread's messages, oldest first.
    ///
    /// A draft among them is left out: it is a message being written, shown
    /// among the drafts, and not mail of the thread. A thread that is only
    /// a draft has no messages, and so is no thread.
    private static func messages(_ thread: [String: Any]) -> [[String: Any]] {
        GoogleJSON.objects(thread, "messages").filter { !labelIDs($0).contains("DRAFT") }.sorted {
            (receivedAt($0) ?? .distantPast) < (receivedAt($1) ?? .distantPast)
        }
    }

    /// Who wrote in the thread, the latest writer first, as the server
    /// lists them.
    private static func writers(_ messages: [[String: Any]]) -> [Participant] {
        messages.reversed().compactMap { message in
            header(payload(message), "From").flatMap { addresses($0).first }
        }
    }

    /// A thread as Gmail sends it whole. Nil when it has no messages.
    static func thread(_ value: [String: Any], labels table: [String: MailLabel]) -> MailThread? {
        guard let id = GoogleJSON.text(value, "id") else { return nil }
        let raw = messages(value)
        let read = raw.compactMap { message($0, threadID: id) }
        guard let first = read.first, let lastRaw = raw.last else { return nil }
        let ids = raw.flatMap(labelIDs)
        return MailThread(
            id: id,
            subject: first.subject,
            participants: writers(raw),
            labels: labels(ids: ids, table: table),
            lastMessageAt: GraphQLDateTime(receivedAt(lastRaw) ?? Date(timeIntervalSince1970: 0)),
            unread: ids.contains("UNREAD"),
            starred: ids.contains("STARRED"),
            messages: read
        )
    }

    /// A thread's row in a list, from Gmail's short form of the thread:
    /// headers and labels, no bodies. Nil when it has no messages.
    ///
    /// The short form does not list a message's parts, so whether a file
    /// came with it is read from the message's kind: `multipart/mixed` is
    /// how a message with files is put together.
    static func summary(_ value: [String: Any], labels table: [String: MailLabel]) -> ThreadSummary? {
        guard let id = GoogleJSON.text(value, "id") else { return nil }
        let raw = messages(value)
        guard let first = raw.first, let last = raw.last else { return nil }
        let ids = raw.flatMap(labelIDs)
        let hasFiles = raw.contains { message in
            ((payload(message)?["mimeType"] as? String) ?? "").lowercased() == "multipart/mixed"
        }
        return ThreadSummary(
            id: id,
            subject: header(payload(first), "Subject") ?? "",
            snippet: snippet(last),
            participants: writers(raw),
            lastMessageAt: GraphQLDateTime(receivedAt(last) ?? Date(timeIntervalSince1970: 0)),
            unread: ids.contains("UNREAD"),
            starred: ids.contains("STARRED"),
            labels: labels(ids: ids, table: table),
            messageCount: raw.count,
            hasAttachments: hasFiles,
            snoozedUntil: nil
        )
    }

    // MARK: - People

    /// The people written to, from the recipients of sent messages given
    /// newest first: whoever was written to most comes first, and among
    /// equals whoever was written to latest. A name is the first one seen.
    static func contacts(_ recipients: [[Participant]], limit: Int) -> [Contact] {
        var order: [String] = []
        var count: [String: Int] = [:]
        var known: [String: Participant] = [:]
        for message in recipients {
            for person in message {
                let key = person.email.lowercased()
                guard key.contains("@") else { continue }
                if count[key] == nil {
                    order.append(key)
                    known[key] = person
                } else if let first = known[key], first.name == nil, person.name != nil {
                    known[key] = Participant(name: person.name, email: first.email)
                }
                count[key, default: 0] += 1
            }
        }
        let place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        let ranked = order.sorted { left, right in
            let (a, b) = (count[left] ?? 0, count[right] ?? 0)
            return a != b ? a > b : (place[left] ?? 0) < (place[right] ?? 0)
        }
        return ranked.prefix(max(0, limit)).compactMap { key in
            known[key].map { Contact(name: $0.name, email: $0.email) }
        }
    }

    // MARK: - Who is signed in

    /// The addresses Gmail lets the account send from. Only verified ones
    /// count; the primary address is always verified.
    static func sendAs(_ list: [String: Any]) -> [SendAsAddress] {
        GoogleJSON.objects(list, "sendAs").compactMap { entry in
            let verified = GoogleJSON.flag(entry, "isPrimary")
                || (entry["verificationStatus"] as? String) == "accepted"
            guard verified, let email = GoogleJSON.text(entry, "sendAsEmail") else { return nil }
            return SendAsAddress(
                email: email,
                name: GoogleJSON.text(entry, "displayName"),
                isDefault: GoogleJSON.flag(entry, "isDefault"),
                signature: (entry["signature"] as? String).flatMap(signatureText)
            )
        }
    }

    /// A Gmail signature as plain text, for a composer that writes plain
    /// text. Gmail keeps signatures as HTML: a `<br>` and the edges of a
    /// block start a new line, every other tag is dropped, and a signature
    /// with no text left is no signature.
    static func signatureText(_ html: String) -> String? {
        var text = ""
        func push(_ piece: Substring) {
            for character in piece {
                if !character.isWhitespace {
                    text.append(character)
                } else if !text.isEmpty, !text.hasSuffix(" "), !text.hasSuffix("\n") {
                    // HTML treats any run of white space as one space.
                    text.append(" ")
                }
            }
        }

        var rest = Substring(html)
        while let start = rest.firstIndex(of: "<") {
            push(rest[..<start])
            guard let end = rest[start...].firstIndex(of: ">") else {
                // A lone `<` is text, not the start of a tag.
                rest = rest[start...]
                break
            }
            let inside = rest[rest.index(after: start)..<end]
            let name = String(
                inside
                    .drop(while: { $0 == "/" || $0 == " " })
                    .prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber) })
            ).lowercased()
            switch name {
            case "br":
                text.append("\n")
            case "div", "p", "li", "tr":
                if !text.isEmpty, !text.hasSuffix("\n") {
                    text.append("\n")
                }
            case "td", "th":
                // Table cells sit side by side.
                push(" ")
            default:
                break
            }
            rest = rest[rest.index(after: end)...]
        }
        push(rest)

        // Entities last, so an escaped `&lt;b&gt;` stays the text `<b>`.
        let plain = unescaped(text.replacingOccurrences(of: "&nbsp;", with: " "))
        var lines: [String] = []
        for line in plain.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty, lines.last?.isEmpty ?? true {
                continue
            }
            lines.append(trimmed)
        }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }
}
