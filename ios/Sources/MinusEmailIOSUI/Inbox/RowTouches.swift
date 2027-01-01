import Combine
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

#if canImport(UIKit)
import UIKit

/// The row's gestures, in UIKit. Its pan only begins for sideways movement
/// (or, while selecting, from the leading edge), so the list's own scrolling
/// never has to compete with it.
struct RowTouches: UIViewRepresentable {
    var selecting: Bool
    let onTap: () -> Void
    let onHold: () -> Void
    let onSwipe: (RowSwipe) -> Void
    let onSelectDrag: (CGFloat, Bool) -> Void
    let onSelectDragEnd: () -> Void

    /// The strip, from the leading edge, where a drag selects rows.
    static let selectStrip: CGFloat = 64

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator

        let hold = UILongPressGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.held(_:))
        )
        hold.minimumPressDuration = 0.35
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
        tap.require(toFail: hold)
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.delegate = coordinator

        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private enum Mode {
            case swipe
            case select
        }

        var parent: RowTouches
        private var mode = Mode.swipe
        /// The hold in progress is the one that started the selection.
        private var holdBeganSelection = false

        init(_ parent: RowTouches) {
            self.parent = parent
        }

        @objc func tapped() {
            parent.onTap()
        }

        /// A hold starts a selection, and the same finger can then slide
        /// up or down over more rows to take them in. A hold while already
        /// selecting does the same from the row it is on. The list does not
        /// scroll under a hold: once this recognises, the list's own drag
        /// has lost the touch.
        @objc func held(_ recognizer: UILongPressGestureRecognizer) {
            // Window coordinates, the same space the rows report.
            let y = recognizer.location(in: nil).y
            switch recognizer.state {
            case .began:
                holdBeganSelection = !parent.selecting
                parent.onHold()
                parent.onSelectDrag(y, holdBeganSelection)
            case .changed:
                parent.onSelectDrag(y, holdBeganSelection)
            case .ended, .cancelled, .failed:
                parent.onSelectDragEnd()
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else {
                return true
            }
            if parent.selecting {
                let x = pan.location(in: view).x
                let fromLeading = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
                    ? view.bounds.width - x
                    : x
                guard fromLeading <= RowTouches.selectStrip else { return false }
                mode = .select
                return true
            }
            let velocity = pan.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) * 1.2 else { return false }
            mode = .swipe
            return true
        }

        @objc func panned(_ pan: UIPanGestureRecognizer) {
            switch mode {
            case .select:
                switch pan.state {
                case .began, .changed:
                    // Window coordinates, the same space the rows report.
                    parent.onSelectDrag(pan.location(in: nil).y, false)
                case .ended, .cancelled, .failed:
                    parent.onSelectDragEnd()
                default:
                    break
                }
            case .swipe:
                let distance = pan.translation(in: pan.view).x
                switch pan.state {
                case .began, .changed:
                    parent.onSwipe(.moved(distance))
                case .ended:
                    parent.onSwipe(.ended(distance: distance, velocity: pan.velocity(in: pan.view).x))
                case .cancelled, .failed:
                    parent.onSwipe(.cancelled)
                default:
                    break
                }
            }
        }
    }
}
#endif
