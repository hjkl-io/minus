import Foundation

/// The pictures a message carries itself (`cid:` images), for looking at
/// one by one outside the page.
///
/// A message's own scripts are off, so a picture cannot say it was tapped.
/// A link can: each picture is put inside one, and following it is the tap.
public extension MessageHTML {
    /// The scheme of the link around a picture that can be looked at.
    static let imageScheme = "minus-image"

    /// Puts each of the message's own pictures inside its link. A picture
    /// that is already a link keeps its link, and one as small as an icon
    /// in a signature is left alone. The app runs this; it can run again.
    static let markImagesScript = """
    (function () {
      var images = document.querySelectorAll('img');
      var next = document.querySelectorAll('img[data-minus-image]').length;
      for (var i = 0; i < images.length; i++) {
        var image = images[i];
        var source = image.getAttribute('src') || '';
        if (source.slice(0, 4).toLowerCase() !== 'cid:') { continue; }
        if (image.hasAttribute('data-minus-image') || image.closest('a')) { continue; }
        if (image.naturalWidth > 0 && (image.naturalWidth < 64 || image.naturalHeight < 64)) { continue; }
        var link = document.createElement('a');
        link.href = '\(imageScheme):' + next;
        link.style.cssText = 'text-decoration:none;color:inherit;cursor:zoom-in';
        image.setAttribute('data-minus-image', String(next));
        image.parentNode.insertBefore(link, image);
        link.appendChild(image);
        next += 1;
      }
    })();
    """

    /// Which picture a followed link stands for.
    static func imageNumber(of url: URL) -> Int? {
        guard url.scheme?.lowercased() == imageScheme else { return nil }
        let text = url.absoluteString.dropFirst(imageScheme.count + 1)
        return Int(text).flatMap { $0 >= 0 ? $0 : nil }
    }

    /// Asks the page for the pictures that can be seen now, in the order
    /// the message has them, and where picture `number` is among them.
    /// Pictures in mail that is quoted and out of sight are left out.
    static func imagesScript(opening number: Int) -> String {
        """
        (function () {
          var sources = [];
          var at = 0;
          var images = document.querySelectorAll('img[data-minus-image]');
          for (var i = 0; i < images.length; i++) {
            var image = images[i];
            var own = image.getAttribute('data-minus-image') === '\(number)';
            if (!own && image.getClientRects().length === 0) { continue; }
            if (own) { at = sources.length; }
            sources.push(image.getAttribute('src') || '');
          }
          return [at, sources];
        })();
        """
    }

    /// Reads that script's answer: the pictures by the ids the message
    /// knows them by, and the one to start at. Nothing when the answer is
    /// not what the script gives or has no picture in it.
    static func images(fromAnswer answer: Any?) -> (contentIDs: [String], start: Int)? {
        guard let parts = answer as? [Any], parts.count == 2,
              let at = (parts[0] as? NSNumber)?.intValue,
              let sources = parts[1] as? [String]
        else { return nil }
        var start = 0
        var contentIDs: [String] = []
        for (index, source) in sources.enumerated() {
            guard let contentID = contentID(ofImageAddress: source) else { continue }
            if index == at {
                start = contentIDs.count
            }
            contentIDs.append(contentID)
        }
        return contentIDs.isEmpty ? nil : (contentIDs, start)
    }

    /// The id inside a `cid:` address, as the message's parts spell it.
    static func contentID(ofImageAddress address: String) -> String? {
        let prefix = "cid:"
        guard address.lowercased().hasPrefix(prefix) else { return nil }
        let raw = String(address.dropFirst(prefix.count))
        let contentID = raw.removingPercentEncoding ?? raw
        return contentID.isEmpty ? nil : contentID
    }
}
