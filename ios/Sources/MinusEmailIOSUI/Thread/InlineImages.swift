import MinusEmailIOS
import Foundation

/// Images that messages show in place (a logo in a signature, a pasted
/// screenshot), kept in the caches folder so each is fetched once. Sign-out
/// removes them.
enum InlineImages {
    static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("InlineImages", isDirectory: true)
    }

    /// The copy on the phone, or a fresh one from `load`.
    static func fetch(
        messageID: String,
        contentID: String,
        load: () async throws -> MobileInlineImage
    ) async throws -> MobileInlineImage {
        let files = FileManager.default
        let folder = directory.appendingPathComponent(
            MobileFormatting.safeFilename(messageID),
            isDirectory: true
        )
        let file = folder.appendingPathComponent(MobileFormatting.safeFilename(contentID))
        let typeFile = file.appendingPathExtension("type")
        if let data = try? Data(contentsOf: file),
           let type = try? String(contentsOf: typeFile, encoding: .utf8) {
            return MobileInlineImage(data: data, type: type)
        }

        let image = try await load()
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? image.data.write(to: file, options: .atomic)
        try? image.type.write(to: typeFile, atomically: true, encoding: .utf8)
        return image
    }

    /// The picture as a file the system's viewer can open, share and
    /// save: a copy under a name that says what it is. `number` is its
    /// place among the message's pictures, counted from one.
    static func file(
        messageID: String,
        contentID: String,
        number: Int,
        load: () async throws -> MobileInlineImage
    ) async throws -> URL {
        let image = try await fetch(messageID: messageID, contentID: contentID, load: load)
        let folder = directory
            .appendingPathComponent(MobileFormatting.safeFilename(messageID), isDirectory: true)
            .appendingPathComponent("shown-" + MobileFormatting.safeFilename(contentID), isDirectory: true)
        let file = folder.appendingPathComponent(PictureFilename.name(number: number, type: image.type))
        let files = FileManager.default
        if !files.fileExists(atPath: file.path) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try image.data.write(to: file, options: .atomic)
        }
        return file
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
