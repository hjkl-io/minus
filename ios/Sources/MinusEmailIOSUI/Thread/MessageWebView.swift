import MinusEmailCore
import MinusEmailDesign
import QuickLook
import SwiftUI

/// A message body. HTML mail is rendered in a web view; plain-text mail is
/// shown as text.
struct MessageBodyView: View {
    @Environment(\.minusEmailPalette) private var palette
    @EnvironmentObject private var model: MobileAppModel
    let message: MailMessage

    #if canImport(WebKit)
    @State private var height: CGFloat = MessageWebView.initialHeight
    #endif
    /// The quoted mail of a plain-text message has been asked for.
    @State private var showsQuoted = false
    /// The message's pictures as files, and the one being looked at.
    @State private var pictures: [URL] = []
    @State private var shownPicture: URL?

    var body: some View {
        #if canImport(WebKit)
        if let html = message.renderableHTML {
            MessageWebView(
                document: MessageHTML.document(for: html),
                height: $height,
                loadImage: { [model, id = message.id] contentID in
                    await model.inlineImage(messageID: id, contentID: contentID)
                },
                openImages: { contentIDs, start in
                    showPictures(contentIDs, startingAt: start)
                }
            )
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: MinusEmailSpacing.sm, style: .continuous))
                // The system's viewer, as for an attachment: it zooms,
                // shares and saves, and goes from one picture to the next.
                .quickLookPreview($shownPicture, in: pictures)
        } else {
            text
        }
        #else
        text
        #endif
    }

    private func showPictures(_ contentIDs: [String], startingAt start: Int) {
        Task {
            let files = await model.inlineImageFiles(messageID: message.id, contentIDs: contentIDs)
            let chosen = files.indices.contains(start) ? files[start] : nil
            pictures = files.compactMap { $0 }
            shownPicture = chosen ?? pictures.first
        }
    }

    /// Plain text, with the mail it quotes behind three dots.
    private var text: some View {
        let parts = MessageText.splitQuoted(message.readableText)
        return VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
            Text(showsQuoted ? message.readableText : parts.written)
                .minusEmailType(MinusEmailTypography.body)
                .foregroundColor(palette.textPrimary.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if parts.quoted != nil, !showsQuoted {
                Button {
                    showsQuoted = true
                } label: {
                    Text("•••")
                        .font(MinusEmailTypography.callout.font(weight: .semibold))
                        .foregroundColor(palette.textSecondary.color)
                        .padding(.horizontal, MinusEmailSpacing.md)
                        .padding(.vertical, MinusEmailSpacing.hairline)
                        .background(Capsule().fill(palette.surface.color))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show quoted text")
            }
        }
    }
}

#if canImport(UIKit) && canImport(WebKit)
import UIKit
import WebKit

/// Renders untrusted mail HTML: page JavaScript is off, nothing is stored,
/// and a tapped link opens outside the app. The view grows to fit its content
/// so the thread scrolls as one page.
struct MessageWebView: UIViewRepresentable {
    static let initialHeight: CGFloat = 80

    let document: String
    @Binding var height: CGFloat
    /// Fetches an image the message carries itself, by its `cid:` id.
    let loadImage: @MainActor (String) async -> (data: Data, type: String)?
    /// One of those images was tapped: all of them, and which one.
    let openImages: @MainActor ([String], Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(height: $height, openImages: openImages)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.dataDetectorTypes = [.link, .phoneNumber]
        // Images inside the message itself are asked for as `cid:<id>`.
        if !WKWebView.handlesURLScheme(MessageInlineImageHandler.scheme) {
            configuration.setURLSchemeHandler(
                MessageInlineImageHandler(load: loadImage),
                forURLScheme: MessageInlineImageHandler.scheme
            )
        }

        // A short frame, so the content size reports the document's own height.
        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 320, height: 1),
            configuration: configuration
        )
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        // What shows before the message has loaded: the page it will have.
        let page = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x11 / 255, green: 0x12 / 255, blue: 0x14 / 255, alpha: 1)
                : .white
        }
        webView.backgroundColor = page
        webView.scrollView.backgroundColor = page
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsLinkPreview = false
        context.coordinator.observe(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.height = $height
        context.coordinator.openImages = openImages
        guard context.coordinator.loadedDocument != document else { return }
        context.coordinator.loadedDocument = document
        webView.loadHTMLString(document, baseURL: nil)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopObserving()
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        /// Mail wider than the screen is scaled down to fit, once.
        private enum Fit {
            case notNeeded
            case waiting
            case done
        }

        var height: Binding<CGFloat>
        var openImages: @MainActor ([String], Int) -> Void
        var loadedDocument: String? {
            didSet {
                fit = .notNeeded
                didFinish = false
            }
        }
        private var observation: NSKeyValueObservation?
        private weak var webView: WKWebView?
        private var fit = Fit.notNeeded
        private var didFinish = false

        init(height: Binding<CGFloat>, openImages: @escaping @MainActor ([String], Int) -> Void) {
            self.height = height
            self.openImages = openImages
        }

        func observe(_ webView: WKWebView) {
            self.webView = webView
            observation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.contentSizeChanged()
                }
            }
        }

        func stopObserving() {
            observation?.invalidate()
            observation = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            didFinish = true
            webView.markImages()
            contentSizeChanged()
        }

        /// Takes the document's height, but not while the document is wider
        /// than the view: that layout is about to be replaced by a scaled
        /// one, and its height would leave a gap under the message.
        private func contentSizeChanged() {
            guard let webView, webView.bounds.width > 0 else { return }
            let size = webView.scrollView.contentSize
            let overflows = size.width > webView.bounds.width + 1

            switch fit {
            case .notNeeded where overflows:
                if didFinish {
                    scaleToFit(webView, contentWidth: size.width)
                }
                return
            case .waiting where overflows:
                return
            case .waiting:
                fit = .done
            case .notNeeded, .done:
                break
            }
            grow(to: size.height)
        }

        /// Lays the message out at its own width; the web view then scales
        /// the page to the screen. This script is the app's own: the
        /// message's scripts stay off.
        private func scaleToFit(_ webView: WKWebView, contentWidth: CGFloat) {
            fit = .waiting
            let width = Int(contentWidth.rounded(.up))
            let script = """
            (function () {
              var meta = document.querySelector('meta[name=viewport]');
              if (meta) { meta.setAttribute('content', 'width=\(width)'); }
            })();
            """
            webView.evaluateJavaScript(script) { _, _ in }
            // If the scaled layout never arrives, show the message as it is.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.fit == .waiting else { return }
                self.fit = .done
                self.contentSizeChanged()
            }
        }

        /// Only grows: once the frame is taller than the document, the content
        /// size follows the frame and would never shrink back.
        private func grow(to value: CGFloat) {
            let next = value.rounded(.up)
            guard next.isFinite, next > height.wrappedValue + 0.5 else { return }
            height.wrappedValue = next
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                let scheme = url.scheme?.lowercased() ?? ""
                if scheme == MessageHTML.quoteScheme {
                    // The three dots: the quoted mail comes back, and the
                    // view grows as the page does.
                    webView.evaluateJavaScript(MessageHTML.showQuotedScript) { _, _ in }
                } else if webView.openImages(following: url, open: openImages) {
                    // A picture of the message's own: the gallery has it.
                } else if scheme == "mailto" {
                    // Written here, not in whichever app has the links.
                    NotificationCenter.default.post(name: .minusEmailMailto, object: url)
                } else if ["http", "https", "tel"].contains(scheme) {
                    UIApplication.shared.open(url)
                }
                decisionHandler(.cancel)
                return
            }
            // The message itself loads as about:blank. Anything else is the
            // page trying to go somewhere on its own.
            decisionHandler(url.scheme?.lowercased() == "about" ? .allow : .cancel)
        }
    }
}
#endif

#if canImport(WebKit)
import WebKit

/// Answers the web view's requests for `cid:` images. A request the web
/// view has stopped must not be answered, so the live ones are tracked.
@MainActor
final class MessageInlineImageHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "cid"

    private let load: @MainActor (String) async -> (data: Data, type: String)?
    private var live: Set<ObjectIdentifier> = []

    init(load: @escaping @MainActor (String) async -> (data: Data, type: String)?) {
        self.load = load
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        let raw = String(url.absoluteString.dropFirst(Self.scheme.count + 1))
        let contentID = raw.removingPercentEncoding ?? raw
        let key = ObjectIdentifier(task)
        live.insert(key)
        Task { @MainActor in
            let image = await self.load(contentID)
            guard self.live.remove(key) != nil else { return }
            guard let image else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            task.didReceive(URLResponse(
                url: url,
                mimeType: image.type,
                expectedContentLength: image.data.count,
                textEncodingName: nil
            ))
            task.didReceive(image.data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        live.remove(ObjectIdentifier(task))
    }
}
#endif

#if os(macOS) && canImport(WebKit)
import AppKit

/// The same on the Mac, where the web view is the Mac's own: it has no
/// scroll view to ask for the document's size, so the app's own script
/// measures the page, and the wheel is handed on to the thread around it.
struct MessageWebView: NSViewRepresentable {
    static let initialHeight: CGFloat = 80

    let document: String
    @Binding var height: CGFloat
    /// Fetches an image the message carries itself, by its `cid:` id.
    let loadImage: @MainActor (String) async -> (data: Data, type: String)?
    /// One of those images was tapped: all of them, and which one.
    let openImages: @MainActor ([String], Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(height: $height, openImages: openImages)
    }

    func makeNSView(context: Context) -> PassiveWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        if !WKWebView.handlesURLScheme(MessageInlineImageHandler.scheme) {
            configuration.setURLSchemeHandler(
                MessageInlineImageHandler(load: loadImage),
                forURLScheme: MessageInlineImageHandler.scheme
            )
        }

        let webView = PassiveWebView(
            frame: CGRect(x: 0, y: 0, width: 320, height: 1),
            configuration: configuration
        )
        webView.navigationDelegate = context.coordinator
        webView.allowsLinkPreview = false
        webView.onResize = { [weak coordinator = context.coordinator] in
            coordinator?.measure()
        }
        context.coordinator.webView = webView
        return webView
    }

    func updateNSView(_ webView: PassiveWebView, context: Context) {
        context.coordinator.height = $height
        context.coordinator.openImages = openImages
        guard context.coordinator.loadedDocument != document else { return }
        context.coordinator.loadedDocument = document
        webView.loadHTMLString(document, baseURL: nil)
    }

    static func dismantleNSView(_ webView: PassiveWebView, coordinator: Coordinator) {
        coordinator.webView = nil
        webView.onResize = nil
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    /// A web view that never scrolls itself: the message is as tall as its
    /// page, and the wheel belongs to the thread.
    final class PassiveWebView: WKWebView {
        var onResize: (() -> Void)?
        private var lastWidth: CGFloat = 0

        override func scrollWheel(with event: NSEvent) {
            nextResponder?.scrollWheel(with: event)
        }

        override func layout() {
            super.layout()
            if abs(bounds.width - lastWidth) > 0.5 {
                lastWidth = bounds.width
                onResize?()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var height: Binding<CGFloat>
        var openImages: @MainActor ([String], Int) -> Void
        var loadedDocument: String? {
            didSet {
                zoom = 1
                widest = 0
            }
        }
        weak var webView: PassiveWebView?
        /// How far the page is scaled down to fit a message wider than the
        /// view.
        private var zoom: CGFloat = 1
        /// The widest the page has measured at its own size.
        private var widest: CGFloat = 0

        init(height: Binding<CGFloat>, openImages: @escaping @MainActor ([String], Int) -> Void) {
            self.height = height
            self.openImages = openImages
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.markImages()
            measure()
            // Pictures arrive after the page: look again as they come in.
            for delay in [0.3, 1.0, 2.5, 5.0] {
                let document = loadedDocument
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard let self, self.loadedDocument == document else { return }
                    self.measure()
                }
            }
        }

        /// Asks the page how large it is. This script is the app's own: the
        /// message's scripts stay off.
        func measure() {
            guard let webView, webView.bounds.width > 0 else { return }
            let script = "[document.documentElement.scrollWidth, document.documentElement.scrollHeight]"
            webView.evaluateJavaScript(script) { [weak self] result, _ in
                Task { @MainActor in
                    guard let self, let sizes = result as? [Double], sizes.count == 2 else { return }
                    self.measured(width: CGFloat(sizes[0]), height: CGFloat(sizes[1]))
                }
            }
        }

        private func measured(width: CGFloat, height pageHeight: CGFloat) {
            guard let webView else { return }
            let available = webView.bounds.width
            guard available > 0, width > 0 else { return }
            // At its own size the page says how wide it is. Scaled down, it
            // only repeats the width it was given.
            if zoom > 0.999 {
                widest = width
            }
            let wanted = widest > available + 1 ? max(0.3, available / widest) : 1
            if abs(wanted - zoom) > 0.01 {
                zoom = wanted
                webView.pageZoom = wanted
                // The page lays itself out again: its height comes next.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    self?.measure()
                }
                return
            }
            let next = (pageHeight * zoom).rounded(.up)
            guard next.isFinite, abs(next - height.wrappedValue) > 0.5 else { return }
            height.wrappedValue = next
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                let scheme = url.scheme?.lowercased() ?? ""
                if scheme == MessageHTML.quoteScheme {
                    // The three dots: the quoted mail comes back, and the
                    // page is measured again.
                    webView.evaluateJavaScript(MessageHTML.showQuotedScript) { [weak self] _, _ in
                        Task { @MainActor in self?.measure() }
                    }
                } else if webView.openImages(following: url, open: openImages) {
                    // A picture of the message's own: the gallery has it.
                } else if scheme == "mailto" {
                    // Written here, not in whichever app has the links.
                    NotificationCenter.default.post(name: .minusEmailMailto, object: url)
                } else if ["http", "https", "tel"].contains(scheme) {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
                return
            }
            // The message itself loads as about:blank. Anything else is the
            // page trying to go somewhere on its own.
            decisionHandler(url.scheme?.lowercased() == "about" ? .allow : .cancel)
        }
    }
}
#endif
