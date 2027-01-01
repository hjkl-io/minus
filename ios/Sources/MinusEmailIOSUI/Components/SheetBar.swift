import MinusEmailDesign
import SwiftUI

/// The bar every sheet has on a touch device: the cross on one side, the
/// sheet's name in the middle and its main button, when it has one, on
/// the other. It is the app's own and not the system's, so that the two
/// buttons are one height and neither sits in glass: inside a sheet a
/// button is solid.
struct SheetBar<Trailing: View>: View {
    @Environment(\.minusEmailPalette) private var palette
    var title = ""
    var closeLabel = "Cancel"
    var isBusy = false
    let onClose: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ZStack {
            Text(title)
                .minusEmailType(MinusEmailTypography.callout)
                .fontWeight(.semibold)
                .foregroundColor(palette.textPrimary.color)
                .lineLimit(1)
                // Clear of a button on either side.
                .padding(.horizontal, MinusEmailControlSize.large + MinusEmailSpacing.sm)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: MinusEmailSpacing.md) {
                SheetCloseButton(label: closeLabel, action: onClose)
                    .disabled(isBusy)
                Spacer(minLength: 0)
                trailing
            }
        }
        .frame(minHeight: MinusEmailControlSize.medium)
        .padding(.horizontal, MinusEmailBar.sheetSide)
        .padding(.top, MinusEmailBar.sheetTop)
        .padding(.bottom, MinusEmailBar.bottom)
        .background(palette.background.color)
    }
}

extension View {
    /// Gives a sheet its bar and its page. On a touch device the bar is
    /// `SheetBar` and the system's is put away. On the Mac the title is at
    /// the top and the buttons along the foot, as in the composer, and
    /// with no line between them and the page: the system's own bar would
    /// draw one.
    @ViewBuilder
    func sheetBar<Trailing: View>(
        _ title: String,
        closeLabel: String = "Cancel",
        isBusy: Bool = false,
        close: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) -> some View {
        #if os(macOS)
        let foot = MacSheetFoot(closeLabel: closeLabel, isBusy: isBusy, onClose: close, trailing: trailing)
        safeAreaInset(edge: .top, spacing: 0) { MacSheetTitle(title: title) }
            .safeAreaInset(edge: .bottom, spacing: 0) { foot }
        #else
        let bar = SheetBar(title: title, closeLabel: closeLabel, isBusy: isBusy, onClose: close, trailing: trailing)
        navigationTitle(title)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) { bar }
            .sheetPage()
        #endif
    }

    /// A sheet with nothing to confirm.
    func sheetBar(_ title: String, closeLabel: String = "Cancel", close: @escaping () -> Void) -> some View {
        sheetBar(title, closeLabel: closeLabel, close: close) { EmptyView() }
    }
}

private struct SheetPage: ViewModifier {
    @Environment(\.minusEmailPalette) private var palette

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(palette.background.color.ignoresSafeArea())
    }
}

extension View {
    /// The page of every sheet: the app's own background, under a form or
    /// a list as under a message being written.
    func sheetPage() -> some View {
        modifier(SheetPage())
    }
}

#if os(macOS)
/// The name of a sheet on the Mac, over its page.
private struct MacSheetTitle: View {
    @Environment(\.minusEmailPalette) private var palette
    let title: String

    var body: some View {
        Text(title)
            .font(MinusEmailTypography.callout.font(weight: .semibold))
            .foregroundColor(palette.textPrimary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MinusEmailBar.sheetSide)
            .padding(.top, MinusEmailBar.sheetTop)
            .padding(.bottom, MinusEmailSpacing.sm)
            .background(palette.background.color)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The buttons of a sheet on the Mac, under its page: the way out on the
/// left and the main action on the right.
private struct MacSheetFoot<Trailing: View>: View {
    @Environment(\.minusEmailPalette) private var palette
    let closeLabel: String
    let isBusy: Bool
    let onClose: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: MinusEmailSpacing.md) {
            SheetCloseButton(label: closeLabel, action: onClose)
                .disabled(isBusy)
            Spacer(minLength: 0)
            trailing()
        }
        .padding(MinusEmailSpacing.lg)
        .background(palette.background.color)
    }
}
#endif
