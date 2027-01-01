import Combine
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// An inbox row and everything a finger does to it. A sideways drag follows
/// the finger and acts on release; a tap opens; a hold starts a selection;
/// while selecting, a drag down the leading edge selects the rows it passes.
/// Up and down movement is left to the list, so scrolling is never taken.
struct ShortSwipeRow<Content: View>: View {
    @Environment(\.minusEmailPalette) private var palette
    /// True while rows are being selected: no swipes, drag-select instead.
    var selecting = false
    /// The row is the open thread, or the one the keyboard is on.
    var highlighted = false
    /// Swipes from the trackpad, and the name this row answers to.
    var swipes: RowSwipeEvents?
    var swipeID: String?
    /// False where a right swipe has nothing to do (the trash).
    var leadingEnabled = true
    var trailingIcon = "archivebox"
    /// False when the action leaves the row in the list: it settles back
    /// instead of leaving the screen.
    var trailingRemoves = true
    let onLeading: () -> Void
    let onTrailing: () -> Void
    let onTap: () -> Void
    let onHold: () -> Void
    /// A finger is sliding over the rows to select them: where it is, and
    /// whether this slide began the selection.
    var onSelectDrag: (CGFloat, Bool) -> Void = { _, _ in }
    var onSelectDragEnd: () -> Void = {}
    @ViewBuilder var content: Content

    @State private var offset: CGFloat = 0
    @State private var armed = false
    @State private var width: CGFloat = 400
    /// The pointer is over the row, on the Mac.
    @State private var hovering = false
    /// Whether the mouse drag in progress is a swipe, once that is known.
    @State private var dragIsSideways: Bool?
    /// The drag in progress is the one that started the selection.
    @State private var dragBeganSelection = false
    /// How far the row must move before letting go acts.
    private let threshold: CGFloat = 56

    var body: some View {
        ZStack {
            if offset != 0 {
                HStack {
                    if offset > 0 {
                        icon("clock")
                        Spacer()
                    } else {
                        Spacer()
                        icon(trailingIcon)
                    }
                }
                .padding(.horizontal, MinusEmailSpacing.xl)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Archive (or back to the inbox) in the accent colour, snooze
                // in grey, so the two directions are not mistaken.
                .background(
                    armed
                        ? (offset > 0 ? palette.textTertiary.color.opacity(MinusEmailOpacity.disabled) : palette.accent.color)
                        : palette.separator.color
                )
            }
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                // Grey, not the accent: the mark is a place, not an action.
                .background(
                    highlighted
                        ? palette.separator.color.opacity(MinusEmailOpacity.pressed)
                        : (hovering ? palette.surface.color : Color.clear)
                )
                .background(palette.background.color)
                .animation(.easeOut(duration: MinusEmailMotion.standard), value: highlighted)
                .offset(x: offset)
        }
        .clipped()
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { width = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, next in width = next }
            }
        )
        #if canImport(UIKit)
        .overlay {
            RowTouches(
                selecting: selecting,
                onTap: { if offset == 0 { onTap() } },
                onHold: { if offset == 0 { onHold() } },
                onSwipe: swipe,
                onSelectDrag: onSelectDrag,
                onSelectDragEnd: onSelectDragEnd
            )
            .accessibilityHidden(true)
        }
        #else
        .contentShape(Rectangle())
        .onTapGesture {
            if offset == 0 {
                onTap()
            }
        }
        .onHover { hovering = $0 }
        // A mouse has no sideways scroll: pressing and dragging the row
        // sideways swipes it. Dragging up or down selects the rows passed,
        // as holding a row and sliding does on the phone. Dragging does not
        // scroll a list on the Mac, so neither competes with scrolling.
        .gesture(
            // In the window's coordinates, the space the rows report.
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { value in
                    if dragIsSideways == nil {
                        let moved = value.translation
                        dragIsSideways = !selecting && abs(moved.width) > abs(moved.height) * 1.2
                        if dragIsSideways == false {
                            dragBeganSelection = !selecting
                            if !selecting {
                                onHold()
                            }
                            onSelectDrag(value.startLocation.y, dragBeganSelection)
                        }
                    }
                    if dragIsSideways == true {
                        swipe(.moved(value.translation.width))
                    } else {
                        onSelectDrag(value.location.y, dragBeganSelection)
                    }
                }
                .onEnded { value in
                    let sideways = dragIsSideways == true
                    dragIsSideways = nil
                    if sideways {
                        swipe(.ended(distance: value.translation.width, velocity: value.velocity.width))
                    } else {
                        onSelectDragEnd()
                    }
                }
        )
        #endif
        .onReceive(swipes ?? noRowSwipes) { event in
            if event.id == swipeID, !selecting {
                swipe(event.phase)
            }
        }
        .accessibilityAction(.default, onTap)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .symbolSize(MinusEmailIconSize.medium, weight: .semibold)
            // White on the accent; dark on the lighter grey of a snooze.
            .foregroundColor(
                armed
                    ? (offset > 0 ? palette.textPrimary.color : Color.white)
                    : palette.textSecondary.color
            )
    }

    private func swipe(_ phase: RowSwipe) {
        switch phase {
        case .moved(let distance):
            let allowed = leadingEnabled ? distance : min(0, distance)
            offset = allowed
            let far = abs(allowed) >= threshold
            // Felt at the point where letting go will act.
            if far, !armed {
                Haptics.firm()
            }
            armed = far
        case .cancelled:
            settle()
        case .ended(let distance, let velocity):
            // A quick flick counts even when it was short.
            let flung = abs(velocity) > 600 && velocity * distance > 0
            if distance <= -threshold || (distance < 0 && flung) {
                // A flick too short to have been felt on the way.
                if !armed {
                    Haptics.firm()
                }
                if trailingRemoves {
                    finishTrailing(velocity: abs(velocity))
                } else {
                    settle()
                    onTrailing()
                }
            } else if leadingEnabled, distance >= threshold || (distance > 0 && flung) {
                if !armed {
                    Haptics.firm()
                }
                settle()
                onLeading()
            } else {
                settle()
            }
        }
    }

    private func settle() {
        armed = false
        withAnimation(.spring(response: 0.15, dampingFraction: 0.9)) {
            offset = 0
        }
    }

    /// The card carries on off the screen at the speed it was thrown, then
    /// the row is acted on and the list closes over it.
    private func finishTrailing(velocity: CGFloat) {
        // Brisk even from a slow release: the rest of the way takes at most
        // 0.105s, and a hard flick less.
        let remaining = max(0, width + offset)
        let duration = min(0.105, max(0.045, Double(remaining / max(velocity, 3_200))))
        armed = true
        withAnimation(.easeOut(duration: duration)) {
            offset = -width
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            onTrailing()
            // Still here a moment later means the action did not remove it.
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if offset != 0 {
                settle()
            }
        }
    }
}

enum RowSwipe {
    case moved(CGFloat)
    case ended(distance: CGFloat, velocity: CGFloat)
    case cancelled
}
