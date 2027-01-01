import MinusEmailCore
import MinusEmailIOS
import Foundation

/// Attachments the reader opened, kept in the caches folder so iOS may
/// reclaim the space. Sign-out removes them.
enum AttachmentFiles {
    static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Attachments", isDirectory: true)
    }

    /// The copy on the phone, or a fresh one from `download`, which is given
    /// the attachment's id and answers with a temporary file.
    static func fetch(
        _ attachment: MailAttachment,
        download: (String) async throws -> URL
    ) async throws -> URL {
        let files = FileManager.default
        let folder = directory.appendingPathComponent(
            MobileFormatting.safeFilename(attachment.id),
            isDirectory: true
        )
        let file = folder.appendingPathComponent(MobileFormatting.safeFilename(attachment.filename))
        if files.fileExists(atPath: file.path) {
            return file
        }

        let downloaded = try await download(attachment.id)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? files.removeItem(at: file)
        try files.moveItem(at: downloaded, to: file)
        return file
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
