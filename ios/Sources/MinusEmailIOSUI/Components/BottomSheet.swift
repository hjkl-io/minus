import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// A sheet that comes up over part of the screen: pulled down it goes away,
/// pulled up it takes the whole screen. It goes up by itself when the
/// keyboard comes, which would otherwise cover most of it.
///
/// On an iPhone. An iPad shows a sheet as a panel in the middle of the
/// screen and the Mac as a sheet of the window, neither with a height to
/// pull at.
struct BottomSheet: ViewModifier {
    enum Start {
        /// Half the screen.
        case half
        /// Two thirds of it.
        case tall
    }

    #if os(iOS)
    private let first: PresentationDetent
    @State private var detent: PresentationDetent

    init(start: Start) {
        let first: PresentationDetent = start == .half ? .medium : .fraction(0.67)
        self.first = first
        _detent = State(initialValue: first)
    }

    func body(content: Content) -> some View {
        content
            .presentationDetents([first, .large], selection: $detent)
            .presentationDragIndicator(.visible)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                detent = .large
            }
    }
    #else
    init(start: Start) {}

    func body(content: Content) -> some View {
        content
    }
    #endif
}

extension View {
    func bottomSheet(_ start: BottomSheet.Start = .tall) -> some View {
        modifier(BottomSheet(start: start))
    }
}

extension View {
    /// The heading every sheet has: its name on one line, and the button
    /// that closes it. One place for it, so the sheets look alike on each
    /// device.
    func sheetTitle(_ title: String, closeLabel: String = "Done", close: @escaping () -> Void) -> some View {
        sheetBar(title, closeLabel: closeLabel, close: close)
    }
}
