import Foundation

/// The name a picture from inside a message is given as a file. The
/// message has no name for it, only an id, and the system's viewer reads
/// what a file is from the end of its name.
public enum PictureFilename {
    /// "Picture 2.png", for the second picture of a message and the kind
    /// the mail says it is.
    public static func name(number: Int, type: String) -> String {
        "Picture \(max(number, 1)).\(fileExtension(forType: type))"
    }

    /// The ending for a kind of picture, such as `image/jpeg`. A kind with
    /// no usual ending keeps its own name when that is plain letters, and
    /// anything else is taken for a JPEG, the commonest picture in mail.
    static func fileExtension(forType type: String) -> String {
        let kind = type
            .split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: .whitespaces)
            .lowercased() ?? ""
        if let known = endings[kind] {
            return known
        }
        let parts = kind.split(separator: "/")
        guard parts.count == 2, parts[0] == "image" else { return "jpg" }
        let own = String(parts[1])
        let plain = !own.isEmpty && own.count <= 5 && own.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return plain ? own : "jpg"
    }

    private static let endings = [
        "image/jpeg": "jpg",
        "image/jpg": "jpg",
        "image/pjpeg": "jpg",
        "image/svg+xml": "svg",
        "image/tiff": "tiff",
        "image/x-icon": "ico",
        "image/vnd.microsoft.icon": "ico",
        "image/x-ms-bmp": "bmp",
    ]
}
