import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

#if canImport(UIKit)
import UIKit

/// A finger held still on the timeline, and where. The view itself takes no
/// touches: it marks out the timeline, and the hold is watched for on the
/// scroll view around it, so taps on events, scrolling and the swipe between
/// days all go on as they did.
struct TimelineHold: UIViewRepresentable {
    /// Whether a hold at this point of the timeline counts at all.
    let accepts: (CGPoint) -> Bool
    let onHold: (CGPoint) -> Void
    /// A mouse or a trackpad dragged from the first point to the second.
    /// A finger's drag is the scroll view's, and is never told here.
    var onDrag: (CGPoint, CGPoint) -> Void = { _, _ in }
    var onDragEnd: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) {
        coordinator.attach(to: nil)
    }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(to: window == nil ? nil : self)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TimelineHold
        private weak var anchor: UIView?
        private var hold: UILongPressGestureRecognizer?
        private var drag: UIPanGestureRecognizer?
        private var dragStart: CGPoint?

        init(_ parent: TimelineHold) {
            self.parent = parent
        }

        /// Watches the scroll view the timeline is in, or stops watching.
        func attach(to anchor: UIView?) {
            if let hold {
                hold.view?.removeGestureRecognizer(hold)
                self.hold = nil
            }
            if let drag {
                drag.view?.removeGestureRecognizer(drag)
                self.drag = nil
            }
            self.anchor = anchor
            var view = anchor?.superview
            while let current = view, !(current is UIScrollView) {
                view = current.superview
            }
            guard let scroll = view else { return }
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            hold.minimumPressDuration = 0.4
            hold.delegate = self
            scroll.addGestureRecognizer(hold)
            self.hold = hold
            let drag = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
            drag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
            drag.delegate = self
            scroll.addGestureRecognizer(drag)
            // With a pointer the scroll view scrolls by its wheel or two
            // fingers; a pressed drag is this one's.
            (scroll as? UIScrollView)?.panGestureRecognizer.require(toFail: drag)
            self.drag = drag
        }

        /// Not on an event or the column of hours: those keep their touches.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let anchor else { return false }
            return parent.accepts(recognizer.location(in: anchor))
        }

        @objc func dragged(_ recognizer: UIPanGestureRecognizer) {
            guard let anchor else { return }
            let now = recognizer.location(in: anchor)
            switch recognizer.state {
            case .began:
                // Where the button went down, not where the drag was noticed.
                let moved = recognizer.translation(in: anchor)
                dragStart = CGPoint(x: now.x - moved.x, y: now.y - moved.y)
                parent.onDrag(dragStart ?? now, now)
            case .changed:
                parent.onDrag(dragStart ?? now, now)
            case .ended, .cancelled, .failed:
                dragStart = nil
                parent.onDragEnd()
            default:
                break
            }
        }

        @objc func held(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, let anchor else { return }
            parent.onHold(recognizer.location(in: anchor))
        }
    }
}
#endif
