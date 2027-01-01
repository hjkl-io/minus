import Combine
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// Where the visible rows are on screen. A plain object, so recording a
/// frame never redraws the list.
final class RowFrames {
    var frames: [String: CGRect] = [:]

    /// The rows a vertical stretch of the screen touches, top first.
    func ids(between first: CGFloat, and second: CGFloat) -> [String] {
        let top = min(first, second)
        let bottom = max(first, second)
        return frames
            .filter { $0.value.maxY > top && $0.value.minY < bottom }
            .sorted { $0.value.minY < $1.value.minY }
            .map(\.key)
    }

    /// The row at a point of the window.
    func id(at point: CGPoint) -> String? {
        frames.first { $0.value.contains(point) }?.key
    }
}

/// The list of mail. On the phone it is the system's list. The Mac's own
/// list is a table with its own ideas about rows, so there the rows are
/// stacked in a plain scrolling column.
struct MailList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(macOS)
        ScrollView {
            LazyVStack(spacing: 0) {
                content
            }
            .thinScrollBars()
            .pullAnchor()
        }
        #else
        List {
            content
        }
        .listStyle(.plain)
        #endif
    }
}

extension View {
    /// The search field's capsule: glass on the Mac's own app, where the
    /// list scrolls under it.
    @ViewBuilder
    func macSearchField(_ palette: MinusEmailPalette) -> some View {
        if Platform.isMac {
            glassBar(palette)
        } else {
            background(Capsule().fill(palette.surface.color))
                .overlay(Capsule().strokeBorder(palette.separator.color, lineWidth: MinusEmailLine.hairline))
        }
    }
}

/// Swipes that reach a row from somewhere other than a finger on it.
typealias RowSwipeEvents = PassthroughSubject<(id: String, phase: RowSwipe), Never>

/// What a row listens to when it is given no swipes: nothing is ever sent.
let noRowSwipes = RowSwipeEvents()
