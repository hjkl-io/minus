import SwiftUI

/// A sheet for writing in: a message, or an event.
///
/// An iPad gives a sheet a panel in the middle of the screen, which is
/// narrow for writing and leaves most of the screen unused. There it takes
/// the whole screen. An iPhone and a Mac show it as any other sheet.
private struct WritingSheet<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    @ViewBuilder let sheet: (Item) -> Sheet

    func body(content: Content) -> some View {
        #if os(iOS)
        if Platform.isPad {
            content.fullScreenCover(item: $item, content: sheet)
        } else {
            content.sheet(item: $item) { sheet($0).bottomSheet() }
        }
        #else
        content.sheet(item: $item, content: sheet)
        #endif
    }
}

/// What stands for a sheet that is shown or not, and is about nothing.
private struct Shown: Identifiable {
    let id = 0
}

extension View {
    /// A sheet for writing in, about `item`.
    func writingSheet<Item: Identifiable, Sheet: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> Sheet
    ) -> some View {
        modifier(WritingSheet(item: item, sheet: content))
    }

    /// A sheet for writing in, shown or not.
    func writingSheet<Sheet: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Sheet
    ) -> some View {
        let shown = Binding<Shown?>(
            get: { isPresented.wrappedValue ? Shown() : nil },
            set: { isPresented.wrappedValue = $0 != nil }
        )
        return modifier(WritingSheet(item: shown) { _ in content() })
    }
}
