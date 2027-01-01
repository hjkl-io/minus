import MinusEmailDesign
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// A hold on the scroll view a screen is drawn in, so that a key can move
/// it. SwiftUI scrolls to a view by its name and not by a distance, and a
/// long message is one view.
@MainActor
final class ScrollHandle: ObservableObject {
    #if canImport(UIKit)
    fileprivate weak var scrollView: UIScrollView?
    #elseif os(macOS)
    fileprivate weak var scrollView: NSScrollView?
    #endif

    /// How far a key moves what is read.
    enum Reach {
        /// A row key. On the Mac a few lines, and a key held down repeats,
        /// so the page rolls. A keyboard on an iPad says a key once however
        /// long it is held, so there a press moves a good part of the screen.
        case step
        /// Nearly all of what is on screen, keeping a little in sight.
        case page
    }

    /// When a key last moved it.
    private var movedAt = Date.distantPast

    /// Whether a key moved it a moment ago: the key is then being held, or
    /// pressed over and over, and reaching the end is not a wish to leave.
    var movedLately: Bool {
        Date().timeIntervalSince(movedAt) < 0.6
    }

    /// Moves down for a step above zero and up for one below. False when
    /// it was at that end already.
    @discardableResult
    func nudge(_ step: Int, _ reach: Reach = .step) -> Bool {
        #if canImport(UIKit)
        guard let scrollView else { return false }
        let inset = scrollView.adjustedContentInset
        let top = -inset.top
        let bottom = max(top, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        let from = scrollView.contentOffset.y
        let seen = scrollView.bounds.height - inset.top - inset.bottom
        let distance = reach == .page ? seen * Self.page : seen * Self.part
        let to = min(bottom, max(top, from + CGFloat(step) * distance))
        guard abs(to - from) >= 1 else { return false }
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: to), animated: true)
        movedAt = Date()
        return true
        #elseif os(macOS)
        guard let scrollView, let document = scrollView.documentView else { return false }
        let clip = scrollView.contentView
        let top = -scrollView.contentInsets.top
        let bottom = max(top, document.frame.height - clip.bounds.height + scrollView.contentInsets.bottom)
        let from = clip.bounds.origin.y
        let seen = clip.bounds.height - scrollView.contentInsets.top - scrollView.contentInsets.bottom
        let distance = reach == .page ? seen * Self.page : Self.lines
        let to = min(bottom, max(top, from + CGFloat(step) * distance))
        guard abs(to - from) >= 1 else { return false }
        NSAnimationContext.runAnimationGroup { context in
            // Shorter than the keyboard's repeat, so a held key rolls on
            // without one move running into the next.
            context.duration = reach == .page ? MinusEmailMotion.maximum : 0.06
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: to))
        }
        scrollView.reflectScrolledClipView(clip)
        movedAt = Date()
        return true
        #else
        return false
        #endif
    }

    /// How much of the screen a row key moves on a touch device: less than
    /// all of it, so the eye keeps its place.
    private static let part: CGFloat = 0.4
    /// How much of it a page key moves.
    private static let page: CGFloat = 0.85
    /// How far a row key moves on the Mac: about three lines of a message.
    private static let lines: CGFloat = 60
}

/// Placed inside a scroll view's content, it tells the handle which scroll
/// view that is. It draws nothing.
struct ScrollHandleAnchor {
    let handle: ScrollHandle
}

#if canImport(UIKit)
extension ScrollHandleAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.handle = handle
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.handle = handle
    }

    final class Anchor: UIView {
        weak var handle: ScrollHandle?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var above = superview
            while let view = above {
                if let scroll = view as? UIScrollView {
                    handle?.scrollView = scroll
                    return
                }
                above = view.superview
            }
        }
    }
}
#elseif os(macOS)
extension ScrollHandleAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.handle = handle
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.handle = handle
    }

    final class Anchor: NSView {
        weak var handle: ScrollHandle?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            handle?.scrollView = enclosingScrollView
        }
    }
}
#endif
