import MinusEmailCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The files a message being written carries: how much fits, what a picked
/// photo is called, what a forward brings along, and which kept files are
/// still needed. Nothing here touches a file or the network.
public enum MobileAttachments {
    /// The most one file may hold, and the most all the attachments of one
    /// message may hold together, forwarded ones included. The server's
    /// limit: Gmail takes 25 MB once the files are encoded.
    public static let limitBytes = 18_000_000

    /// The limit in words, for when something is left out because of it.
    public static let limitNote = "Attachments can be 18 MB in total at most."

    public static func totalBytes(_ attachments: [ComposeAttachment]) -> Int {
        attachments.reduce(0) { $0 + max(0, $1.sizeBytes) }
    }

    /// How many more bytes the message can take.
    public static func room(with attachments: [ComposeAttachment]) -> Int {
        max(0, limitBytes - totalBytes(attachments))
    }

    /// Whether a file of this size can join what the message carries.
    public static func fits(_ sizeBytes: Int, with attachments: [ComposeAttachment]) -> Bool {
        sizeBytes >= 0 && sizeBytes <= room(with: attachments)
    }

    /// What to say after picking when some files were left out: `tooLarge`
    /// did not fit under the limit, `unreadable` could not be read or were
    /// empty. Nil when everything picked was added.
    public static func leftOutNote(tooLarge: [String], unreadable: [String]) -> String? {
        var parts: [String] = []
        if tooLarge.count == 1 {
            parts.append("\(tooLarge[0]) was not added. \(limitNote)")
        } else if tooLarge.count > 1 {
            parts.append("\(tooLarge.count) files were not added. \(limitNote)")
        }
        if unreadable.count == 1 {
            parts.append("\(unreadable[0]) could not be attached.")
        } else if unreadable.count > 1 {
            parts.append("\(unreadable.count) files could not be attached.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    // MARK: - Photos

    /// A kind of picture: what mail calls it and how its file name ends.
    public struct ImageKind: Equatable, Sendable {
        public let contentType: String
        public let fileExtension: String

        public init(contentType: String, fileExtension: String) {
            self.contentType = contentType
            self.fileExtension = fileExtension
        }

        public static let jpeg = ImageKind(contentType: "image/jpeg", fileExtension: "jpg")
        public static let png = ImageKind(contentType: "image/png", fileExtension: "png")
        public static let gif = ImageKind(contentType: "image/gif", fileExtension: "gif")
        public static let webp = ImageKind(contentType: "image/webp", fileExtension: "webp")
        public static let tiff = ImageKind(contentType: "image/tiff", fileExtension: "tiff")
        public static let heic = ImageKind(contentType: "image/heic", fileExtension: "heic")
    }

    /// What kind of picture the bytes are, read from how the file begins.
    /// The photo picker says what a photo was in the library, which is not
    /// always what it hands over. Nil for anything not known here.
    public static func imageKind(of data: Data) -> ImageKind? {
        let head = [UInt8](data.prefix(12))
        func starts(with bytes: [UInt8], at offset: Int = 0) -> Bool {
            head.count >= offset + bytes.count
                && Array(head[offset..<(offset + bytes.count)]) == bytes
        }
        if starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if starts(with: [0x89, 0x50, 0x4E, 0x47]) { return .png }
        if starts(with: Array("GIF8".utf8)) { return .gif }
        if starts(with: Array("RIFF".utf8)), starts(with: Array("WEBP".utf8), at: 8) { return .webp }
        if starts(with: [0x49, 0x49, 0x2A, 0x00]) || starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return .tiff }
        if starts(with: Array("ftyp".utf8), at: 4) {
            let brands = ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"]
            if brands.contains(where: { starts(with: Array($0.utf8), at: 8) }) { return .heic }
        }
        return nil
    }

    /// A name for a picked photo, which has none of its own: "Photo 1.jpg",
    /// with the first number no attachment of the message uses yet.
    public static func photoName(fileExtension: String, among attachments: [ComposeAttachment]) -> String {
        var ending = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while ending.hasPrefix(".") {
            ending.removeFirst()
        }
        if ending == "jpeg" {
            ending = "jpg"
        }
        let taken = Set(attachments.map { stem($0.filename).lowercased() })
        var number = 1
        while taken.contains("photo \(number)") {
            number += 1
        }
        return ending.isEmpty ? "Photo \(number)" : "Photo \(number).\(ending)"
    }

    private static func stem(_ filename: String) -> String {
        guard let dot = filename.lastIndex(of: "."), dot != filename.startIndex else { return filename }
        return String(filename[..<dot])
    }

    // MARK: - Forwarding

    /// A received message's attachments as a forward of it carries them. The
    /// server has them and sends them on by their ids, so the phone keeps no
    /// file for these.
    public static func forwarded(from message: MailMessage) -> [ComposeAttachment] {
        message.attachments.map { attachment in
            ComposeAttachment(
                id: "forward:\(attachment.id)",
                filename: attachment.filename,
                contentType: attachment.contentType,
                sizeBytes: attachment.sizeBytes,
                forwardedAttachmentId: attachment.id
            )
        }
    }

    /// The message with none of its files uploaded. A send that was taken
    /// back used up its uploads: the server keeps an upload for one send.
    public static func withoutUploads(_ draft: ComposeDraft) -> ComposeDraft {
        var next = draft
        for index in next.attachments.indices {
            next.attachments[index].uploadId = nil
        }
        return next
    }

    // MARK: - Kept files

    /// The ids of the files the phone keeps for these attachments.
    public static func fileIDs(of attachments: [ComposeAttachment]) -> Set<String> {
        Set(attachments.filter { !$0.isForwarded }.map(\.id))
    }

    /// The kept files the drafts still need.
    public static func fileIDs(in drafts: [SavedDraft]) -> Set<String> {
        drafts.reduce(into: Set<String>()) { ids, saved in
            ids.formUnion(fileIDs(of: saved.draft.attachments))
        }
    }

    /// The kept files of sends that are not over: one still inside its
    /// retract window can be taken back and sent again, and a failed one is
    /// still in the outbox. A sent, cancelled or scheduled message is the
    /// server's from here on.
    public static func fileIDs(inUnfinished outbox: [OutboxRecord]) -> Set<String> {
        outbox.reduce(into: Set<String>()) { ids, record in
            switch record.state {
            case .pendingRetract, .releasing, .failed:
                ids.formUnion(fileIDs(of: record.draft.attachments))
            case .sent, .scheduled, .cancelled:
                break
            }
        }
    }
}

// MARK: - Uploading

/// How far the uploads that go before a send have got.
public struct MobileUploadProgress: Equatable, Sendable {
    /// The file going up now, counted from one.
    public let file: Int
    public let total: Int

    public init(file: Int, total: Int) {
        self.file = file
        self.total = total
    }

    public var label: String {
        total > 1 ? "Uploading \(file) of \(total)…" : "Uploading attachment…"
    }
}

/// What the server answers about a file it has taken in.
public struct MobileUploadedFile: Codable, Equatable, Sendable {
    /// Names the file when its message is sent. Good for one message.
    public let id: String
    public let filename: String
    public let contentType: String
    public let sizeBytes: Int
    public let sha256: String

    public init(id: String, filename: String, contentType: String, sizeBytes: Int, sha256: String) {
        self.id = id
        self.filename = filename
        self.contentType = contentType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}

public enum MobileUploadError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The server refused the file and said why, in words for the reader.
    case refused(String)
    /// The server did not accept the session.
    case signedOut
    /// Any other answer that is not a success.
    case server(status: Int)
    /// A success that could not be read.
    case unreadableAnswer
    /// The file is no longer on the phone.
    case missingFile(String)
    /// This mailbox has nowhere to upload to.
    case unavailable

    public var description: String {
        switch self {
        case .refused(let words):
            return words
        case .signedOut:
            return "The server did not accept the sign-in. Sign in again, then send the message."
        case .server(let status):
            return "The attachment could not be uploaded (HTTP \(status)). Try again."
        case .unreadableAnswer:
            return "The server answered the upload in an unexpected shape."
        case .missingFile(let filename):
            return "\(filename) is no longer on this phone. Remove it and attach it again."
        case .unavailable:
            return "Attachments cannot be sent from here."
        }
    }
}

/// Sends one of a message's files to the server, which keeps it until the
/// message goes. The mailbox asks for one file at a time.
public protocol MobileAttachmentUploading: Sendable {
    func upload(_ attachment: ComposeAttachment) async throws -> MobileUploadedFile
}

/// The upload as HTTP: the request that carries a file, and what the
/// server's answer means. The file itself is the body, sent by whoever makes
/// the request.
public enum MobileUpload {
    /// Long enough for the largest file on a slow connection.
    public static let timeout: TimeInterval = 600

    public static func request(
        endpoint: MobileEndpoint,
        filename: String,
        contentType: String,
        token: String
    ) -> URLRequest? {
        guard let url = endpoint.attachmentUploadURL(filename: filename) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(
            contentType.isEmpty ? "application/octet-stream" : contentType,
            forHTTPHeaderField: "Content-Type"
        )
        return request
    }

    /// Reads the answer. A refusal comes as a line of plain text meant for
    /// the person; anything else that is not a success is told by its status.
    public static func result(status: Int, body: Data) throws -> MobileUploadedFile {
        if (200..<300).contains(status) {
            guard let file = try? JSONDecoder().decode(MobileUploadedFile.self, from: body) else {
                throw MobileUploadError.unreadableAnswer
            }
            return file
        }
        if status == 401 {
            throw MobileUploadError.signedOut
        }
        let words = String(decoding: body, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A page from something in between is not a sentence from the server.
        guard !words.isEmpty, words.count <= 200, !words.contains("<") else {
            throw MobileUploadError.server(status: status)
        }
        throw MobileUploadError.refused(words)
    }
}
