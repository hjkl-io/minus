import Combine
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

#if os(macOS)
import AppKit

/// Two fingers moving sideways on the trackpad swipe the row under the
/// pointer, as a finger on the glass does on the phone. One watch on the
/// app's scrolling: movement that is not sideways, or not over a row, goes
/// on to the list untouched.
@MainActor
final class TrackpadSwipes: ObservableObject {
    private enum Axis {
        case undecided
        case sideways
        case other
    }

    let events = RowSwipeEvents()
    /// The row at a point of the window, measured from its top left.
    var rowAt: @MainActor (CGPoint) -> String? = { _ in nil }
    var enabled: @MainActor () -> Bool = { true }

    private var monitor: Any?
    private var axis = Axis.other
    private var row: String?
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    /// The glide after a sideways swipe is the swipe's, not the list's.
    private var swallowsMomentum = false

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let used = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return used ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let phase = event.phase
        if phase.isEmpty {
            // The glide after the fingers lift, or a mouse's wheel.
            return !event.momentumPhase.isEmpty && swallowsMomentum
        }
        if phase.contains(.began) || phase.contains(.mayBegin) {
            swallowsMomentum = false
            dx = 0
            dy = 0
            row = nil
            axis = .other
            guard enabled(), let window = event.window, !window.isSheet, window.attachedSheet == nil else {
                return false
            }
            let height = window.contentView?.bounds.height ?? window.frame.height
            let point = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
            row = rowAt(point)
            if row != nil {
                axis = .undecided
            }
            return false
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            defer { axis = .other }
            guard axis == .sideways, let row else { return false }
            swallowsMomentum = true
            events.send((id: row, phase: phase.contains(.cancelled) ? .cancelled : .ended(distance: dx, velocity: 0)))
            // The list saw this movement begin, so it is told that it ended.
            return false
        }
        guard phase.contains(.changed), axis != .other, let row else { return false }
        // The row follows the fingers, whichever way the system scrolls.
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        dx += event.scrollingDeltaX * direction
        dy += event.scrollingDeltaY
        if axis == .undecided {
            if abs(dx) > 8, abs(dx) > abs(dy) * 1.5 {
                axis = .sideways
            } else if abs(dy) > 8 {
                axis = .other
                return false
            } else {
                return false
            }
        }
        events.send((id: row, phase: .moved(dx)))
        return true
    }
}
#endif
