import MinusEmailCore
import Foundation

/// What a server keeps for messages on their way, kept by the phone when it
/// does the mail work itself: the files of a message until it is sent, and
/// the messages scheduled for later. One folder per account, in the app's
/// own data.
///
/// A scheduled message leaves when the app is next open at or after its
/// time; nothing can send it while the app is closed.
public actor PhoneOutbox {
    /// A message waiting for its time.
    struct Entry: Codable, Equatable, Sendable {
        var id: String
        var input: ScheduleSendInput
        var state: OutboundQueueState
        var lastError: String?
        var createdAt: Date
        var updatedAt: Date
        var attempts: Int
    }

    /// A file taken in for a message.
    struct Upload: Codable, Equatable, Sendable {
        var id: String
        var filename: String
        var contentType: String
        var sizeBytes: Int
    }

    /// Sends remembered as tried, so a second try looks for the first.
    static let attemptsKept = 200

    private let directory: URL
    private let files = FileManager.default

    public init(directory: URL) {
        self.directory = directory
    }

    private var uploads: URL {
        directory.appendingPathComponent("uploads", isDirectory: true)
    }

    private var scheduledFile: URL {
        directory.appendingPathComponent("scheduled.json")
    }

    private var attemptsFile: URL {
        directory.appendingPathComponent("attempts.json")
    }

    /// Forgets everything: the account signed out.
    public func removeAll() {
        try? files.removeItem(at: directory)
    }

    // MARK: - Files

    /// An id as this hands them out, and nothing that could name a file
    /// outside the folder.
    static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 64 && text.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-")
        }
    }

    private func content(_ id: String) -> URL {
        uploads.appendingPathComponent("\(id).bin")
    }

    private func description(_ id: String) -> URL {
        uploads.appendingPathComponent("\(id).json")
    }

    /// Takes a copy of a message's file and answers as a server does.
    public func keep(_ attachment: ComposeAttachment, from source: URL) throws -> MobileUploadedFile {
        try files.createDirectory(at: uploads, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        try files.copyItem(at: source, to: content(id))
        let size = attachment.sizeBytes
        let kept = Upload(
            id: id,
            filename: attachment.filename,
            contentType: attachment.contentType,
            sizeBytes: size
        )
        try JSONEncoder().encode(kept).write(to: description(id), options: .atomic)
        return MobileUploadedFile(
            id: id,
            filename: kept.filename,
            contentType: kept.contentType,
            sizeBytes: size,
            sha256: ""
        )
    }

    /// A kept file and what it is; nil when it is not here.
    func upload(_ id: String) -> (upload: Upload, data: Data)? {
        guard Self.isID(id),
              let described = try? Data(contentsOf: description(id)),
              let kept = try? JSONDecoder().decode(Upload.self, from: described),
              let data = try? Data(contentsOf: content(id))
        else { return nil }
        return (kept, data)
    }

    func removeUploads(_ ids: [String]) {
        for id in ids where Self.isID(id) {
            try? files.removeItem(at: content(id))
            try? files.removeItem(at: description(id))
        }
    }

    /// How long a file no message is waiting for is kept. A send that was
    /// taken back leaves its copies behind; the next try makes new ones.
    static let strayLifetime: TimeInterval = 48 * 60 * 60

    /// Removes the kept files that no scheduled message needs and that
    /// have been here longer than a message takes to go.
    func sweepUploads(now: Date) {
        let needed = Set(entries().flatMap { $0.input.attachmentIds ?? [] })
        let names = (try? files.contentsOfDirectory(atPath: uploads.path)) ?? []
        for name in names {
            let id = String(name.prefix(while: { $0 != "." }))
            guard !needed.contains(id) else { continue }
            let file = uploads.appendingPathComponent(name)
            let changed = (try? files.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            if let changed, now.timeIntervalSince(changed) > Self.strayLifetime {
                try? files.removeItem(at: file)
            }
        }
    }

    // MARK: - Scheduled messages

    func entries() -> [Entry] {
        guard let data = try? Data(contentsOf: scheduledFile) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([Entry].self, from: data)) ?? []
    }

    private func save(_ entries: [Entry]) throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(entries).write(to: scheduledFile, options: .atomic)
    }

    /// Keeps a message for its time. Asked twice for the same message, it
    /// answers with the one it has; `known` says so.
    func schedule(_ input: ScheduleSendInput, now: Date) throws -> (entry: Entry, known: Bool) {
        var all = entries()
        if let kept = all.first(where: { $0.input.idempotencyKey == input.idempotencyKey }) {
            return (kept, true)
        }
        let entry = Entry(
            id: UUID().uuidString.lowercased(),
            input: input,
            state: .scheduled,
            lastError: nil,
            createdAt: now,
            updatedAt: now,
            attempts: 0
        )
        all.append(entry)
        try save(all)
        return (entry, false)
    }

    func entry(_ id: String) -> Entry? {
        entries().first(where: { $0.id == id })
    }

    /// Writes an entry's new state. One that is sent or cancelled is done
    /// with and leaves the list.
    func update(_ entry: Entry) throws {
        var all = entries()
        all.removeAll { $0.id == entry.id }
        if entry.state == .scheduled || entry.state == .failed {
            all.append(entry)
        }
        try save(all)
    }

    // MARK: - Tries

    /// Notes that a send is being tried and says whether it was tried
    /// before, in which case Gmail may already have the message.
    func noteAttempt(_ key: String) -> Bool {
        var keys = (try? Data(contentsOf: attemptsFile))
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        if keys.contains(key) {
            return true
        }
        keys.append(key)
        if keys.count > Self.attemptsKept {
            keys.removeFirst(keys.count - Self.attemptsKept)
        }
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(keys).write(to: attemptsFile, options: .atomic)
        return false
    }
}

/// "Uploads" a message's file by handing the phone's outbox a copy of it.
public struct PhoneAttachmentUploader: MobileAttachmentUploading {
    let outbox: PhoneOutbox
    /// Where the app keeps the file of an attachment being written.
    let file: @Sendable (ComposeAttachment) -> URL

    public init(outbox: PhoneOutbox, file: @escaping @Sendable (ComposeAttachment) -> URL) {
        self.outbox = outbox
        self.file = file
    }

    public func upload(_ attachment: ComposeAttachment) async throws -> MobileUploadedFile {
        let source = file(attachment)
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw MobileUploadError.missingFile(attachment.filename)
        }
        do {
            return try await outbox.keep(attachment, from: source)
        } catch {
            throw MobileUploadError.refused("\(attachment.filename) could not be kept for sending. Try again.")
        }
    }
}
