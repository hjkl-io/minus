#if canImport(WebKit)
import MinusEmailCore
import WebKit

/// What a message's web view does for the pictures the message carries:
/// makes each one a link, and says which pictures there are when one is
/// followed.
extension WKWebView {
    func markImages() {
        evaluateJavaScript(MessageHTML.markImagesScript) { _, _ in }
    }

    /// Whether `url` is the link around a picture. When it is, `open` is
    /// given the message's pictures and the one that was chosen.
    func openImages(
        following url: URL,
        open: @escaping @MainActor ([String], Int) -> Void
    ) -> Bool {
        guard let number = MessageHTML.imageNumber(of: url) else { return false }
        evaluateJavaScript(MessageHTML.imagesScript(opening: number)) { answer, _ in
            guard let images = MessageHTML.images(fromAnswer: answer) else { return }
            let contentIDs = images.contentIDs
            let start = images.start
            Task { @MainActor in open(contentIDs, start) }
        }
        return true
    }
}
#endif
