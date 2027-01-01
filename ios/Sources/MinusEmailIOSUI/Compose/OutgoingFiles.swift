import MinusEmailCore
import MinusEmailIOS
import Foundation
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The files attached to messages that are not sent yet, each under its
/// attachment's id. They are kept with the app's own data and not in a
/// cache: a draft can wait for days and must still have its files. A file
/// goes when its attachment is taken off the message or the message is
/// sent, and whatever nothing refers to is cleared out at start-up.
enum OutgoingFiles {
    /// What became of a chosen file.
    enum Taken: Sendable {
        case kept(ComposeAttachment)
        /// Larger than the room the message has left; nothing was copied.
        case tooLarge
    }

    static var directory: URL {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return support
            .appendingPathComponent("Minus", isDirectory: true)
            .appendingPathComponent("Outgoing", isDirectory: true)
    }

    /// The name a file is kept under, which is its attachment's id.
    static func name(for id: String) -> String {
        MobileFormatting.safeFilename(id)
    }

    static func file(id: String) -> URL {
        directory.appendingPathComponent(name(for: id), isDirectory: false)
    }

    /// Keeps a picked picture under the attachment's id.
    static func write(_ data: Data, id: String) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file(id: id), options: .atomic)
    }

    /// Copies a chosen file in under the attachment's id, unless it is
    /// larger than `room` bytes. The caller holds the right to read it.
    static func take(_ source: URL, id: String, room: Int) async throws -> Taken {
        try copy(source, id: id, room: room)
    }

    private static func copy(_ source: URL, id: String, room: Int) throws -> Taken {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = file(id: id)

        var coordinationError: NSError?
        var outcome: Result<Taken, Error>?
        // Reading through a coordinator waits for a file that is still
        // coming down from iCloud or another provider.
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
            outcome = Result<Taken, Error>(catching: {
                let values = try readable.resourceValues(
                    forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]
                )
                guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
                    throw CocoaError(.fileReadUnknown)
                }
                guard size <= room else { return Taken.tooLarge }
                try? files.removeItem(at: destination)
                try files.copyItem(at: readable, to: destination)
                let type = values.contentType
                    ?? UTType(filenameExtension: source.pathExtension)
                return Taken.kept(
                    ComposeAttachment(
                        id: id,
                        filename: source.lastPathComponent,
                        contentType: type?.preferredMIMEType ?? "application/octet-stream",
                        sizeBytes: size
                    )
                )
            })
        }
        if let coordinationError {
            throw coordinationError
        }
        guard let outcome else {
            throw CocoaError(.fileReadUnknown)
        }
        return try outcome.get()
    }

    /// A HEIC picture as a JPEG, which every mail reader can open. Nil when
    /// the picture cannot be read.
    static func jpeg(from data: Data) async -> Data? {
        #if canImport(UIKit)
        return UIImage(data: data)?.jpegData(compressionQuality: 0.9)
        #elseif os(macOS)
        guard let image = NSImage(data: data), let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff)
        else { return nil }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        #else
        return nil
        #endif
    }

    /// The names of the files kept now.
    static func keptNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    static func remove(ids: Set<String>) {
        for id in ids {
            try? FileManager.default.removeItem(at: file(id: id))
        }
    }

    /// Clears out every kept file that is not one of the attachments
    /// `needed`. Only the files in `names` are looked at: the ones that
    /// were there before the caller worked out what is needed.
    static func remove(names: [String], except needed: Set<String>) {
        let keep = Set(needed.map { name(for: $0) })
        for kept in names where !keep.contains(kept) {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(kept, isDirectory: false)
            )
        }
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Uploads a kept file to the server the app is signed in to, as the body
/// of one request, straight from the file.
struct ServerAttachmentUploader: MobileAttachmentUploading {
    let configuration: MobileConfiguration

    func upload(_ attachment: ComposeAttachment) async throws -> MobileUploadedFile {
        let file = OutgoingFiles.file(id: attachment.id)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw MobileUploadError.missingFile(attachment.filename)
        }
        guard let token = configuration.sessionToken,
              let request = MobileUpload.request(
                  endpoint: configuration.endpoint,
                  filename: attachment.filename,
                  contentType: attachment.contentType,
                  token: token
              )
        else { throw MobileUploadError.signedOut }

        let (body, response) = try await URLSession.shared.upload(for: request, fromFile: file)
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw MobileUploadError.unreadableAnswer
        }
        return try MobileUpload.result(status: status, body: body)
    }
}
